#!/usr/bin/env bash
# Apply only in a fresh Android build directory, before resolving dependencies.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ ${1:-} != --in-place || -e .dart_tool || -e build || -e android/app/src/main/jniLibs ]]; then
  echo 'Use bash tool/prepare-fdroid.sh --in-place in a fresh copy of the source.' >&2
  exit 1
fi
grep -q '^import .package:mobile_scanner/mobile_scanner.dart' lib/ui/qr_camera.dart
test -s tool/fdroid/qr_camera.dart.in
git apply --check tool/fdroid/android.patch
git apply tool/fdroid/android.patch
cp tool/fdroid/qr_camera.dart.in lib/ui/qr_camera.dart
if grep -q 'mobile_scanner' pubspec.yaml pubspec.lock lib/ui/qr_camera.dart; then
  echo 'Unexpected camera dependency in Android build' >&2
  exit 1
fi
# F-Droid manages installation and updates.
echo 'const directDistribution = false;' > lib/distribution.dart
manifest=android/app/src/main/AndroidManifest.xml
sed '/android.permission.REQUEST_INSTALL_PACKAGES/d' "$manifest" > "$manifest.tmp"
mv "$manifest.tmp" "$manifest"
