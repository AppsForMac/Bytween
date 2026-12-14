"""Validate lab evidence and print medians. Trial 0 is always a warm-up."""
import argparse
import csv
import json
from collections import defaultdict
from math import isfinite
from statistics import median

MIB = 1024 ** 2
SHAPES = [
    ('uncapped', 1, 128*MIB, '128 MiB'),
    ('uncapped', 1, 512*MIB, '512 MiB'),
    ('uncapped', 128, 8*MIB, '128 small'),
    ('uncapped', 4, 256*MIB, '4 × 64 MiB'),
    ('constrained', 1, 32*MIB, '32 MiB limited'),
    ('constrained', 32, 2*MIB, '32 small limited'),
]
NAMES = {'Bytween': 'Bytween', 'previous': 'Previous Bytween', 'croc': 'croc',
         'LocalSend': 'LocalSend CLI', 'SCP': 'SCP', 'rsync': 'rsync',
         'tar-SSH': 'tar over SSH', 'rclone': 'rclone',
         'clear': 'Bytween clear payload', 'tar-TCP': 'tar over TCP'}


def load(path, tv):
    groups = defaultdict(dict)
    candidates = ['Bytween', 'croc', 'clear', 'tar-TCP'] if tv else list(NAMES)
    trials = 4 if tv else 6
    with open(path, encoding='utf-8') as stream:
        rows = [json.loads(line) for line in stream]
    for row in rows:
        name, index = row['tool'], row['trial']
        key = row['profile'], row['files'], row['bytes'], name
        good = (row['verified'] is True and row['layout'] in ('preserved', 'flat')
                and (row['layout'] != 'flat' or (name == 'LocalSend' and row['files'] > 1))
                and isfinite(row['seconds']) and row['seconds'] > 0)
        if not tv:
            after = row['after_approval']
            consent = name in ('Bytween', 'previous', 'LocalSend', 'clear')
            good = (good and consent == (after is not None)
                    and (after is None or 0 < after <= row['seconds'])
                    and 0 <= row['sync'] and isfinite(row['sync']))
        if not good or type(index) is not int or index in groups[key]:
            raise ValueError(f'Unverified or duplicate trial {key} {index}')
        groups[key][index] = row
    required = {(link, count, size, name)
                for link, count, size, _ in SHAPES for name in candidates}
    if set(groups) != required or any(set(v) != set(range(trials)) for v in groups.values()):
        raise ValueError('Missing or unexpected trials')
    return rows, groups, candidates


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('file')
    parser.add_argument('--tv', action='store_true')
    parser.add_argument('--csv')
    parser.add_argument('--gib', action='store_true')
    args = parser.parse_args()
    if args.gib:
        SHAPES[:] = [('uncapped', 1, 1024*MIB, '1 GiB')]
    rows, groups, names = load(args.file, args.tv)
    if args.csv:
        with open(args.csv, 'w', newline='', encoding='utf-8') as stream:
            writer = csv.writer(stream)
            writer.writerow(['link', 'files', 'total_bytes', 'workflow', 'trial',
                             'warmup', 'seconds', 'MiB_per_second', 'after_approval_seconds',
                             'additional_sync_seconds', 'layout', 'verified'])
            for r in rows:
                writer.writerow([r['profile'], r['files'], r['bytes'], NAMES[r['tool']],
                                 r['trial'], r['trial'] == 0, r['seconds'],
                                 round(r['bytes'] / MIB / r['seconds'], 3),
                                 r.get('after_approval'), r.get('sync'), r['layout'], r['verified']])
    for mode in (['exit'] if args.tv else ['exit', 'sync', 'accepted']):
        print({'exit': '### Delivery time in seconds', 'sync': '### Delivery plus file sync in seconds',
               'accepted': '### Speed after approval in MiB/s'}[mode])
        print('\n| Workflow | ' + ' | '.join(s[3] for s in SHAPES) + ' |')
        print('|---|' + '---:|' * len(SHAPES))
        for name in names:
            values = []
            for link, count, size, _ in SHAPES:
                measured = [r for i, r in groups[link, count, size, name].items() if i]
                if mode == 'accepted':
                    if measured[0]['after_approval'] is not None:
                        rate = size / MIB / median(r['after_approval'] for r in measured)
                        values.append(f'{rate:.1f}')
                else:
                    value = median(r['seconds'] + (r['sync'] if mode == 'sync' else 0)
                                   for r in measured)
                    values.append(f'{value:.3f}')
            if values:
                print('| ' + NAMES[name] + ' | ' + ' | '.join(values) + ' |')
        print()


if __name__ == '__main__':
    main()
