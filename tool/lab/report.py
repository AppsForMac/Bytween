"""Read a Transfer lab job log or archived JSONL and print the same medians."""
import json
import math
import statistics
import sys
from collections import defaultdict

groups = defaultdict(dict)
profiles = {'uncapped': [(1, 128), (128, 8)], 'constrained': [(1, 32), (32, 2)]}
tools = ('Bytween', 'LocalSend', 'SCP', 'rsync')
if '--original' not in sys.argv:
    profiles['uncapped'].insert(1, (1, 512))
    tools = ('Bytween', 'Bytween-1.0', 'LocalSend', 'SCP', 'rsync', 'tar-SSH', 'rclone', 'croc')
for line in sys.stdin:
    if 'SAMPLE {' in line:
        line = line.split('SAMPLE ', 1)[1]
    elif not line.startswith('{"profile":'):
        continue
    row = json.loads(line)
    key = (row['profile'], row['files'], row['bytes'], row['tool'])
    seconds, after = row['seconds'], row['after_approval']
    if (type(row['trial']) is not int or row['trial'] in groups[key] or row['verified'] is not True
            or row['layout'] not in ('preserved', 'flat')
            or (row['layout'] == 'flat' and (row['tool'] != 'LocalSend' or row['files'] == 1))
            or not (0 < seconds < math.inf)
            or (after is None) != (row['tool'] not in ('Bytween', 'Bytween-1.0', 'LocalSend'))
            or (after is not None and not 0 < after <= seconds)):
        sys.exit(f'Invalid or duplicate measurement: {key}')
    groups[key][row['trial']] = row

median = statistics.median
if '--jsonl' not in sys.argv:
    print('| Link | Payload | Tool | Overall s (range) | MiB/s | Before approval s | After approval s |')
    print('|---|---|---|---:|---:|---:|---:|')
for profile, workloads in profiles.items():
    for files, mib in workloads:
        for tool in tools:
            key = (profile, files, mib * 1024**2, tool)
            group = groups.pop(key, {})
            if set(group) != set(range(6)):
                sys.exit(f'Incomplete trial set: {key}')
            if '--jsonl' in sys.argv:
                for trial in range(6):
                    print(json.dumps(group[trial], separators=(',', ':')))
                continue
            rows = [group[i] for i in range(1, 6)]
            total = [r['seconds'] for r in rows]
            after = [r['after_approval'] for r in rows]
            overall = f'{median(total):.3f} ({min(total):.3f}–{max(total):.3f})'
            split = 'n/a | n/a'
            if after[0] is not None:
                before = [t - a for t, a in zip(total, after)]
                split = f'{median(before):.3f} | {median(after):.3f}'
            payload = f'{mib} MiB' if files == 1 else f'{files} × 64 KiB'
            print(f'| {profile} | {payload} | {tool} | {overall} | {mib/median(total):.2f} | {split} |')
if groups:
    sys.exit('Unexpected measurements')
