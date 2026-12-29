# Android transfer comparison

Disposable GitHub-hosted Linux runners only. Never ship these control endpoints or the temporary test APK. Inputs are generated pseudorandom fixtures. Each sender gets a 1 MiB warm-up and five rounds with rotating case and sender order.

- Bytween uses the profile Flutter app with the production encrypted sender and the compiled Linux receiver. Only the lab selects the inputs and approves automatically.
- WireFerry uses the Rust engine and upstream headless receiver at the pinned commit. The custom Android shell driver calls send on a preselected list. The app front end is excluded. Scheduling and file access can differ between shell and app.
- ShareMe uses the verified Android APK and a logged-in active FTP client requesting one file at a time. Its payload is unencrypted. No app startup or FTP login time is counted. A passive fallback invalidates the comparison.

All payloads use the emulator host alias. Time from manifest construction or first FTP request through completion, then add file enumeration and fsync. Verify SHA-256 and counts separately. Use the median of synced_s for each workload. These are virtual results, not physical Wi-Fi measurements. See the separate Linux job for croc and the prior release.

The CI matrix splits compact, medium and large cases across three runners.
Each runs both the candidate and the release at d81d4b9 with their own native
libraries, storage state, Android application ID and receiver port. Both builds
use the same lab entrypoints. Each job installs both APKs and rotates four
tools on one emulator. The tools share the same synthetic files and output
volume. Compare only within each workload. The compact group covers the
8 MiB file plus the three 8 MiB batches. Medium covers 64 MiB and 32 × 2 MiB.
Large covers 256 MiB.

Every ShareMe sample requires a fresh active data connection and a positive
completion reply per file. The harness rejects passive transfer, incorrect byte
counts, mismatched SHA-256 or incomplete groups. Every Android record includes
the source commit and a digest of the fixture manifest. In each Bytween record,
scan_us, created_us and ready_us are cumulative times from start through
manifest construction, job creation and readiness to send after approval.
journal_us is a separate sum of calls to Journal.write and can overlap other
timings. data_done_us is optional because combined completion need not emit
an intermediate update.

The 8 MiB single file requires four acknowledged HTTPS ranges. Each
compact batch requires four acknowledged HTTPS bundles. These cases use
no native sockets. The 32-photo batch requires four successful native
sockets and four native bundle acknowledgements. The 64 and 256 MiB single
files require four and eight successful native sockets respectively.
The uploads field counts acknowledgements for short HTTPS ranges and
bundles. The connect_us pairs cover HTTPS connection setup only.
