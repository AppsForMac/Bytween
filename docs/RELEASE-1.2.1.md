# Bytween 1.2.1 build record

2 January 2027 · [Release files](https://github.com/AppsForMac/Bytween/releases/tag/v1.2.1) · [Install and upgrade](INSTALL.md) · [Changes](../CHANGELOG.md)

## What changed

Use one Send screen for TVs and other devices. The remote starts on Accept and Transfers opens at the start of a copy. Auto-accept requires an individually verified sender and an encrypted transfer. New Android 10+ profiles save an extra copy in Downloads/Bytween by default. A failed export leaves the original in the app. Existing folder choices are preserved.

App lock is optional. Existing Windows Portable keys remain protected until the current passphrase is entered and the lock is explicitly disabled. Keep the portable folder private. App lock does not encrypt files or history.

Settings now includes About Bytween and an update checker. If you have 1.2.0 or earlier, install 1.2.1 manually once. An update check contacts bytween.app and compares the version locally. Startup checks are opt-in. Downloads require confirmation. Packages come from GitHub and are checked against signed metadata before the installation step.

## Distribution

Flutter 3.50.1 · Go 1.27.5 for native transfer workers · Android version code 10 · [Build instructions](BUILD.md)

| Package | Target and signing |
| --- | --- |
| Android-and-TV.apk and three ABI-specific APKs | Android 7+ including Android TV. The universal package contains arm64-v8a, armeabi-v7a and x86_64. All four use the existing release certificate. |
| Windows Setup.exe and Portable.zip | Windows 10/11 x64 and Windows 11 ARM64. No publisher signature. Setup requires administrator access. Extract the portable ZIP before launch. |
| Windows PortableUpdate.exe | One helper for each CPU. Use from inside Portable only. Keeps BytweenData in place. |
| macOS.dmg | macOS 12+, Apple silicon and Intel. Ad hoc signed, without Apple notarization. Replace the app in Applications after quitting. |
| Linux AppImage, .deb and tar.gz | x86-64 and ARM64. Each AppImage has a matching .zsync for external updaters. A Secret Service keyring is required. |
| iOS Simulator ZIP | Debug build for Xcode Simulator only. No physical iPhone or iPad distribution. |

[SHA256SUMS.txt](https://github.com/AppsForMac/Bytween/releases/download/v1.2.1/SHA256SUMS.txt) covers all 20 files. [SHA256SUMS-ARM64.txt](https://github.com/AppsForMac/Bytween/releases/download/v1.2.1/SHA256SUMS-ARM64.txt) contains the seven Linux and Windows ARM64 entries.

## Source and checks

- [Packaging revision](https://github.com/AppsForMac/Bytween/commit/7318ac283ddd2982f997d1c47bc7d9367b5f38d0) has the same application code, build scripts and dependency locks as this tag. The final changes add tests and documentation. Chat is outside this release.
- [Native builds and tests](https://github.com/AppsForMac/Bytween/actions/runs/53256310578) ran Flutter analysis, 298 Flutter tests and Go tests with the race detector. Additional local tests covered the complete TV prompt with focus previously on Send, automatic navigation on a trusted start and resume, and installed app lock authentication. The [full patch suite](../test/patch_test.dart) contains nine cases.
- [ARM64 builds](https://github.com/AppsForMac/Bytween/actions/runs/53256310494) use native Linux and Windows hosts. On both Windows architectures the portable app launched, then its helper restored a changed application binary while retaining a test file in BytweenData. Linux AppImages launched on virtual displays. The installer, ZIP and helper payloads were compared on Windows, and corresponding runtime and transfer libraries were compared across the three Linux formats.
- [CodeQL checks](https://github.com/AppsForMac/Bytween/actions/runs/53256362583) include Android, iOS and macOS build tracing.
- The release workflow stages the four direct Android release APKs without signing credentials. After CI artifact verification the packages are signed offline. The SHA-256 fingerprint of the distribution certificate is `32050cab66201c3295800cc599de694e609b13f2253e0682abc57da27b292df6`.
- [Two independent Ubuntu jobs](https://github.com/AppsForMac/Bytween/actions/runs/53256359259) produced identical unsigned F-Droid APKs. SHA-256 was `7bc264f9d7846a25308a9f31b0f1d7c8ce6cc943b95fb5f7292c6eeda538eca8`. This separate build uses the open-source camera variant and omits the installer permission and update UI. The comparison does not establish reproducibility of the signed GitHub downloads or F-Droid acceptance.

## Update verification and limits

The [stable update list](https://bytween.app/updates/stable.json) contains the version, size and SHA-256 for 17 packages. The app verifies an Ed25519 signature with its embedded public key. It selects the matching installer or portable helper, uses the universal APK on Android and never offers a downgrade. The iOS simulator and two .zsync files are outside the update channel. OS permission prompts still apply. See [platform-specific steps](INSTALL.md#future-updates).

The checks cover automated tests and hosted runners. Physical TV remotes, physical Android installation prompts and a complete upgrade from this release to a future version have not been tested. The historical performance and resume charts retain their original test revisions.
