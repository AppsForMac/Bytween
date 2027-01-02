# Release history

## 1.2.1 · 2 January 2027

[Downloads](https://github.com/AppsForMac/Bytween/releases/tag/v1.2.1) · [Build and verification record](docs/RELEASE-1.2.1.md)

- Choose App lock on first launch or change it in Settings. Windows Portable retains existing locked identities and requires the current passphrase to disable protection.
- Use Send on TV and other devices. The TV remote starts on Accept and the highlight follows focus. Transfers opens on start, including trusted transfers. Auto-accept remains opt-in for each verified device.
- Export completed Android batches to the selected folder. New Android 10+ profiles default to Downloads/Bytween and keep an inbox copy. Existing preferences stay intact.
- Read the project story, dated GitHub counts and optional support links in About Bytween.
- Check for updates in Settings or opt into startup checks. Direct Android and desktop builds verify a signed list and the package before handing off installation. F-Droid builds omit this update channel.

## 1.2.0 · 29 December 2026

[Downloads](https://github.com/AppsForMac/Bytween/releases/tag/v1.2.0) · [Builds, checksums and test coverage](docs/RELEASE-1.2.0.md)

### Sending and receiving

- Start with the desktop notch off, including after an upgrade. Enable it in Settings under Desktop notch (Experimental).
- Prepare a draft from the file manager in Dolphin or Thunar with the Linux Debian package.
- Show the verification code on the receiving screen when someone selects a new device. Matching codes and file approval remain separate.
- Default to Downloads/Bytween on installed Windows, macOS and Linux systems. Keep custom destinations and existing transfer locations.
- Choose Paste text on Send to review clipboard contents before attaching them.
- Share text directly and preview it before copying. Received text is saved as a text file. The clipboard is never shared automatically.
- Accept incoming transfers on Android without opening a second app window. Send text from the Android share menu.

### Transfer engine

- Add native encrypted file transfers on Windows and supported Macs. Keep the portable transfer path available when native support is unavailable.
- Limit concurrent disk flushes on Windows and reduce buffering for iOS batches. Large encrypted transfers can adjust to a busy Windows receiver.
- Keep sender verification, receiver approval and durable resume checkpoints in place during parallel transfers.

### Distribution

- Added after the original tag on 30 December 2026, [Linux and Windows ARM64 packages](docs/RELEASE-1.2.0.md#arm64-additions) use the same app code. Check these extra downloads with `SHA256SUMS-ARM64.txt`.
- Add a separate Android build recipe, open-source QR scanner and store metadata for F-Droid review. The signed GitHub APKs use the regular Android build.
- Include the recorded transfer samples and an offline script to check the README figures.

## 1.0.2

- Use a compatibility renderer on NVIDIA Shield TV to address reported pixelation and distorted colours. Physical Shield confirmation is pending.
- Choose a destination for new transfers on Windows and Linux. Android can automatically copy completed batches to a selected folder or to Downloads on Android 10 and later. Original Android inbox files stay available (#4).
- Allow automatic acceptance of encrypted transfers from specific saved and verified devices. This is off by default and revoked when you remove or forget a device (#4).

## 1.0.1

- Add a portable Windows x64 ZIP with folder-local settings, history, received files and a passphrase-protected device key (#1).
- Offer smaller, compressed Android and TV APKs for ARM64, ARMv7 and x86-64 as well as a universal build (#2).
- Add a Linux x86-64 AppImage with versioned desktop metadata, embedded update information and a companion zsync file (#3).

- Reuse the soft desktop background when scrolling and clicking. Keep foreground text and controls at full resolution. Use outlined panels without blurred shadows on Linux.
- Make the TV inbox and transfer history load only the visible rows. Keep the remote on interactive controls and ignore repeated OK presses.
- Keep the receiver available when Back backgrounds Android. Use the Android device name for phones and TVs.
- Keep mobile inbox entries when clearing history. Only explicit declines delay subsequent requests.
- Prefer independent macOS file clones, Android document references and same-volume recovery links. Keep copy fallback for incompatible storage.
- Clean up abandoned private drafts on launch while retaining pending transfers. Refresh ad-hoc Mac signatures at packaging time.

- Use parallel Go workers for large direct transfers between compatible Linux and Android builds. Keep existing HTTPS uploads for older peers.
- Handle sender disconnects during streamed acknowledgements and check for writes still in progress before resuming.
- Add Android TV emulator tests and separate encrypted and clear-payload comparisons in [GitHub CI](https://github.com/AppsForMac/Bytween/blob/main/docs/benchmarks/parallel.md).
- Batch encrypted network I/O on Linux with system OpenSSL 3 and keep the Dart TLS fallback. Begin writing large ranges to storage earlier on Linux x86-64.
- Overlap writes for small files and allow parallel, resumable transfers for eligible batches from 24 MiB up to but excluding 64 MiB on updated peers.
- Compare six other open-source transfer workflows and the original release in the [transfer lab](https://github.com/AppsForMac/Bytween/blob/main/docs/benchmarks/README.md).

## 1.0.0 • 2026-12-14

First standalone open-source release. The version sequence starts here.

- Send files and directory trees between nearby devices with explicit approval, transfer progress, cancellation and recovery.
- Pair by verification code, address or QR. Save devices for later.
- Use the Android TV launcher, remote controls, TV inbox and local export.
- Choose from nine glass palettes in system, light or dark mode.
- Build for Android, iOS, macOS, Windows and Linux from one Flutter project.

See the [install guide](docs/INSTALL.md) for operating system limits and the GitHub release for binary checksums.
