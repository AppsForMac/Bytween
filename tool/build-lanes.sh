#!/usr/bin/env bash
# Build the optional worker with only the Go standard library.
set -euo pipefail
target=$1
out=$2
mkdir -p "$out"
out=$(cd "$out" && pwd)
cd "$(dirname "$0")/../native/lanes"
if [[ "$target" != linux ]]; then
  ndk=${ANDROID_NDK_HOME:-}
  if [[ -z "$ndk" ]]; then ndk=$(ls -d "$ANDROID_HOME"/ndk/* | sort -V | tail -1); fi
  case "$target" in
    x86_64) arch=amd64; cc=x86_64 ;;
    arm64-v8a) arch=arm64; cc=aarch64 ;;
    armeabi-v7a) arch=arm; cc=armv7a; export GOARM=7 ;;
    *) echo "Unknown Android ABI" >&2; exit 2 ;;
  esac
  host=linux-x86_64
  if [[ $(uname) == Darwin ]]; then host=darwin-x86_64; fi
  export GOOS=android GOARCH=$arch
  triple=$cc-linux-android
  if [[ $arch == arm ]]; then triple+=eabi; fi
  export CC="$ndk/toolchains/llvm/prebuilt/$host/bin/$triple"24-clang
  export CGO_LDFLAGS="-Wl,-z,max-page-size=16384"
fi
CGO_ENABLED=1 go build -trimpath -buildmode=c-shared -ldflags="-s -w" -o "$out/libbytween_lanes.so" .

