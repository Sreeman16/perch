#!/bin/bash
# Builds Perch.app into ./build
set -euo pipefail
cd "$(dirname "$0")"
APP=build/Perch.app
rm -rf build
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" build/AppIcon.iconset

SOURCES=(); while IFS= read -r f; do SOURCES+=("$f"); done < <(find Sources -name '*.swift' | sort)
swiftc -O -swift-version 5 -target arm64-apple-macos14.0 -file-prefix-map "$PWD=." "${SOURCES[@]}" -o "$APP/Contents/MacOS/Perch"
clang -Os -arch arm64 -arch arm64e -mmacosx-version-min=14.0 -fobjc-arc -dynamiclib -framework Foundation -w helper/nowplaying.m -o "$APP/Contents/Resources/nowplaying.dylib"
clang -Os -arch arm64 -mmacosx-version-min=14.0 -fobjc-arc -framework Foundation -framework IOKit -framework Security helper/fans.m -o "$APP/Contents/Resources/perch-fans"
cp helper/nowplaying.pl "$APP/Contents/Resources/"
cp Resources/Info.plist "$APP/Contents/Info.plist"
# Set by release.sh: where this app looks for updates. Without it, updating is off.
if [ -n "${UPDATE_FEED:-}" ]; then
  /usr/libexec/PlistBuddy -c "Add UpdateFeed string $UPDATE_FEED" "$APP/Contents/Info.plist"
fi

swift tools/make_icon.swift Resources/Icon/artwork.png Resources/Icon/body.svg build/icon_1024.png
for s in 16 32 128 256 512; do
  # macOS puts a gray tile behind icons that carry their own 16 and 32 pixel versions, so it scales the larger ones instead.
  [ $s -lt 128 ] || sips -z $s $s build/icon_1024.png --out build/AppIcon.iconset/icon_${s}x${s}.png >/dev/null
  d=$((s * 2))
  sips -z $d $d build/icon_1024.png --out build/AppIcon.iconset/icon_${s}x${s}@2x.png >/dev/null
done
iconutil -c icns build/AppIcon.iconset -o "$APP/Contents/Resources/AppIcon.icns"

# The public download is signed with Perch's own certificate (see release.sh). Otherwise a developer identity is used when there
# is one, so macOS keeps permissions across rebuilds. Ad-hoc signing ties permissions to one exact build.
if [ -n "${SIGN_KEYCHAIN:-}" ]; then
  SIGN=(--keychain "$SIGN_KEYCHAIN" --sign "$SIGN_ID")
else
  IDENTITY=$(security find-identity -v -p codesigning 2>/dev/null | awk '/Apple Development|Developer ID Application/ {print $2; exit}')
  [ -n "$IDENTITY" ] || echo "note: no signing identity found, so permissions must be given again after each rebuild"
  SIGN=(--sign "${IDENTITY:--}")
fi
codesign --force "${SIGN[@]}" "$APP/Contents/Resources/nowplaying.dylib"
codesign --force --options runtime --identifier local.perch.fans "${SIGN[@]}" "$APP/Contents/Resources/perch-fans"
codesign --force "${SIGN[@]}" "$APP"
echo "Built $APP"
