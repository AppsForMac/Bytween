# Android transfer comparison

Disposable GitHub-hosted Linux runners only. Never ship these control endpoints or the temporary test APK. Inputs are generated pseudorandom fixtures. Each sender gets a 1 MiB warm-up and five rounds with rotating case and sender order.

- Bytween uses the profile Flutter app with the production encrypted sender and the compiled Linux receiver. Only the lab selects the inputs and approves automatically.
- WireFerry uses the Rust engine and upstream headless receiver at the pinned commit. The custom Android shell driver calls send on a preselected list. The app front end is excluded. Scheduling and file access can differ between shell and app.
- ShareMe uses the verified Android APK and a logged-in active FTP client requesting one file at a time. Its payload is unencrypted. No app startup or FTP login time is counted. A passive fallback invalidates the comparison.

All payloads use the emulator host alias. Time from manifest construction or first FTP request through completion, then add file enumeration and fsync. Verify SHA-256 and counts separately. Use the median of synced_s for each workload. These are virtual results, not physical Wi-Fi measurements. See the separate Linux job for croc and the prior release.

The second CI series splits the 256 MiB workload into its own job to keep both emulators within the time budget. Compare tools within a workload only. Each job starts a fresh emulator, runs all three engines, and checks the same number of trials per engine.

The compact Android trial runs only the affected workloads with a total
payload up to 8 MiB on two separate emulators. The sender keeps its HTTPS
channel for these jobs, respecting the advertised chunk and bundle limits.
The same manifest, approvals, disk flushes, hashes and warm-up still apply.
Each emulator gets its own results. Do not average across runners.
