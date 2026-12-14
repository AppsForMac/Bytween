set -euo pipefail
[[ "$GITHUB_ACTIONS" == true && "$RUNNER_ENVIRONMENT" == github-hosted ]]
flutter pub get --enforce-lockfile
bash tool/build-lanes.sh linux build/lab/lib
bash tool/build-lanes.sh x86_64 android/app/src/main/jniLibs/x86_64
dart compile exe tool/tv_lab/send.dart -o build/lab/send
# Enable run-as to verify this test APK's inbox. Never package this build.
sed -i '/^        release {$/a\            signingConfig = signingConfigs.getByName("debug")' android/app/build.gradle.kts
sed -i '/<application$/a\        android:debuggable="true"' android/app/src/main/AndroidManifest.xml
flutter build apk --release --target-platform android-x64 -t tool/tv_lab/tv.dart --dart-define=TV_LAB=true

unzip -l build/app/outputs/flutter-apk/app-release.apk | grep -E 'libapp.so|libbytween_lanes.so'
unzip -Z1 build/app/outputs/flutter-apk/app-release.apk | grep -qx 'lib/x86_64/libapp.so'
