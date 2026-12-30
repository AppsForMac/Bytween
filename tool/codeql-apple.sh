#!/bin/bash
# Share DerivedData across preparation and analysis. Build Flutter and plug-ins
# first, then require CodeQL to capture the two application targets themselves.
set -euo pipefail
platform=$1
phase=$2
case "$platform" in
  macos) destination='platform=macOS' ;;
  ios) destination='generic/platform=iOS Simulator' ;;
  *) exit 2 ;;
esac
dd="$RUNNER_TEMP/dd-$platform"
if [[ "$phase" == prepare ]]; then
  if [[ "$platform" == macos ]]; then
    flutter build macos --debug --config-only --no-pub
  else
    flutter build ios --simulator --debug --config-only --no-pub
  fi
elif [[ "$phase" == trace ]]; then
  # Force a fresh Swift compilation for Xcode app and extension targets only.
  # Keep the SDK module cache, packages and Flutter framework intact.
  targets="$dd/Build/Intermediates.noindex/Runner.build"
  test -d "$targets"
  mv "$targets" "$RUNNER_TEMP/prepared-targets-$platform"
else
  exit 2
fi

xc="$(xcrun --find xcodebuild)"
"$xc" -workspace "$platform/Runner.xcworkspace" -scheme Runner \
  -configuration Debug -destination "$destination" -derivedDataPath "$dd" \
  CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES ARCHS=arm64 build
if [[ "$phase" == trace ]]; then
  find "$CODEQL_EXTRACTOR_SWIFT_SOURCE_ARCHIVE_DIR" -iname '*.swift*' | grep -E "/$platform/(Runner|Share|TransferActivity)/" || true
  find "$CODEQL_EXTRACTOR_SWIFT_SOURCE_ARCHIVE_DIR" -path "*/$platform/Runner/AppDelegate.swift*" | grep AppDelegate
fi
