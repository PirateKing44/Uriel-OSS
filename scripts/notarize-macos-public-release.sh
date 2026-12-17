#!/bin/zsh
# Submit and staple an already Developer ID-signed release. Upload is deliberately separate.
set -euo pipefail

release_root="${1:?Usage: scripts/notarize-macos-public-release.sh /absolute/release/path}"
[[ "$release_root" = /* && -d "$release_root" ]] || { print -u2 'Release path must be an existing absolute directory'; exit 2; }
: "${URIELOSS_NOTARY_KEY_ID:?Set URIELOSS_NOTARY_KEY_ID}"
: "${URIELOSS_NOTARY_ISSUER:?Set URIELOSS_NOTARY_ISSUER}"
: "${URIELOSS_NOTARY_KEY_PATH:?Set URIELOSS_NOTARY_KEY_PATH to an absolute .p8 path}"
[[ "$URIELOSS_NOTARY_KEY_PATH" = /* && -f "$URIELOSS_NOTARY_KEY_PATH" ]] || { print -u2 'Notary key must be an existing absolute path'; exit 2; }

unset SENTRY_DSN SENTRY_AUTH_TOKEN GH_TOKEN GITHUB_TOKEN
dmgs=("$release_root"/*.dmg(N))
zips=("$release_root"/*.zip(N))
(( ${#dmgs} == 1 && ${#zips} == 2 )) || { print -u2 'Expected exactly one DMG and two ZIPs'; exit 1; }

identity="${URIELOSS_MAC_SIGN_IDENTITY:?Supply the Developer ID Application identity}"
[[ "$identity" == 'Developer ID Application:'* ]] || exit 2
"$(dirname "$0")/verify-macos-public-release.sh" "$release_root" "$identity"
for artifact in "$dmgs[@]" "$zips[@]"; do
  xcrun notarytool submit "$artifact" --key "$URIELOSS_NOTARY_KEY_PATH" --key-id "$URIELOSS_NOTARY_KEY_ID" --issuer "$URIELOSS_NOTARY_ISSUER" --wait --output-format json | python3 -c 'import json,sys; sys.exit(0 if json.load(sys.stdin).get("status") == "Accepted" else 1)' 
done
xcrun stapler staple "$dmgs[1]"
xcrun stapler validate "$dmgs[1]"
spctl --assess --type open --context context:primary-signature --verbose=4 "$dmgs[1]"
(
  cd "$release_root"
  shasum -a 256 *.dmg *.zip > SHA256SUMS
)
print 'Notarization and stapling passed. Upload remains a separate manual release step.'
