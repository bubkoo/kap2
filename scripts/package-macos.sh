#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
source scripts/local-signing.sh
mode=${1:-preview}
bundles=app,dmg
local_fingerprint=
case "$mode" in
  preview|unsigned)
    unset APPLE_CERTIFICATE APPLE_CERTIFICATE_PASSWORD
    export APPLE_SIGNING_IDENTITY=-
    ;;
  local)
    unset APPLE_CERTIFICATE APPLE_CERTIFICATE_PASSWORD APPLE_ID APPLE_PASSWORD APPLE_TEAM_ID
    unset APPLE_API_KEY APPLE_API_ISSUER APPLE_API_KEY_PATH
    local_fingerprint=$(kap2_local_signing_fingerprint)
    if [[ -z "$local_fingerprint" ]]; then
      export APPLE_SIGNING_IDENTITY="${APPLE_SIGNING_IDENTITY:--}"
    fi
    bundles=app
    ;;
  release)
    : "${APPLE_SIGNING_IDENTITY:?Set the Developer ID Application signing identity.}"
    : "${APPLE_API_KEY:?Set the App Store Connect API key ID.}"
    : "${APPLE_API_ISSUER:?Set the App Store Connect API issuer ID.}"
    : "${APPLE_API_KEY_PATH:?Set the path to the App Store Connect private key.}"
    [[ -r "$APPLE_API_KEY_PATH" ]]
    ;;
  *)
    printf 'Usage: bash scripts/package-macos.sh [unsigned|preview|local|release]\n' >&2
    exit 2
    ;;
esac

[[ "$(uname -m)" == arm64 ]]
export CARGO_TARGET_DIR="$PWD/src-tauri/target"
if [[ -n "$local_fingerprint" ]]; then
  npm run tauri build -- --bundles "$bundles" --ci --no-sign -- --locked
else
  npm run tauri build -- --bundles "$bundles" --ci -- --locked
fi

config=src-tauri/tauri.conf.json
product=$(/usr/bin/plutil -extract productName raw -o - "$config")
version=$(/usr/bin/plutil -extract version raw -o - "$config")
app="$CARGO_TARGET_DIR/release/bundle/macos/$product.app"
dmg="$CARGO_TARGET_DIR/release/bundle/dmg/${product}_${version}_aarch64.dmg"

verify_app() {
  local bundle=$1
  local item
  /usr/bin/codesign --verify --deep --strict "$bundle"
  [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$bundle/Contents/Info.plist")" == com.bubkoo.kap2 ]]
  [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$bundle/Contents/Info.plist")" == "$version" ]]
  [[ -r "$bundle/Contents/Resources/kap-plugin-host.cjs" ]]
  node scripts/localizations.mjs --verify-app "$bundle"
  [[ -x "$bundle/Contents/MacOS/$product" && ! -e "$bundle/Contents/MacOS/kap2ctl" ]]
  "$bundle/Contents/MacOS/$product" --help >/dev/null
  while IFS= read -r -d '' item; do
    if [[ "$(/usr/bin/file -b "$item")" == Mach-O* ]]; then
      /usr/bin/lipo "$item" -verify_arch arm64
    fi
  done < <(/usr/bin/find "$bundle/Contents" -type f -print0)
}

if [[ -n "$local_fingerprint" ]]; then
  kap2_sign_local_app "$app" "$local_fingerprint"
fi
verify_app "$app"
if [[ "$mode" == local ]]; then
  printf 'Verified local app %s\n' "$app"
  exit 0
fi
if [[ "$mode" == release ]]; then
  signature=$(/usr/bin/codesign -dvv "$app" 2>&1)
  [[ "$signature" == *"Authority=Developer ID Application:"* ]]
  xcrun stapler validate "$app"
  /usr/bin/codesign --verify "$dmg"
  xcrun notarytool submit "$dmg" --key "$APPLE_API_KEY_PATH" --key-id "$APPLE_API_KEY" \
    --issuer "$APPLE_API_ISSUER" --wait
  xcrun stapler staple "$dmg"
  xcrun stapler validate "$dmg"
fi

/usr/bin/hdiutil verify "$dmg"
mount_dir=$(mktemp -d)
mounted=false
cleanup_image() {
  if [[ "$mounted" == true ]]; then /usr/bin/hdiutil detach "$mount_dir"; fi
  /bin/rmdir "$mount_dir"
}
trap cleanup_image EXIT
/usr/bin/hdiutil attach -readonly -nobrowse -mountpoint "$mount_dir" "$dmg"
mounted=true
verify_app "$mount_dir/$product.app"
/usr/bin/cmp "$app/Contents/MacOS/$product" "$mount_dir/$product.app/Contents/MacOS/$product"
printf 'Verified %s installer %s\n' "$mode" "$dmg"
