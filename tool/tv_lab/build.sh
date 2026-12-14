set -euo pipefail
[[ "$GITHUB_ACTIONS" == true && "$RUNNER_ENVIRONMENT" == github-hosted ]]
flutter pub get --enforce-lockfile
bash tool/build-lanes.sh linux build/lab/lib
bash tool/build-lanes.sh x86_64 android/app/src/main/jniLibs/x86_64
dart compile exe tool/tv_lab/send.dart -o build/lab/send
# Profile builds provide AOT Dart and allow CI to inspect its disposable inbox.
flutter build apk --profile --target-platform android-x64 -t tool/tv_lab/tv.dart --dart-define=TV_LAB=true

unzip -l build/app/outputs/flutter-apk/app-profile.apk | grep -E 'libapp.so|libbytween_lanes.so'
unzip -Z1 build/app/outputs/flutter-apk/app-profile.apk | grep -qx 'lib/x86_64/libapp.so'
