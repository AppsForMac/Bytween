<div align="center">
  <img src="assets/brand/mark.png" width="86" alt="">
  <h1>Bytween</h1>
  <p>Send files and whole folders across your local network, including to the living room TV.</p>
  <a href="https://github.com/AppsForMac/Bytween/releases/latest">Download</a> ·
  <a href="docs/INSTALL.md">Installation</a> ·
  <a href="docs/BUILD.md">Build from source</a> ·
  <a href="CONTRIBUTING.md">Contribute</a>
</div>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/dark.png">
  <img src="docs/light.png" alt="Bytween Send screen with a file drop target and two nearby example devices">
</picture>

[Latest builds](https://github.com/AppsForMac/Bytween/actions/workflows/native.yml) · [Glacier Blue](docs/light.png) · [Lavender](docs/dark.png) · [Phone](docs/mobile.png) · [TV](docs/tv.png)

*App previews use sample devices. The TV screenshot is from an emulator.*

## First transfer

1. Open Bytween on both devices on the same Wi-Fi, Ethernet network or local hotspot.
2. On the receiving device, open **My QR** and check that **Receive** is on.
3. On the sender, choose **Add files** or **Add folder**. On desktop you can also drag items into the window.
4. Pick the other device. Compare its code with the one shown on the receiver, or scan its QR. Accept only a match.
5. Choose **Send files**. Review the incoming request on the receiver and choose **Accept**. Follow progress under **Transfers**.

Files move directly between devices over an encrypted connection. There is no Bytween account, cloud relay, subscription or monthly quota. Each send copies a selection once. The sender keeps the originals and the receiver gets a separate copy. A folder transfer preserves the directory tree without giving anyone future access to the source.

## Supported platforms

| Device | Distribution | Requirements |
| --- | --- | --- |
| Android phone or tablet | Universal APK | Android 7+, ARM32, ARM64 or x86-64 |
| Android TV, Google TV, Android-based Fire TV | Same APK, remote navigation | Android 7+ and APK support |
| iPhone and iPad | Xcode project and simulator build | iOS 15+ and Apple signing for a device |
| Mac | Disk image | macOS 12+, see signing notes |
| Windows | x64 installer | Windows 10 or 11 |
| Linux | Debian package or portable archive | Modern x86-64 desktop with a Secret Service keyring |

Use the [installation guide](docs/INSTALL.md) for per-platform steps, signatures, limitations, save locations and network troubleshooting. See [release notes](https://github.com/AppsForMac/Bytween/releases) for the exact builds tested.

## Practical details

- Pause and resume large transfers, queue another send or cancel and choose whether to keep completed files.
- Pair by local discovery, QR or address. Saved devices still need to accept transfers.
- Personalize **Settings → Color theme** with Glacier Blue, Cherry Cola, Lavender, Tropical Aqua, Desert Sand, Peach Sorbet, Olive Luxe, Electric Cyan or Pistachio. Appearance follows the system or stays light or dark.
- Keep both apps open. Each batch supports up to 10,000 entries, including directories, within an 8 MiB control message. Device storage and filesystem limits apply.
- TV file pickers vary by manufacturer. You can receive without a picker and send a previously received batch from the inbox.

This repository contains the standalone transfer application. It excludes persistent folder sharing, remote browsing, media streaming, guest web access and messaging.

## Transfer benchmarks

**Bytween led two of seven encrypted Linux tests by time to completion and six of seven when every tool also waited for outstanding file writes.** croc finished first on the other five completion tests. The 32 MiB limited link still favoured croc under both measures. Raw tar over TCP reported completion first in all seven Linux clear-payload comparisons.

Median delivery time in seconds on GitHub-hosted Linux runners. **Lower is faster.** The first seven rows are encrypted. Previous Bytween is a control. The last two rows compare clear file bytes in the lab only. Bold marks the fastest median in each category.

| Seconds ↓ | 128 MiB | 512 MiB | 128 small files | 4 × 64 MiB | Limited 32 MiB | Limited 32 small files | 1 GiB¹ |
|---|---:|---:|---:|---:|---:|---:|---:|
| Bytween | 0.639 | 2.612 | **0.136** | 1.171 | 3.668 | **0.498** | 4.290 |
| croc | **0.263** | **0.665** | 0.198 | **0.413** | **3.308** | 0.628 | **1.412** |
| LocalSend CLI | 3.283 | 5.428 | 2.704 | 3.827 | 5.733 | 3.608 | 9.489 |
| SCP | 0.613 | 1.513 | 0.327 | 0.897 | 3.513 | 3.573 | 2.874 |
| rsync | 0.700 | 1.672 | 0.396 | 1.012 | 3.673 | 0.871 | 3.173 |
| tar over SSH | 0.663 | 1.669 | 0.414 | 1.009 | 3.430 | 0.717 | 3.233 |
| rclone | 0.783 | 2.247 | 0.621 | 1.050 | 3.800 | 3.015 | 4.516 |
| Previous Bytween | 0.735 | 2.951 | 0.122 | 1.878 | 3.876 | 0.498 | 4.579 |
| Bytween clear | 0.719 | 3.008 | 0.229 | 1.239 | 4.374 | 0.550 | 4.893 |
| tar over TCP | **0.298** | **1.140** | **0.031** | **0.568** | **4.145** | **0.321** | **2.797** |

### Android TV emulator

| Seconds ↓ | 128 MiB | 512 MiB | 128 small files | 4 × 64 MiB | Limited 32 MiB | Limited 32 small files | 1 GiB¹ |
|---|---:|---:|---:|---:|---:|---:|---:|
| Bytween | 0.968 | 2.637 | 1.117 | 1.423 | 4.373 | **0.866** | 5.060 |
| croc | **0.749** | **2.174** | **0.741** | **1.324** | **3.317** | 3.193 | **4.278** |
| Bytween clear | 1.422 | 4.485 | 0.916 | 2.126 | 4.724 | 0.866 | 8.525 |
| tar over TCP | **0.717** | **2.577** | **0.072** | **1.272** | **3.034** | **0.328** | **5.103** |

On TV, Bytween finished the limited 32-file transfer in 0.866 s against 3.193 s for croc. Croc finished first on the other six encrypted tests. Bytween took 7.5% longer on four 64 MiB files and 18.3% longer on 1 GiB. Raw tar over TCP led all seven TV clear-payload tests.

**How to read these tests.** Small files are 64 KiB each. Limited tests simulate 100 Mbit/s with a 20 ms round trip and 0.1% loss per direction. ¹ Each 1 GiB test ran on a separate host. Both endpoints shared one runner per comparison. We used five timed trials on Linux and three on TV after a warm-up. All 434 timed copies matched the source hashes. LocalSend CLI flattened subfolders on Linux.

The new build cut the four-file Linux time by 38% against the previous build. On 128 small files it took 14 ms longer. On 1 GiB, croc reported completion in 1.412 s against 4.290 s for Bytween. Waiting for pending file writes changed the totals to 6.327 s for croc and 4.290 s for Bytween. Bytween saves progress to disk before confirming receipt.

These are development measurements. The optional workers accelerate direct transfers between compatible Linux and Android builds. The 1.0.0 downloads are unchanged. The app keeps encryption enabled. Physical Wi-Fi and TV hardware remain untested.

[Results, raw data and instructions](docs/benchmarks/parallel.md) · [Linux CI](https://github.com/AppsForMac/Bytween/actions/runs/49253928835) · [TV CI](https://github.com/AppsForMac/Bytween/actions/runs/49260007149) · [Previous comparison](docs/benchmarks/README.md) · [Original 1.0.0 report](docs/benchmarks/1.0.0.md)

### Shared Wi-Fi

Receive starts enabled. Nearby devices may see your device name and discovery details. Use a trusted network, check both screens before accepting and switch Receive off when finished. When the network blocks devices from reaching each other, pairing by address or QR cannot restore connectivity. Use a private hotspot you control. See [what we tested](docs/benchmarks/README.md#reliability-and-privacy).

## Project

[How transfers work](docs/PROTOCOL.md) · [Security](SECURITY.md) · [Release history](CHANGELOG.md) · [Third-party notices](third_party/README.md)

Bytween is available under the [MIT license](LICENSE). Geist is distributed under the [SIL Open Font License](assets/fonts/Geist-OFL.txt). Vendored plugins retain their original licenses.
