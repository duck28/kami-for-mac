#!/bin/bash
# Builds Kami.app and a disk image to install it, without Xcode or an Apple Developer account.
#
#   ./build.sh            release build -> build/Kami.app and build/Kami.dmg
#   ./build.sh debug      debug build (no disk image)
#   OUT=dir ./build.sh    build into another folder, for example while build/Kami.app is running
#
# The app is ad-hoc signed unless you pass a signing identity:
#
#   SIGN_IDENTITY="Developer ID Application: ..." ./build.sh
set -euo pipefail
cd "$(dirname "$0")"

# SwiftUI in the macOS 27 SDK needs macros that ship only with Xcode. With just the Command Line
# Tools, build against the newest macOS 26 SDK instead.
if [ -z "${SDKROOT:-}" ] && ! xcodebuild -version >/dev/null 2>&1; then
    SDK="$(ls -d /Library/Developer/CommandLineTools/SDKs/MacOSX26.*.sdk 2>/dev/null | sort -V | tail -1)"
    if [ -n "$SDK" ]; then export SDKROOT="$SDK"; fi
fi

CONFIG="${1:-release}"
OUT="${OUT:-build}"
APP="$OUT/Kami.app"
# Replacing the files of a running app can crash it or lose unsaved work.
if [ -d "$APP" ] && pgrep -f "$(cd "$APP" && pwd -P)/Contents/MacOS/Kami" >/dev/null; then
    echo "$APP is running. Quit it first, or build elsewhere with OUT=dir." >&2; exit 1
fi
EXTRA_FLAGS=()
if [ -n "${SWIFT_BUILD_FLAGS:-}" ]; then
    read -r -a EXTRA_FLAGS <<< "$SWIFT_BUILD_FLAGS"
fi

# Build universal binary (Apple silicon + Intel) unless ARCHS is overridden.
ARCH_LIST=(${ARCHS:-arm64 x86_64})
WORK_TMP="$(mktemp -d)"
trap 'rm -rf "$WORK_TMP"' EXIT
BINARIES=()
for ARCH in "${ARCH_LIST[@]}"; do
    swift build -c "$CONFIG" --triple "$ARCH-apple-macosx14.0" ${EXTRA_FLAGS[@]+"${EXTRA_FLAGS[@]}"}
    BIN_SRC="$(swift build -c "$CONFIG" --triple "$ARCH-apple-macosx14.0" ${EXTRA_FLAGS[@]+"${EXTRA_FLAGS[@]}"} --show-bin-path)/Kami"
    BIN_DST="$WORK_TMP/Kami-$ARCH"
    cp "$BIN_SRC" "$BIN_DST"
    BINARIES+=("$BIN_DST")
done

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
if [ "${#BINARIES[@]}" -gt 1 ]; then
    lipo -create "${BINARIES[@]}" -output "$APP/Contents/MacOS/Kami"
else
    cp "${BINARIES[0]}" "$APP/Contents/MacOS/Kami"
fi
chmod +x "$APP/Contents/MacOS/Kami"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

codesign --force --deep --sign "${SIGN_IDENTITY:--}" "$APP"
echo "Built $APP (signed with: ${SIGN_IDENTITY:-ad-hoc})"

if [ "$CONFIG" = "release" ]; then
    STAGE="$WORK_TMP/dmg"
    mkdir -p "$STAGE"
    cp -R "$APP" "$STAGE/"
    ln -s /Applications "$STAGE/Applications"
    rm -f "$OUT/Kami.dmg"
    hdiutil create -volname "Kami" -srcfolder "$STAGE" -fs HFS+ -format UDZO -quiet "$OUT/Kami.dmg"
    echo "Built $OUT/Kami.dmg"
fi
echo "Run it with: open $APP"
