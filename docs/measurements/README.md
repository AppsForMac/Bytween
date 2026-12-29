# Reproduce the transfer table

Use Python 3.9+ from the repository root. The script reads five logs, checks their SHA-256 digests, verifies file checks and trial pairs, then recalculates the [table](../../README.md#transfer-times). It rejects missing, duplicate or damaged samples. No Android SDK or network is needed for replay.

```sh
python3 -B tool/replay_metrics.py --check
python3 -B tool/replay_metrics.py
```

Use `--write` to regenerate the marked results in the README and the two SVG charts under `docs/visuals`. The source archive carries the same logs. A replay reproduces the calculations. A new run on another machine will have different timings.

## Resume evidence

The separate [resume chart](../../README.md#resume-integrity) uses [nine trial records](resume.csv) from the [restart test](https://github.com/AppsForMac/Bytween/actions/runs/52587194008). The chart generator verifies the pinned CSV digest, original and final checksums, changed-bit controls and byte counts. It plots saved and remaining file bytes for each trial. The times in the CSV exclude startup and journal loading. These records are separate from the preview timings. For a new test, use the [pinned instructions](https://github.com/AppsForMac/Bytween/blob/5020736a3ef1fc667ccee52d669aa5fb469f4644/docs/benchmarks/resume.md).

## Where the numbers came from

[Preview source](https://github.com/AppsForMac/Bytween/tree/844769ba92d0afc2d74b790457e9da098837f9fe) and [1.0.2 source](https://github.com/AppsForMac/Bytween/tree/d81d4b967b7259db728a39bf8ff2385c30cc2976) ran side by side within each job. Each JSON line here is a complete, unchanged record for one of those two versions, including warm-ups. Other tools in the original experiment are outside this comparison. [The manifest](sources.json) records the commits, run and job IDs, artifact IDs and digests of each ZIP, full log and subset.

To check the selection against GitHub while its artifacts are still available, use the GitHub CLI with Actions read access. The directory must be new. From the project root run the following in a POSIX shell.

```sh
mkdir original-logs && python3 - <<'PY'
import json, pathlib, subprocess
for source in json.loads(pathlib.Path('docs/measurements/sources.json').read_text())['archives'].values():
    ident = source['artifact_id']
    with open(f'original-logs/{ident}.zip', 'xb') as output:
        subprocess.run(['gh', 'api', f'repos/AppsForMac/Bytween/actions/artifacts/{ident}/zip'],
                       stdout=output, check=True)
PY
python3 -B tool/replay_metrics.py --archives original-logs --check
```

The archive check repeats the selection and compares each subset byte for byte. The bundled records remain usable after artifact expiry. A local checksum alone cannot establish who published a file.

## Repeat the experiment

Use a full Git checkout of the measured revision in a test fork with standard hosted runners. The application ZIP omits the lab. Use the exact [Linux and Android workflow](https://github.com/AppsForMac/Bytween/blob/844769ba92d0afc2d74b790457e9da098837f9fe/.github/workflows/speed.yml) and [desktop workflow](https://github.com/AppsForMac/Bytween/blob/844769ba92d0afc2d74b790457e9da098837f9fe/.github/workflows/platform-metrics.yml). Both workflows use the `perf/stream-v1` push trigger. Preserve both revisions, the fixture generators, run order, approval automation and job boundaries. Record new job IDs and digests separately. Keep failed trials in the evidence.

- **Linux** uses two network namespaces on one Ubuntu host with shared storage. The limited profile applies 100 Mbit/s, 10 ms delay and 0.1% loss in each direction. The clock includes command launch, peer checks and automated approval. Add `sync` to `seconds` per trial.
- **Windows and macOS** use local loopback. Use `reported` for return and `synced` for the sum of return and `external_sync`. Verify the checked file count. Each desktop workload has one warm-up per version, then five rotating rounds.
- **Android** uses separate Android 11 x86-64 emulators for compact and medium groups. Both versions in a group share an emulator and its Linux host. The sender starts with files selected and may reuse connections. Each version warms once per group with 1 MiB. Compare `seconds` and `synced_s`. Check matching fixture hashes and transport workers. The failed [large group](https://github.com/AppsForMac/Bytween/actions/runs/52461524089) has no complete set of five pairs.
- **Calculation** uses the median of each version's five per-trial totals, excluding trial zero. It also counts strict wins in the five matched rounds. Percentages use full precision before display rounding. The integrity checks happen outside the timing window. Android includes listing files in the extra flush, Linux excludes the directory walk. Compare versions within a row only.

The 230 timed transfers and 38 warm-ups cover these two versions only. The [separate verification failure](https://github.com/AppsForMac/Bytween/actions/runs/52461524061) concerned the Downloads folder in tests. TV return-only tests and iOS debug simulator tests have different timing boundaries. No result here estimates real Wi-Fi speed, battery life or the performance of a signed release.
