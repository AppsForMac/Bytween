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
  echo "SWIFTC=$(xcrun --find swiftc)" >> "$GITHUB_ENV"
  echo "SDK_PATH=$(xcrun --sdk "$sdk" --show-sdk-path)" >> "$GITHUB_ENV"
  exit
fi
[[ "$phase" == trace ]]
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
  "$SWIFTC" -swift-version 5 -module-name "$module" -parse-as-library \
    -sdk "$SDK_PATH" -target "$triple" -I "$products" \
    -F "$products" -F "$products/PackageFrameworks" \
    -Xcc "-I$target/DerivedSources" -Xcc "-I$products/include" \
    -whole-module-optimization -Onone -c "@$files" -o "$out/$module.o" "$@"
}
# Xcode emits Clang module maps for the Objective-C Flutter plugins.
flags=()
add_plugin(){
  local name=$1
  local map="$intermediates/GeneratedModuleMaps${config#Debug}/$name.modulemap"
  test -s "$map"
  flags+=(-Xcc "-fmodule-map-file=$map")
  for include in "$PWD/$platform/Flutter/ephemeral/Packages/.packages/$name"-*/Sources/"$name"/include; do
    if [[ -d "$include" ]]; then flags+=(-Xcc "-I$include"); fi
  done
}
add_plugin package_info_plus
if [[ "$platform" == macos ]]; then
  compile_target Runner Bytween arm64-apple-macos12.0 "${flags[@]}"
else
  add_plugin flutter_local_notifications
  add_plugin wakelock_plus
  compile_target Runner Runner arm64-apple-ios15.0-simulator \
    -disable-bridging-pch -import-objc-header "$PWD/ios/Runner/Runner-Bridging-Header.h" "${flags[@]}"
  compile_target Share Share arm64-apple-ios15.0-simulator -application-extension
  compile_target TransferActivity TransferActivity arm64-apple-ios16.2-simulator -application-extension
fi
