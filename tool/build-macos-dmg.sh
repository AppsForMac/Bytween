#!/usr/bin/env bash
set -euo pipefail

if [[ "$(uname -s)" != Darwin ]]; then
  printf 'Building the macOS disk image requires macOS and Xcode.\n' >&2
  exit 1
fi

cd "$(dirname "$0")/.."
output=${1:-build/Bytween-macOS.dmg}
flutter build macos --release
app=build/macos/Build/Products/Release/Bytween.app
test -d "$app"

stage=$(mktemp -d)
trap 'rm -rf -- "$stage"' EXIT
ditto "$app" "$stage/Bytween.app"
ln -s /Applications "$stage/Applications"
mkdir -p "$(dirname "$output")"
hdiutil create -ov -format UDZO -volname Bytween -srcfolder "$stage" "$output"
hdiutil verify "$output"
