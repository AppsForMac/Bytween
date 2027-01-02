<div align="center">
  <img src="docs/visuals/bytween.svg" width="100%" alt="Bytween 1.2.1 · Encrypted file transfer over your local network">
  <h1>Bytween · Local file sharing for phones, computers and TVs</h1>
  <p>Send a folder from your laptop to a phone or a video straight to Android TV.<br>Use Wi-Fi, Ethernet or a private hotspot. No account, cloud storage or internet connection required.</p>
  <p>
    <a href="https://github.com/AppsForMac/Bytween/releases/latest"><img alt="Latest release" src="https://img.shields.io/github/v/release/AppsForMac/Bytween?style=for-the-badge&amp;labelColor=111b32&amp;color=50e9cd"></a>
    <a href="https://github.com/AppsForMac/Bytween/releases"><img alt="GitHub release downloads" src="https://img.shields.io/github/downloads/AppsForMac/Bytween/total?style=for-the-badge&amp;labelColor=111b32&amp;color=aab7ff"></a>
    <a href="https://github.com/AppsForMac/Bytween/actions/workflows/native.yml"><img alt="Native builds on main" src="https://img.shields.io/github/actions/workflow/status/AppsForMac/Bytween/native.yml?branch=main&amp;style=for-the-badge&amp;labelColor=111b32&amp;label=builds"></a>
    <a href="LICENSE"><img alt="MIT license" src="https://img.shields.io/github/license/AppsForMac/Bytween?style=for-the-badge&amp;labelColor=111b32&amp;color=50e9cd"></a>
  </p>
  <p><strong><a href="#supported-platforms">Downloads</a> · <a href="#first-transfer">Quick start</a> · <a href="#inside-a-transfer">Architecture</a> · <a href="#transfer-times">Benchmarks</a> · <a href="#resume-integrity">Resume tests</a> · <a href="#faq">FAQ</a></strong></p>
</div>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screens/night.png">
  <img src="docs/screens/send.png" width="100%" alt="Bytween desktop with a folder ready to send and two nearby devices, Living room TV and Pixel">
</picture>

## Supported platforms

**[Bytween 1.2.1](https://github.com/AppsForMac/Bytween/releases/tag/v1.2.1)** · [Installation and upgrades](docs/INSTALL.md) · [Changelog](CHANGELOG.md) · [Build record](docs/RELEASE-1.2.1.md)

| Device | Choose a download | Requirements |
| :--- | :--- | :--- |
| Android phones, tablets and TV | [Universal APK](https://github.com/AppsForMac/Bytween/releases/download/v1.2.1/Bytween-1.2.1-Android-and-TV.apk) · [ARM64](https://github.com/AppsForMac/Bytween/releases/download/v1.2.1/Bytween-1.2.1-Android-arm64-v8a.apk) · [ARMv7](https://github.com/AppsForMac/Bytween/releases/download/v1.2.1/Bytween-1.2.1-Android-armeabi-v7a.apk) · [x86-64](https://github.com/AppsForMac/Bytween/releases/download/v1.2.1/Bytween-1.2.1-Android-x86_64.apk) | Android 7+, including compatible Google TV and Fire TV devices |
| Windows x64 | [Installer](https://github.com/AppsForMac/Bytween/releases/download/v1.2.1/Bytween-1.2.1-Windows-x64-Setup.exe) · [Portable ZIP](https://github.com/AppsForMac/Bytween/releases/download/v1.2.1/Bytween-1.2.1-Windows-x64-Portable.zip) | Windows 10 or 11 |
| Windows ARM64 | [Installer](https://github.com/AppsForMac/Bytween/releases/download/v1.2.1/Bytween-1.2.1-Windows-arm64-Setup.exe) · [Portable ZIP](https://github.com/AppsForMac/Bytween/releases/download/v1.2.1/Bytween-1.2.1-Windows-arm64-Portable.zip) | Windows 11 on ARM |
| Mac | [Universal DMG](https://github.com/AppsForMac/Bytween/releases/download/v1.2.1/Bytween-1.2.1-macOS.dmg) | macOS 12+, Apple silicon or Intel |
| Linux x86-64 | [AppImage](https://github.com/AppsForMac/Bytween/releases/download/v1.2.1/Bytween-1.2.1-Linux-x86_64.AppImage) · [Debian](https://github.com/AppsForMac/Bytween/releases/download/v1.2.1/Bytween-1.2.1-Linux-amd64.deb) · [Archive](https://github.com/AppsForMac/Bytween/releases/download/v1.2.1/Bytween-1.2.1-Linux-x86_64.tar.gz) | GTK 3 and an unlocked Secret Service keyring |
| Linux ARM64 | [AppImage](https://github.com/AppsForMac/Bytween/releases/download/v1.2.1/Bytween-1.2.1-Linux-aarch64.AppImage) · [Debian](https://github.com/AppsForMac/Bytween/releases/download/v1.2.1/Bytween-1.2.1-Linux-arm64.deb) · [Archive](https://github.com/AppsForMac/Bytween/releases/download/v1.2.1/Bytween-1.2.1-Linux-aarch64.tar.gz) | 64-bit ARM desktop with the same Linux dependencies |
| iPhone and iPad | [Xcode Simulator ZIP](https://github.com/AppsForMac/Bytween/releases/download/v1.2.1/Bytween-1.2.1-iOS-Simulator.zip) · [Build for a device](docs/BUILD.md#ios) | iOS 15+. A physical device requires Apple signing |

Choose the **universal APK** if you’re unsure which Android processor you have. On Linux, run `uname -m` to choose between `x86_64` and `aarch64` (ARM64). The `.zsync` files are for AppImage updaters.

> [!IMPORTANT]
> Check your download against [Linux and Windows ARM64 checksums](https://github.com/AppsForMac/Bytween/releases/download/v1.2.1/SHA256SUMS-ARM64.txt) or [all 1.2.1 checksums](https://github.com/AppsForMac/Bytween/releases/download/v1.2.1/SHA256SUMS.txt). Windows downloads are unsigned. The Mac app is ad hoc signed and has no Apple notarization. [Verification commands](docs/INSTALL.md#check-your-download)

## First transfer

1. **Connect** both devices to the same trusted network. Open Bytween on each and check **My QR → Receive** on the destination.
2. **Choose** files or a folder. Drop them into the desktop window or use **Add files** or **Add folder**.
3. **Verify** the destination. Select the nearby device and compare the code shown on both screens, or scan a fresh QR from the receiver. Stop if the codes differ.
4. **Send** with **Send files** and choose **Accept** on the receiver. Watch **Transfers** on either device. Keep both apps open.

<p align="center">
  <a href="docs/screens/phone.png"><img src="docs/screens/phone.png" width="20%" alt="Phone showing a paused 640 MB transfer with Resume available"></a>
  &nbsp;
  <a href="docs/screens/lounge.png"><img src="docs/screens/lounge.png" width="75%" alt="Android TV ready to receive a file using the remote"></a>
</p>

<p align="center"><a href="docs/screens/send.png">Light desktop</a> · <a href="docs/screens/night.png">Dark desktop</a> · <a href="docs/screens/transfers.png">Transfer history</a> · <a href="docs/screens/phone.png">Phone</a> · <a href="docs/screens/lounge.png">TV</a><br><sub>Rendered in Bytween with sample files and devices.</sub></p>

## Bytween 1.2.1

- **Choose App lock once.** Start without a passphrase or set one in Settings. Existing Windows Portable vaults still require their current passphrase. If you disable the lock, anyone with access to that folder can copy the device key.
- **Send to any screen.** Choose a TV like any other destination. Transfers opens as the copy starts. On TV, OK activates the highlighted button, starting on Accept. For repeat transfers verify and save the sender, then enable **Settings → Receiving files → Auto-accept** for that device.
- **Find the saved copy.** New Android 10+ profiles automatically export to Downloads/Bytween. Existing preferences stay in place. Select another folder or Inbox only in Settings. Allow room for the private original too.
- **Update from Settings.** Install 1.2.1 manually once. Use **Check for updates** for future direct Android and desktop releases. Startup checks are optional. Review the download and follow the [platform instructions](docs/INSTALL.md#future-updates).
- **Meet the project.** Open **About Bytween** in Settings for the project story, dated GitHub counts and optional support.

### Other transfer features

- **Send from a file manager.** Windows **Send to** and Mac **Services** offer **Send with Bytween**. The Debian package adds actions for Dolphin and Thunar. Each opens a draft for review.
- **Send a note.** Choose **Paste text**, review or edit up to 64 KiB, then **Add to transfer**. The receiver gets a UTF-8 text file and can choose **Transfers → Copy text**. Android also accepts text from the Share menu. Clipboard sharing is manual.
- **Receive on TV.** Use the remote to accept a batch and open the saved copy in your preferred player. TVs without a file picker can send a previously received batch from the inbox.
- **Find your files.** Installed desktop apps use **Downloads → Bytween** for new transfers. Custom folders and paused transfers keep their locations. The optional desktop notch on Windows and Mac starts off.
- **Resume a large transfer.** Bytween can send several parts of a file in parallel and record completed ranges on disk. Leave the source unchanged and reconnect to resume.

## Inside a transfer

Bytween copies the files you select. The recipient gets an independent copy, including subfolders. A transfer gives the other device no ongoing access to your disk.

```mermaid
sequenceDiagram
    participant S as Sender
    participant R as Receiver
    S->>R: Discover locally or connect by address
    S->>R: Connect over TLS
    R-->>S: Present certificate for verification
    S->>R: Signed list of paths and sizes
    R->>R: Check consent and destination
    R-->>S: Approval and saved byte ranges
    loop Missing data only
        S->>R: Encrypted file bytes over TLS
        R->>R: Write data and save progress
        R-->>S: Acknowledge completed ranges
    end
```

| Layer | How it works | Source |
| --- | --- | --- |
| Discovery | Local IPv4, DNS service discovery and UDP beacons. Use QR or an address when discovery is blocked but peers can still connect. | [Beacons](lib/core/lan_beacon.dart) · [QR](lib/core/compact_qr.dart) |
| Identity | Each installation has its own key. Pinning remembers the verified certificate fingerprint. Device names alone grant no access. | [Identity](lib/core/identity.dart) · [Signed offers](lib/core/offer_signatures.dart) |
| Transfer | Flutter and Dart handle the interface and transfer state. Eligible encrypted files use parallel ranges with native Go workers where supported. Direct Linux connections can use OpenSSL 3. | [Sender](lib/core/sender.dart) · [Receiver](lib/core/receiver.dart) · [Workers](native/lanes) |
| Recovery | A local journal tracks saved progress. A fresh process reads it to determine which ranges remain. | [Journal](lib/core/journal.dart) · [Protocol](docs/PROTOCOL.md) |

<details>
<summary>Range sizes, approval limits and network ports</summary>

- A batch can contain up to 10,000 entries including directories, with up to 8 MiB of control data. Filesystem and storage limits still apply.
- For eligible encrypted batches from 24 MiB to below 64 MiB, compatible peers can send up to four 8 MiB ranges at a time. Large files use 32 MiB ranges. Older peers can transfer sequentially.
- Up to four requests can await approval for 90 seconds each. Auto-accept is opt-in per verified device under **Settings → Receiving files**. Remove a saved device to revoke it.
- Discovery uses UDP 5353 and 47438. The preferred listener is TCP 47437. Check the port shown in the app. Never forward these ports from the internet.

</details>

## Shared Wi-Fi

Receive starts enabled. Other devices on the network may see your name and discovery details. Check both screens, keep QR codes private and turn Receive off when finished. An unexpected identity change calls for a fresh verification. [Security policy](SECURITY.md)

## Transfer times

We measured **elapsed time through disk sync** for the [1.2 preview](https://github.com/AppsForMac/Bytween/tree/844769ba92d0afc2d74b790457e9da098837f9fe) and [1.0.2](https://github.com/AppsForMac/Bytween/tree/d81d4b967b7259db728a39bf8ff2385c30cc2976) on GitHub-hosted machines. The preview predates final feature changes. These results do not measure the signed downloads or the new ARM64 packages.

The largest drop was on macOS, where a 64 MiB file took **0.2002 s** instead of **1.0014 s**. Small files were a mixed result. For 128 files of 64 KiB each, time fell on Linux but rose on macOS and Windows. Compare versions within a row because the hosts differ.

![Time saved through disk sync in all 23 completed comparisons. Linux 128 MiB and both macOS and Windows small-file batches were slower. Exact times follow.](docs/visuals/time-saved.svg)

<!-- measurements:start -->

The preview took less time through disk sync in **14 of 17 desktop workloads** and **6 of 6 completed Android emulator workloads**. Each workload counts once.

<details>
<summary>All 23 completed comparisons, including slowdowns</summary>

| Environment | Files × size | 1.0.2 sync (s) | Preview sync (s) | Time saved | Faster pairs | Return (s), old → preview |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| Linux | 1 × 128 MiB | 0.2964 | 0.3014 | -1.69% | 2/5 | 0.2964 → 0.3014 |
| Linux | 1 × 512 MiB | 1.2109 | 1.1974 | +1.12% | 3/5 | 1.2109 → 1.1974 |
| Linux | 1 × 1024 MiB | 2.5152 | 2.4808 | +1.37% | 4/5 | 2.5152 → 2.4808 |
| Linux | 4 × 64 MiB | 0.5544 | 0.4486 | +19.08% | 5/5 | 0.5544 → 0.4486 |
| Linux | 128 × 64 KiB | 0.1295 | 0.0754 | +41.77% | 5/5 | 0.1284 → 0.0743 |
| Linux limited | 1 × 32 MiB | 3.6667 | 3.2917 | +10.23% | 3/5 | 3.6667 → 3.2916 |
| Linux limited | 32 × 64 KiB | 0.5073 | 0.3807 | +24.95% | 5/5 | 0.5070 → 0.3805 |
| macOS | 1 × 8 MiB | 0.1994 | 0.0692 | +65.27% | 5/5 | 0.1993 → 0.0692 |
| macOS | 1 × 64 MiB | 1.0014 | 0.2002 | +80.01% | 5/5 | 1.0013 → 0.2001 |
| macOS | 1 × 256 MiB | 3.0163 | 0.6519 | +78.39% | 5/5 | 3.0161 → 0.6517 |
| macOS | 32 × 2 MiB | 0.7851 | 0.1744 | +77.78% | 5/5 | 0.7840 → 0.1732 |
| macOS | 128 × 64 KiB | 0.2455 | 0.2617 | -6.61% | 2/5 | 0.2395 → 0.2588 |
| Windows | 1 × 8 MiB | 0.2460 | 0.1474 | +40.09% | 5/5 | 0.2459 → 0.1472 |
| Windows | 1 × 64 MiB | 1.0523 | 0.4355 | +58.62% | 5/5 | 1.0522 → 0.4353 |
| Windows | 1 × 256 MiB | 2.7955 | 1.6348 | +41.52% | 5/5 | 2.7953 → 1.6347 |
| Windows | 32 × 2 MiB | 0.8819 | 0.5893 | +33.17% | 5/5 | 0.8778 → 0.5855 |
| Windows | 128 × 64 KiB | 0.7410 | 0.8373 | -13.00% | 2/5 | 0.7304 → 0.8274 |
| Android emulator | 1 × 8 MiB | 2.1160 | 1.4353 | +32.17% | 5/5 | 2.1157 → 1.4351 |
| Android emulator | 16 × 512 KiB | 1.9972 | 1.5141 | +24.19% | 3/5 | 1.9967 → 1.5135 |
| Android emulator | 64 × 128 KiB | 2.0668 | 1.5056 | +27.15% | 4/5 | 2.0651 → 1.5039 |
| Android emulator | 256 × 32 KiB | 2.3390 | 1.6573 | +29.14% | 5/5 | 2.3332 → 1.6517 |
| Android emulator | 1 × 64 MiB | 10.3266 | 7.9908 | +22.62% | 5/5 | 10.3264 → 7.9906 |
| Android emulator | 32 × 2 MiB | 9.0499 | 7.8330 | +13.45% | 5/5 | 9.0492 → 7.8323 |

</details>

<!-- measurements:end -->

**Reading the results.** Each time is the median of five trials in seconds. Return ends when the sender finishes. Sync also includes flushing the received files to disk. Time saved is `100 × (1 − preview sync / 1.0.2 sync)` using unrounded medians. A negative value means the preview was slower. Faster pairs counts rounds where the preview finished through sync first.

**Coverage.** The desktop tests ran both ends on one machine. The Android tests sent files from an emulator to its Linux host. The 256 MiB Android test had two worker failures out of eight. Its file hash matched, but the run was incomplete and has no score. A separate build verification job also failed in this preview. These timings do not certify release readiness.

**Reproduce the table and charts** from the root of the source with Python 3.9 or newer. No network or external Python packages are needed.

```sh
python3 -B tool/replay_metrics.py
python3 -B tool/replay_metrics.py --check
```

The [measurement guide](docs/measurements/README.md) explains how to verify the original archives, review every trial and repeat the experiment. [Linux and Android run](https://github.com/AppsForMac/Bytween/actions/runs/52461524089) · [Windows and macOS run](https://github.com/AppsForMac/Bytween/actions/runs/52461524109)

## Resume integrity

**9 of 9 interrupted transfers matched the original, byte for byte.** Each sent a 671,087,909-byte file over an encrypted connection. The test stopped the process after checkpoint 1, 6 or 12, restarted both peers and checked that only missing ranges completed. Each trial compared the full file, SHA-256 hash and CRC32 checksum. Both checks detected all nine one-bit changes in separate test copies.

![Nine restart trials on Linux x64, macOS ARM64 and Windows x64. Between 32 and 512 MiB had already been saved at interruption. The remainder completed after restart.](docs/visuals/resume.svg)

Each **cut** marks the checkpoint at which the process stopped. Several writes can finish together, so one checkpoint can cover different amounts of data. The bars show saved and remaining file bytes, excluding network overhead. Each test used one hosted machine. The operating system stayed running throughout.

[Trial data](docs/measurements/resume.csv) · [GitHub run](https://github.com/AppsForMac/Bytween/actions/runs/52587194008) · [Test method and commands](https://github.com/AppsForMac/Bytween/blob/5020736a3ef1fc667ccee52d669aa5fb469f4644/docs/benchmarks/resume.md)

<details>
<summary>Exact hashes, source revision and exclusions</summary>

The [test revision](https://github.com/AppsForMac/Bytween/commit/5020736a3ef1fc667ccee52d669aa5fb469f4644) uses the same application, native workers and dependencies as 1.2.0. The fixture’s SHA-256 was `3bdb83e9b216bdebf48b02b9a37ffacc512ce51afc87cbe32b3d965241267936` and CRC32 was `38250fbb`.

In an [earlier run](https://github.com/AppsForMac/Bytween/actions/runs/52586570770), the smaller file could finish before the interruption. That entire run is excluded. The revised test requires both saved and missing ranges before restart. Recovery from power loss and mobile suspension remains untested here.

</details>

## FAQ

<details>
<summary><strong>What happens when two files have the same name?</strong></summary>

Each new transfer has its own destination. Sending a folder again creates a separate batch. If two top-level selections in one batch share a name, Bytween adds a number such as `photo (2).jpg`. Files in distinct subfolders keep their separate paths. The destination filesystem may require name adjustments. [Naming rules](lib/core/models.dart)

</details>

<details>
<summary><strong>Why can’t I see the other device?</strong></summary>

Check **Receive**, local network permissions and whether the other device is awake. Try **Add device** with its address and port. Guest Wi-Fi, VPNs and network isolation can block direct connections even when you scan a QR. Try a private hotspot you control. [Troubleshooting](docs/INSTALL.md#pair-and-verify)

</details>

<details>
<summary><strong>Where did my files go?</strong></summary>

Choose **Show files** on desktop. In **Settings → Receiving files**, Windows and Linux support custom folders. Portable Windows keeps its default beside the app. Android can copy finished transfers from its private inbox to an approved folder or Downloads on Android 10+. Allow space for both copies. On iOS, open **Files → On My iPhone/iPad → Bytween → Received**.

</details>

<details>
<summary><strong>Can I pause, cancel or automatically accept transfers?</strong></summary>

Use **Transfers** to pause or resume. Reconnect the original drive if needed. Cancellation lets you keep completed files. Enable auto-accept only for a verified device you control. An unattended receiver can run out of space.

</details>

## Build and contribute

Use **Flutter 3.50.1** with its bundled Dart SDK. The packaged native transfer workers use **Go 1.27.5**. From a full clone, start with these checks.

```sh
flutter pub get --enforce-lockfile
flutter analyze
flutter test
(cd native/lanes && go test ./...)
python3 -B tool/replay_metrics.py --check
```

[Platform build instructions](docs/BUILD.md) · [ARM64 packaging](docs/BUILD.md#arm64-desktops) · [F-Droid preparation](docs/FDROID.md) · [CI](https://github.com/AppsForMac/Bytween/actions/workflows/native.yml)

[Contribute](CONTRIBUTING.md) · [Report a bug](https://github.com/AppsForMac/Bytween/issues/new) · [Request a feature](https://github.com/AppsForMac/Bytween/issues/new?title=Feature+request%3A+) · [Security](SECURITY.md)

Bytween is available under the [MIT license](LICENSE). Geist uses the [SIL Open Font License](assets/fonts/Geist-OFL.txt). Bundled plugins retain their [original licenses](third_party/README.md).
