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

## Project

[How transfers work](docs/PROTOCOL.md) · [Security](SECURITY.md) · [Release history](CHANGELOG.md) · [Third-party notices](third_party/README.md)

Bytween is available under the [MIT license](LICENSE). Geist is distributed under the [SIL Open Font License](assets/fonts/Geist-OFL.txt). Vendored plugins retain their original licenses.
