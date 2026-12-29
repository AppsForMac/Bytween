<div align="center">
  <img src="assets/brand/mark.png" width="80" alt="">
  <h1>Bytween</h1>
  <p><strong>From your laptop to the living room TV.</strong><br>Send files and folders directly over Wi-Fi or Ethernet. No account or cloud upload.</p>
  <p>
    <a href="https://github.com/AppsForMac/Bytween/releases/latest"><strong>Latest stable download</strong></a> ·
    <a href="docs/INSTALL.md">Install</a> ·
    <a href="#supported-platforms">Platforms</a> ·
    <a href="#transfer-times">Transfer times</a> ·
    <a href="https://github.com/AppsForMac/Bytween/issues/new?title=Feature+request%3A+">Request a feature</a>
  </p>
</div>

## Bytween 1.2.0

[Download 1.2.0](https://github.com/AppsForMac/Bytween/releases/tag/v1.2.0) · [What changed](CHANGELOG.md) · [Build details and checksums](docs/RELEASE-1.2.0.md) · [F-Droid preparation](docs/FDROID.md)

Send a folder from your computer, pick up a paused transfer or share a short note from your clipboard. Version 1.2 focuses on transfer speed and making it easier to pair devices and find received files.

- **Large transfers** can use parallel encrypted connections. Windows and supported Macs now have native transfer workers. Verified checkpoints let you resume interrupted transfers.
- **Connecting** shows the verification code in the receiving app when you select the device. Check both screens before you accept.
- **Finding files** is easier on desktop. New transfers default to **Downloads → Bytween** on installed Windows, macOS and Linux apps. Existing files and paused transfers stay where they are.
- **Sending from a file manager** opens a draft. On Windows use **Send to → Send with Bytween**. On macOS use **Services → Send with Bytween**. The Debian package adds actions for Dolphin and Thunar. Choose a device and confirm before anything leaves your computer.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screens/night.png">
  <img src="docs/screens/send.png" width="100%" alt="Bytween on desktop with a folder drop area and two nearby devices, Living room TV and Pixel">
</picture>

**Send an album in one go.** Choose a folder and Bytween keeps its subfolders together. The receiver gets an independent copy. Adding photos later won’t give anyone access to the originals.

**Pick up where you left off.** Pause a large video, queue another file or resume after a connection drops. Search your transfer history by file or device.

**Share clipboard text.** On phones and computers, choose **Paste text** to read the clipboard, review or type up to 64 KiB, then choose **Add to transfer** and send. Android also accepts text from the system Share menu. On the receiving device, open **Transfers → Copy text**, review it and choose **Copy to clipboard**. Bytween sends an encrypted transfer and saves the text as a regular UTF-8 `.txt` file, so older versions can open it too. The file stays in the receiving folder. Clipboard sharing is manual.

**Use the TV remote.** Review an incoming request, accept it and export the files to Downloads. Open the video in your preferred player.

<p align="center">
  <a href="docs/screens/phone.png"><img src="docs/screens/phone.png" width="20%" alt="Phone showing a paused video transfer at 416 of 640 MB and a Resume button"></a>
  &nbsp;
  <a href="docs/screens/lounge.png"><img src="docs/screens/lounge.png" width="75%" alt="Android TV ready to receive a file from a nearby laptop"></a>
</p>

[Light desktop](docs/screens/send.png) · [Dark desktop](docs/screens/night.png) · [Transfer history](docs/screens/transfers.png) · [Phone](docs/screens/phone.png) · [Android TV](docs/screens/lounge.png)

*Screens rendered from the open-source app with sample devices and files. The TV image shows the remote layout.*

## First transfer

1. Open Bytween on both devices on the same trusted Wi-Fi, Ethernet network or private hotspot.
2. On the receiver, open **My QR** and check that **Receive** is on.
3. Choose **Add files** or **Add folder** on the sender. On desktop, you can drag files into the window.
4. Select the other device. On first connection, the receiver shows its code automatically in Bytween. If the card is missing, open **My QR** there. Compare the codes on both screens or scan the receiver’s QR code. Stop if the codes differ.
5. Choose **Send files**. Review the request on the other device and choose **Accept**. Follow progress under **Transfers**.

**Edition guide.** This repository contains the free, open-source transfer app. Persistent shared folders, remote browsing, guest links and streaming from a shared library to a TV belong to the separate Enterprise preview.

On Mac and Windows the desktop notch starts off, including after upgrading from the previous default. Turn it on under **Settings → Desktop notch (Experimental)**.

## Supported platforms

| Device | Distribution | Requirements |
| --- | --- | --- |
| Android phone or tablet | Universal or processor-specific APK | Android 7+, ARM32, ARM64 or x86-64 |
| Android TV, Google TV, Android-based Fire TV | Same APK, remote navigation | Android 7+ and APK support |
| iPhone and iPad | Xcode project and simulator build | iOS 15+ and Apple signing for a device |
| Mac | Disk image | macOS 12+, see signing notes |
| Windows | x64 installer or portable ZIP | Windows 10 or 11 |
| Linux | AppImage, Debian package or portable archive | Modern x86-64 desktop with a Secret Service keyring |

For Android phones and TVs, choose **Android-and-TV** if you are unsure which APK to install. For Windows, choose **Setup** or extract **Portable**. The iOS ZIP runs only in Xcode’s Simulator. The Mac download is ad hoc signed and lacks Apple notarization. Windows downloads lack a publisher signature.

Use the [installation guide](docs/INSTALL.md) for per-platform steps, signatures, limitations, save locations and network troubleshooting. See [release notes](https://github.com/AppsForMac/Bytween/releases) for the exact builds tested.

## Practical details

- When cancelling a transfer, choose whether to keep completed files.
- Pair by local discovery, QR or address. By default, each transfer needs approval. Under **Settings → Receiving files → Auto-accept**, enable individual saved devices after comparing their codes. Removing a saved device also revokes its auto-accept setting.
- In **Settings → Receiving files**, check where incoming files go. Installed Windows, macOS and Linux apps default to **Downloads → Bytween**. Windows and Linux also support custom folders. Android can automatically copy finished batches to a folder you grant access to, or to Downloads on Android 10 and later. Android keeps its inbox copy too. Select **Inbox only** to stop extra copies. Some TVs have no folder picker.
- Personalize **Settings → Color theme** with Ink & Ember (default), Glacier Blue, Cherry Cola, Lavender, Tropical Aqua, Desert Sand, Peach Sorbet, Olive Luxe, Electric Cyan or Pistachio. Appearance follows the system or stays light or dark.
- Keep both apps open. Each batch supports up to 10,000 entries, including directories, within an 8 MiB control message. Device storage and filesystem limits apply.
- TV file pickers vary by manufacturer. You can receive without a picker and send a previously received batch from the inbox.

## Shared Wi-Fi

Receive starts enabled. Nearby devices may see your device name and discovery details. Use a trusted network, check both screens before accepting and switch Receive off when finished. When the network blocks devices from reaching each other, pairing by address or QR cannot restore connectivity. Use a private hotspot you control. See [how Bytween verifies a device](docs/PROTOCOL.md).

## Transfer times

We compared a [1.2 preview](https://github.com/AppsForMac/Bytween/tree/844769ba92d0afc2d74b790457e9da098837f9fe) with [1.0.2](https://github.com/AppsForMac/Bytween/tree/d81d4b967b7259db728a39bf8ff2385c30cc2976) on GitHub-hosted runners. The preview predates the final feature changes and the F-Droid build. These measurements describe those two revisions only. Real networks, devices and disks will differ.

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

**Reproduce the table** from the root of the source with Python 3.9 or newer. No network or external Python packages are needed.

```sh
python3 -B tool/replay_metrics.py
python3 -B tool/replay_metrics.py --check
```

The [measurement guide](docs/measurements/README.md) explains how to verify the original archives, review every trial and repeat the experiment. [Linux and Android run](https://github.com/AppsForMac/Bytween/actions/runs/52461524089) · [Windows and macOS run](https://github.com/AppsForMac/Bytween/actions/runs/52461524109)

## Project

[Build from source](docs/BUILD.md) · [Native builds](https://github.com/AppsForMac/Bytween/actions/workflows/native.yml) · [Contribute](CONTRIBUTING.md) · [Report a bug](https://github.com/AppsForMac/Bytween/issues/new)

[How transfers work](docs/PROTOCOL.md) · [Security](SECURITY.md) · [Release history](CHANGELOG.md) · [Third-party notices](third_party/README.md)

Bytween is available under the [MIT license](LICENSE). Geist is distributed under the [SIL Open Font License](assets/fonts/Geist-OFL.txt). Vendored plugins retain their original licenses.
