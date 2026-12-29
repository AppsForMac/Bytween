# Bytween 1.2.0 build record

29 December 2026 · [Downloads](https://github.com/AppsForMac/Bytween/releases/tag/v1.2.0) · [Install or update](INSTALL.md) · [Changes](../CHANGELOG.md) · [Build from source](BUILD.md)

## ARM64 additions

The extra desktop packages use the same 1.2.0 application source. See the [ARM64 build instructions](BUILD.md#arm64-desktops) and use [SHA256SUMS-ARM64.txt](https://github.com/AppsForMac/Bytween/releases/download/v1.2.0/SHA256SUMS-ARM64.txt) for these files.

- On 64-bit ARM Linux use `Linux-arm64.deb`, `Linux-aarch64.tar.gz` or `Linux-aarch64.AppImage`. The matching `.zsync` file is for updaters.
- On Windows 11 ARM64 use `Windows-arm64-Setup.exe` or `Windows-arm64-Portable.zip`.

The [packaging revision](https://github.com/AppsForMac/Bytween/commit/e2387136ed44197d826a88f13c5889f962378e36) changed the desktop packaging scripts and added the [ARM64 build jobs](https://github.com/AppsForMac/Bytween/actions/runs/52591755801). Both hosts passed the native worker suite and 12 recovery and download-folder tests. Linux launched the extracted AppImage and tested file handoff. The three Linux formats contain identical program binaries. The Windows portable app opened a responsive window and its program files match the installer payload. Installation and upgrade on physical ARM hardware have not been tested. The original tag and downloads are unchanged.

## Original downloads

The table omits the common `Bytween-1.2.0-` prefix. Choose one package per device. Keep your existing installation and back up important files before updating.

| Download | Platform and contents | Verification |
| --- | --- | --- |
| Android-and-TV.apk | Android 7+ phones, tablets and TVs. Includes all three architectures below. | Release signature matches 1.0.2 |
| Android-arm64-v8a.apk | 64-bit ARM Android | Same release key |
| Android-armeabi-v7a.apk | 32-bit ARM Android | Same release key |
| Android-x86_64.apk | x86-64 Android | Same release key |
| Windows-x64-Setup.exe | Windows 10/11 x64, installed app | Unsigned NSIS installer with x64 payload |
| Windows-x64-Portable.zip | Windows x64, extract before use | App code matches Setup. Portable launch tested |
| macOS.dmg | macOS 12+, Apple silicon and Intel | Ad hoc signature verified. No Apple notarization |
| Linux-x86_64.AppImage | Standalone GTK desktop app | Launched under a virtual display |
| Linux-x86_64.AppImage.zsync | Update information for the AppImage | File length and update target checked |
| Linux-amd64.deb | Debian-compatible x86-64 desktop, Dolphin and Thunar actions | Menu entries and running-instance handoff checked |
| Linux-x86_64.tar.gz | Portable Linux desktop folder | App and worker match the Debian package and AppImage |
| iOS-Simulator.zip | Xcode Simulator debug build, iOS 15+ | Simulator bundle only. Physical devices require Apple signing |

## Source and tools

The [package source](https://github.com/AppsForMac/Bytween/commit/517cd8cb62b2a6d5ffc537859b4bb72010b58d50) and the tag have identical app code, dependencies and build scripts. Subsequent changes cover GitHub workflow dispatch, SDK lookup and release documentation. Check the difference with a full clone.

```sh
git diff --name-only 517cd8cb62b2a6d5ffc537859b4bb72010b58d50 v1.2.0
```

- Flutter 3.50.1, locked packages, Go 1.27.5 for native workers. The [platform jobs](https://github.com/AppsForMac/Bytween/actions/runs/52519164102) produced the desktop packages and iOS Simulator archive. GitHub's Android job built a debug APK for checks only.
- The four downloadable Android builds were compiled separately on macOS with JDK 21, SDK 36 and NDK 28.2.13676358 using `bash tool/build-android.sh`. Each has application ID `io.github.appsformac.bytween`, version code 9, minimum SDK 24 and target SDK 36. Each passed signature, library alignment, architecture and TV launcher checks.
- Android signing certificate SHA-256 for the direct downloads is `32050cab66201c3295800cc599de694e609b13f2253e0682abc57da27b292df6`. Check with `apksigner verify --print-certs`. Signing keys stay outside the repository.

## What passed and what remains

- On Ubuntu, 292 Flutter tests passed in each of the regular and F-Droid configurations. Static analysis, both Linux TLS tests, Go vet and the Go race detector passed. The removed messaging route returns HTTP 404. The app still sends reviewed text as a file.
- The original workflow also reported two failures before compilation because the Android SDK manager was missing from the command path. After correcting the workflow, [two separate Ubuntu 24.04 runners](https://github.com/AppsForMac/Bytween/actions/runs/52519570441) produced identical **unsigned F-Droid APKs**. All 125 entries matched and both files had SHA-256 `5ac4752809c40b2b78a424adc7151a88e5cddd2c6871e6e7733c6287169802f4`.
- The unsigned macOS rebuild differed in 11 entries, including the manifest, notices and native libraries. The comparison establishes Linux-to-Linux reproducibility for that configuration only. The [F-Droid variant](FDROID.md) is separate from these signed downloads. Submission and review are pending.
- Physical Android phone, TV and iOS tests, and a Windows installer upgrade on hardware, remain unverified for these packages. The [transfer measurements](../README.md#transfer-times) apply to the named preview revision. No new speed claim is made for the signed downloads.

## File checksums

Compare the file you downloaded with the corresponding line below or use [SHA256SUMS.txt](https://github.com/AppsForMac/Bytween/releases/download/v1.2.0/SHA256SUMS.txt). The [installation guide](INSTALL.md#check-your-download) gives commands for each desktop.

```text
101c009edad1faadcaa3675640ba21b4d0d0fc57f07ff2376b01c392561eee7d  Bytween-1.2.0-Android-and-TV.apk
17fc8333cdad2e4162736bec263009028dd6979d4c7570c6eee7c9802b2be341  Bytween-1.2.0-Android-arm64-v8a.apk
e08a93f8805e30b949b1f3dde6a9810e8b56b0427133f27e953f681b91d11678  Bytween-1.2.0-Android-armeabi-v7a.apk
f0a9415eed0cdb7c72cd84cd3442979d1b189ea84b2f5eb7629178fd484800e8  Bytween-1.2.0-Android-x86_64.apk
c89318600efd259a0cb93d2b8f8067d847877bd58dd93a57053bd67c3a9662d2  Bytween-1.2.0-Linux-amd64.deb
ab53674793b0da20c1d79660f4add51fbd79ad3f63b46b2463abf63cc9ed6e27  Bytween-1.2.0-Linux-x86_64.AppImage
25f2f94fd4734d7802ec69d99305c6e9d2a710ae43d20ed688db168b358578ca  Bytween-1.2.0-Linux-x86_64.AppImage.zsync
3b0a72006b6cc77496ba00ee476a33479b65b1ceeb3c2e70c5526118479811b2  Bytween-1.2.0-Linux-x86_64.tar.gz
8b70639ad0351e40c86802d673be72e0513f19ae47c61bdf4e83317152c16ee6  Bytween-1.2.0-Windows-x64-Portable.zip
eb8b7b8112cce7592376bf3ebda23e146ce5727f564d1df85c9e4ba1eb603af2  Bytween-1.2.0-Windows-x64-Setup.exe
dd8c8a105f54669858cbfaba1d34241318fc9741451384bcde990eca0d44886c  Bytween-1.2.0-iOS-Simulator.zip
c7b739dff710f958b848327d1f1196617289606122414514c02b66dc7e42c1c1  Bytween-1.2.0-macOS.dmg
```
