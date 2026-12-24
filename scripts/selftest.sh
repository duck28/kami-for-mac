#!/bin/bash
# Runs the in-app self-test of a debug build. All parts run at the same time, in temporary folders.
#   OUT=/tmp/kami-test ./build.sh debug && APP=/tmp/kami-test/Kami.app scripts/selftest.sh [log folder]
# It works on a copy of the app with its own bundle ID, so an installed Kami and its settings stay untouched.
# The test windows take the keyboard focus for up to a minute. PARTS="text" runs only that part;
# PARTS="demo" saves pictures of sample pages instead.
set -uo pipefail
cd "$(dirname "$0")/.."
LOGS="${1:-$(mktemp -d)}"; TMP="$(mktemp -d)"; ID=dev.rollando.kami.selftest
trap 'defaults delete $ID >/dev/null 2>&1; rm -rf "$TMP"' EXIT
cp -R "${APP:-build/Kami.app}" "$TMP/KamiSelfTest.app"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $ID" "$TMP/KamiSelfTest.app/Contents/Info.plist" || exit 1
codesign --force --deep --sign - "$TMP/KamiSelfTest.app" 2>/dev/null || exit 1
BIN="$TMP/KamiSelfTest.app/Contents/MacOS/Kami"
mkdir -p "$LOGS"/{app,text,board,themes,ai,vault,demo} "$TMP/home/Library/Preferences"
PIDS=()
for p in ${PARTS:-app text board themes ai vault}; do
  H="$HOME"; [ $p = vault ] && H="$TMP/home"
  CFFIXED_USER_HOME="$H" KAMI_SELFTEST="$LOGS/$p" KAMI_SELFTEST_PART=$p "$BIN" >"$LOGS/$p.log" 2>&1 & PIDS+=($!)
done
( sleep 180; kill "${PIDS[@]}" 2>/dev/null ) & W=$! # nothing here takes that long unless it hangs
R=0; for p in "${PIDS[@]}"; do wait $p || R=1; done
pkill -P $W 2>/dev/null; kill $W 2>/dev/null
for p in ${PARTS:-app text board themes ai vault}; do cat "$LOGS/$p.log"; done
exit $R
