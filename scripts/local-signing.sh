# Sourced by the local build and install scripts.

kap2_local_signing_fingerprint() {
  local file="$HOME/Library/Application Support/Kap2/local-signing-fingerprint"
  [[ -z "${APPLE_SIGNING_IDENTITY:-}" && -e "$file" ]] || return 0

  local fingerprint
  fingerprint=$(/bin/cat "$file") || return 1
  if [[ ! "$fingerprint" =~ ^[0-9a-fA-F]{40}$ ]]; then
    printf 'Invalid local signing certificate fingerprint in %s\n' "$file" >&2
    return 1
  fi
  printf '%s\n' "$fingerprint"
}

kap2_verify_local_signature() {
  local app=$1 fingerprint=$2
  /usr/bin/codesign --verify --strict -R="certificate leaf = H\"$fingerprint\"" "$app"
}

kap2_sign_local_app() {
  local app=$1 fingerprint=$2
  /usr/bin/codesign --force --sign "$fingerprint" --timestamp=none --options runtime \
    --entitlements src-tauri/Entitlements.plist "$app"
  kap2_verify_local_signature "$app" "$fingerprint"
}
