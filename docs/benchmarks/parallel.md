# Linux and Android TV transfers · 14 December 2026

**Bytween led two of seven encrypted Linux tests by time to completion and six of seven when every tool also waited for outstanding file writes.** croc finished first on the other five completion tests. The 32 MiB limited link still favoured croc under both measures. Raw tar over TCP reported completion first in all seven Linux clear-payload comparisons.

**Scope.** These measurements use the development build with the [optional workers](../PROTOCOL.md#optional-parallel-workers) on both ends. The [previous build](https://github.com/AppsForMac/Bytween/tree/70e99502278acaac4cea327ee31ec8116655b345) is a same-run control. Neither is the original [1.0.0 release](1.0.0.md). Other platforms keep the portable transport. The experiments did not measure physical Wi-Fi, ARM TV hardware, battery use or background transfers.

## Linux

Seven encrypted workflows compete in the ranking. The previous build is a control and the final two rows compare unencrypted payloads separately. Each cell is the median of five timed copies after one warm-up. All 350 timed copies and 70 warm-ups passed their file checks.

[Six workloads](https://github.com/AppsForMac/Bytween/actions/runs/49253928835) · [1 GiB](https://github.com/AppsForMac/Bytween/actions/runs/49254240454) · [Raw measurements](linux-ranges.jsonl) · [1 GiB samples](linux-gib.jsonl)

### Delivery time

**Lower is faster.** Bold marks the best time in each category. ¹ The 1 GiB column used its own runner. Compare tools within each column.

| Seconds ↓ | 128 MiB | 512 MiB | 128 small files | 4 × 64 MiB | Limited 32 MiB | Limited 32 small files | 1 GiB¹ |
|---|---:|---:|---:|---:|---:|---:|---:|
| Bytween | 0.639 | 2.612 | **0.136** | 1.171 | 3.668 | **0.498** | 4.290 |
| croc | **0.263** | **0.665** | 0.198 | **0.413** | **3.308** | 0.628 | **1.412** |
| LocalSend CLI | 3.283 | 5.428 | 2.704 | 3.827 | 5.733 | 3.608 | 9.489 |
| SCP | 0.613 | 1.513 | 0.327 | 0.897 | 3.513 | 3.573 | 2.874 |
| rsync | 0.700 | 1.672 | 0.396 | 1.012 | 3.673 | 0.871 | 3.173 |
| tar over SSH | 0.663 | 1.669 | 0.414 | 1.009 | 3.430 | 0.717 | 3.233 |
| rclone | 0.783 | 2.247 | 0.621 | 1.050 | 3.800 | 3.015 | 4.516 |
| Previous Bytween | 0.735 | 2.951 | 0.122 | 1.878 | 3.876 | 0.498 | 4.579 |
| Bytween clear | 0.719 | 3.008 | 0.229 | 1.239 | 4.374 | 0.550 | 4.893 |
| tar over TCP | **0.298** | **1.140** | **0.031** | **0.568** | **4.145** | **0.321** | **2.797** |

The percentage below is the difference in elapsed time relative to croc. A negative value means Bytween took less time.

| Workload | Bytween rank | Best encrypted time | Bytween vs croc |
|---|---:|---|---:|
| 128 MiB | 3/7 | croc · 0.263 s | +142.9% |
| 512 MiB | 6/7 | croc · 0.665 s | +292.8% |
| 128 small files | 1/7 | Bytween · 0.136 s | -31.2% |
| 4 × 64 MiB | 6/7 | croc · 0.413 s | +183.3% |
| Limited 32 MiB | 4/7 | croc · 3.308 s | +10.9% |
| Limited 32 small files | 1/7 | Bytween · 0.498 s | -20.6% |
| 1 GiB¹ | 5/7 | croc · 1.412 s | +203.8% |

### Delivery plus file sync

These times include a final wait for outstanding file writes on every workflow. Bytween flushes each range before saving its checkpoint. Other methods may return while writes are still pending.

| Seconds ↓ | 128 MiB | 512 MiB | 128 small files | 4 × 64 MiB | Limited 32 MiB | Limited 32 small files | 1 GiB¹ |
|---|---:|---:|---:|---:|---:|---:|---:|
| Bytween | **0.639** | **2.612** | **0.137** | **1.172** | 3.668 | **0.499** | **4.290** |
| croc | 0.729 | 3.079 | 0.199 | 1.364 | **3.422** | 0.628 | 6.327 |
| LocalSend CLI | 3.326 | 5.504 | 2.705 | 3.873 | 5.748 | 3.608 | 9.534 |
| SCP | 1.079 | 3.931 | 0.373 | 1.851 | 3.630 | 3.586 | 7.819 |
| rsync | 1.163 | 4.066 | 0.444 | 1.960 | 3.783 | 0.882 | 8.141 |
| tar over SSH | 1.134 | 4.147 | 0.460 | 1.964 | 3.542 | 0.731 | 8.432 |
| rclone | 1.251 | 4.689 | 0.668 | 1.998 | 3.919 | 3.028 | 9.823 |
| Previous Bytween | 0.735 | 2.951 | 0.122 | 1.878 | 3.876 | 0.498 | 4.579 |
| Bytween clear | **0.719** | **3.008** | 0.230 | **1.239** | 4.374 | 0.550 | **4.893** |
| tar over TCP | 0.766 | 3.099 | **0.079** | 1.536 | **4.263** | **0.332** | 7.853 |

With outstanding writes included, Bytween finished first in four of seven clear-payload tests. Raw tar still led both small-file cases and the limited 32 MiB case. Bytween checks and records progress, while the tar stream simply extracts the files.

Compared with the previous engine on the same host, four 64 MiB files took 37.6% less time, 512 MiB took 11.5% less and 1 GiB took 6.3% less. On 128 small files Bytween took 14 ms longer than the previous build. This workload uses the existing small-file path. With five samples, these medians cannot establish whether the difference will persist.

The Linux six-workload runner reported an Intel Xeon Platinum 8573C. The 1 GiB and storage jobs each reported an AMD EPYC 9V74. The virtual machines can differ in CPU and storage performance. The main engine changes are shared across runs. The first six workloads used [this revision](https://github.com/AppsForMac/Bytween/tree/bac0443f750268d8453ecc2682e587b5ea39e756), with [a separate lab extension](https://github.com/AppsForMac/Bytween/tree/282121395620c23e59f899a2abb9d6c9c1d3d847) for the 1 GiB trials.

### Transfer rate after approval

Higher is faster. Each value uses the payload divided by the median time from the automated approval prompt to completion.

| MiB/s ↑ | 128 MiB | 512 MiB | 128 small files | 4 × 64 MiB | Limited 32 MiB | Limited 32 small files | 1 GiB¹ |
|---|---:|---:|---:|---:|---:|---:|---:|
| Bytween | 213.8 | 199.1 | 99.7 | 226.7 | 9.1 | 5.8 | 240.7 |
| Previous Bytween | 183.8 | 175.7 | 118.0 | 139.4 | 8.6 | 5.8 | 225.3 |
| LocalSend CLI | 192.3 | 182.1 | 91.1 | 211.5 | 10.4 | 2.1 | 149.0 |
| Bytween clear | 188.5 | 172.5 | 45.8 | 213.7 | 7.6 | 5.2 | 211.2 |

## Android TV

[Both emulator jobs](https://github.com/AppsForMac/Bytween/actions/runs/49260007149) · [Raw measurements](tv-ranges.jsonl) · [1 GiB samples](tv-gib.jsonl)

The [TV harness](https://github.com/AppsForMac/Bytween/tree/a85f8d50b690df5210d6dffc5043fcb9b6065ed3/tool/tv_lab) ran on an Android TV 16 x86-64 emulator. The Linux sender and the emulator shared a GitHub runner. Each group used three timed transfers and one warm-up. All 84 timed copies and 28 warm-ups passed digest and folder checks. ¹ The 1 GiB test ran on a separate host.

| Seconds ↓ | 128 MiB | 512 MiB | 128 small files | 4 × 64 MiB | Limited 32 MiB | Limited 32 small files | 1 GiB¹ |
|---|---:|---:|---:|---:|---:|---:|---:|
| Bytween | 0.968 | 2.637 | 1.117 | 1.423 | 4.373 | **0.866** | 5.060 |
| croc | **0.749** | **2.174** | **0.741** | **1.324** | **3.317** | 3.193 | **4.278** |
| Bytween clear | 1.422 | 4.485 | 0.916 | 2.126 | 4.724 | 0.866 | 8.525 |
| tar over TCP | **0.717** | **2.577** | **0.072** | **1.272** | **3.034** | **0.328** | **5.103** |

On TV, Bytween finished the limited 32-file transfer in 0.866 s against 3.193 s for croc. Croc finished first on the other six encrypted tests. Bytween took 7.5% longer on four 64 MiB files and 18.3% longer on 1 GiB. Raw tar over TCP led all seven TV clear-payload tests.

We launched the Flutter TV interface, declined a folder with the simulated remote, checked automatic rejection of a repeat offer during the 30-second cooldown, then accepted a new offer with the remote and verified the inbox. For repeatable timing the same profile APK relaunched in a loopback-only test mode with the production receiver and automatic consent. We separately checked export to Downloads, full network isolation, recovery after reconnection, abrupt sender termination after a checkpoint, hidden partial results and resumed file integrity.

The Android Debug Bridge forwarded the data ports to the emulator. The croc command-line receiver ran inside the guest and used a private relay on the host. The tar reference used Android shell tools. The paths differ in setup, storage locations and forwarding overhead. The times exclude manual interaction, Downloads export and verification. No extra file sync was timed on TV. This measures Linux-to-TV receipt only.

## Storage experiment

[Storage workflow](https://github.com/AppsForMac/Bytween/actions/runs/49250501294) · [Raw measurements](worker-storage.jsonl)

This independent run varied the storage location on a single Linux runner. The memory-backed filesystem removes most physical disk delay. Each cell uses four timed copies and one warm-up. All 80 copies passed verification. The label `prior` identifies the previous Bytween build.

| Destination | MiB | Tool | Exit s | Additional file sync s | Combined s | After approval MiB/s |
|---|---:|---|---:|---:|---:|---:|
| disk | 128 | Bytween | 0.682 | 0.000051 | 0.682 | 197.8 |
| disk | 128 | prior | 0.814 | 0.000041 | 0.814 | 163.8 |
| disk | 128 | LocalSend | 3.360 | 0.060872 | 3.425 | 172.0 |
| disk | 128 | croc | 0.270 | 0.498028 | 0.767 | n/a |
| disk | 512 | Bytween | 2.157 | 0.000053 | 2.157 | 241.3 |
| disk | 512 | prior | 2.932 | 0.000042 | 2.932 | 176.7 |
| disk | 512 | LocalSend | 5.925 | 0.041683 | 6.010 | 154.7 |
| disk | 512 | croc | 0.731 | 1.950095 | 2.715 | n/a |
| memory | 128 | Bytween | 0.250 | 0.000051 | 0.251 | 591.4 |
| memory | 128 | prior | 0.584 | 0.000041 | 0.584 | 232.4 |
| memory | 128 | LocalSend | 2.868 | 0.000058 | 2.869 | 505.9 |
| memory | 128 | croc | 0.290 | 0.000059 | 0.290 | n/a |
| memory | 512 | Bytween | 0.559 | 0.000048 | 0.559 | 979.3 |
| memory | 512 | prior | 1.775 | 0.000039 | 1.775 | 293.7 |
| memory | 512 | LocalSend | 3.575 | 0.000058 | 3.575 | 533.5 |
| memory | 512 | croc | 0.775 | 0.000059 | 0.775 | n/a |

On the memory-backed filesystem, Bytween finished the 512 MiB copy in 0.559 s against 0.775 s for croc. On disk croc returned first, but the additional flush took a median 1.950 s. Bytween had already waited for its writes. These are independent observations on one host. They do not prove that every difference comes from storage.

## Reliability checks

The Linux lab verified broadcast discovery, changed identity rejection, an explicit decline, simulated client isolation, recovery when the network came back and successful delivery in both directions against the previous build. The sender was forcibly stopped after a saved range. The receiver kept partial data hidden, accepted the resumed job and delivered the expected hash.

That interruption exposed a failure in the experimental worker build. A disconnected sender could leave a response writing to a closed TLS engine, and a retry could arrive before the receiver had released its previous writes. The receiver now handles closed sockets, and a restarting sender checks for outstanding writes before continuing.

The [verification job](https://github.com/AppsForMac/Bytween/actions/runs/49253928652/job/151530679235) passed 142 Flutter tests and five Go tests with race detection. The [focused desktop checks](https://github.com/AppsForMac/Bytween/actions/runs/49250501294) passed 53 tests on Linux and 51 on each of macOS and Windows with two skips each. The latter two platforms use the portable implementation.

The 1 GiB Linux workflow also restricted the sender to the normal Bytween port for a 128 MiB preflight. With all extra TCP ports blocked it completed the encrypted copy, used no successful native range and passed the full hash check. The rule was removed before timing.

## What the timers include

We tested six workloads together and a separate 1 GiB file. The nested folders contained either 128 files of 64 KiB, 32 files of 64 KiB, or four files of 64 MiB. The two limited columns simulate a link capped at 100 Mbit/s with 20 ms round-trip delay and 0.1% random packet loss in each direction. The uncapped tests measure the limits of these virtual hosts, storage and software. They cannot predict a particular router or TV.

- **Elapsed time** starts when the sending process launches. It includes connection setup, automated approval where applicable, delivery and shutdown. Servers are already listening. For croc it includes starting both clients and waiting for both to finish. We used a private relay and no compression. No transfer uses an internet relay.
- **Approval time** starts when the harness confirms the incoming request on Linux. LocalSend CLI runs discovery before its prompt. The SSH tools use preconfigured keys and croc uses a prearranged code. There is no comparable prompt on those paths.
- **File sync** asks the operating system to finish writing each received file with `fsync`. We time this immediately after the copy, excluding the file search and digest calculation. We add the two timings per trial before taking the median. This checks file data on the test filesystem. Directory metadata, hardware cache failure and power loss are outside this test.
- **Verification** compares the relative paths and SHA-256 digests of reproducible pseudo-random files on each side. LocalSend CLI delivered the nested files in a flat directory. We recorded this separately, requiring the exact names and hashes. The other transfers had to preserve the folder tree.
- **Clear payload** means the file bytes travel without encryption. Bytween still uses a pinned HTTPS control connection, receiver consent and integrity checks. We disabled its normal encrypted small-file bundling for this experiment. The tar reference pipes an uncompressed archive over raw TCP. It has no equivalent pairing, acceptance, individual checkpoints or integrity protection. Only synthetic files were used. The public app requires encryption.

### Reading the comparisons

The previous Bytween build is a control. The seven encrypted workflows are the new Bytween, croc, LocalSend CLI, SCP, rsync, rclone over SFTP and tar over SSH. The two clear-payload paths are a separate comparison. The fastest measured median in this set does not establish a universal speed record. Setup costs, storage and loss can change the order. Each comparison rotated the starting tool and included a warm-up outside the median.

The [previous report](README.md) describes the underlying configurations in detail. The [transfer protocol](../PROTOCOL.md#optional-parallel-workers) describes what changes when both devices have the new workers. The [croc implementation](https://github.com/schollz/croc/blob/v11.7.2/src/croc/croc.go#L3889-L3891) informed the design. Bytween's worker code was written independently.

## Repeat the experiment

Use disposable GitHub-hosted Ubuntu runners. Each invocation uses new files and temporary identities. The lab disables compression for croc, keeps the relay on the test host and pins the downloaded binaries by SHA-256. The test APK permits automatic acceptance inside the disposable receiver. Never distribute it.

1. In Actions, run [Parallel transfer lab](../../.github/workflows/parallel-lab.yml) with the 1 GiB option off, then on.
2. Run [TV transfer lab](../../.github/workflows/tv-lab.yml) once. The two jobs cover the six workloads and the separate 1 GiB case. This requires a Linux runner with KVM support.
3. Run [Transfer lab](../../.github/workflows/transfer-lab.yml) with the storage diagnostic enabled for the independent disk and memory comparison.
4. Download the JSONL artifacts. To reproduce the tables from the archived evidence, run the commands below from the repository root. The validators reject missing measurements, duplicates and unsuccessful transfers. Append `--csv results.csv` to a rank command for its individual trials.

```sh
python3 tool/lab/rank.py docs/benchmarks/linux-ranges.jsonl
python3 tool/lab/rank.py --gib docs/benchmarks/linux-gib.jsonl
python3 tool/lab/rank.py --tv docs/benchmarks/tv-ranges.jsonl
python3 tool/lab/rank.py --tv --gib docs/benchmarks/tv-gib.jsonl
python3 tool/lab/storage.py < docs/benchmarks/worker-storage.jsonl
```

An initial Linux attempt left the recovery test’s 100 Mbit/s limit in place. We discarded those measurements. We also excluded incomplete TV runs. The harness now specifies the emulator directory, initializes its temporary ADB identity before boot, checks the repeat-offer cooldown and keeps the raw guest receiver connected through the full copy. Both labs now remove the network rule entirely and inspect each endpoint before the six-workload series. The separate Linux 1 GiB comparison starts on a fresh virtual link without a limiter.
