#!/bin/bash
# Build Flutter and its dependency graph outside the tracer. Recompile only
# Bytween's Swift targets, using Xcode's file lists and built module maps.
set -euo pipefail
platform=$1
phase=$2
dd="$RUNNER_TEMP/dd-$platform"
case "$platform" in
  macos) destination='platform=macOS'; sdk=macosx; config=Debug ;;
  ios) destination='generic/platform=iOS Simulator'; sdk=iphonesimulator; config=Debug-iphonesimulator ;;
  *) exit 2 ;;
esac
if [[ "$phase" == prepare ]]; then
  if [[ "$platform" == macos ]]; then
    flutter build macos --debug --config-only --no-pub
  else
    flutter build ios --simulator --debug --config-only --no-pub
  fi
  xcodebuild -quiet -workspace "$platform/Runner.xcworkspace" -scheme Runner \
    -configuration Debug -destination "$destination" -derivedDataPath "$dd" \
    CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES ARCHS=arm64 build
  exit
fi
[[ "$phase" == trace ]]
swiftc="$(xcrun --find swiftc)"
sdk_path="$(xcrun --sdk "$sdk" --show-sdk-path)"
products="$dd/Build/Products/$config"
intermediates="$dd/Build/Intermediates.noindex"
compile_target(){
  local name=$1 module=$2 triple=$3
  shift 3
  local target="$intermediates/Runner.build/$config/$name.build"
  local files="$target/Objects-normal/arm64/$module.SwiftFileList"
  test -s "$files" || { find "$intermediates/Runner.build" -name '*.SwiftFileList'; exit 1; }
  local out="$RUNNER_TEMP/scan-$platform-$module"
  mkdir -p "$out"
  echo "Compiling $module for $triple"
  cat "$files"
  "$swiftc" -swift-version 5 -module-name "$module" -parse-as-library \
    -sdk "$sdk_path" -target "$triple" -I "$products" \
    -F "$products" -F "$products/PackageFrameworks" \
    -Xcc "-I$target/DerivedSources" -Xcc "-I$products/include" \
    -whole-module-optimization -Onone -c "@$files" -o "$out/$module.o" "$@"
}
if [[ "$platform" == macos ]]; then
  compile_target Runner Bytween arm64-apple-macos12.0
else
  flags=()
  for map in "$intermediates/GeneratedModuleMaps-iphonesimulator/"*.modulemap; do
    if [[ -f "$map" ]]; then flags+=(-Xcc "-fmodule-map-file=$map"); fi
  done
  compile_target Runner Runner arm64-apple-ios15.0-simulator \
    -import-objc-header "$PWD/ios/Runner/Runner-Bridging-Header.h" "${flags[@]}"
  compile_target Share Share arm64-apple-ios15.0-simulator -application-extension
  compile_target TransferActivity TransferActivity arm64-apple-ios16.2-simulator -application-extension
fi
find "$CODEQL_EXTRACTOR_SWIFT_SOURCE_ARCHIVE_DIR" -iname '*.swift*' | grep -E "/$platform/(Runner|Share|TransferActivity)/" || true
find "$CODEQL_EXTRACTOR_SWIFT_SOURCE_ARCHIVE_DIR" -path "*/$platform/Runner/AppDelegate.swift*" | grep AppDelegate
