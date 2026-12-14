# What happens after a tool reports success?

[Storage experiment](https://github.com/AppsForMac/Bytween/actions/runs/49241012260) · [Tested change](https://github.com/AppsForMac/Bytween/tree/f1c008360bdff5d2e4911182388af51c272d977d) · [Raw samples](storage.jsonl) · [Full comparison](README.md)

**A disk flush closed most of the 512 MiB gap, but croc was still faster.** On disk, Bytween took 2.159 seconds including the follow-up sync. croc took 1.907 seconds including that sync, compared with 0.931 seconds to exit. In memory croc finished in 1.000 second and Bytween in 2.145 seconds. Storage alone cannot explain the full difference.

This is a separate experiment on one GitHub-hosted Linux runner with an AMD EPYC 9V74 host. Every tool used the same virtual link and files. First we used the runner's disk, then a Linux memory filesystem (tmpfs). The memory run removes most storage delays, and cannot measure persistent storage or survival after power loss.

- **Exit** measures delivery from process launch, as in the full comparison.
- **Additional file sync** is the time to open the received payload, ask Linux to flush pending writes using `fsync`, and close it. The timer excludes finding the batch and hashing. This checks one file, not directory metadata, hardware write caches or full crash consistency.
- **Combined** is the median of exit time plus the additional sync per trial. The two medians may not add up exactly. All 80 copies passed independent SHA-256 checks. Each cell reports four trials after one warm-up. The starting order rotated.
- **After approval** excludes pre-approval work and the additional file sync. croc used a preconfigured code, so this measure does not apply.
- **prior** is the [same optimized TLS code without early writeback](https://github.com/AppsForMac/Bytween/tree/65d13ea40c430fa4edb064380d23bfaafcd2cba8). Both Bytween variants keep their mandatory file and journal flushes.

| Destination | MiB | Tool | Exit s | Additional file sync s | Combined s | After approval MiB/s |
|---|---:|---|---:|---:|---:|---:|
| disk | 128 | Bytween | 0.690 | 0.000059 | 0.690 | 198.1 |
| disk | 128 | prior | 0.712 | 0.000048 | 0.712 | 191.3 |
| disk | 128 | LocalSend | 2.949 | 0.005947 | 2.954 | 387.8 |
| disk | 128 | croc | 0.335 | 0.024697 | 0.362 | n/a |
| disk | 512 | Bytween | 2.159 | 0.000058 | 2.159 | 241.9 |
| disk | 512 | prior | 2.218 | 0.000049 | 2.218 | 235.2 |
| disk | 512 | LocalSend | 4.402 | 0.521421 | 4.955 | 287.3 |
| disk | 512 | croc | 0.931 | 0.990339 | 1.907 | n/a |
| memory | 128 | Bytween | 0.693 | 0.000057 | 0.693 | 196.8 |
| memory | 128 | prior | 0.689 | 0.000046 | 0.689 | 197.5 |
| memory | 128 | LocalSend | 2.921 | 0.000065 | 2.921 | 426.6 |
| memory | 128 | croc | 0.348 | 0.000067 | 0.349 | n/a |
| memory | 512 | Bytween | 2.145 | 0.000058 | 2.145 | 243.3 |
| memory | 512 | prior | 2.175 | 0.000046 | 2.175 | 240.0 |
| memory | 512 | LocalSend | 3.822 | 0.000064 | 3.823 | 425.1 |
| memory | 512 | croc | 1.000 | 0.000067 | 1.001 | n/a |

Bytween asks Linux x86-64 to start writing completed pages while later encrypted ranges arrive. The [writeback hint](../../lib/core/writeback.dart) uses [sync_file_range](https://man7.org/linux/man-pages/man2/sync_file_range.2.html) on eligible parallel ranges. This can overlap storage with network time. The receiver still waits for the normal final flush and a journal record before acknowledging a completed range.

Storage and network timings vary between machines. Compare paths within this job only. A fast exit matters to users, even if the operating system still has work to do.

## Reproduce

Run the [transfer lab](../../.github/workflows/transfer-lab.yml) with the storage diagnostic selected. This mode starts no SSH services. To regenerate this table from the published data, run the following from the repository root.

```sh
python3 tool/lab/storage.py < docs/benchmarks/storage.jsonl
```

A first attempt completed its disk phase but stopped before the memory phase because the SSH daemon rejected credentials located under a shared directory. The [failed job](https://github.com/AppsForMac/Bytween/actions/runs/49240397918) contributes no data to this table. The rerun removed unnecessary SSH setup from the storage experiment.
