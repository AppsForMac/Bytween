# Build and release Bytween

Use Flutter 3.50.1 with its bundled Dart SDK. The [native workflow](../.github/workflows/native.yml) records the CI hosts, tool versions and package commands. Follow the [Flutter setup guide](https://docs.flutter.dev/get-started/install) for your host and target.

```sh
git clone https://github.com/AppsForMac/Bytween.git
cd Bytween
git checkout v1.0.0
flutter doctor -v
flutter pub get --enforce-lockfile
dart format --output=none --set-exit-if-changed lib test tool
flutter analyze
flutter test
flutter devices
flutter run -d DEVICE_ID
```

Use main instead of a tag for contributions. Keep the pinned dependencies and both local plugin overrides in `third_party`. Tests use temporary files and loopback sockets. Performance output is diagnostic and varies by host.

## Parallel range workers on main

The main branch adds an optional Go library on Linux and Android. The release tag above predates this change. For the accelerated build, check out main and use the Go toolchain pinned in [native CI](../.github/workflows/native.yml) and a C compiler. The library only uses the Go standard library. Its [notice](../native/lanes/GO-LICENSE) is bundled with the app. The portable Dart path works without this library. To disable the workers when comparing builds, pass `--dart-define=BYTWEEN_PORTABLE=true`.

```sh
(cd native/lanes && go vet ./... && go test -race ./...)
```

## Android and TV

Install Android Studio, the Android SDK (API 36), platform tools and a compatible JDK. CI uses JDK 21. Install the SDK and NDK components requested by Gradle. Run `flutter doctor --android-licenses` to review the SDK terms.

For accelerated Android and TV builds, run `bash tool/android-lanes.sh` before building the APK on Linux or macOS. Set `ANDROID_NDK_HOME` to your NDK directory. The script generates libraries under `android/app/src/main/jniLibs` for ARMv7, ARM64 and x86-64. Rebuild them after worker changes. The Android TV lab creates a separate disposable test APK in a GitHub runner. Never distribute that APK or use it on a personal device.

```sh
flutter build apk --debug
adb install -r build/app/outputs/flutter-apk/app-debug.apk
```

Use an Android 7+ emulator or authorized device. The same project declares the TV launcher. Test D-pad navigation and receiving on a device without a system picker. Debug signing differs from distributed APKs.

For your own release, provision an external PKCS12 keystore with key alias `bytween` and matching store/key password. Set `BYTWEEN_KEYSTORE` to the absolute keystore path and `BYTWEEN_PASSWORD_FILE` to a private text file containing that password. Never commit them. Back them up securely for future updates. Without these settings the build is unsuitable for distribution.

```sh
flutter build apk --release
apksigner verify --print-certs build/app/outputs/flutter-apk/app-release.apk
```

## iOS

Use macOS with Xcode, its simulator runtime and CocoaPods. Run `flutter build ios --simulator --debug` to build `build/ios/iphonesimulator/Runner.app`. Keep local signing enabled for Keychain access.

For a device, open `ios/Runner.xcworkspace`. Select an Apple team with App Groups support for Runner, Share and TransferActivity. Use unique bundle IDs you control, keeping the extension IDs under the Runner ID. Register one shared App Group for Runner and Share. Change the group in `ios/Share/Share.entitlements` and `ios/Share/ShareInbox.swift` together if using your own identifier. Confirm the resulting provisioning profiles. Select your connected iPhone or iPad and run the Runner scheme. iOS 15 is the app minimum. Live Activities require 16.2+. Test the Share Sheet and Local Network prompt on hardware. App Store or TestFlight delivery requires separate distribution signing.

## macOS

On a Mac with Xcode and CocoaPods, run `bash tool/build-macos-dmg.sh`. Find the disk image under `build/`. Check the architectures of the Mach-O executable using `lipo -archs build/macos/Build/Products/Release/Bytween.app/Contents/MacOS/Bytween`. The local packaging script does not notarize. For managed distribution, sign with an appropriate Developer ID and complete Apple's notarization process before publishing.

## Windows

Use Windows x64, Visual Studio with Desktop development with C++, the Windows SDK and NSIS 3. In PowerShell:

```powershell
$env:NSIS_X86_STUB = '1'
powershell -ExecutionPolicy Bypass -File tool/build-windows.ps1
```

The script builds the x64 app and packages the full runtime in `build/*Setup.exe`. The environment variable selects the commonly installed NSIS installer stub. The app remains x64. Sign separately for publisher verification.

## Linux

The packaging script builds the range library into the Linux bundle. The current main branch can use the distribution's OpenSSL 3 library (`libssl.so.3`) at runtime. Keep your OS security updates current. No OpenSSL headers or extra manual linking are required. If unavailable, Bytween uses Dart TLS. To compare both paths on Linux, run `flutter test` and `flutter test --dart-define=BYTWEEN_DART_TLS=true`. The two OpenSSL-specific tests skip when the library is disabled. See the [transport notes](PROTOCOL.md#encrypted-transport-and-compatibility).

Use Ubuntu 24.04 x86-64 or an equivalent desktop environment. Install Flutter and these build dependencies:

```sh
sudo apt update
sudo apt install clang cmake ninja-build pkg-config libgtk-3-dev libsecret-1-dev libjsoncpp-dev liblzma-dev dpkg-dev
bash tool/build-linux.sh
```

Find the archive and package in `build/packages/`. For runtime prerequisites see [Install](INSTALL.md#linux).

## Maintainer checklist

1. Update the version in `pubspec.yaml`, native workflow output names, changelog and installation examples. Review licenses and repository contents. Keep credentials and local data out of the source tree.
2. Build from a clean commit. Require the analyzer, test suite and platform jobs to pass. Record skipped checks. Install the signed Android package separately from the CI debug artifact.
3. Check file and folder transfer, decline, pause, resume, cancellation, duplicate names and a TV export. Verify contents, platform identifiers, OS requirements and signing. Disclose missing physical tests.
4. Stage release assets in an empty directory. Generate `shasum -a 256 Bytween-* > SHA256SUMS.txt` before upload. Tag the reviewed revision, publish the release and compare each uploaded digest with the manifest. Label the simulator separately from physical device builds.
