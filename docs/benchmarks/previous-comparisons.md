# Historical comparison notes

These tables preserve the earlier comparison and the limits of the original measurements. They do not describe the current development build. Use the linked raw trials to check the reported versions and timing boundaries.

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

**Android TV.** Bytween delivered 32 small files in 0.866 seconds on a limited connection in the Android TV emulator. Physical TV and home Wi-Fi speeds will vary. The [full benchmark report](parallel.md) includes all competitors, where other tools finished first, disk-write times and steps to reproduce the tests.

[Raw Linux runs](linux-ranges.jsonl) · [1 GiB runs](linux-gib.jsonl) · [TV runs](https://github.com/AppsForMac/Bytween/actions/runs/49260007149) · [Original release tests](1.0.0.md)

## Implementation background

The design of Bytween’s native range transport drew on [concurrent writes at explicit offsets](https://github.com/schollz/croc/blob/v11.7.2/src/croc/croc.go#L3889-L3891). Bytween has an independent implementation and protocol. The comparison tools run separately in the test environment.
