#!/usr/bin/env bash
set -euo pipefail

if [[ "$(uname -s)" != Darwin ]]; then
  printf 'Building the macOS disk image requires macOS and Xcode.\n' >&2
  exit 1
fi

cd "$(dirname "$0")/.."
output=${1:-build/Datadash-macOS.dmg}
flutter build macos --release
app=build/macos/Build/Products/Release/Datadash.app
test -d "$app"

stage=$(mktemp -d)
trap 'rm -rf -- "$stage"' EXIT
ditto "$app" "$stage/Datadash Open.app"
ln -s /Applications "$stage/Applications"
mkdir -p "$(dirname "$output")"
hdiutil create -ov -format UDZO -volname Datadash -srcfolder "$stage" "$output"
hdiutil verify "$output"
