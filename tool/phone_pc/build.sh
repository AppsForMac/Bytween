set -euo pipefail
[[ "$GITHUB_ACTIONS" == true && "$RUNNER_ENVIRONMENT" == github-hosted ]]
flutter pub get --enforce-lockfile
bash tool/build-lanes.sh linux build/lab/lib
bash tool/build-lanes.sh x86_64 android/app/src/main/jniLibs/x86_64
dart compile exe -DPHONE_BASELINE=${PHONE_BASELINE:-false} tool/phone_pc/pc.dart -o build/lab/pc
# Only this ephemeral profile APK reads the synthetic Download fixtures directly.
sed -i '2i\    <uses-permission android:name="android.permission.MANAGE_EXTERNAL_STORAGE" />' android/app/src/main/AndroidManifest.xml
flutter build apk --profile --target-platform android-x64 -t tool/phone_pc/phone.dart --dart-define=PHONE_CI=true --dart-define=PHONE_BASELINE=${PHONE_BASELINE:-false}
cp build/app/outputs/flutter-apk/app-profile.apk build/lab/phone.apk

if [[ "${PHONE_BASELINE:-false}" == false ]]; then
  control=$(mktemp -d "$RUNNER_TEMP/bytween-control.XXXXXXXX")
  git archive d81d4b967b7259db728a39bf8ff2385c30cc2976 | tar -x -C "$control"
  mkdir -p "$control/tool/phone_pc"
  cp tool/phone_pc/{build.sh,phone.dart,pc.dart} "$control/tool/phone_pc/"
  (
    cd "$control"
    # Release code has no diagnostic callback.
    sed -i '/onTransportReady =/d; /onUploadAcknowledged =/d; /onWorkerFailure =/d; /onUploadTiming =/d' tool/phone_pc/phone.dart
    sed -i '/onHttpsBundleCheckpoint =/d' tool/phone_pc/pc.dart
    sed -i 's/applicationId = "io.github.appsformac.bytween"/applicationId = "io.github.appsformac.bytweenstable"/' android/app/build.gradle.kts
    PHONE_BASELINE=true bash tool/phone_pc/build.sh
  )
  mv "$control/build/lab" build/lab/stable
fi
