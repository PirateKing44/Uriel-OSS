#!/bin/zsh
# Build a local Uriel OSS macOS release. This script never uploads an artifact.
set -euo pipefail

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
app_root="$repo_root/apps/aionui"
release_root="${1:?Usage: scripts/build-macos-public.sh /absolute/output/path}"
version="${URIELOSS_VERSION:?Set URIELOSS_VERSION to a semver release version, for example 0.1.0}"
identity="${URIELOSS_MAC_SIGN_IDENTITY:?Set URIELOSS_MAC_SIGN_IDENTITY to '-' or a Developer ID Application identity}"

[[ "$release_root" = /* ]] || { print -u2 'Output path must be absolute'; exit 2; }
[[ "$version" =~ '^[0-9]+\.[0-9]+\.[0-9]+([-.][0-9A-Za-z.-]+)?$' ]] || { print -u2 'URIELOSS_VERSION must be semver'; exit 2; }
[[ "$identity" == '-' || "$identity" == 'Developer ID Application:'* ]] || {
  print -u2 'URIELOSS_MAC_SIGN_IDENTITY must be - or a Developer ID Application identity'
  exit 2
}
[[ ! -e "$release_root" ]] || { print -u2 "Refusing to overwrite existing output: $release_root"; exit 2; }

# A release build must not inherit telemetry credentials, publishing credentials,
# or a prior private update URL from the operator's shell.
unset SENTRY_DSN SENTRY_AUTH_TOKEN GH_TOKEN GITHUB_TOKEN URIELOSS_UPDATE_FEED_URL AIONUI_BACKEND_LOCAL_BINARY AIONUI_BACKEND_RUN_ID
export CSC_IDENTITY_AUTO_DISCOVERY=false
export URIELOSS_MAC_SIGN_IDENTITY="$identity"

if [[ "$identity" != '-' ]]; then
  security find-identity -v -p codesigning | grep -Fq "$identity" || {
    print -u2 'Requested Developer ID Application identity is unavailable in this keychain'
    exit 2
  }
fi

[[ -n "${URIELOSS_PRIVATE_IDENTIFIER_FILE:-}" ]] || {
  print -u2 'Set URIELOSS_PRIVATE_IDENTIFIER_FILE to an absolute, private newline-delimited scan list'
  exit 2
}
[[ "$URIELOSS_PRIVATE_IDENTIFIER_FILE" = /* && -f "$URIELOSS_PRIVATE_IDENTIFIER_FILE" ]] || {
  print -u2 'URIELOSS_PRIVATE_IDENTIFIER_FILE must be an existing absolute file'
  exit 2
}
umask 077
mkdir -p "$release_root"
cd "$app_root"
export ELECTRON_CACHE="${ELECTRON_CACHE:-$HOME/Library/Caches/electron}"
export HUSKY=0
mkdir -p "$release_root/build-tools"
ln -s "$(command -v bun)" "$release_root/build-tools/bunx"
export PATH="$release_root/build-tools:$PATH"
export NODE_OPTIONS=--max-old-space-size=8192
export CARGO_BUILD_JOBS="${CARGO_BUILD_JOBS:-3}"
unset RUSTFLAGS
# Unit separators preserve build directories containing spaces.
export CARGO_ENCODED_RUSTFLAGS="--remap-path-prefix=$repo_root=/src"$'\x1f'"--remap-path-prefix=$release_root=/build"$'\x1f'"--remap-path-prefix=$HOME=/home/builder"

# Build the backend from this candidate's source. prepare-aioncore receives
# this local bundle and must not download a binary from a release or artifact.
backend_bundle="$release_root/backend-bundle"
backend_target="$release_root/cargo-target"
prepare_data="$release_root/prepare-data"
staged_backend="$app_root/resources/bundled-aioncore/darwin-arm64"
[[ ! -e "$app_root/public/licenses" && ! -e "$app_root/out" ]] || { print -u2 "Build from a clean checkout"; exit 1; }
[[ ! -e "$staged_backend" ]] || { print -u2 "Refusing to replace existing bundled backend: $staged_backend"; exit 1; }
cleanup_local_build() {
  rm -rf -- "$app_root/public/licenses" "$release_root/build-tools" "$backend_bundle" "$backend_target" "$prepare_data" "$staged_backend"
}
trap cleanup_local_build EXIT
mkdir -p "$backend_bundle"
(
  cd "$repo_root/services/aioncore"
  CARGO_TARGET_DIR="$backend_target" cargo build --release --locked --bin aioncore --target aarch64-apple-darwin
)
cp "$backend_target/aarch64-apple-darwin/release/aioncore" "$backend_bundle/aioncore"
"$backend_bundle/aioncore" --data-dir "$prepare_data" prepare-managed-resources --bundle-out "$backend_bundle/managed-resources"
rm -rf -- "$prepare_data"
export AIONUI_BACKEND_LOCAL_BUNDLE_DIR="$backend_bundle"

[[ ! -e "$backend_bundle/managed-resources/cli" ]] || { print -u2 'Unexpected bundled CLI'; exit 1; }
[[ -f "$backend_bundle/managed-resources/manifest.json" ]] || { print -u2 'Missing managed resources'; exit 1; }
mkdir -p public/licenses
for file in LICENSE NOTICE THIRD_PARTY_NOTICES.md; do cp "$repo_root/$file" "public/licenses/$file"; done
bun install --frozen-lockfile
node scripts/build-with-builder.js arm64 --mac --arm64 --force "-c.extraMetadata.version=$version"

artifact="Uriel-$version-mac-arm64"
for file in "out/$artifact.dmg" "out/$artifact.zip"; do
  [[ -f "$file" ]] || { print -u2 "Expected artifact was not built: $file"; exit 1; }
done

cp "out/$artifact.dmg" "out/$artifact.zip" "$release_root/"
ditto "out/mac-arm64/Uriel.app" "$release_root/Uriel.app"
# The standalone service runs on the user's Mac, independently of Electron.
host="$release_root/host"
mkdir -p "$host/bundled-aioncore"
ditto "$backend_bundle" "$host/bundled-aioncore/darwin-arm64"
ditto out/renderer "$host/static"
bun build --compile --outfile="$host/aionui-web" packages/web-cli/src/index.ts
printf '{"name":"uriel-oss-host","version":"%s"}\n' "$version" > "$host/package.json"
for file in LICENSE NOTICE THIRD_PARTY_NOTICES.md; do cp "$repo_root/$file" "$host/"; done
if [[ "$identity" != '-' ]]; then
  codesign --force --options runtime --timestamp --sign "$identity" "$release_root/$artifact.dmg"
  codesign --force --options runtime --timestamp --sign "$identity" --entitlements entitlements.plist "$host/aionui-web"
  codesign --force --options runtime --timestamp --sign "$identity" "$host/bundled-aioncore/darwin-arm64/aioncore"
fi
ditto -c -k --keepParent "$host" "$release_root/Uriel-Host-$version-mac-arm64.zip"
(
  cd "$release_root"
  shasum -a 256 "$artifact.dmg" "$artifact.zip" "Uriel-Host-$version-mac-arm64.zip" > SHA256SUMS
)

"$repo_root/scripts/verify-macos-public-release.sh" "$release_root" "$identity"
print "Built local artifacts in $release_root"
