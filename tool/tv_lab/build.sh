set -euo pipefail
[[ "$GITHUB_ACTIONS" == true && "$RUNNER_ENVIRONMENT" == github-hosted ]]
flutter pub get --enforce-lockfile
dart compile exe tool/tv_lab/send.dart -o build/lab/send
# Enable run-as to verify this test APK's inbox. Never package this build.
sed -i '/^        release {$/a\            isDebuggable = true\n            signingConfig = signingConfigs.getByName("debug")' android/app/build.gradle.kts
flutter build apk --release --target-platform android-x64 -t tool/tv_lab/tv.dart --dart-define=TV_LAB=true
