"""Draw static GitHub charts using the same records as the README table."""
import csv
from hashlib import sha256
from html import escape
from itertools import groupby
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
WHITE, MUTED = '#f2f6ff', '#b0c4df'
GREEN, BLUE, ORANGE = '#49e4c5', '#99a6ff', '#ffb38a'


def canvas(height, title, subtitle):
    return [f'<svg xmlns="http://www.w3.org/2000/svg" width="1000" height="{height}" '
            f'viewBox="0 0 1000 {height}" role="img" aria-labelledby="title desc">',
            f'<title id="title">{escape(title)}</title><desc id="desc">{escape(subtitle)}</desc>',
            '<rect width="100%" height="100%" rx="20" fill="#0b1428"/>',
            '<g font-family="Arial, Helvetica, sans-serif" fill="#f2f6ff">',
            label(34, 49, title, 30, WHITE, True), label(34, 82, subtitle, 19, MUTED)]


def label(x, y, text, size=19, color=WHITE, bold=False, end=False):
    anchor = 'end' if end else 'start'
    weight = 700 if bold else 400
    return (f'<text x="{x}" y="{y}" font-size="{size}" fill="{color}" '
            f'font-weight="{weight}" text-anchor="{anchor}">{escape(text)}</text>')


def bar(x, y, width, color):
    return (f'<rect x="{x:.2f}" y="{y - 14}" width="{width:.2f}" height="14" '
            f'rx="4" fill="{color}"/>')


def finish(parts):
    return '\n'.join(parts + ['</g>', '</svg>', ''])


def speed(records):
    parts = canvas(1104, 'Time saved through disk sync',
                   '1.2 preview vs 1.0.2   /   Five paired trials per row   /   Positive means less time')
    parts.extend([label(34, 127, 'Files × size', 18, MUTED),
                  label(299, 127, 'Slower', 17, ORANGE, True, True),
                  label(359, 127, '0', 17, MUTED),
                  label(389, 127, 'Faster', 17, GREEN, True),
                  label(966, 127, 'Saved', 18, MUTED, True, True)])
    y = 130
    for platform, rows in groupby(records, key=lambda row: row[0]):
        rows = list(rows)
        y += 34
        parts.append(label(34, y, platform, 21, WHITE, True))
        parts.append(f'<path d="M364 {y+7}v{len(rows)*32+1}" stroke="#879bb8"/>')
        for _, count, total, before, after, *_ in rows:
            size = total // count
            unit = f'{size//1048576} MiB' if size % 1048576 == 0 else f'{size//1024} KiB'
            delta = 100 * (1 - after / before)
            if not -20 <= delta <= 85:
                raise ValueError('Revisit the plotted range')
            color = GREEN if delta >= 0 else ORANGE
            y += 32
            parts.extend([label(34, y, f'{count} × {unit}', 19, MUTED),
                          bar(364 + min(0, delta * 5.9), y, abs(delta * 5.9), color),
                          label(966, y, f'{delta:+.2f}%', 19, color, True, True)])
        y += 7
    return finish(parts)


def recovery():
    data = (ROOT / 'docs/measurements/resume.csv').read_bytes().replace(b'\r\n', b'\n')
    if sha256(data).hexdigest() != '3f73658bff76fa28ba22c6a98b270ea925945fea4278229f6174df1d52f38f0f':
        raise ValueError('Unexpected resume trial data')
    parts = canvas(514, 'Which bytes survived a restart?',
                   '1.2 app code   /   One encrypted transfer per row   /   671,087,909 bytes per file')
    parts.extend([label(34, 128, 'Host', 18, MUTED), label(248, 128, 'Saved before exit', 18, GREEN, True),
                  label(552, 128, 'Completed after restart', 18, BLUE, True),
                  label(965, 128, 'Saved', 18, MUTED, True, True)])
    for i, row in enumerate(csv.DictReader(data.decode().splitlines())):
        saved, rest = int(row['saved_bytes']), int(row['resumed_bytes'])
        if not (0 < saved < saved + rest == int(row['equal_bytes']) == 671087909
                and row['source_sha256'] == row['received_sha256']
                and row['source_crc'] == row['received_crc']
                and row['one_bit_change_detected'] == 'True'):
            raise ValueError('Resume evidence failed validation')
        y = 169 + 35*i + 16*(i//3)
        w = 590 * saved / (saved + rest)
        if i % 3 == 0:
            parts.append(label(34, y, row['platform'], 20, WHITE, True))
        parts.extend([label(213, y, 'Cut ' + row['cut'], 17, MUTED, end=True),
                      bar(248, y, w, GREEN), bar(250+w, y, 590-w, BLUE),
                      label(965, y, f'{saved//1048576} MiB', 18, WHITE, end=True)])
    return finish(parts)


def sync_charts(records, write):
    for name, content in [('time-saved', speed(records)), ('resume', recovery())]:
        path = ROOT / 'docs/visuals' / (name + '.svg')
        if write:
            path.write_text(content, encoding='utf-8')
        elif path.read_text(encoding='utf-8') != content:
            raise ValueError(f'Stale chart: {path}')
