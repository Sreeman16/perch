#!/bin/bash
# Builds and runs the tests. The notch opens and closes by itself for a few seconds. Pass a folder for the screenshots.
set -euo pipefail
cd "$(dirname "$0")"
OUT="${1:-build/tests}"; mkdir -p "$OUT"; OUT="$(cd "$OUT" && pwd)"
BIN="$(mktemp -d)"; trap 'rm -rf "$BIN"; defaults delete perch-tests >/dev/null 2>&1 || true; rm -f "$HOME"/Library/Preferences/perch-tests*.plist' EXIT
SOURCES=(); while IFS= read -r f; do SOURCES+=("$f"); done < <(find Sources -name '*.swift' ! -name main.swift | sort)
swiftc -suppress-warnings -swift-version 5 -target arm64-apple-macos14.0 "${SOURCES[@]}" Tests/main.swift -o "$BIN/perch-tests"
PIDS=(); FAILED=0
for g in parts windows tabs tools search more new rest links last settings routine medicine; do PERCH_DATA="$BIN/data-$g" PERCH_HOME="$BIN/home/$g" "$BIN/perch-tests" "$OUT" $g >"$BIN/$g.log" 2>"$BIN/$g.err" & PIDS+=($!); done
for p in "${PIDS[@]}"; do wait "$p" || FAILED=1; done
cat "$BIN"/{parts,windows,tabs,tools,search,more,new,rest,links,last,settings,routine,medicine}.log
grep -hv sandbox_extension "$BIN"/*.err || true
exit $FAILED
