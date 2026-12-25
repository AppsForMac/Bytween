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
# Flutter may replace App.framework after the initial ad-hoc signature.
# Refresh only local builds. Never replace a distribution identity.
if codesign -dv "$stage/Bytween.app" 2>&1 | grep -Fx 'Signature=adhoc' >/dev/null; then
  # Embed before the final local signature, for every slice of the runner.
  read -r -a cpus <<< "$(lipo -archs "$stage/Bytween.app/Contents/MacOS/Bytween")"
  bash tool/mac-lanes.sh "$stage/Bytween.app/Contents/Frameworks" "${cpus[@]}"
  codesign --force --sign - --entitlements macos/Runner/Release.entitlements "$stage/Bytween.app"
fi
codesign --verify --deep --strict "$stage/Bytween.app"
ln -s /Applications "$stage/Applications"
mkdir -p "$(dirname "$output")"
hdiutil create -ov -format UDZO -volname Bytween -srcfolder "$stage" "$output"
hdiutil verify "$output"
