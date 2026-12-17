#!/bin/zsh
# Build an iPhone/iPad Simulator copy of Uriel from the committed Xcode project.
# The app needs iOS 26 and Xcode 26; the Mac uses the Electron desktop app.
set -euo pipefail

APPLE_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUTPUT_ROOT="${1:-$APPLE_ROOT/../../dist/apple}"
DERIVED="$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/uriel-ios.XXXXXX")"
[[ -d "$DERIVED" && ! -L "$DERIVED" && "$DERIVED" == /*/uriel-ios.?????? ]] || exit 1
IOS_APP="$OUTPUT_ROOT/Uriel-Simulator.app"

cleanup() {
  rm -rf "$DERIVED"
}
trap cleanup EXIT

mkdir -p "$OUTPUT_ROOT"
rm -rf "$IOS_APP"

DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild \
  -project "$APPLE_ROOT/CCCommandCenter.xcodeproj" \
  -scheme CCCommandCenter \
  -configuration Release \
  -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath "$DERIVED" \
  OTHER_SWIFT_FLAGS='$(inherited) -file-prefix-map $(SRCROOT)=/src/apple' \
  CODE_SIGNING_ALLOWED=NO \
  build

ditto "$DERIVED/Build/Products/Release-iphonesimulator/Uriel.app" "$IOS_APP"
xcrun strip -S -x "$IOS_APP/Uriel"
codesign --force --sign - --timestamp=none "$IOS_APP"
codesign --verify --deep --strict "$IOS_APP"
rm -f "$OUTPUT_ROOT/Uriel-iOS-Simulator.zip"
ditto -c -k --norsrc --keepParent "$IOS_APP" "$OUTPUT_ROOT/Uriel-iOS-Simulator.zip"

printf 'iOS Simulator: %s\n' "$IOS_APP"
