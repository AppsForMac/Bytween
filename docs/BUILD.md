# Build and release Bytween

See the [1.2.1 build record](RELEASE-1.2.1.md) for package contents, signing and test coverage.

The downloadable source archive includes the app, tests, licenses and platform build scripts. The [README replay](measurements/README.md) and its trial logs are included. The complete lab and comparison workflows require a full Git checkout. Neither is required to build the app.

Use Flutter 3.50.1 with its bundled Dart SDK. The [native workflow](../.github/workflows/native.yml) records the CI hosts, tool versions and package commands. Follow the [Flutter setup guide](https://docs.flutter.dev/get-started/install) for your host and target.

```sh
git clone https://github.com/AppsForMac/Bytween.git
cd Bytween
git checkout --detach v1.2.1
flutter doctor -v
flutter pub get --enforce-lockfile
dart format --output=none --set-exit-if-changed lib test tool
flutter analyze
flutter test
flutter devices
flutter run -d DEVICE_ID
```

Use main instead of a tag for contributions. Keep the pinned dependencies and both local plugin overrides in `third_party`. Tests use temporary files and loopback sockets. Performance output is diagnostic and varies by host.

## Desktop responsiveness

Use a local build on the target OS. The probe runs the normal Home screen with 180 sample jobs. It taps Transfers, Settings and Send five times each, scrolls the history and exits. It bypasses live discovery and real transfers. Run it from a disposable worktree so test output cannot replace a release bundle.

```sh
flutter test test/desktop_sky_test.dart test/ui_latency_test.dart
flutter run --release -d windows -t tool/ui_probe.dart
```

Substitute `macos` or `linux` for `windows` on those hosts. Keep the window visible, use the same display scale, and wait for other builds to finish. Save the console lines beginning with `PROBE`. A complete run includes `scroll_extent`, `frames` and `DONE` without `ERROR` or `ABORT`. If the host does not forward release logs, capture the app console directly. Compare before and after in both orders.

- Navigation times are microseconds from starting a synthetic tap to the framework finishing that frame. They include finding the target. They exclude display presentation latency.
- `build95_us` and `raster95_us` are the 95th percentiles for building and drawing frames. Each stage has about 16,667 microseconds available at 60 Hz. `buildOver16` counts builds exceeding that interval. It is not a count of dropped frames.
- Test the final installer separately with a mouse, keyboard, live window resize, light and dark palettes and high contrast. Widget tests can emulate the Windows layout on another OS, but they cannot measure the native Windows renderer.

## Parallel range workers

This branch builds an optional Go library on Linux, Android, Windows and macOS. For the accelerated build, use the Go toolchain pinned in [native CI](../.github/workflows/native.yml) and a C compiler. The library only uses the Go standard library. Its [notice](../native/lanes/GO-LICENSE) is bundled with the app. The portable Dart path works without this library. To disable the workers when comparing builds, pass `--dart-define=BYTWEEN_PORTABLE=true`.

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
bash tool/build-android.sh
for apk in build/packages/Bytween-1.2.1-Android-*.apk; do
  apksigner verify --print-certs "$apk" || exit 1
done
```

### F-Droid Android build

Follow the [F-Droid build and review guide](FDROID.md) for prerequisites, metadata and verification. From a clean source copy with the pinned tools installed, use `python3 -B tool/build_fdroid.py --verify`. This makes two unsigned Android packages, compares their bytes and writes one to `build/fdroid/Bytween-unsigned.apk`. It leaves your regular QR plugin, lockfile and signed packages alone.

## iOS

Use macOS with Xcode, its simulator runtime and CocoaPods. Run `flutter build ios --simulator --debug` to build `build/ios/iphonesimulator/Runner.app`. Keep local signing enabled for Keychain access.

For a device, open `ios/Runner.xcworkspace`. Select an Apple team with App Groups support for Runner, Share and TransferActivity. Use unique bundle IDs you control, keeping the extension IDs under the Runner ID. Register one shared App Group for Runner and Share. Change the group in `ios/Share/Share.entitlements` and `ios/Share/ShareInbox.swift` together if using your own identifier. Confirm the resulting provisioning profiles. Select your connected iPhone or iPad and run the Runner scheme. iOS 15 is the app minimum. Live Activities require 16.2+. Test the Share Sheet and Local Network prompt on hardware. App Store or TestFlight delivery requires separate distribution signing.

On Windows use MinGW-w64 GCC for x64 or LLVM MinGW for ARM64, plus native Go. It includes the same native DLL in the installer and portable ZIP. macOS 12 keeps the Dart transport. On macOS 13 and later, the local ad-hoc package script embeds a library matching the app architectures before signing. For distribution signing, build the library with `bash tool/mac-lanes.sh <Frameworks-folder> arm64 x86_64` and sign it with the intended distribution identity before signing the app. The DMG script leaves distribution signatures untouched.

## macOS

On a Mac with Xcode and CocoaPods, run `bash tool/build-macos-dmg.sh`. Find the disk image under `build/`. Check the architectures of the Mach-O executable using `lipo -archs build/macos/Build/Products/Release/Bytween.app/Contents/MacOS/Bytween`. The local packaging script does not notarize. For managed distribution, sign with an appropriate Developer ID and complete Apple's notarization process before publishing.

## ARM64 desktops

Use the same release tag on a native ARM64 host. The [ARM64 workflow](../.github/workflows/arm64.yml) pins the Flutter revision and Windows compiler archive.

- On Linux `uname -m` should report `aarch64`. Build the packages below. Run `bash tool/check-appimage.sh` with zsync, desktop-file-utils, xvfb, xdotool, gnome-keyring and dbus-x11 installed. It checks the update channel, compares binaries across all three formats and tests file handoff to a running app.
- On Windows 11 use native ARM64 PowerShell, Visual Studio ARM64 C++ build tools and the ARM64 redistributable files. Put `aarch64-w64-mingw32-clang` on PATH. Run `./tool/build-windows.ps1`. The 32-bit installer checks for Windows on ARM before installing the native ARM64 app. Extract the portable ZIP before running it.

## Windows

Use Windows x64 or ARM64, Visual Studio with Desktop development with C++, the Windows SDK and NSIS 3. In PowerShell:

```powershell
$env:NSIS_X86_STUB = '1'
powershell -ExecutionPolicy Bypass -File tool/build-windows.ps1
```

The script builds the app for the host processor and packages the full runtime in `build/*Setup.exe`. The environment variable selects the commonly installed NSIS installer stub. Sign separately for publisher verification.

Test Windows setup on a disposable machine with the previous edition installed. A same-edition upgrade should replace the program and preserve the inbox. Setup must stop before writing files when a different edition is installed. In silent mode, check for exit code 3 on edition conflict and 4 if the setup lock is unavailable. Test both an older installation without an Edition value and a current one. Check that uninstall leaves an unrelated DLL in the installation folder. When plugins change, compare the bundle against the explicit DLL list in the uninstaller.

## Linux

The packaging script builds the range library into the Linux bundle. Bytween 1.2 can use the distribution's OpenSSL 3 library (`libssl.so.3`) at runtime. Keep your OS security updates current. No OpenSSL headers or extra manual linking are required. If unavailable, Bytween uses Dart TLS. To compare both paths on Linux, run `flutter test` and `flutter test --dart-define=BYTWEEN_DART_TLS=true`. The two OpenSSL-specific tests skip when the library is disabled. See the [transport notes](PROTOCOL.md#encrypted-transport-and-compatibility).

Use Ubuntu 24.04 x86-64 or ARM64 or an equivalent desktop environment. Install Flutter and these build dependencies:

```sh
sudo apt update
sudo apt install clang cmake ninja-build pkg-config libgtk-3-dev libsecret-1-dev libjsoncpp-dev liblzma-dev dpkg-dev
bash tool/build-linux.sh
```

Find the archive and package in `build/packages/`. For runtime prerequisites see [Install](INSTALL.md#linux).

## Maintainer checklist

1. Update the version in `pubspec.yaml`, native workflow output names, changelog and installation examples. Review licenses and repository contents. Keep credentials and local data out of the source tree.
2. Build from a clean commit. Require the analyzer, test suite and platform jobs to pass. Record skipped checks. Install the signed Android package separately from the CI debug artifact.
3. Check a previous installation for preserved identity, saved peers, auto-accept choices and paused transfers. Check the connection request, pasted text preview and desktop notch setting after a restart. Check file and folder transfer, decline, pause, resume, cancellation, duplicate names and a TV export. Verify contents, platform identifiers, OS requirements and signing. Disclose missing physical tests.
4. Stage release assets in an empty directory. Generate `shasum -a 256 Bytween-* > SHA256SUMS.txt` before upload. Tag the reviewed revision, publish the release and compare each uploaded digest with the manifest. Label the simulator separately from physical device builds.

## Release packages

Run the Windows script above for both Setup and the portable ZIP. Distribute the ZIP intact.
On Linux x86-64 or ARM64 run bash tool/build-linux.sh then bash tool/build-appimage.sh from the repository root with appimagetool and zsyncmake on PATH. Publish both the AppImage and its .zsync under the matching stable vVERSION tag without renaming them. Check the update channel after publishing.
For direct Android downloads set BYTWEEN_KEYSTORE and BYTWEEN_PASSWORD_FILE to the existing release files, set ANDROID_HOME and put Go on PATH. Run bash tool/build-android.sh. All four builds share the same version code so switching to universal in a future release remains possible. Increment the build number for every release. Verify all four APKs with `apksigner verify --print-certs`. Compare the signing certificate fingerprint with the previous published build and check that the application ID matches and the version code increased before testing an in-place upgrade.

## Publishing the update list

Build and test the release packages before signing. Match the version in pubspec.yaml and lib/core/updates.dart. Include both Windows PortableUpdate executables and the regular ZIPs. The direct Android APKs are signed with the existing Android distribution key. Android signing and update list signing use different keys.

With the final packages and checksums in a dedicated directory, use Python 3 and OpenSSL 3+ to sign the version, file sizes and SHA-256 hashes. Store the Ed25519 private key outside all checkouts, CI and release assets. The script checks the matching embedded public key. Keep the output separate from the packages.

```sh
python3 tool/sign-update.py "$PACKAGE_DIR" "$PRIVATE_SIGNING_KEY_PATH" > stable.json
```

Verify the envelope with Package.verify and compare all file digests against the uploaded packages. Once the release is public, publish that same file at https://bytween.app/updates/stable.json. Verify it again over HTTPS, including the version comparison. Changing the pinned key requires a transition release trusted by current clients. The iOS simulator and zsync metadata are outside this channel. The F-Droid build disables it.
