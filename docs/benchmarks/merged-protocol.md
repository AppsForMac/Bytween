# Bytween transfer comparison after the update lands

We maintain Bytween. These tests compare specific transfer paths under controlled conditions. They cannot tell you which graphical app will finish first on your home network.

## What counts

The primary outcome is median elapsed time through an additional receiver file sync. This asks the operating system to flush every output file. It does not prove survival of every power failure. Also report time at the tool's own completion signal. A product can lead at one boundary and trail at the other. TV has only the completion signal.

Each row compares the same inputs within one runner and workload. Use every measured trial, including stalls. Exclude only the declared warm-ups from timing summaries. Count strict median wins and individual matched-round wins separately. A tie earns no win. Percentage difference is 100 × (Bytween time / reference time − 1). Positive means Bytween took longer. Throughput divides total MiB by median seconds. It measures the same result in different units and earns no additional win.

Report the median and full range. Five rounds, or three on TV, give limited evidence about repeatability. The order rotates where the harness allows. These short runs do not establish statistical significance. Never combine different machines into a universal speedup. Include regressions against [Bytween 1.0.2](https://github.com/AppsForMac/Bytween/tree/d81d4b967b7259db728a39bf8ff2385c30cc2976).

## Coverage fixed before the run

| Host and direction | Compared with Bytween | Workloads | Rounds per workload |
|---|---|---|---:|
| Linux, two virtual network stacks on one host | croc, WireFerry, LocalSend CLI, 1.0.2 | 128, 512 and 1,024 MiB single files, 4 × 64 MiB, 128 × 64 KiB, limited 32 MiB and limited 32 × 64 KiB | 5 |
| Android 11 emulator to Linux | WireFerry, ShareMe FTP, 1.0.2 | 8, 64 and 256 MiB single files, 16 × 512 KiB, 64 × 128 KiB, 256 × 32 KiB and 32 × 2 MiB | 5 |
| Windows and macOS, separate local loopbacks | croc, WireFerry, 1.0.2 | 8, 64 and 256 MiB single files, 32 × 2 MiB and 128 × 64 KiB | 5 |
| Linux to Android TV emulator | croc plus two unranked diagnostics | Same sizes as Linux, with 1 GiB on a separate runner | 3 |
| iOS simulator, debug loopback | 1.0.2 only | Desktop sizes except 256 MiB | 5 |

Both iOS builds can reconnect once on a timed-out, read-only device probe. The original attempt stays on the clock. Report every nonzero `first_probe_timeout_us`, including warm-ups. Identity errors, rejected offers and payloads are never retried by the harness. Incomplete runs stay separate. Android verifies file contents even if a worker-count mismatch subsequently disqualifies the trial. The candidate records worker failures and fallbacks in `worker_failures`.

Linux, desktop, TV and iOS exclude trial zero for each tool and workload. Android excludes one 1 MiB warm-up per tool and runner. Android uses separate compact, medium and large jobs. The limited Linux link applies 100 Mbit/s, 10 ms delay and 0.1% loss in each direction. Synthetic binary files stand in for photos and documents.

## Differences that affect interpretation

- Linux launches fresh sender processes. Bytween, LocalSend and WireFerry have listening receivers. Each batch gets one automated acceptance where prompted. Report time to the prompt and after approval separately. The second part still includes finalization. Human response time is outside the comparison. The [LocalSend CLI](https://github.com/localsend/localsend/releases/tag/v1.19.1) receives the target IP. Its discovery work still counts. Its receiver can flatten paths, so unique basenames and hashes are checked and the layout is recorded. This is not a test of an open app with a remembered device.
- [croc](https://github.com/schollz/croc/tree/v11.7.2) uses a dedicated local relay, fresh commands at both ends, compression off and automatic acceptance. Desktop builds use [pinned source](https://github.com/schollz/croc/tree/b58e88b7ef34d6cc4549fa431653212916c54988). No public relay latency is included. [WireFerry](https://github.com/d-ranjan/wireferry/tree/e8d82f1a3585831473b04fb34c143a495b8775d7) uses its upstream benchmark peer on computers and its Rust send API in the Android shell.
- Android starts with selected inputs. App launch and user navigation are excluded. Bytween uses profile builds. ShareMe uses the signature-checked Xiaomi build 34806 with a pre-established active FTP session. This unencrypted reference has different setup and security costs. Do not count it as an encrypted peer.
- TV clear and tar-TCP are diagnostics only. The iOS simulator runs two debug builds in sequence, so there are no paired or cross-product iOS wins. No matching tests for Quick Share or AirDrop are available. Physical hardware, everyday Wi-Fi, battery usage, background operation and interactive speed remain open questions.
- Desktop CPU and resident memory are approximate 50 ms samples across both endpoints and the local relay where applicable. They can miss short processes. The CSV gives trial coverage and leaves incomplete medians blank. Missing values never mean zero.

## Blip comparison

[Blip](https://blip.net/download) is on the comparison list for Linux. It is **unmeasured** and earns neither a win nor a loss. [Blip requires verified email sign-in](https://www.blip.net/security) and may route transfers through a relay. The isolated Linux test has no internet route and no signed-in Blip endpoints.

To include timings, first establish two authorized test endpoints on a standard hosted runner, with sign-in outside the timer. Confirm the data path for each transfer. Repeat the seven Linux workloads with matching Bytween runs, the same inputs, five measured trials, SHA-256 checks and both completion clocks. Compare open apps separately from fresh launches. Report relayed or unidentified routes separately from confirmed direct transfers. Never put personal credentials in the public workflow or its artifacts.

## Reproduction and review

The first push to main containing this file runs the [comparison workflow](../../.github/workflows/merged-benchmark.yml) against that exact commit on standard public GitHub runners. All jobs must succeed. The native builds run independently and must be reviewed before publication. The workflow has read-only repository access. No social post, release or documentation update is sent automatically.

The [auditor](../../tool/lab/merged_report.py) requires every expected tool, trial and workload. The harness checks received contents with SHA-256 outside the transfer clock. The auditor checks verification results, sample coverage, available revision stamps, active FTP results and worker traces. Keep the original logs and all attempts, including partial failures. Investigate before rerunning only failed jobs. Do not rerun successful jobs to improve a score. If an issue requires new code, run a separate complete comparison on that revision.

Download the benchmark-review artifact within 30 days. Verify SHA256SUMS, then run the command in REPLAY.txt with Python 3.11 or newer. The archive contains raw measurements, the auditor, comparisons.csv, measurements.csv, GitHub.md and Reddit.md. In measurements.csv, setup ends at automated approval or Android send readiness, after runs from that point to return and flush is the additional sync. Missing splits stay blank. Phase medians can come from different trials.

Before sharing, check attempt history and native builds, disclose failures and preserve the archive at a stable public link. Link the evidence from both drafts. Lead with host-specific results, discuss the biggest losses and show disagreements between the two clocks. Keep the author disclosure. Leave unsupported products and claims unranked.
