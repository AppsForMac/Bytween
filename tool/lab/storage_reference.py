"""Post-benchmark local file writes, with no network, app, encryption or journal."""
import concurrent.futures
import hashlib
import json
import os
from pathlib import Path
import tempfile
import time

MiB = 1 << 20


def write_lane(f, payload, lane, lanes):
    start = lane * len(payload) // lanes
    end = (lane + 1) * len(payload) // lanes
    for offset in range(start, end, MiB):
        if os.pwrite(f.fileno(), payload[offset:offset + MiB], offset) != MiB:
            raise IOError("Short local write")


def trial(payload, lanes, repeat, expected):
    with tempfile.TemporaryFile(dir=Path.home()) as f:
        start = time.perf_counter()
        if lanes == 1:
            write_lane(f, payload, 0, 1)
        else:
            with concurrent.futures.ThreadPoolExecutor(max_workers=lanes) as pool:
                futures = [pool.submit(write_lane, f, payload, i, lanes) for i in range(lanes)]
                for result in futures:
                    result.result()
        submitted = time.perf_counter()
        os.fsync(f.fileno())
        end = time.perf_counter()
        f.seek(0)
        if hashlib.file_digest(f, "sha256").digest() != expected:
            raise IOError("Local reference mismatch")
        print(json.dumps(dict(commit=os.environ['GITHUB_SHA'], lanes=lanes, trial=repeat,
                              size_mib=len(payload)//MiB, submit_s=submitted-start,
                              synced_s=end-start, verified=True)), flush=True)


if __name__ == '__main__':
    if os.environ.get('RUNNER_ENVIRONMENT') != 'github-hosted':
        raise SystemExit("Disposable CI only")
    for size in (128, 1024):
        data = memoryview(os.urandom(size * MiB))
        checksum = hashlib.sha256(data).digest()
        for i in range(1, 6):
            for threads in ((1, 4) if i % 2 else (4, 1)):
                trial(data, threads, i, checksum)
