# Android build for F-Droid

**Status** · Preparing to apply. The proposed [build metadata](../tool/fdroid/metadata/io.github.appsformac.bytween.yml) targets `v1.2.1`. The GitHub Android packages use the regular build. The F-Droid variant disables the updater and omits the package installation permission. F-Droid has not reviewed or published this variant.

For 1.2.1, [two fresh Ubuntu builds](https://github.com/AppsForMac/Bytween/actions/runs/53256359259) matched. See the [build record](RELEASE-1.2.1.md) for the digest.

For 1.2.0, [two independent Ubuntu builds](https://github.com/AppsForMac/Bytween/actions/runs/52519570441) produced the same unsigned APK. All 125 entries matched. The [build record](RELEASE-1.2.0.md) includes the digest and cross-platform limitations.

| Field | Value |
| --- | --- |
| Application ID | `io.github.appsformac.bytween` |
| Version | 1.2.1, Android code 10 |
| Supported systems | Android 7 and later, including Android TV |
| Architectures | arm64-v8a, armeabi-v7a, x86_64 |
| Store text and icon | [English listing](../fastlane/metadata/android/en-US/) and [version notes](../fastlane/metadata/android/en-US/changelogs/9.txt) |

## Build twice and compare

Start with clean source on Linux or macOS. Install Git, Bash, Python 3.9+, Flutter 3.50.1, Go 1.27.5 and JDK 21. Install Android SDK platform 36, Build Tools 36.0.0 and NDK 28.2.13676358. Set `ANDROID_HOME` to the SDK and `JAVA_HOME` to the JDK. Put Flutter, Go and Java on PATH. Flutter, Gradle and the package manager need access to their dependencies on the first build.

```sh
python3 -B tool/build_fdroid.py --verify
```

The command stages only build inputs in a fresh `/tmp/bytween-fdroid-build`, excludes signing information, generates the three Go workers from source and builds a universal release APK. Flutter embeds some build paths, so both passes use the same private directory name. An existing directory stops the build. The script cleans up its own workspace after each pass. Use a trusted host, keep the SDK and cache locations stable and run one build at a time.

The command prints both SHA-256 values and writes `build/fdroid/Bytween-unsigned.apk` only if the bytes agree. Specify a fresh path with `--out` to preserve earlier evidence. A single pass without `--verify` is for packaging. Repeat on an independent host to check portability. The two local passes share tools and dependency caches. They cannot establish [independent reproducibility of a signed APK](https://f-droid.org/docs/Reproducible_Builds/).

The manual [Android reproducibility workflow](../.github/workflows/fdroid.yml) builds the same Git revision on two separate Ubuntu runners and compares their SHA-256 values. It uploads APK and entry digests plus a hash of each host’s boot ID to confirm the two jobs used distinct machines. In GitHub Actions, manually run **Native builds** on the reviewed revision. This also checks the F-Droid configuration with the Flutter tests on Linux. Compare the resulting digest with your local build separately. A match on two Linux hosts does not imply a match across operating systems.

## Dependency and source review

The regular build uses a camera plugin with ML Kit. The [preparation script](../tool/prepare-fdroid.sh) applies a reviewed [dependency and lockfile patch](../tool/fdroid/android.patch) and swaps in the [QR adapter](../tool/fdroid/qr_camera.dart.in). This path uses `qr_code_scanner_plus` 2.5.0 with ZXing on Android. Device verification and transfer approval stay in the app. Camera access is optional. Users can enter a device address instead.

The helper checks the Android plugin list and release dependency tree. It rejects unresolved dependencies and selected Google mobile SDKs including ML Kit, Firebase and Play Services. It checks the unsigned Gradle output, app identity, SDK levels, TV entry point, ZIP alignment and native libraries. Run the F-Droid scanner with current signatures as a separate check.

```sh
fdroid scanner --exit-code build/fdroid/Bytween-unsigned.apk
```

To run the Flutter checks, start in **another disposable source copy** before any dependency resolution. This command changes files in that copy.

```sh
bash tool/prepare-fdroid.sh --in-place
flutter pub get --enforce-lockfile
flutter analyze --no-pub
flutter test --no-pub
```

## Before submitting

1. Review all bundled licenses and the [inclusion policy](https://f-droid.org/docs/Inclusion_Policy/). A clean scanner result covers known signatures only. It cannot settle eligibility or certify every dependency.
2. Confirm the [Fastlane listing](https://f-droid.org/docs/All_About_Descriptions_Graphics_and_Screenshots/) matches the app, including a changelog file named for its Android version code.
3. Replace the proposed tag in the recipe with the approved public revision. Copy the YAML to `metadata/` in an up-to-date fdroiddata checkout. Use the [build metadata reference](https://f-droid.org/docs/Build_Metadata_Reference/) to review pinned source libraries, bootstrap packages and SDK versions.

```sh
fdroid lint io.github.appsformac.bytween
fdroid rewritemeta --list io.github.appsformac.bytween
fdroid build --server io.github.appsformac.bytween:9
```

4. On a separately signed test package, check camera access and denial, code comparison, file acceptance and rejection, pause and resume, a large interrupted transfer and TV navigation. Keep the unsigned output for verification only. Different distributors may sign with different keys. Back up received files before switching channels.
