#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
: "${BYTWEEN_KEYSTORE:?Set the release keystore path}" "${BYTWEEN_PASSWORD_FILE:?Set the release password file path}"
version=$(awk '/^version:/{sub(/\+.*/, "", $2); print $2}' pubspec.yaml)
out=${1:-build/packages}
mkdir -p "$out"
bash tool/android-lanes.sh
flutter build apk --release --split-per-abi
for abi in arm64-v8a armeabi-v7a x86_64; do
  cp "build/app/outputs/flutter-apk/app-$abi-release.apk" "$out/Bytween-$version-Android-$abi.apk"
done
flutter build apk --release
cp build/app/outputs/flutter-apk/app-release.apk "$out/Bytween-$version-Android-and-TV.apk"
