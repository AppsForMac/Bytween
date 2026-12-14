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

**Bytween finished first on both folder tests. croc finished first on all three single-file tests.**

This [Linux CI comparison](https://github.com/AppsForMac/Bytween/actions/runs/49241012199) on 14 December 2026 tested [development code](https://github.com/AppsForMac/Bytween/tree/f1c008360bdff5d2e4911182388af51c272d977d) and rebuilt 1.0.0 on the same runner. The 1.0.0 downloads do not include these changes.

Median seconds from launch to completion, including setup and automated approval where applicable. **Lower is faster.** The last two columns simulate 100 Mbit/s, 20 ms round trip and 0.1% loss per direction. Both endpoints share one virtual machine. Physical Wi-Fi, mobile devices and graphical apps were outside this test.

| Delivery in seconds ↓ | 128 MiB | 512 MiB | 128 × 64 KiB | Limited 32 MiB | Limited 32 × 64 KiB |
|---|---:|---:|---:|---:|---:|
| Bytween | 0.709 | 2.892 | **0.102** | 3.850 | **0.466** |
| Bytween 1.0 | 1.410 | 5.583 | 0.115 | 4.380 | 0.477 |
| LocalSend CLI | 3.237 | 5.222 | 2.676 | 5.797 | 3.598 |
| SCP | 0.547 | 1.315 | 0.290 | 3.668 | 3.783 |
| rsync | 0.637 | 1.391 | 0.366 | 3.469 | 0.840 |
| tar over SSH | 0.577 | 1.387 | 0.325 | 3.506 | 0.696 |
| rclone | 0.710 | 2.067 | 0.583 | 3.988 | 3.033 |
| croc | **0.226** | **0.550** | 0.192 | **3.285** | 0.582 |

**Large files after approval.** On 128 MiB, Bytween went from 92.6 to **188.7 MiB/s**. LocalSend CLI reached **205.9 MiB/s** on that runner. On 512 MiB, Bytween reached **178.9 MiB/s** against **196.4 MiB/s** for LocalSend CLI. LocalSend CLI spent about 2.62 seconds on setup before approval. Bytween saves progress to disk for recovery. The SSH tools and croc used preconfigured credentials or a transfer code.

Five measured runs per cell after one warm-up. All 200 measured copies matched their original SHA-256 hashes. LocalSend CLI saved the files in a single directory. All other workflows preserved the folder tree.

[Complete results and limitations](docs/benchmarks/README.md) · [Storage experiment](docs/benchmarks/storage.md) · [Raw data](docs/benchmarks/comparison.jsonl) · [Original 1.0.0 report](docs/benchmarks/1.0.0.md)

### Shared Wi-Fi

Receive starts enabled. Nearby devices may see your device name and discovery details. Use a trusted network, check both screens before accepting and switch Receive off when finished. When the network blocks devices from reaching each other, pairing by address or QR cannot restore connectivity. Use a private hotspot you control. See [what we tested](docs/benchmarks/README.md#reliability-and-privacy).

## Project

[How transfers work](docs/PROTOCOL.md) · [Security](SECURITY.md) · [Release history](CHANGELOG.md) · [Third-party notices](third_party/README.md)

Bytween is available under the [MIT license](LICENSE). Geist is distributed under the [SIL Open Font License](assets/fonts/Geist-OFL.txt). Vendored plugins retain their original licenses.
