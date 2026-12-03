#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

mode=${1:-launch}
case "$mode" in
  launch|agent) ;;
  *) printf 'Usage: %s [launch|agent]\n' "$0" >&2; exit 2 ;;
esac
product=$(plutil -extract productName raw -o - src-tauri/tauri.conf.json)
version=$(plutil -extract version raw -o - src-tauri/tauri.conf.json)
dmg="${KAP2_DMG_PATH:-$PWD/src-tauri/target/release/bundle/dmg/${product}_${version}_aarch64.dmg}"
work=$(mktemp -d)
mount="$work/mount"
app="$work/Applications/$product.app"
launcher="$work/verify-app-launch"
mounted=false
cleanup() {
  if [[ -x "$launcher" ]]; then "$launcher" stop "$app" || true; fi
  if [[ "$mounted" == true ]]; then hdiutil detach "$mount" || return; fi
  rm -rf "$work"
}
trap cleanup EXIT

mkdir -p "$mount" "$work/Applications"
hdiutil attach -readonly -nobrowse -mountpoint "$mount" "$dmg"
mounted=true
ditto "$mount/$product.app" "$app"
hdiutil detach "$mount"
mounted=false
codesign --verify --deep --strict "$app"
xcrun swiftc -swift-version 6 scripts/verify-app-launch.swift -o "$launcher"
"$launcher" start "$app"
if [[ "$mode" == agent ]]; then
  node scripts/verify-agent-control.mjs "$app/Contents/MacOS/$product" "$launcher" "$app" "${2:?Pass the path to the recording fixture}"
fi
