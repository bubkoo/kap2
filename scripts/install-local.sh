#!/bin/bash
set -euo pipefail

usage() {
  printf 'Usage: bash scripts/install-local.sh [--reuse]\n\n'
  printf 'Build and install Kap2 in /Applications. Use --reuse to install the app from the last build.\n'
}

fail() {
  printf '%s\n' "$1" >&2
  exit 1
}

if (( $# > 1 )); then
  usage >&2
  exit 2
fi
case "${1:-}" in
  "") reuse=false ;;
  --reuse) reuse=true ;;
  --help|-h) usage; exit 0 ;;
  *) usage >&2; exit 2 ;;
esac

[[ "$(uname -m)" == arm64 ]] || fail "This installer requires an Apple Silicon Mac."
cd "$(dirname "$0")/.."
source scripts/local-signing.sh
config=src-tauri/tauri.conf.json
product=$(/usr/bin/plutil -extract productName raw -o - "$config")
bundle_id=$(/usr/bin/plutil -extract identifier raw -o - "$config")
target="$PWD/src-tauri/target"
built="$target/release/bundle/macos/$product.app"
installed=/Applications/Kap2.app
staging=/Applications/.kap2-local-install
previous=

/bin/mkdir -m 700 "$staging" ||
  fail "Could not reserve $staging. Check write access and whether another install is running."
cleanup() {
  if [[ -n "$previous" && -d "$previous" && ! -e "$installed" ]]; then
    /bin/mv -n "$previous" "$installed" || printf 'Previous app is available at %s\n' "$previous" >&2
  fi
  /bin/rm -rf "$staging"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

if [[ "$reuse" == false ]]; then
  bash scripts/package-macos.sh local
fi

bundle_identifier() {
  /usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$1/Contents/Info.plist"
}

code_hash() {
  /usr/bin/codesign -d --verbose=4 "$1" 2>&1 | /usr/bin/sed -n 's/^CDHash=//p'
}

requirement() {
  /usr/bin/codesign -d -r- "$1" 2>&1 | /usr/bin/sed -n '/designated => /p'
}

[[ -x "$built/Contents/MacOS/$product" ]] ||
  fail "No bundled app found. Run the installer without --reuse to build it."
[[ "$(bundle_identifier "$built")" == "$bundle_id" ]] || fail "The bundled app has an unexpected identifier."
/usr/bin/codesign --verify --deep --strict "$built"
local_fingerprint=$(kap2_local_signing_fingerprint)
if [[ -n "$local_fingerprint" ]]; then
  kap2_verify_local_signature "$built" "$local_fingerprint" ||
    fail "Run the installer without --reuse to build with the configured local signing certificate."
fi
old_requirement=
if [[ -e "$installed" || -L "$installed" ]]; then
  [[ -d "$installed" && ! -L "$installed" && "$(bundle_identifier "$installed")" == "$bundle_id" ]] ||
    fail "$installed is occupied by a different app."
  if /usr/bin/codesign --verify --deep --strict "$installed" 2>/dev/null &&
     [[ "$(code_hash "$built")" == "$(code_hash "$installed")" ]]; then
    printf 'Kap2 is already up to date in /Applications.\n'
    exit 0
  fi
  old_requirement=$(requirement "$installed" || true)
fi

candidate="$staging/Kap2.app"
/usr/bin/ditto "$built" "$candidate"
/usr/bin/codesign --verify --deep --strict "$candidate"
new_requirement=$(requirement "$candidate")

xcrun swift - "$installed" "$bundle_id" <<'SWIFT'
import AppKit
import Darwin

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

let path = URL(filePath: CommandLine.arguments[1]).resolvingSymlinksInPath().path
let apps = NSRunningApplication.runningApplications(withBundleIdentifier: CommandLine.arguments[2])
guard apps.allSatisfy({ $0.bundleURL?.resolvingSymlinksInPath().path == path }) else {
    fail("Close the other running copy of Kap2 before installing.")
}
for app in apps {
    guard app.terminate() else { fail("Kap2 did not accept the quit request.") }
}
let pids = apps.map(\.processIdentifier)
let deadline = Date.now.addingTimeInterval(15)
while pids.contains(where: { kill($0, 0) == 0 }) {
    if Date.now >= deadline { fail("Kap2 is still running. Let it finish saving, then try again.") }
    Thread.sleep(forTimeInterval: 0.1)
}
SWIFT

if [[ -d "$installed" ]]; then
  backup=$(mktemp -d "$target/local-install.XXXXXX")
  previous="$backup/Kap2.app"
  /bin/mv -n "$installed" "$previous"
fi
/bin/mv -n "$candidate" "$installed"
[[ ! -e "$candidate" ]] || fail "The destination changed during installation."
if ! /usr/bin/open "$installed"; then
  if [[ -n "$previous" ]]; then /bin/mv "$installed" "$staging/Failed.app"; fi
  fail "macOS could not launch Kap2."
fi
printf 'Installed and opened %s\n' "$installed"
if [[ -n "$previous" ]]; then printf 'Previous bundle saved at %s\n' "$previous"; fi
if [[ -n "$old_requirement" && "$old_requirement" != "$new_requirement" ]]; then
  printf 'The signing requirement changed. macOS may ask you to renew Screen Recording permission.\n'
fi
