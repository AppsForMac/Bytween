# Android to Linux PC transfer benchmark

Run on an ephemeral standard Ubuntu 24.04 GitHub-hosted runner only. This branch
is for measurement. Its native release CI is manual and its phone entrypoint
and extra test permission must never be shipped. No user accounts, personal
files, or public FTP listeners are required.

* ShareMe 3.48.06 is the unmodified Android app, downloaded at run time with
  a fixed file digest and verified Xiaomi signing certificate. Use its exported
  PC connection screen and a binary FTP client on Linux, as described in
  [Xiaomi's instructions](https://www.mi.com/global/support/article/KA-11615/).
* Bytween v1.0.2 uses the unchanged sender and receiver modules, the native
  transfer libraries, a Flutter profile Android build and a compiled Dart
  Linux receiver. The harness selects files and accepts offers automatically.
  Encrypted is the default to compare. Plain is an optional diagnostic.
* Both read the same seeded pseudorandom files in Android shared storage.
  The virtual phone and PC share one machine. CPU scheduling, storage cache,
  emulated networking and architecture matter. ShareMe packages ARM native
  libraries while Bytween uses x86-64 on this emulator. No physical Wi-Fi,
  user taps, discovery, pairing, installation or connection setup are measured.
* Keep each sender in front during its measurements. Warm up with 1 MiB,
  alternate mode order between rounds and rotate case order. Run five timed
  repetitions per case. The cases are one 8 MiB file, one 64 MiB file and
  16 separate 512 KiB files. For FTP, use a single logged-in session per round,
  one RETR per file sequentially. Check ftp_mode in the samples. Active mode
  sends data via the same emulator alias as Bytween. If the warm-up requires
  passive-adb, the data path differs and a speed ratio is not comparable. Bytween can batch or use parallel transfers.
* Time FTP from the first transfer operation through final reply and file close.
  Time Bytween from manifest creation through sender completion including offer,
  receiver writes and acknowledgement. Add a Linux file scan and fsync on all
  output files to both times (synced_s). No directory durability guarantee.
  SHA-256 and byte/count checks are outside the timer. Reject incomplete runs.
* Use median MiB_s = bytes / 1048576 / synced_s per case and mode, excluding
  warm-ups. Inspect raw samples for variation. Do not use workflow duration
  or extrapolate these virtual results to physical devices.
