[Historical comparison tables and sources](previous-comparisons.md)

> This report covers the earlier implementation. See the [parallel transfers and TV results](parallel.md) for the current development build.

# Transfer lab · 14 December 2026

**Bytween finished first on both folder tests. croc finished first on all three single-file tests.**

The comparison includes Bytween and six other open-source transfer workflows. The original release is a separate control.

[Full comparison](https://github.com/AppsForMac/Bytween/actions/runs/49241012199) · [Tested code](https://github.com/AppsForMac/Bytween/tree/f1c008360bdff5d2e4911182388af51c272d977d) · [Raw samples](comparison.jsonl) · [Storage test](storage.md) · [Original 1.0.0 report](1.0.0.md)

## End-to-end time

**Seconds, lower is faster.** Medians of five deliveries after a warm-up. The last two columns simulate 100 Mbit/s, 20 ms round trip and 0.1% loss per direction. Each folder file is 64 KiB. All 200 measured copies and 40 warm-ups matched their independent file hashes. LocalSend CLI flattened all 12 folder trials. The other workflows kept the subdirectories.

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

Bytween's ranks from left to right were **5, 6, 1, 5, 1** out of seven. These are measured medians on this runner. Overlapping ranges, random loss and differences in setup and confirmation make close results difficult to interpret.

## After approval

**MiB/s, higher is faster.** Payload divided by median time from the acceptance key to exit. This removes discovery and initial connection time, while retaining final checks and shutdown. Only Bytween and LocalSend CLI have comparable approval prompts.

| Payload | Bytween 1.0 | Bytween now | LocalSend CLI | Speedup vs 1.0 |
|---|---:|---:|---:|---:|
| 128 MiB | 92.6 | 188.7 | 205.9 | 2.04× |
| 512 MiB | 92.2 | 178.9 | 196.4 | 1.94× |
| 128 × 64 KiB | 100.9 | 125.2 | 135.3 | 1.24× |
| 32 MiB | 7.5 | 8.6 | 10.2 | 1.14× |
| 32 × 64 KiB | 5.9 | 6.2 | 2.1 | 1.04× |

The new code trailed LocalSend CLI by 8.4% on the 128 MiB file and 8.9% on the 512 MiB file after approval. LocalSend CLI spent about 2.62 seconds before approval on the uncapped link. Its [Rust receiver](https://github.com/localsend/localsend/blob/v1.19.1/packages/core/src/http/server/common/save.rs) queues chunks for a buffered writer, flushes the writer at the end and checks the byte count. Bytween also syncs file data and records durable range checkpoints before acknowledging them. Those operations make interrupted transfers recoverable. The timing comparison alone cannot assign each operation a share of the difference.

### Which change helped?

The original [Dart TLS adapter](https://github.com/dart-lang/sdk/blob/main/sdk/lib/_internal/vm/bin/secure_socket_patch.dart) uses 8 KiB plaintext and 10 KiB encrypted buffers. Bytween now batches up to 256 KiB per call into the [Linux OpenSSL adapter](../../lib/core/tls_transport.dart). The receiver and sender still use HTTPS, certificate pinning and the same wire protocol. The new folder writer overlaps bounded file writes. Updated peers can also transfer 8 MiB ranges in parallel for eligible medium batches. See [protocol details](../PROTOCOL.md#encrypted-transport-and-compatibility).

The [storage experiment](storage.md) compared a 512 MiB copy before and after asking Linux to write pages earlier. End-to-end time improved from 2.218 to 2.159 seconds on that runner. croc exited in 0.931 seconds, but asking the OS to flush its output brought the combined median to 1.907 seconds. On a memory filesystem, croc remained faster. This points to work beyond disk writes. The remaining overhead could include data copies, socket handling, CPU scheduling and checkpoint coordination. These tests do not isolate those costs individually.

### Updating only one endpoint

128 MiB after approval, in MiB/s. Each row is a separate CI run. Compare within rows because hosts and storage differ. Mixed pairs ran three times after one warm-up and passed the same hash and path checks. Matched pairs ran five times after one warm-up. There is no guaranteed advantage for a one-sided upgrade.

| Experiment and host | 1.0 → 1.0 | 1.0 → new | New → 1.0 | New → new | LocalSend CLI |
|---|---:|---:|---:|---:|---:|
| [TLS adapter only](tls-only-mixed.json) · 7763 | 75.3 | 103.7 | 67.5 | 204.0 | 323.9 |
| [Before early writeback](pre-writeback-mixed.json) · 9V45 | 91.2 | 94.7 | 78.1 | 125.0 | 199.9 |
| [Final](comparison-mixed.json) · 9V45 | 92.6 | 126.9 | 83.6 | 188.7 | 205.9 |

Mixed files contain pairs of overall seconds and post-approval seconds, starting with trial zero. `old-tx` means the original sender. `old-rx` means the original receiver. Comparing 204.0 MiB/s from the first experiment with the earlier LocalSend result of 178.4 MiB/s from a different host would reverse the conclusion on that experiment.

## Reliability and privacy

The [full Linux suite](https://github.com/AppsForMac/Bytween/actions/runs/49241012257) passed 142 tests. The focused suite passed 53 tests on Linux and 51 on each of macOS and Windows, where two Linux-only tests were skipped. These counts overlap.

- **P0** covers silent corruption, data loss and unauthorized delivery. No such failure appeared. The lab rejected a changed identity and a declined send. Tests included rejection of an incorrect certificate before the HTTP offer and refusal of an unencrypted connection.
- **P1** covers broken transfers, discovery or recovery. No such failure appeared. Tests covered a missing first range followed by a restart, simultaneous same-name deliveries, pausing a bundle and resuming at a file boundary.
- **Network checks** received and parsed a broadcast. Dropping all traffic prevented delivery and the direct probe failed in 5.025 seconds. Restoring the link allowed a verified copy. The harness killed a sender during a 48 MiB transfer after a checkpoint record appeared. No partial batch was published. A restart recovered the job and the output passed SHA-256.
- **Coverage limits** include actual radio interference, public hotspots, captive portals, device sleep, battery use, low storage, power loss and independent security review. A successful CI run does not rule out other defects.

## Full timing data

Standard Ubuntu 24.04 x86-64 virtual machine, AMD EPYC 9V45. LocalSend CLI 1.19.1, croc 11.7.2, OpenSSH 9.6p1, rclone 1.60.1-DEV from the Ubuntu package, GNU tar 1.35, rsync 3.2.8 and OpenSSL 3.0.13. Overall rate uses full elapsed time. Parentheses give the observed minimum and maximum in seconds.

| Link | Payload | Tool | Overall s (range) | MiB/s | Before approval s | After approval s |
|---|---|---|---:|---:|---:|---:|
| uncapped | 128 MiB | Bytween | 0.709 (0.687–1.029) | 180.65 | 0.031 | 0.678 |
| uncapped | 128 MiB | Bytween-1.0 | 1.410 (1.361–1.458) | 90.77 | 0.027 | 1.383 |
| uncapped | 128 MiB | LocalSend | 3.237 (3.209–3.253) | 39.54 | 2.616 | 0.622 |
| uncapped | 128 MiB | SCP | 0.547 (0.484–0.695) | 233.84 | n/a | n/a |
| uncapped | 128 MiB | rsync | 0.637 (0.604–0.649) | 201.03 | n/a | n/a |
| uncapped | 128 MiB | tar-SSH | 0.577 (0.572–0.601) | 221.98 | n/a | n/a |
| uncapped | 128 MiB | rclone | 0.710 (0.708–0.754) | 180.24 | n/a | n/a |
| uncapped | 128 MiB | croc | 0.226 (0.223–0.230) | 565.87 | n/a | n/a |
| uncapped | 512 MiB | Bytween | 2.892 (2.812–3.137) | 177.01 | 0.031 | 2.863 |
| uncapped | 512 MiB | Bytween-1.0 | 5.583 (5.371–5.666) | 91.71 | 0.028 | 5.556 |
| uncapped | 512 MiB | LocalSend | 5.222 (5.166–5.248) | 98.05 | 2.615 | 2.607 |
| uncapped | 512 MiB | SCP | 1.315 (1.188–1.455) | 389.37 | n/a | n/a |
| uncapped | 512 MiB | rsync | 1.391 (1.370–1.423) | 367.99 | n/a | n/a |
| uncapped | 512 MiB | tar-SSH | 1.387 (1.327–1.388) | 369.08 | n/a | n/a |
| uncapped | 512 MiB | rclone | 2.067 (2.046–2.073) | 247.70 | n/a | n/a |
| uncapped | 512 MiB | croc | 0.550 (0.549–0.563) | 931.19 | n/a | n/a |
| uncapped | 128 × 64 KiB | Bytween | 0.102 (0.092–0.118) | 78.12 | 0.040 | 0.064 |
| uncapped | 128 × 64 KiB | Bytween-1.0 | 0.115 (0.111–0.123) | 69.52 | 0.036 | 0.079 |
| uncapped | 128 × 64 KiB | LocalSend | 2.676 (2.675–2.678) | 2.99 | 2.617 | 0.059 |
| uncapped | 128 × 64 KiB | SCP | 0.290 (0.286–0.290) | 27.63 | n/a | n/a |
| uncapped | 128 × 64 KiB | rsync | 0.366 (0.359–0.375) | 21.88 | n/a | n/a |
| uncapped | 128 × 64 KiB | tar-SSH | 0.325 (0.316–0.334) | 24.64 | n/a | n/a |
| uncapped | 128 × 64 KiB | rclone | 0.583 (0.572–0.603) | 13.73 | n/a | n/a |
| uncapped | 128 × 64 KiB | croc | 0.192 (0.183–0.215) | 41.68 | n/a | n/a |
| constrained | 32 MiB | Bytween | 3.850 (3.576–4.373) | 8.31 | 0.141 | 3.710 |
| constrained | 32 MiB | Bytween-1.0 | 4.380 (3.246–8.411) | 7.31 | 0.138 | 4.240 |
| constrained | 32 MiB | LocalSend | 5.797 (5.666–11.013) | 5.52 | 2.666 | 3.133 |
| constrained | 32 MiB | SCP | 3.668 (3.488–6.349) | 8.72 | n/a | n/a |
| constrained | 32 MiB | rsync | 3.469 (3.468–11.353) | 9.22 | n/a | n/a |
| constrained | 32 MiB | tar-SSH | 3.506 (3.328–5.362) | 9.13 | n/a | n/a |
| constrained | 32 MiB | rclone | 3.988 (3.760–7.145) | 8.02 | n/a | n/a |
| constrained | 32 MiB | croc | 3.285 (3.224–3.544) | 9.74 | n/a | n/a |
| constrained | 32 × 64 KiB | Bytween | 0.466 (0.446–0.497) | 4.29 | 0.143 | 0.324 |
| constrained | 32 × 64 KiB | Bytween-1.0 | 0.477 (0.475–0.529) | 4.19 | 0.140 | 0.336 |
| constrained | 32 × 64 KiB | LocalSend | 3.598 (3.530–3.766) | 0.56 | 2.667 | 0.931 |
| constrained | 32 × 64 KiB | SCP | 3.783 (3.534–3.999) | 0.53 | n/a | n/a |
| constrained | 32 × 64 KiB | rsync | 0.840 (0.836–1.096) | 2.38 | n/a | n/a |
| constrained | 32 × 64 KiB | tar-SSH | 0.696 (0.691–0.776) | 2.87 | n/a | n/a |
| constrained | 32 × 64 KiB | rclone | 3.033 (2.702–3.272) | 0.66 | n/a | n/a |
| constrained | 32 × 64 KiB | croc | 0.582 (0.578–0.594) | 3.43 | n/a | n/a |

<details>
<summary>Before early writeback on an AMD EPYC 9V45</summary>

[CI run](https://github.com/AppsForMac/Bytween/actions/runs/49238914290) · [Revision](https://github.com/AppsForMac/Bytween/tree/65d13ea40c430fa4edb064380d23bfaafcd2cba8) · [Samples](pre-writeback.jsonl)

| Link | Payload | Tool | Overall s (range) | MiB/s | Before approval s | After approval s |
|---|---|---|---:|---:|---:|---:|
| uncapped | 128 MiB | Bytween | 1.054 (0.981–1.467) | 121.42 | 0.031 | 1.024 |
| uncapped | 128 MiB | Bytween-1.0 | 1.432 (1.340–1.502) | 89.41 | 0.027 | 1.404 |
| uncapped | 128 MiB | LocalSend | 3.254 (3.210–3.276) | 39.33 | 2.615 | 0.640 |
| uncapped | 128 MiB | SCP | 0.452 (0.448–0.616) | 283.22 | n/a | n/a |
| uncapped | 128 MiB | rsync | 0.599 (0.583–0.619) | 213.86 | n/a | n/a |
| uncapped | 128 MiB | tar-SSH | 0.552 (0.532–0.599) | 231.89 | n/a | n/a |
| uncapped | 128 MiB | rclone | 0.694 (0.684–0.728) | 184.35 | n/a | n/a |
| uncapped | 128 MiB | croc | 0.226 (0.223–0.230) | 565.95 | n/a | n/a |
| uncapped | 512 MiB | Bytween | 3.979 (3.872–4.116) | 128.68 | 0.031 | 3.947 |
| uncapped | 512 MiB | Bytween-1.0 | 5.651 (5.417–5.952) | 90.60 | 0.027 | 5.625 |
| uncapped | 512 MiB | LocalSend | 5.296 (5.153–5.320) | 96.68 | 2.615 | 2.681 |
| uncapped | 512 MiB | SCP | 1.207 (1.179–1.384) | 424.33 | n/a | n/a |
| uncapped | 512 MiB | rsync | 1.364 (1.322–1.448) | 375.26 | n/a | n/a |
| uncapped | 512 MiB | tar-SSH | 1.353 (1.325–1.444) | 378.49 | n/a | n/a |
| uncapped | 512 MiB | rclone | 2.093 (2.042–2.197) | 244.60 | n/a | n/a |
| uncapped | 512 MiB | croc | 0.558 (0.538–0.572) | 917.01 | n/a | n/a |
| uncapped | 128 × 64 KiB | Bytween | 0.115 (0.090–0.173) | 69.30 | 0.040 | 0.075 |
| uncapped | 128 × 64 KiB | Bytween-1.0 | 0.129 (0.120–0.207) | 62.12 | 0.037 | 0.094 |
| uncapped | 128 × 64 KiB | LocalSend | 2.678 (2.675–2.722) | 2.99 | 2.616 | 0.062 |
| uncapped | 128 × 64 KiB | SCP | 0.290 (0.286–0.293) | 27.61 | n/a | n/a |
| uncapped | 128 × 64 KiB | rsync | 0.373 (0.362–0.377) | 21.45 | n/a | n/a |
| uncapped | 128 × 64 KiB | tar-SSH | 0.330 (0.327–0.334) | 24.24 | n/a | n/a |
| uncapped | 128 × 64 KiB | rclone | 0.582 (0.569–0.600) | 13.74 | n/a | n/a |
| uncapped | 128 × 64 KiB | croc | 0.196 (0.189–0.217) | 40.73 | n/a | n/a |
| constrained | 32 MiB | Bytween | 3.541 (3.224–4.187) | 9.04 | 0.139 | 3.401 |
| constrained | 32 MiB | Bytween-1.0 | 4.190 (3.286–9.811) | 7.64 | 0.137 | 4.054 |
| constrained | 32 MiB | LocalSend | 6.154 (5.682–6.933) | 5.20 | 2.665 | 3.490 |
| constrained | 32 MiB | SCP | 3.731 (3.486–7.879) | 8.58 | n/a | n/a |
| constrained | 32 MiB | rsync | 3.704 (3.488–7.489) | 8.64 | n/a | n/a |
| constrained | 32 MiB | tar-SSH | 3.375 (3.321–3.493) | 9.48 | n/a | n/a |
| constrained | 32 MiB | rclone | 3.772 (3.750–6.545) | 8.48 | n/a | n/a |
| constrained | 32 MiB | croc | 3.234 (3.181–3.585) | 9.89 | n/a | n/a |
| constrained | 32 × 64 KiB | Bytween | 0.459 (0.449–0.544) | 4.35 | 0.142 | 0.317 |
| constrained | 32 × 64 KiB | Bytween-1.0 | 0.474 (0.469–0.716) | 4.22 | 0.139 | 0.334 |
| constrained | 32 × 64 KiB | LocalSend | 3.597 (3.530–3.966) | 0.56 | 2.665 | 0.932 |
| constrained | 32 × 64 KiB | SCP | 3.596 (3.524–3.755) | 0.56 | n/a | n/a |
| constrained | 32 × 64 KiB | rsync | 0.838 (0.829–0.864) | 2.39 | n/a | n/a |
| constrained | 32 × 64 KiB | tar-SSH | 0.714 (0.687–0.726) | 2.80 | n/a | n/a |
| constrained | 32 × 64 KiB | rclone | 3.334 (2.852–3.533) | 0.60 | n/a | n/a |
| constrained | 32 × 64 KiB | croc | 0.611 (0.594–0.660) | 3.28 | n/a | n/a |

</details>

<details>
<summary>First experiment with the TLS change alone on an AMD EPYC 7763</summary>

[CI run](https://github.com/AppsForMac/Bytween/actions/runs/49238408711) · [Revision](https://github.com/AppsForMac/Bytween/tree/700e85015f69ebeec06f71dcd724cefedc2589ad) · [Samples](tls-only.jsonl)

This separate run used the same tool versions and payloads. The starting tool rotated by one per round here and by three in subsequent comparisons. The two hosts gave different absolute results. All 200 measured copies and 40 warm-ups passed the independent checks on this host as well.

| Link | Payload | Tool | Overall s (range) | MiB/s | Before approval s | After approval s |
|---|---|---|---:|---:|---:|---:|
| uncapped | 128 MiB | Bytween | 0.667 (0.657–0.771) | 191.82 | 0.040 | 0.628 |
| uncapped | 128 MiB | Bytween-1.0 | 1.736 (1.725–1.871) | 73.72 | 0.037 | 1.700 |
| uncapped | 128 MiB | LocalSend | 3.012 (2.915–3.045) | 42.49 | 2.618 | 0.395 |
| uncapped | 128 MiB | SCP | 0.740 (0.732–0.757) | 173.05 | n/a | n/a |
| uncapped | 128 MiB | rsync | 0.890 (0.865–0.923) | 143.83 | n/a | n/a |
| uncapped | 128 MiB | tar-SSH | 0.914 (0.846–0.924) | 140.11 | n/a | n/a |
| uncapped | 128 MiB | rclone | 0.997 (0.981–1.256) | 128.35 | n/a | n/a |
| uncapped | 128 MiB | croc | 0.335 (0.330–0.337) | 382.30 | n/a | n/a |
| uncapped | 512 MiB | Bytween | 2.322 (2.279–2.417) | 220.46 | 0.040 | 2.283 |
| uncapped | 512 MiB | Bytween-1.0 | 6.421 (6.007–6.553) | 79.74 | 0.036 | 6.384 |
| uncapped | 512 MiB | LocalSend | 4.384 (4.270–4.714) | 116.78 | 2.619 | 1.766 |
| uncapped | 512 MiB | SCP | 2.185 (2.104–2.501) | 234.30 | n/a | n/a |
| uncapped | 512 MiB | rsync | 2.338 (2.247–2.736) | 219.01 | n/a | n/a |
| uncapped | 512 MiB | tar-SSH | 2.428 (2.406–2.513) | 210.89 | n/a | n/a |
| uncapped | 512 MiB | rclone | 3.065 (2.995–3.083) | 167.05 | n/a | n/a |
| uncapped | 512 MiB | croc | 0.914 (0.913–0.923) | 559.88 | n/a | n/a |
| uncapped | 128 × 64 KiB | Bytween | 0.144 (0.142–0.147) | 55.59 | 0.055 | 0.089 |
| uncapped | 128 × 64 KiB | Bytween-1.0 | 0.196 (0.193–0.223) | 40.77 | 0.054 | 0.143 |
| uncapped | 128 × 64 KiB | LocalSend | 2.717 (2.717–2.720) | 2.94 | 2.620 | 0.098 |
| uncapped | 128 × 64 KiB | SCP | 0.379 (0.377–0.390) | 21.09 | n/a | n/a |
| uncapped | 128 × 64 KiB | rsync | 0.455 (0.355–0.460) | 17.57 | n/a | n/a |
| uncapped | 128 × 64 KiB | tar-SSH | 0.405 (0.396–0.408) | 19.75 | n/a | n/a |
| uncapped | 128 × 64 KiB | rclone | 0.753 (0.686–0.761) | 10.62 | n/a | n/a |
| uncapped | 128 × 64 KiB | croc | 0.212 (0.212–0.213) | 37.69 | n/a | n/a |
| constrained | 32 MiB | Bytween | 3.180 (3.179–3.270) | 10.06 | 0.151 | 3.029 |
| constrained | 32 MiB | Bytween-1.0 | 3.545 (3.180–8.011) | 9.03 | 0.149 | 3.396 |
| constrained | 32 MiB | LocalSend | 5.601 (5.584–6.019) | 5.71 | 2.668 | 2.932 |
| constrained | 32 MiB | SCP | 3.724 (3.534–8.176) | 8.59 | n/a | n/a |
| constrained | 32 MiB | rsync | 3.749 (3.511–5.561) | 8.54 | n/a | n/a |
| constrained | 32 MiB | tar-SSH | 4.778 (3.371–5.391) | 6.70 | n/a | n/a |
| constrained | 32 MiB | rclone | 3.919 (3.803–10.834) | 8.17 | n/a | n/a |
| constrained | 32 MiB | croc | 3.260 (3.200–3.425) | 9.81 | n/a | n/a |
| constrained | 32 × 64 KiB | Bytween | 0.501 (0.459–0.503) | 3.99 | 0.155 | 0.346 |
| constrained | 32 × 64 KiB | Bytween-1.0 | 0.500 (0.490–0.517) | 4.00 | 0.152 | 0.348 |
| constrained | 32 × 64 KiB | LocalSend | 3.541 (3.539–3.763) | 0.56 | 2.670 | 0.870 |
| constrained | 32 × 64 KiB | SCP | 3.597 (3.594–3.862) | 0.56 | n/a | n/a |
| constrained | 32 × 64 KiB | rsync | 0.883 (0.877–1.136) | 2.26 | n/a | n/a |
| constrained | 32 × 64 KiB | tar-SSH | 0.739 (0.736–0.853) | 2.71 | n/a | n/a |
| constrained | 32 × 64 KiB | rclone | 3.063 (2.800–3.455) | 0.65 | n/a | n/a |
| constrained | 32 × 64 KiB | croc | 0.618 (0.593–0.620) | 3.24 | n/a | n/a |

</details>

## How we compared the tools

Two separate Linux network namespaces use a private virtual Ethernet link without a default route. They share a CPU, filesystem and page cache on one GitHub-hosted Ubuntu 24.04 x86-64 runner. Sender and receiver are separate processes. There is no external internet relay or physical radio in this test.

- **Uncapped** measures host and software limits. It includes a 128 MiB file, a sustained 512 MiB copy and 128 files of 64 KiB each.
- **Limited** uses Linux netem with 100 Mbit/s, 10 ms delay and 0.1% random loss in each direction. It includes a 32 MiB file and 32 files of 64 KiB each. The nominal payload ceiling before protocol overhead is 11.92 MiB/s. Loss is random and five runs cannot characterize tail latency.
- **Overall** starts just before launching the sender and ends at successful sender exit. It includes namespace startup, connection, approval where applicable, transfer, acknowledgements and shutdown. Receivers and server processes are already running except for croc, whose two clients launch together against a running private relay. For croc both clients must finish. Address and key setup is outside the clock. Each product has different discovery and delivery semantics.
- **After approval** starts when the test harness sends the acceptance key. It still includes acknowledgements, finalization and sender shutdown. Only Bytween and LocalSend CLI have a comparable acceptance prompt. Phase medians need not sum to the total median.
- **Verification** uses deterministic pseudo-random files, fresh destinations, unique basenames and an independent SHA-256 digest of every file. Generation and verification are outside the timer. A folder has four subdirectories. Only LocalSend CLI may deliver a flat directory, which is explicitly recorded. All other tools must preserve every relative path. No transfer is discarded from a successful run.
- **Sampling** rotates the starting tool each round. Each workload has one warm-up per tool followed by five timed trials. The original release is rebuilt from source in the same job. Rankings compare the new code with six other workflows and exclude the historical control. Results are observations from one host, with no statistical tie-breaker.

### What ran

| Workflow | Configuration |
|---|---|
| Bytween | Compiled Dart [adapter](../../tool/lab/peer.dart) using the app's real sender, receiver, manifest and journal. Known address, certificate pin, automated consent, encrypted payloads and recovery enabled. |
| Bytween 1.0 | The same adapter compiled against [v1.0.0](https://github.com/AppsForMac/Bytween/tree/b7fae77d07f6abfc15bb03fa7e05f5a99407f210), on a separate port with separate receiving storage. |
| [LocalSend CLI](https://github.com/localsend/localsend/releases/tag/v1.19.1) | Official binary, direct IP, automated approval. Its [headless sender](https://github.com/localsend/localsend/blob/v1.19.1/cli/src/app/headless.rs) runs discovery first. Its [CLI save path](https://github.com/localsend/localsend/blob/v1.19.1/cli/src/util.rs#L89-L116) differs from the source tree. |
| [croc](https://github.com/schollz/croc/releases/tag/v11.7.2) | Two CLI clients with a fresh code per trial and the private relay on the receiving endpoint. No compression, automatic confirmation, no public relay. Includes relay work and client startup. |
| [rclone](https://rclone.org/sftp/) | Copy to SFTP with a pinned SSH host key and a dedicated client key. Default SFTP checks and concurrency. |
| [SCP](https://man.openbsd.org/scp) | Recursive OpenSSH copy using SFTP. |
| [rsync](https://rsync.samba.org/) | Recursive copy over SSH to an empty directory. No existing blocks to reuse. |
| [GNU tar](https://www.gnu.org/software/tar/) over SSH | Uncompressed archive piped to extraction at the receiver. Includes both processes and SSH setup. This is a scripted reference with no per-file consent or restart journal. |

The SSH tools use the same preconfigured key, pinned host and disabled compression. They serve as performance references for scripted copies. None of the tests includes human response time or graphical rendering. A short completion time does not establish equivalent durability or privacy.

## Reproduce the run

Use a fresh GitHub-hosted Linux VM. The [workflow](../../.github/workflows/transfer-lab.yml) checks the LocalSend and croc archives against their pinned digests. The [setup script](../../tool/lab/run.sh) creates the isolated network and short-lived keys. The [driver](../../tool/lab/compare.py) runs the preflight, compatibility tests, measured transfers and isolation checks. Do not run it on a shared LAN.

1. Run **Transfer lab** from Actions on a public fork with the original release commit in its history.
2. Check that the compare job and all three platform jobs passed. The compare job summary contains the medians. Download the job log before GitHub expires it.
3. Replace JOB_ID with the numeric compare job identifier. Use Python 3.11 or newer.

```sh
gh run view --job JOB_ID --log > compare.log
python3 tool/lab/report.py --jsonl < compare.log > samples.jsonl
python3 tool/lab/report.py < samples.jsonl
```

The report rejects missing cells, duplicate trials, inconsistent phase timing and unverified deliveries. Keep separate CI runs separate.

## On a shared network

Use a trusted private network or your own hotspot for sensitive files. [Receive starts enabled on a new install](../../lib/app_state.dart). Where the network permits discovery, nearby peers may see the device label, platform and public identity fingerprint. This visibility is separate from approval to transfer files. Compare the verification code on both screens, decline unfamiliar requests and turn Receive off when finished. If devices cannot reach each other, use a network you control. See the [security policy](../../SECURITY.md).

A field comparison needs two owned devices and permission to test on that network. Use synthetic files only. Record device models, versions, Wi-Fi band and link conditions without publishing network identifiers. Check discovery and direct pairing separately. Test decline, a successful delivery and an interruption. Repeat each direction, verify every output and keep isolated-network failures in the record. Report those results separately from CI.
