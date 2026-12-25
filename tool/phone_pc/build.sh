set -euo pipefail
[[ "$GITHUB_ACTIONS" == true && "$RUNNER_ENVIRONMENT" == github-hosted ]]
flutter pub get --enforce-lockfile
bash tool/build-lanes.sh linux build/lab/lib
bash tool/build-lanes.sh x86_64 android/app/src/main/jniLibs/x86_64
dart compile exe tool/phone_pc/pc.dart -o build/lab/pc
# Only this ephemeral profile APK reads the synthetic Download fixtures directly.
sed -i '2i\    <uses-permission android:name="android.permission.MANAGE_EXTERNAL_STORAGE" />' android/app/src/main/AndroidManifest.xml
flutter build apk --profile --target-platform android-x64 -t tool/phone_pc/phone.dart --dart-define=PHONE_CI=true
cp build/app/outputs/flutter-apk/app-profile.apk build/lab/phone.apk
