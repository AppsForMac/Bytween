"""Recompute the README's historical, within-project timings using Python 3.9+."""
import argparse
from collections import defaultdict
from hashlib import sha256
import json
from math import isfinite
from pathlib import Path
from statistics import median
from zipfile import ZipFile

ROOT = Path(__file__).resolve().parents[1]
DATA = ROOT / 'docs/measurements'
SOURCES = {'linux': 7, 'metrics-macOS': 5, 'metrics-Windows': 5,
           'android-compact': 4, 'android-medium': 2}
START = '<!-- measurements:start -->'
END = '<!-- measurements:end -->'
MIB = 1024 ** 2


def check(condition, message):
    if not condition:
        raise ValueError(message)


def engine(row):
    return row.get('tool', row.get('engine', row.get('mode')))


def read_samples(name, source, archives):
    data = (DATA / (name + '.jsonl')).read_bytes()
    check(sha256(data).hexdigest() == source['subset_sha256'], name + ' data changed')
    if archives:
        path = archives / (str(source['artifact_id']) + '.zip')
        check(sha256(path.read_bytes()).hexdigest() == source['archive_sha256'],
              name + ' archive digest mismatch')
        with ZipFile(path) as archive:
            raw = archive.read(source['member'])
        check(sha256(raw).hexdigest() == source['original_sha256'], name + ' raw log mismatch')
        selected = b''.join(line for line in raw.splitlines(keepends=True)
                            if engine(json.loads(line)) in ('Bytween', 'stable', 'tls'))
        check(data == selected, name + ' incomplete or altered sample selection')
    return map(json.loads, data.splitlines())


def measure(name, samples, commit):
    phone = name.startswith('android-')
    groups = defaultdict(dict)
    for r in samples:
        stable = engine(r) == 'stable'
        check(stable or engine(r) == ('tls' if phone else 'Bytween'), 'Unknown engine')
        n = r['files']
        if name != 'linux':
            check(r['commit'] == commit and r['sha256_ok'] is True, 'Commit or file check failed')
        if phone:
            trial, size, label = r['rep'], r['bytes'], 'Android emulator'
            elapsed, total = r['seconds'], r['synced_s']
            check(r['baseline'] is stable and (r['case'] == 'warm') == (trial == 0),
                  'Invalid warm-up or baseline')
            if not stable:
                check(r['worker_failures'] == [] and
                      r['workers'] == (4 if r['case'] in ('photos', 'large') else 0),
                      'Unexpected worker count or failure')
        elif name == 'linux':
            trial, size = r['trial'], r['bytes']
            label = {'constrained': 'Linux limited', 'uncapped': 'Linux'}[r['profile']]
            elapsed = r['seconds']
            total = elapsed + r['sync']
            check(r['verified'] is True and r['layout'] == 'preserved', 'File verification failed')
        else:
            trial, size = r['trial'], n * r['size']
            label = {'darwin': 'macOS', 'win32': 'Windows'}[r['platform']]
            elapsed, total = r['reported'], r['synced']
            check(name == 'metrics-' + label and r['checked'] == n and
                  total == elapsed + r['external_sync'], 'Invalid desktop sample')
        check(n > 0 and size > 0 and size % n == 0 and 0 < elapsed <= total and isfinite(total),
              'Invalid workload or timing')
        block = groups[label, n, size]
        check((trial, stable) not in block, 'Duplicate trial')
        block[trial, stable] = (elapsed, total, r.get('fixture_sha256'))

    if phone:
        warm = groups.pop(('Android emulator', 1, MIB))
        check(set(warm) == {(0, True), (0, False)} and
              warm[0, True][2] == warm[0, False][2], 'Unmatched warm-up')
    check(len(groups) == SOURCES[name], 'Missing workload')
    results = []
    for key, rows in sorted(groups.items()):
        check(set(rows) == {(i, v) for i in range(int(phone), 6) for v in (True, False)},
              'Incomplete trial block')
        if phone:
            check(len({v[2] for v in rows.values()}) == 1 and rows[1, True][2],
                  'Fixture mismatch')
        def timings(stable, column):
            return [rows[i, stable][column] for i in range(1, 6)]
        old, new = (timings(v, 1) for v in (True, False))
        results.append((*key, median(old), median(new), sum(a < b for a, b in zip(new, old)),
                        median(timings(True, 0)), median(timings(False, 0))))
    return results


def results_for(archives=None):
    manifest = json.loads((DATA / 'sources.json').read_text())
    check(set(manifest['archives']) == set(SOURCES), 'Unexpected archive list')
    results = []
    for name in SOURCES:
        samples = read_samples(name, manifest['archives'][name], archives)
        results.extend(measure(name, samples, manifest['preview']))
    check(len(set(row[:3] for row in results)) == 23, 'Duplicate or missing workload')
    return results


def render(archives=None, *, records=None):
    results = results_for(archives) if records is None else records

    def wins(rows):
        return sum(row[4] < row[3] for row in rows)
    lines = [START, '', f"The preview took less time through disk sync in **{wins(results[:17])} "
             f"of 17 desktop workloads** and **{wins(results[17:])} of 6 completed Android emulator "
             "workloads**. Each workload counts once.", '',
             '<details>', '<summary>All 23 completed comparisons, including slowdowns</summary>', '',
             '| Environment | Files × size | 1.0.2 sync (s) | Preview sync (s) | Time saved | Faster pairs | Return (s), old → preview |',
             '| --- | --- | ---: | ---: | ---: | ---: | ---: |']
    for label, n, size, old, new, pairs, old_return, new_return in results:
        per_file = size // n
        amount = f'{per_file // MIB} MiB' if per_file % MIB == 0 else f'{per_file // 1024} KiB'
        lines.append(f'| {label} | {n} × {amount} | {old:.4f} | {new:.4f} | '
                     f'{100 * (1 - new / old):+.2f}% | {pairs}/5 | {old_return:.4f} → {new_return:.4f} |')
    lines.extend(['', '</details>', '', END])
    return '\n'.join(lines)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--archives', type=Path, help='also verify original GitHub artifact ZIPs')
    options = parser.add_mutually_exclusive_group()
    options.add_argument('--write', action='store_true', help='regenerate the marked README section')
    options.add_argument('--check', action='store_true', help='fail if README timings differ')
    args = parser.parse_args()
    records = results_for(args.archives)
    output = render(records=records)
    if args.check or args.write:
        from readme_charts import sync_charts
        sync_charts(records, args.write)
        path = ROOT / 'README.md'
        doc = path.read_text(encoding='utf-8')
        check(doc.count(START) == doc.count(END) == 1 and doc.index(START) < doc.index(END),
              'Invalid README markers')
        updated = doc[:doc.index(START)] + output + doc[doc.index(END) + len(END):]
        if args.check:
            check(doc == updated, 'README measurements are stale')
        else:
            path.write_text(updated, encoding='utf-8')
        print('Verified 230 timed transfers and 38 warm-ups across five logs.')
    else:
        print(output)
