#!/bin/bash
# Makes the files for a GitHub release in ./release: a disk image for people, and a ZIP plus a small JSON file for the app's own updates.
#   ./release.sh https://github.com/OWNER/perch "What's new"
# Raise CFBundleShortVersionString and CFBundleVersion in Resources/Info.plist first.
# It signs with Perch's own certificate. Keep using the same one, or people can't update and must give every permission again.
set -euo pipefail
cd "$(dirname "$0")"
REPO="${1%/}"; NOTES="${2:-}"
KEYS="${PERCH_SIGNING:-$HOME/Library/Application Support/Perch Signing}"
export SIGN_KEYCHAIN="$KEYS/perch.keychain-db"
SIGN_ID=$(openssl x509 -in "$KEYS/perch.cer" -noout -fingerprint -sha1 | sed 's/.*=//; s/://g'); export SIGN_ID
security unlock-keychain -p "$(cat "$KEYS/password")" "$SIGN_KEYCHAIN"

UPDATE_FEED="$REPO/releases/latest/download/Perch.json" ./build.sh
APP=build/Perch.app
VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$APP/Contents/Info.plist")
codesign --verify --strict --deep "$APP"
if grep -rqa "$HOME" "$APP"; then echo "This build mentions your home folder, so it wasn't packed." >&2; exit 1; fi

rm -rf release; mkdir -p release
ditto -c -k --norsrc --noextattr --keepParent "$APP" "release/Perch-$VERSION.zip"
STAGE=$(mktemp -d); trap 'rm -rf "$STAGE"' EXIT
ditto --norsrc --noextattr "$APP" "$STAGE/Perch.app"; ln -s /Applications "$STAGE/Applications"
hdiutil create -quiet -volname Perch -srcfolder "$STAGE" -format UDZO -ov release/Perch.dmg
VERSION="$VERSION" URL="$REPO/releases/download/v$VERSION/Perch-$VERSION.zip" NOTES="$NOTES" python3 -c 'import json, os
e = os.environ
print(json.dumps({"version": e["VERSION"], "url": e["URL"], "notes": e["NOTES"] or None}, indent=2, ensure_ascii=False))' > release/Perch.json
(cd release && shasum -a 256 Perch.dmg "Perch-$VERSION.zip" > checksums.txt)
echo "Ready in release/ for v$VERSION"
