"""Audit one GitHub Actions run. Python 3.11+, standard library only."""
import csv
import hashlib
import itertools
import json
import math
from pathlib import Path
import re
import shutil
from statistics import median
import sys

M = 1 << 20
REPO = 'https://github.com/AppsForMac/Bytween'
LAN = [('uncapped', 1, 128*M), ('uncapped', 1, 512*M), ('uncapped', 128, 65536),
       ('uncapped', 4, 64*M), ('uncapped', 1, 1024*M),
       ('constrained', 1, 32*M), ('constrained', 32, 65536)]
DESK = [('loopback', 1, 8*M), ('loopback', 1, 64*M), ('loopback', 32, 2*M),
        ('loopback', 128, 65536), ('loopback', 1, 256*M)]
PHONE = {'warm': (1, M), 'medium': (1, 8*M), 'large': (1, 64*M), 'batch': (16, M//2),
         'batch64': (64, M//8), 'docs': (256, M//32), 'photos': (32, 2*M), 'big': (1, 256*M)}
GROUPS = {'compact': ['medium', 'batch', 'batch64', 'docs'], 'medium': ['large', 'photos'],
          'large': ['big']}
MODES = {'tls': 'Bytween', 'wireferry': 'WireFerry', 'stable': '1.0.2', 'shareme': 'ShareMe FTP'}
ENGINES = ['Bytween', 'stable', 'WireFerry', 'croc']
IOS = 'iOS simulator'
TV = 'Android TV'
DIAGNOSTICS = {'clear', 'tar-TCP'}


def check(condition, *context):
    if not condition:
        raise ValueError(context)


def audit(raw, sha):
    data = {}
    paths = []

    def rows(filename):
        paths.append(filename)
        for line in (raw / filename).read_text().splitlines():
            yield json.loads(line)

    storage = set(itertools.product([128, 1024], [1, 4], range(1, 6)))
    for r in rows('storage/storage.jsonl'):
        storage.remove((r['size_mib'], r['lanes'], r['trial']))
        check(r['commit'] == sha and r['verified'] is True and
              0 < r['submit_s'] <= r['synced_s'] < math.inf, 'storage')
    check(not storage, storage)

    def add(host, case, tool, trial, sec, synced, setup=None, cpu=None, rss=None):
        check(0 < sec < math.inf and (synced is None or sec <= synced < math.inf),
              'timing', host, case, tool)
        check((setup is None or 0 <= setup <= sec) and
              all(v is None or 0 <= v < math.inf for v in (cpu, rss)), 'sampling', host, case)
        if trial:
            trials = data.setdefault((host, case), {}).setdefault(tool, {})
            check(trial not in trials, 'duplicate', host, tool, case, trial)
            trials[trial] = dict(reported=sec, synced=synced, setup=setup,
                                after=None if setup is None else sec-setup,
                                flush=None if synced is None else synced-sec,
                                cpu=cpu, rss=None if rss is None else rss/M)

    for host, file, cases, engines, repeats in [
        ('Linux', 'linux/linux.jsonl', LAN, ENGINES + ['LocalSend'], 5),
        (TV, 'tv-evidence-true/tv.jsonl', LAN[4:5], ['Bytween', 'croc', *DIAGNOSTICS], 3),
        (TV, 'tv-evidence-false/tv.jsonl', LAN[:4]+LAN[5:], ['Bytween', 'croc', *DIAGNOSTICS], 3),
        ('Windows', 'metrics-Windows/desktop.jsonl', DESK, ENGINES, 5),
        ('macOS', 'metrics-macOS/desktop.jsonl', DESK, ENGINES, 5),
        (IOS, 'metrics-iOS/ios-candidate.jsonl', DESK[:-1], ['Bytween'], 5),
        (IOS, 'metrics-iOS/ios-stable.jsonl', DESK[:-1], ['stable'], 5),
    ]:
        expected = set(itertools.product(cases, engines, range(repeats+1)))
        for r in rows(file):
            n, i = r['files'], r['trial']
            setup = synced = cpu = rss = None
            if host in ('Linux', TV):
                tool, sec = r['tool'], r['seconds']
                case = r['profile'], n, r['bytes']//n
                check(n*case[2] == r['bytes'] and r['verified'] is True, file, case)
                check(r['layout'] == 'preserved' or
                      (tool == 'LocalSend' and n > 1 and r['layout'] == 'flat'), file, tool)
                if host == 'Linux':
                    synced = sec + r['sync']
                    if tool != 'croc':
                        setup = sec - r['after_approval']
            else:
                case = 'loopback', n, r['size']
                check(r['checked'] == n, file, case)
                if host == IOS:
                    tool, sec = engines[0], r['reported_us']/1e6
                    check(0 < r['probe_us'] <= r['approved_us'], file, case)
                    check(0 <= r.get('first_probe_timeout_us', 0) <= r['probe_us'], file, 'timeout')
                    synced, setup = sec+r['extra_sync_us']/1e6, r['approved_us']/1e6
                else:
                    tool, sec, synced, setup = r['engine'], r['reported'], r['synced'], r['setup']
                    check(r['commit'] == sha and r['sha256_ok'] is True and
                          r['platform'] == {'macOS': 'darwin', 'Windows': 'win32'}[host] and
                          abs(sec+r['external_sync']-synced) < 1e-6, file, tool)
                    cpu, rss = r.get('sampled_cpu_s'), r.get('sampled_rss_bytes')
            expected.remove((case, tool, i))
            if tool == 'Bytween' and host not in (TV, IOS):
                check(r['setup_us'] and setup is not None and
                      (r['native_ranges'] == 0 if host == 'Linux' and n == 32
                       else r['native_ranges'] > 0), file, case, 'worker trace')
            add(host, case, '1.0.2' if tool == 'stable' else tool, i, sec, synced, setup, cpu, rss)
        check(not expected, file, expected)

    fixtures = {}
    for group, cases in GROUPS.items():
        expected = set(itertools.product(cases, MODES, range(1, 6)))
        expected.update(('warm', mode, 0) for mode in MODES)
        for r in rows(f'android-{group}/samples.jsonl'):
            case, mode, i = r['case'], r['mode'], r['rep']
            expected.remove((case, mode, i))
            n, size = PHONE[case]
            digest = r['fixture_sha256']
            check(r['commit'] == sha and r['sha256_ok'] is True and r['files'] == n
                  and r['bytes'] == n*size and re.fullmatch('[0-9a-f]{64}', digest)
                  and fixtures.setdefault(case, digest) == digest, group, case, mode)
            if mode == 'shareme':
                check(r['ftp_mode'] == 'active' and r['ftp_completed'] == n and r['ftp_codes']
                      and set(r['ftp_codes']) <= {'226', '250'}, case, 'FTP')
            if mode == 'tls' and i:
                route = {'photos': {'workerBundle': 4}, 'medium': {'short': 4},
                         'large': {}, 'big': {}}.get(case, {'bundle': 4})
                check(r.get('worker_failures', []) == [], case, 'worker failure')
                check(r['uploads'] == route and r['baseline'] is False, case, 'route')
                check(r['workers'] == {'photos': 4, 'large': 4, 'big': 8}.get(case, 0),
                      case, 'workers')
            setup = r['ready_us']/1e6 if mode in ('tls', 'stable') else None
            add('Android', (group, n, size), MODES[mode], i, r['seconds'], r['synced_s'], setup)
        check(not expected, group, expected)
    return data, paths


def values(series, field):
    return [r[field] for r in series.values() if r[field] is not None]


def mid(series, field):
    v = values(series, field)
    return median(v) if len(v) == len(series) else None


def score(a, b, field):
    check(a.keys() == b.keys() and bool(a), 'unmatched trials')
    delta = mid(a, field)/mid(b, field) - 1
    wins = sum(x[field] < b[i][field] for i, x in a.items())
    return delta, wins


def workload(case):
    profile, n, size = case
    label = f'{n} × {size/M:g} MiB' if size >= M else f'{n} × {size//1024} KiB'
    return label + (' limited' if profile == 'constrained' else '')


def fmt(x):
    return 'n/a' if x is None else f'{x:.4f}'


def render(data, link, source, attempt):
    results, pairs, standings, losses = [], [], {}, []
    lines = []
    copies = transfers = 0
    for (host, case), tools in data.items():
        name = workload(case)
        own = tools['Bytween']
        field = 'reported' if host == TV else 'synced'
        for tool, series in tools.items():
            n = len(series)
            transfers += n
            copies += n*case[1]
            clocks = {k: mid(series, k) for k in own[1]}
            row = dict(host=host, profile=case[0], workload=name, engine=tool, trials=n,
                       **{k+'_s': clocks[k] for k in ('reported','synced','setup','after','flush')},
                       cpu_samples_with_value=len(values(series, 'cpu')), sampled_cpu_s=clocks['cpu'],
                       rss_samples_with_value=len(values(series, 'rss')), sampled_rss_MiB=clocks['rss'])
            for k in ('reported','synced'):
                if clocks[k] is not None:
                    v = values(series, k)
                    row.update({k+'_min_s': min(v), k+'_max_s': max(v),
                                k+'_MiB_s': case[1]*case[2]/M/clocks[k]})
            results.append(row)
            if tool == 'Bytween' or tool in DIAGNOSTICS:
                continue
            summary = standings.setdefault((host, tool), [0, 0, 0, 0, 0, 0])
            summary[0] += 1
            summary[1] += n
            pair = dict(host=host, workload=name, reference=tool, trials=n)
            for j, k in enumerate(('reported', 'synced')):
                if clocks[k] is None:
                    continue
                delta, wins = score(own, series, k)
                summary[2+j*2] += int(delta < 0)
                summary[3+j*2] += wins
                pair[k+'_difference_pct'] = delta*100
                if host != IOS:
                    pair[k+'_paired_wins'] = wins
            pairs.append(pair)
            delta = pair[field+'_difference_pct']/100
            if delta > 0:
                losses.append((mid(own, field)-clocks[field], host, name, tool, delta, case, own, series))
            lines.append(f'| {host} | {name} | {tool} | {fmt(mid(own,"reported"))} / {fmt(clocks["reported"])} '
                         f'| {fmt(mid(own,"synced"))} / {fmt(clocks["synced"])} | {delta:+.1%} |')
    intro = [
        'We build Bytween and ran this comparison ourselves on public GitHub-hosted runners.',
        f'[Exact source]({source}) · [Run and attempt history]({link}) · [Protocol]({source}/docs/benchmarks/merged-protocol.md)',
        f'This report uses attempt {attempt} and all {transfers} measured transfers '
        f'({copies:,} file copies including TV controls). Warm-ups are checked separately.',
    ]
    if attempt > 1:
        intro.append('**Retry involved. Review every earlier failure before sharing.** '
                     'Successful jobs may come from earlier attempts in this same run. '
                     'Failed jobs are not counted as completed trials.')
    table = ['Wins count strictly shorter medians. Parentheses show individual rounds won. '
             'A tie earns no win. Each comparison stays within one host and workload.',
             '| Platform | Compared with | At return | Including extra file sync |',
             '|---|---|---:|---:|']
    for (host, tool), (n, trials, r, rp, s, sp) in standings.items():
        def cell(count, paired):
            return f'{count}/{n}' + ('' if host == IOS else f' ({paired}/{trials})')
        table.append(f'| {host} | {tool} | {cell(r,rp)} | {cell(s,sp) if host != TV else "n/a"} |')
    if not any(tool == 'Blip' for host, tool in standings):
        table.append('| Linux | Blip | Unmeasured | Unmeasured |')
        intro.append('**Blip is unranked.** [Blip requires verified email sign-in](https://www.blip.net/security). '
                     'Our isolated Linux runner has no signed-in Blip endpoints. We need matched trials '
                     'that distinguish direct transfers from relayed ones before comparing speeds.')
    # Always explain this example. A fresh CLI launch can dominate a tiny transfer.
    small = data['Linux', ('uncapped', 128, 65536)]
    def split(engine):
        a = small[engine]
        return (f'{engine} took {mid(a,"reported"):.3f} s at return '
                f'(range {min(values(a,"reported")):.3f} to {max(values(a,"reported")):.3f} s), '
                f'{mid(a,"setup"):.3f} s to the prompt and {mid(a,"after"):.3f} s after approval.')
    example = ('**128 files on Linux.** ' + split('Bytween') + ' ' + split('LocalSend') +
               ' Each batch had one automatic approval. Phase medians may not add up.')
    notes = [
        'Five trials per workload, three on Android TV. These are small samples on virtual hosts. '
        'They cannot predict home Wi-Fi speed, battery use or performance on physical devices.',
        'Linux times include fresh sender launch and automated approval where offered. '
        'LocalSend CLI discovery counts here and folder paths can be flattened. '
        'The time after approval includes finalization. '
        'We did not time already-open graphical apps.', example,
        'WireFerry used its benchmark peer or Rust API. croc used a local relay. '
        'ShareMe used an already logged-in, unencrypted FTP session. '
        'The iOS simulator compares sequential debug builds of Bytween only. '
        'TV has no extra sync measurement. No result for Quick Share or AirDrop.',
    ]
    todo = []
    seen = set()
    for gap, host, name, tool, delta, case, ours, other in sorted(losses, key=lambda x: -x[0]):
        if host in seen:
            continue
        seen.add(host)
        phase = 'reported'
        if mid(ours, 'setup') is not None and mid(other, 'setup') is not None:
            phase = max(('setup', 'after', 'flush'), key=lambda k: mid(ours,k)-mid(other,k))
        action = {'setup': 'Trace discovery, connection and identity checks separately.',
                  'after': 'Measure file-open, write and checkpoint waits separately.' if case[1]>1
                  else 'Profile encrypted streaming and disk waits after approval.',
                  'flush': 'Trace pending writes at return and keep all durability checks.',
                  'reported': 'Instrument startup, transfer and completion separately on this host.'}[phase]
        todo.append(f'- **{host}, {name}** took {gap:.3f} s longer than {tool} ({delta:.1%}). {action}')
    if not todo:
        todo.append('Repeat independently on fresh runners and physical devices before drawing broader conclusions.')
    focus = ['### What to test next', 'Largest median time deficit per platform, including the previous release. '
             'These are hypotheses. Overlapping phases and host load can affect timings.', '\n'.join(todo)]
    common = intro + [table[0], '\n'.join(table[1:])] + notes
    github = ['# Bytween transfer results'] + common + [
        '### Every comparison',
        'Median seconds, Bytween first. Positive differences mean Bytween took longer. '
        'The percentage uses time through file sync where available and return time on TV.',
        '\n'.join(['| Platform | Files × size | Reference | Return | With sync | Difference |',
                   '|---|---|---|---:|---:|---:|', *lines]),
        'The review archive contains every measured range, throughput, timing splits, sampled desktop CPU '
        'and memory, paired wins and raw records. Sampled resource use can miss short-lived processes.'
    ] + focus
    reddit = ['# How Bytween compared with other transfer tools on hosted runners'] + common + focus
    return results, pairs, '\n\n'.join(github)+'\n', '\n\n'.join(reddit)+'\n'


def main(raw, out, sha, run, attempt):
    check(re.fullmatch('[0-9a-f]{40}', sha) and run.isdecimal() and int(attempt) >= 1, 'provenance')
    data, paths = audit(raw, sha)
    results, pairs, github, reddit = render(data, f'{REPO}/actions/runs/{run}',
                                           f'{REPO}/tree/{sha}', int(attempt))
    retries = []
    for build in ('candidate', 'stable'):
        for line in (raw/'metrics-iOS'/f'ios-{build}.jsonl').read_text().splitlines():
            r = json.loads(line)
            if r.get('first_probe_timeout_us'):
                trial = f"trial {r['trial']}" if r['trial'] else 'warm-up'
                retries.append(f"{build} {r['files']} × {r['size']} bytes, {trial} "
                               f"({r['first_probe_timeout_us']/1e6:.3f} s before retry)")
    disclosure = ('\nBoth iOS simulator builds allowed one reconnect on a device probe timeout. '
                  'The original attempt stayed on the clock. '
                  + ('Recorded retries include ' + ', '.join(retries) + '.' if retries else
                     'No retry was recorded.') + '\n')
    github += disclosure
    reddit += disclosure
    out.mkdir(parents=True, exist_ok=False)
    for file, rows in [('measurements.csv', results), ('comparisons.csv', pairs)]:
        with (out/file).open('w', newline='') as f:
            writer = csv.DictWriter(f, fieldnames=list(dict.fromkeys(k for r in rows for k in r)))
            writer.writeheader()
            writer.writerows(rows)
    for path in paths:
        dest = out/'raw'/path
        dest.parent.mkdir(exist_ok=True, parents=True)
        shutil.copyfile(raw/path, dest)
    (out/'GitHub.md').write_text(github)
    (out/'Reddit.md').write_text(reddit)
    shutil.copyfile(__file__, out/'merged_report.py')
    (out/'REPLAY.txt').write_text(f'python3 merged_report.py raw replay {sha} {run} {attempt}\n')
    hashes = [f'{hashlib.sha256(p.read_bytes()).hexdigest()}  {p.relative_to(out)}'
              for p in sorted(out.rglob('*')) if p.is_file()]
    (out/'SHA256SUMS').write_text('\n'.join(hashes)+'\n')


if __name__ == '__main__':
    main(Path(sys.argv[1]), Path(sys.argv[2]), *sys.argv[3:])
