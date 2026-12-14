# Transfer lab

The lab exercises the same [sender](../../lib/core/sender.dart), [receiver](../../lib/core/receiver.dart) and [journal](../../lib/core/journal.dart) as Bytween 1.0.0. It checks real encrypted file deliveries on a virtual network. These results describe one Linux VM. Phone storage, TV hardware, radio interference, desktop rendering and human response time can all change the outcome.

## Results · 14 December 2026

[Run and job logs](https://github.com/AppsForMac/Bytween/actions/runs/49231690335) · [Tested revision](https://github.com/AppsForMac/Bytween/tree/31535f121e453d118bb59ed6d7f4cf5a712faf76) · [Raw samples](samples.jsonl) · [Full test suite](https://github.com/AppsForMac/Bytween/actions/runs/49231690200)

Standard Ubuntu 24.04 x86-64 runner on an AMD EPYC 9V74 host. LocalSend CLI 1.19.1, OpenSSH 9.6p1 and rsync 3.2.8. The application source and dependency lockfile match [v1.0.0](https://github.com/AppsForMac/Bytween/tree/v1.0.0). Each row below summarizes five runs. Parentheses show the fastest and slowest overall times. All 80 measured and 16 warm-up deliveries passed the independent name and content checks.

| Link | Payload | Tool | Overall s (range) | MiB/s | Before approval s | After approval s |
|---|---|---|---:|---:|---:|---:|
| uncapped | 128 MiB | Bytween | 1.805 (1.679–2.090) | 70.92 | 0.036 | 1.729 |
| uncapped | 128 MiB | LocalSend | 3.334 (3.285–3.501) | 38.40 | 2.616 | 0.718 |
| uncapped | 128 MiB | SCP | 0.566 (0.548–0.597) | 226.08 | n/a | n/a |
| uncapped | 128 MiB | rsync | 0.717 (0.699–0.753) | 178.40 | n/a | n/a |
| uncapped | 128 × 64 KiB | Bytween | 0.165 (0.136–0.177) | 48.35 | 0.042 | 0.123 |
| uncapped | 128 × 64 KiB | LocalSend | 2.692 (2.689–2.692) | 2.97 | 2.617 | 0.074 |
| uncapped | 128 × 64 KiB | SCP | 0.327 (0.326–0.529) | 24.49 | n/a | n/a |
| uncapped | 128 × 64 KiB | rsync | 0.401 (0.389–0.412) | 19.93 | n/a | n/a |
| constrained | 32 MiB | Bytween | 3.688 (3.276–6.881) | 8.68 | 0.142 | 3.546 |
| constrained | 32 MiB | LocalSend | 5.715 (5.695–5.749) | 5.60 | 2.666 | 3.049 |
| constrained | 32 MiB | SCP | 3.512 (3.508–3.595) | 9.11 | n/a | n/a |
| constrained | 32 MiB | rsync | 3.495 (3.487–7.409) | 9.16 | n/a | n/a |
| constrained | 32 × 64 KiB | Bytween | 0.720 (0.479–1.498) | 2.78 | 0.147 | 0.567 |
| constrained | 32 × 64 KiB | LocalSend | 3.539 (3.537–4.644) | 0.57 | 2.667 | 0.872 |
| constrained | 32 × 64 KiB | SCP | 3.576 (3.573–3.659) | 0.56 | n/a | n/a |
| constrained | 32 × 64 KiB | rsync | 0.858 (0.857–0.866) | 2.33 | n/a | n/a |

The input folders contained four subdirectories. LocalSend CLI received all files in one directory in all 12 folder trials including warm-ups. The other three tools retained all relative paths. Use the folder rows to compare copying the same bytes and file count, with that layout difference in mind.

**Performance follow-up.** Bytween had the shortest overall median for both small-file workloads. SCP led the uncapped large-file test and rsync led the constrained large-file test. The 32 MiB Bytween runs varied from 3.276 to 6.881 seconds. Profile the large-file path and repeat on hardware before drawing conclusions about consistency.

## Reliability and privacy

The Linux suite passed 139 tests. A focused set of 50 transfer, pairing, file handling, discovery and diagnostic tests passed on each of Linux, Windows and macOS. The focused tests overlap the full suite. These are host tests, with no claim of phone, TV or physical Wi-Fi coverage.

| Priority | What would block release | Evidence in this run |
|---|---|---|
| P0 | Unapproved delivery, data loss or silent corruption | No such failure observed. Repeat senders still needed consent. Closing Receive during review and declining left no staged or published payload. Changed identity, altered offers and stale invitations were rejected. All timed copies passed digest checks. |
| P1 | A normal send, recovery or discovery path fails without a practical workaround | No such failure reproduced on the tested paths. Concurrent same-name batches stayed separate. A changed source did not report success. A killed sender resumed the saved job and delivered an identical file. The receiver parsed a live IPv4 discovery broadcast. |

**Isolation.** With all packets dropped, the direct Bytween probe failed in 5.026 seconds. No file arrived. After connectivity returned, a fresh transfer passed its hash check. This is expected behavior on networks that isolate clients. It is not a timeout guarantee.

**Privacy follow-up.** Receive is enabled by default and discovery may expose a recognizable device label. An option to be discoverable only for a short interval would limit that exposure. The repeat-sender test still required approval for each new batch. These checks do not certify the app for untrusted networks.

**Outside the test.** No captive portal, true access point roaming, physical power loss, mobile background suspension, hardware storage exhaustion or independent security audit. The [installation limitations](../INSTALL.md) still apply, including simulator-only iOS downloads and desktop signing limitations.

## How to read the timing

- **Overall** starts just before launching a fresh sender process and ends at successful process exit. It includes the namespace wrapper, connection, setup, protocol work, copying and shutdown. The receiver is already running. All tools get a numeric destination address.
- **Before approval** covers everything up to the test harness sending the acceptance key. LocalSend CLI performs staged discovery even with a direct IP. Bytween probes the known address and checks the pinned certificate. SSH tools use preconfigured keys and have no approval prompt.
- **After approval** runs from the acceptance key through sender exit. It includes acknowledgements and shutdown. It is useful for comparing the two interactive workflows, but does not isolate wire speed. The two phase medians need not sum to the overall median.
- **MiB/s** is payload in binary megabytes divided by median overall seconds. The link setting uses decimal megabits per second. Neither the file generator nor the independent SHA-256 check is on the clock. Every trial must deliver exactly the original file names and SHA-256 digests in a fresh destination. Relative paths must also match, except for the explicitly recorded flat layout of the LocalSend CLI receiver. Every basename in the fixture is unique.

## Reproduce on GitHub

1. Run [Transfer lab](../../.github/workflows/transfer-lab.yml) from Actions on a public fork using a standard Ubuntu runner. Use a disposable hosted VM. The script sets up network namespaces, temporary SSH credentials and a temporary SSH daemon. Never run the harness on a public LAN.
2. Open the **compare** job. Check the LocalSend archive hash, tool versions, virtual link settings, negative checks and packet counters. Download its log before GitHub expires it. The workflow publishes no file payloads or test keys.
3. Extract all samples and regenerate the table from the repository root with Python 3.11 or later. Replace `JOB_ID` with the numeric compare job ID.

```sh
gh run view --job JOB_ID --log > compare.log
python3 tool/lab/report.py --jsonl < compare.log > samples.jsonl
python3 tool/lab/report.py < samples.jsonl
```

The report rejects duplicates, missing trials, failed verification and inconsistent timing. A failed job needs investigation even if it emitted some successful rows. Keep complete runs separate.

## Conditions and limits

The [runner script](../../tool/lab/run.sh) connects two Linux network namespaces with a virtual Ethernet pair and no default route. The two endpoints share CPU, filesystem and page cache. Separate processes exchange bytes over sockets. No external peer participates. The [driver](../../tool/lab/compare.py) regenerates deterministic pseudo-random payloads for each workload. Every tool gets the same source, an empty destination, one warm-up (trial 0) and five measured deliveries. Starting order rotates each round. No failed trial is discarded.

- **Uncapped** uses the virtual link with no added delay or loss. It measures host and software limits.
- **Constrained** adds a nominal 100 Mbit/s rate, 10 ms delay and 0.1% random packet loss on each direction using Linux netem. Loss varies by trial. These are chosen stress conditions, not a sample of real hotspots.
- **Isolation** drops all packets in both directions for a connection check. A network that blocks communication between clients cannot carry a direct transfer, even with the correct QR code. The lab restores connectivity and requires a successful delivery.
- **Interruption** stops a sender process mid-file, checks that the receiver has not published a partial batch, then restarts from the saved job and verifies the result. This checks recovery, not the number of retransmitted bytes.

Bytween uses a [compiled Dart adapter](../../tool/lab/peer.dart) with encrypted transfers and automated consent. The [official LocalSend CLI](https://github.com/localsend/localsend/releases/tag/v1.19.1) runs unmodified with [direct address selection](https://github.com/localsend/localsend/blob/v1.19.1/cli/src/app/headless.rs) and an automated Y response. Its [receiver saves the last path component](https://github.com/localsend/localsend/blob/v1.19.1/cli/src/util.rs#L89-L116). A flat delivery is recorded as `flat` and is not a preserved tree. This behavior is specific to the tested CLI. SCP uses OpenSSH's default SFTP transport. rsync copies recursively over SSH with no pre-existing destination files to reuse. The SSH tools are reference workflows for scripted copies. They do not offer the same device discovery or approval interface. These tests do not compare graphical apps or their idle resource use.

## On a shared network

Use a trusted private network or your own hotspot for sensitive files. [Receive starts enabled on a new install](../../lib/app_state.dart). Where the network permits discovery, nearby peers may see the device label, platform and public identity fingerprint. This visibility is separate from approval to transfer files. Compare the verification code on both screens, decline unfamiliar requests and turn Receive off when finished. If devices cannot reach each other, use a network you control. See the [security policy](../../SECURITY.md).

A field comparison needs two owned devices and permission to test on that network. Use synthetic files only. Record device models, versions, Wi-Fi band and link conditions without publishing network identifiers. Check discovery and direct pairing separately. Test decline, a successful delivery and an interruption. Repeat each direction, verify every output and keep isolated-network failures in the record. Report those results separately from CI.
