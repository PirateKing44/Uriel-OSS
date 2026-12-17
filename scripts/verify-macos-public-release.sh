#!/bin/zsh
# Verify an already-built Uriel OSS macOS release before a human uploads it.
set -euo pipefail

release_root="${1:?Usage: scripts/verify-macos-public-release.sh /absolute/release/path <identity-or-minus>}"
identity="${2:?Pass the identity used to build, or '-'}"
scan_list="${URIELOSS_PRIVATE_IDENTIFIER_FILE:?Set URIELOSS_PRIVATE_IDENTIFIER_FILE to an absolute, private newline-delimited scan list}"
[[ "$release_root" = /* && -d "$release_root" ]] || { print -u2 'Release path must be an existing absolute directory'; exit 2; }
[[ "$scan_list" = /* && -f "$scan_list" ]] || { print -u2 'URIELOSS_PRIVATE_IDENTIFIER_FILE must be an existing absolute file'; exit 2; }
app="$release_root/Uriel.app"
[[ -d "$app" ]] || { print -u2 "Missing app bundle: $app"; exit 1; }

codesign --verify --deep --strict "$app"
bundle_id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist")"
[[ "$bundle_id" == 'org.urieloss.desktop' ]] || { print -u2 "Unexpected bundle identifier: $bundle_id"; exit 1; }

if [[ "$identity" == '-' ]]; then
  codesign -dvv "$app" 2>&1 | grep -Fx 'Signature=adhoc' || {
    print -u2 'Developer build was expected to be ad-hoc signed'
    exit 1
  }
else
  codesign -dvv "$app" 2>&1 | grep -F "Authority=$identity" || {
    print -u2 'App is not signed with the requested Developer ID identity'
    exit 1
  }
fi

resources="$app/Contents/Resources"
[[ ! -e "$resources/bundled-aioncore/darwin-arm64/managed-resources/cli" ]] || {
  print -u2 'Refusing a release with bundled third-party agent CLIs'
  exit 1
}

host="$release_root/host"
[[ -s "$host/aionui-web" && -s "$host/bundled-aioncore/darwin-arm64/aioncore" && -f "$host/static/index.html" ]] || exit 1
[[ -f "$resources/bundled-aioncore/darwin-arm64/aioncore" && -f "$resources/app.asar" ]] || exit 1
if [[ "$identity" != '-' ]]; then
  for binary in "$host/aionui-web" "$host/bundled-aioncore/darwin-arm64/aioncore"; do
    codesign --verify --strict "$binary"
    codesign -dvv "$binary" 2>&1 | grep -Fx "Authority=$identity" >/dev/null
  done
fi
python3 "$(dirname "$0")/scan-artifacts.py" "$scan_list" "$app" "$host"
[[ -f "$release_root/SHA256SUMS" ]] || { print -u2 'Missing SHA256SUMS'; exit 1; }
(
  cd "$release_root"
  shasum -a 256 -c SHA256SUMS
)
print 'Mac release verification passed.'
