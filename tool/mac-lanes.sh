#!/usr/bin/env bash
# Build the same architectures as the executable which loads this library.
set -euo pipefail
[[ $(uname -s) == Darwin ]]
out=$1
shift
mkdir -p "$out"
out=$(cd "$out" && pwd)
cd "$(dirname "$0")/../native/lanes"
stage=$(mktemp -d)
trap 'rm -rf -- "$stage"' EXIT
name=libbytween_lanes.dylib
if [[ $# == 0 ]]; then set -- "$(uname -m)"; fi
for cpu in "$@"; do
  case "$cpu" in
    x86_64) arch=amd64 ;;
    arm64) arch=arm64 ;;
    *) echo "Unsupported macOS architecture $cpu" >&2; exit 1 ;;
  esac
  MACOSX_DEPLOYMENT_TARGET=13.0 CGO_CFLAGS="-O2 -g -mmacosx-version-min=13.0" CGO_ENABLED=1 GOARCH="$arch" CC=clang \
    go build -trimpath -buildmode=c-shared -ldflags="-s -w" -o "$stage/$cpu.dylib" .
done
lipo -create "$stage"/*.dylib -output "$out/$name"
codesign --force --sign - "$out/$name"
slices=$(lipo -archs "$out/$name")
for cpu in "$@"; do
  [[ " $slices " == *" $cpu "* ]] || exit 1
done
