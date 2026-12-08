#!/bin/bash
# Builds DisplayMemory.app into ./build.
#
# Signing: uses $CODESIGN_IDENTITY if set, otherwise the first "Apple Development"
# certificate in your keychain, otherwise an ad-hoc signature.
# A real certificate keeps the Accessibility permission across rebuilds;
# with ad-hoc signing macOS asks for it again after every build.
set -euo pipefail

cd "$(dirname "$0")/.."

swift build -c release
BIN="$(swift build -c release --show-bin-path)/DisplayMemory"

APP="build/DisplayMemory.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp "$BIN" "$APP/Contents/MacOS/DisplayMemory"
cp "Resources/Info.plist" "$APP/Contents/Info.plist"

IDENTITY="${CODESIGN_IDENTITY:-}"
if [ -z "$IDENTITY" ]; then
    IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null \
        | awk -F'"' '/Apple Development/ {print $2; exit}')"
fi
if [ -z "$IDENTITY" ]; then
    IDENTITY="-"
    echo "No signing certificate found: using an ad-hoc signature."
fi

codesign --force --options runtime --sign "$IDENTITY" "$APP"
codesign --verify --strict "$APP"

echo "Built $APP"
