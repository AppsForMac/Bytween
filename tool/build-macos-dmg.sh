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
# Verify permissions on the final signed app before packaging it.
codesign -d --entitlements - --xml "$stage/Bytween.app" > "$stage/signed.plist"
for permission in app-sandbox files.downloads.read-write; do
  /usr/libexec/PlistBuddy -c "Print :com.apple.security.$permission" "$stage/signed.plist" | grep -Fx true
done
unlink "$stage/signed.plist"
echo "Verified signed sandbox and Downloads access"
ln -s /Applications "$stage/Applications"
mkdir -p "$(dirname "$output")"
# A hosted runner can briefly report a busy disk image service. Retry
# only that error, without rebuilding or changing the signed contents.
for attempt in 1 2 3; do
  if result=$(hdiutil create -ov -format UDZO -volname Bytween -srcfolder "$stage" "$output" 2>&1); then
    printf '%s\n' "$result"
    break
  fi
  printf '%s\n' "$result" >&2
  if [[ "$result" != *"Resource busy"* || "$attempt" == 3 ]]; then exit 1; fi
  sleep "$((attempt * 3))"
done
hdiutil verify "$output"
