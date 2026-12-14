"""Summarize the optional storage diagnostic without pooling hosts or stores."""
import json
import math
import statistics
import sys
from collections import defaultdict

tools = ('Bytween', 'prior', 'LocalSend', 'croc')
samples = defaultdict(dict)
for line in sys.stdin:
    if 'STORAGE {' in line:
        line = line.split('STORAGE ', 1)[1]
    elif not line.startswith('{"store":'):
        continue
    row = json.loads(line)
    cell = row['store'], row['mib'], row['tool']
    trial = row['trial']
    after = row['after']
    if (type(trial) is not int or trial in samples[cell] or row['verified'] is not True
            or not 0 < row['seconds'] < math.inf or not 0 <= row['sync'] < math.inf
            or (after is None) != (row['tool'] == 'croc')
            or (after is not None and not 0 < after <= row['seconds'])):
        sys.exit(f'Invalid or duplicate storage trial {cell}')
    samples[cell][trial] = row

table = [
    '| Destination | MiB | Tool | Exit s | Additional file sync s | Combined s | After approval MiB/s |',
    '|---|---:|---|---:|---:|---:|---:|',
]
raw = []
for store in ('disk', 'memory'):
    for size in (128, 512):
        for tool in tools:
            key = store, size, tool
            group = samples.pop(key, {})
            if set(group) != set(range(5)):
                sys.exit(f'Incomplete storage trials {key}')
            raw.extend(json.dumps(group[i], separators=(',', ':')) for i in range(5))
            # Compute combined time before taking medians. Exclude trial zero.
            rows = [group[i] for i in range(1, 5)]
            elapsed = statistics.median(r['seconds'] for r in rows)
            sync = statistics.median(r['sync'] for r in rows)
            combined = statistics.median(r['seconds'] + r['sync'] for r in rows)
            rate = 'n/a' if tool == 'croc' else f"{size / statistics.median(r['after'] for r in rows):.1f}"
            table.append(f'| {store} | {size} | {tool} | {elapsed:.3f} | {sync:.6f} | {combined:.3f} | {rate} |')
if samples:
    sys.exit('Unexpected storage measurements')
print('\n'.join(raw if '--jsonl' in sys.argv else table))
