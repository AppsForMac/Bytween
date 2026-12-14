#!/usr/bin/env bash
set -euo pipefail
for abi in arm64-v8a armeabi-v7a x86_64; do
  bash tool/build-lanes.sh "$abi" "android/app/src/main/jniLibs/$abi"
done
