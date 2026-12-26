<div align="center">
  <img src="assets/brand/mark.png" width="80" alt="">
  <h1>Bytween</h1>
  <p><strong>From your laptop to the living room TV.</strong><br>Send files and folders directly over Wi-Fi or Ethernet. No account or cloud upload.</p>
  <p>
    <a href="https://github.com/AppsForMac/Bytween/releases/latest"><strong>Try for free</strong></a> ·
    <a href="docs/INSTALL.md">Install</a> ·
    <a href="#compare-apps">Compare apps</a> ·
    <a href="#transfer-benchmarks">Speed tests</a> ·
    <a href="https://github.com/AppsForMac/Bytween/issues/new?title=Feature+request%3A+">Request a feature</a>
  </p>
</div>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screens/night.png">
  <img src="docs/screens/send.png" width="100%" alt="Bytween on desktop with a folder drop area and two nearby devices, Living room TV and Pixel">
</picture>

**Send an album in one go.** Choose a folder and Bytween keeps its subfolders together. The receiver gets an independent copy. Adding photos later won’t give anyone access to the originals.

**Pick up where you left off.** Pause a large video, queue another file or resume after a connection drops. Search your transfer history by file or device.

**Share clipboard text.** On phones and computers, choose **Add text**, type or paste up to 64 KiB, then choose **Add to transfer** and send. Android also accepts text from the system Share menu. On the receiving device, open **Transfers → Copy text**, review it and choose **Copy to clipboard**. Bytween sends an encrypted transfer and saves the text as a regular UTF-8 `.txt` file, so older versions can open it too. The file stays in the receiving folder. Clipboard sharing is manual.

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
4. Select the other device. Compare the codes on both screens or scan the receiver’s QR code. Stop if the codes differ.
5. Choose **Send files**. Review the request on the other device and choose **Accept**. Follow progress under **Transfers**.

## Compare apps

Bytween’s main advantage for a mixed household is a dedicated Android TV layout alongside Windows, Mac, Linux and Android. You can send a folder from a Linux laptop and accept it with the TV remote.

| Feature | Bytween Free | LocalSend | AirDrop | Quick Share |
| :--- | :---: | :---: | :---: | :---: |
| Windows | ✓ | ✓ | — | ✓ |
| Mac | ✓ | ✓ | ✓ | — |
| Linux | ✓ | ✓ | — | — |
| Android phones | ✓ | ✓ | — | ✓ |
| Available on iPhone and iPad without building from source | — | ✓ | ✓ | — |
| Native ChromeOS support | — | — | — | ✓ |
| Dedicated Android TV remote layout | ✓ | — | — | — |
| Encrypted device transfers | ✓ | ✓ | ✓ | ✓ |
| Open-source transfer app | ✓ | ✓ | — | — |

✓ means the project lists support. A dash means no dedicated support listed for that feature. Bytween offers an iOS simulator build and source for developers. Quick Share was formerly called Nearby Share. [Some Android devices can exchange files with AirDrop](https://support.google.com/android/answer/9286773?hl=en).

**Finding a device.** Bytween offers nearby discovery, a QR code or a local address. [LocalSend](https://localsend.org/) discovers devices on the same network. [AirDrop](https://support.apple.com/en-us/119857) uses the Apple share menu with Wi-Fi and Bluetooth enabled. [Quick Share](https://www.android.com/quick-share/) works from Android’s share menu and supports selected Windows PCs.

**Edition guide.** This repository contains the free, open-source transfer app. Persistent shared folders, remote browsing, guest links and streaming from a shared library to a TV belong to the separate Enterprise preview.

## Transfer benchmarks

**Bytween took 95% less time to deliver 128 small files and 55% less time for 1 GiB than LocalSend’s command-line tool.** Bytween finished sooner in all seven matched Linux tests.

The first seven rows compare encrypted copies on the same Linux computer. CLI means the command-line version. Each time is the median of five runs after a warm-up, including setup and automated acceptance. The Bytween development build used parallel transfers. The public 1.0.0 downloads predate this work.

<table>
<thead>
<tr><th align="left">Linux test</th><th>Bytween</th><th>LocalSend CLI</th><th>Time saved</th><th>MiB/s<br>Bytween vs LocalSend</th></tr>
</thead>
<tbody>
<tr><th align="left">128 × 64 KiB</th><td align="right"><b>0.136 s</b></td><td align="right">2.704 s</td><td align="right">95%</td><td align="right">58.8 vs 3.0</td></tr>
<tr><th align="left">4 × 64 MiB</th><td align="right"><b>1.171 s</b></td><td align="right">3.827 s</td><td align="right">69%</td><td align="right">218.5 vs 66.9</td></tr>
<tr><th align="left">128 MiB</th><td align="right"><b>0.639 s</b></td><td align="right">3.283 s</td><td align="right">81%</td><td align="right">200.4 vs 39.0</td></tr>
<tr><th align="left">512 MiB</th><td align="right"><b>2.612 s</b></td><td align="right">5.428 s</td><td align="right">52%</td><td align="right">196.0 vs 94.3</td></tr>
<tr><th align="left">1 GiB</th><td align="right"><b>4.290 s</b></td><td align="right">9.489 s</td><td align="right">55%</td><td align="right">238.7 vs 107.9</td></tr>
<tr><th align="left">32 × 64 KiB (limited)</th><td align="right"><b>0.498 s</b></td><td align="right">3.608 s</td><td align="right">86%</td><td align="right">4.0 vs 0.6</td></tr>
<tr><th align="left">32 MiB (limited)</th><td align="right"><b>3.668 s</b></td><td align="right">5.733 s</td><td align="right">36%</td><td align="right">8.7 vs 5.6</td></tr>
</tbody>
<tbody>
<tr><th colspan="5" align="left">Published device tests · Different files and hardware. These times cannot rank the apps against Bytween.</th></tr>
<tr><th align="left">App</th><th>File</th><th>Devices</th><th>Time and rate</th><th>Source</th></tr>
<tr><th align="left">AirDrop</th><td>1 GB video</td><td>MacBook Air M2 → iPhone 13 · 1 ft</td><td align="right">27 s<br>≈ 37.0 MB/s</td><td><a href="https://setapp.com/how-to/use-airdrop-on-mac">Setapp, 2026</a></td></tr>
<tr><th align="left">AirDrop</th><td>1 GB video</td><td>Same devices · 13 ft</td><td align="right">1 min 37 s<br>≈ 10.3 MB/s</td><td><a href="https://setapp.com/how-to/use-airdrop-on-mac">Setapp, 2026</a></td></tr>
<tr><th align="left">AirDrop</th><td>5 GB folder</td><td>MacBook Air M2 → iPhone 13 · 1 ft</td><td align="right">1 min 59 s<br>≈ 42.0 MB/s</td><td><a href="https://setapp.com/how-to/use-airdrop-on-mac">Setapp, 2026</a></td></tr>
<tr><th align="left">Quick Share</th><td>435 MB file</td><td>Windows 11 and Android</td><td align="right">12 s<br>≈ 36.3 MB/s</td><td><a href="https://beebom.com/how-phone-link-file-transfer-windows-android/">Beebom, 2024</a></td></tr>
<tr><th align="left">Quick Share</th><td>3.01 GB video</td><td>Galaxy S10+ → Windows 11 · two-run average</td><td align="right">4 min 13 s<br>≈ 11.9 MB/s</td><td><a href="https://www.makeuseof.com/fastest-way-to-move-files-off-your-phone/">MakeUseOf, 2026</a></td></tr>
<tr><th align="left">LocalSend</th><td>3.01 GB video</td><td>Galaxy S10+ → Windows 11 · two-run average</td><td align="right">3 min 44 s<br>≈ 13.4 MB/s</td><td><a href="https://www.makeuseof.com/fastest-way-to-move-files-off-your-phone/">MakeUseOf, 2026</a></td></tr>
<tr><th align="left">Nearby Share</th><td>205 MB video</td><td>Android phones disconnected from Wi-Fi · legacy version</td><td align="right">9 s<br>≈ 22.8 MB/s</td><td><a href="https://beebom.com/infuriating-flaw-in-nearby-share/">Beebom, 2020</a></td></tr>
</tbody>
</table>

**Reading the results.** Time saved is the reduction in delivery time relative to LocalSend CLI. Limited tests used 100 Mbit/s, a 20 ms round trip and 0.1% packet loss in each direction. The 1 GiB test used a separate machine for both tools. All timed Linux copies passed file checks. The LocalSend command-line tool flattened nested folders in these tests. Its desktop and mobile interfaces were outside the Linux comparison.

**Phone results.** MakeUseOf averaged two runs per app and rounded to the nearest second. The 2020 Nearby Share result describes the older software. Approximate rates use the published file sizes and times, with 1 GB = 1,000 MB. The Linux tests use MiB, about 1.05 MB each.

**Android TV.** Bytween delivered 32 small files in 0.866 seconds on a limited connection in the Android TV emulator. Physical TV and home Wi-Fi speeds will vary. The [full benchmark report](docs/benchmarks/parallel.md) includes all competitors, where other tools finished first, disk-write times and steps to reproduce the tests.

[Raw Linux runs](docs/benchmarks/linux-ranges.jsonl) · [1 GiB runs](docs/benchmarks/linux-gib.jsonl) · [TV runs](https://github.com/AppsForMac/Bytween/actions/runs/49260007149) · [Original release tests](docs/benchmarks/1.0.0.md)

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
- In **Settings → Receiving files**, choose a save folder on Windows or Linux. Android can automatically copy finished batches to a folder you grant access to, or to Downloads on Android 10 and later. Android keeps its inbox copy too. Select **Inbox only** to stop extra copies. Some TVs have no folder picker.
- Personalize **Settings → Color theme** with Ink & Ember (default), Glacier Blue, Cherry Cola, Lavender, Tropical Aqua, Desert Sand, Peach Sorbet, Olive Luxe, Electric Cyan or Pistachio. Appearance follows the system or stays light or dark.
- Keep both apps open. Each batch supports up to 10,000 entries, including directories, within an 8 MiB control message. Device storage and filesystem limits apply.
- TV file pickers vary by manufacturer. You can receive without a picker and send a previously received batch from the inbox.

## Shared Wi-Fi

Receive starts enabled. Nearby devices may see your device name and discovery details. Use a trusted network, check both screens before accepting and switch Receive off when finished. When the network blocks devices from reaching each other, pairing by address or QR cannot restore connectivity. Use a private hotspot you control. See [what we tested](docs/benchmarks/README.md#reliability-and-privacy).

## Project

[Build from source](docs/BUILD.md) · [Native builds](https://github.com/AppsForMac/Bytween/actions/workflows/native.yml) · [Contribute](CONTRIBUTING.md) · [Report a bug](https://github.com/AppsForMac/Bytween/issues/new)

[How transfers work](docs/PROTOCOL.md) · [Security](SECURITY.md) · [Release history](CHANGELOG.md) · [Third-party notices](third_party/README.md)

Bytween is available under the [MIT license](LICENSE). Geist is distributed under the [SIL Open Font License](assets/fonts/Geist-OFL.txt). Vendored plugins retain their original licenses.
