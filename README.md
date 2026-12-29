<div align="center">
  <img src="assets/brand/mark.png" width="80" alt="">
  <h1>Bytween</h1>
  <p><strong>From your laptop to the living room TV.</strong><br>Send files and folders directly over Wi-Fi or Ethernet. No account or cloud upload.</p>
  <p>
    <a href="https://github.com/AppsForMac/Bytween/releases/latest"><strong>Try for free</strong></a> ·
    <a href="docs/INSTALL.md">Install</a> ·
    <a href="#supported-platforms">Platforms</a> ·
    <a href="https://github.com/AppsForMac/Bytween/issues/new?title=Feature+request%3A+">Request a feature</a>
  </p>
</div>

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

## Direct chat

Save and verify each device on the other one. Keep **Receive** on in **My QR**. Open **Chats**, select the device and type a message, or use the paperclip and choose **Send files**. Both devices need a build with chat on the same local network.

- **Online** means Bytween is open and in focus. **Away** means it is in the background and still responds. **Offline** means it cannot be reached, including when the operating system suspends it.
- Unread badges stay inside Bytween. Text goes directly over an encrypted connection. Each chat keeps up to 200 texts in memory until you quit or forget the device. There is no offline queue.
- Review files in the conversation within 90 seconds. Existing auto-accept settings still apply. Manage received files, cancellations and resume under **Transfers**. The operating system may show ongoing transfer progress.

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

Use the [installation guide](docs/INSTALL.md) for per-platform steps, signatures, limitations, save locations and network troubleshooting. See [release notes](https://github.com/AppsForMac/Bytween/releases) for the exact builds tested.

## Practical details

- When cancelling a transfer, choose whether to keep completed files.
- Pair by local discovery, QR or address. By default, each transfer needs approval. Under **Settings → Receiving files → Auto-accept**, enable individual saved devices after comparing their codes. Removing a saved device also revokes its auto-accept setting.
- In **Settings → Receiving files**, check where incoming files go. Installed Windows, macOS and Linux apps default to **Downloads → Bytween**. Windows and Linux also support custom folders. Android can automatically copy finished batches to a folder you grant access to, or to Downloads on Android 10 and later. Android keeps its inbox copy too. Select **Inbox only** to stop extra copies. Some TVs have no folder picker.
- Personalize **Settings → Color theme** with Ink & Ember (default), Glacier Blue, Cherry Cola, Lavender, Tropical Aqua, Desert Sand, Peach Sorbet, Olive Luxe, Electric Cyan or Pistachio. Appearance follows the system or stays light or dark.
- Keep both apps open. Each batch supports up to 10,000 entries, including directories, within an 8 MiB control message. Device storage and filesystem limits apply.
- TV file pickers vary by manufacturer. You can receive without a picker and send a previously received batch from the inbox.

## Shared Wi-Fi

Receive starts enabled. Nearby devices may see your device name and discovery details. Use a trusted network, check both screens before accepting and switch Receive off when finished. When the network blocks devices from reaching each other, pairing by address or QR cannot restore connectivity. Use a private hotspot you control. See [what we tested](https://github.com/AppsForMac/Bytween/blob/main/docs/benchmarks/README.md#reliability-and-privacy).

## Project

[Build from source](docs/BUILD.md) · [Native builds](https://github.com/AppsForMac/Bytween/actions/workflows/native.yml) · [Contribute](CONTRIBUTING.md) · [Report a bug](https://github.com/AppsForMac/Bytween/issues/new)

[How transfers work](docs/PROTOCOL.md) · [Security](SECURITY.md) · [Release history](CHANGELOG.md) · [Third-party notices](third_party/README.md)

Bytween is available under the [MIT license](LICENSE). Geist is distributed under the [SIL Open Font License](assets/fonts/Geist-OFL.txt). Vendored plugins retain their original licenses.
