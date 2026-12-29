"""Restart both encrypted peers and independently check every recovered byte."""
import hashlib
import json
import os
from pathlib import Path
import platform
import subprocess
import sys
import tempfile
import zlib

MIB = 1 << 20
SIZE = 640 * MIB - 731  # Include a final range that is not block aligned.
CHUNK = 32 * MIB
# Up to eight writes can share one durable save. Even at the last cut,
# 11 earlier replies plus 8 in flight cannot finish all 20 ranges.
CUTS = (1, 6, 12)
ALL = set(range(0, SIZE, CHUNK))


def check(ok, detail):
    if not ok:
        raise RuntimeError(detail)


def blocks():
    for offset in range(0, SIZE, MIB):
        seed = b'bytween-resume-v1/' + offset.to_bytes(8, 'big')
        yield hashlib.shake_256(seed).digest(min(MIB, SIZE - offset))


def checksum(data):
    sha, crc, size = hashlib.sha256(), 0, 0
    for block in data:
        sha.update(block)
        crc = zlib.crc32(block, crc)
        size += len(block)
    return dict(bytes=size, crc32=f'{crc:08x}', sha256=sha.hexdigest())


def read_blocks(file):
    return iter(lambda: file.read(MIB), b'')


def verify(row, expected):
    check(row['original'] == row['received'] == expected and
          row['equalBytes'] == SIZE, 'Content mismatch')
    check(row['changedByte']['sha256'] != expected['sha256'] and
          row['changedByte']['crc32'] != expected['crc32'] and
          row['changedByte']['bytes'] == SIZE, 'Missed one-bit change')
    before, after = row['before'], row['after']
    check(before['offers'] == 1 and after['offers'] == 0 and
          not before['failures'] and not after['failures'], 'Offer or worker error')
    saved = set(after['saved'])
    check(len(saved) == len(after['saved']) and set() < saved < ALL,
          'Invalid saved ranges')
    for trace in (before, after):
        starts = set()
        for offset, size, parts, worker, flush, journal in trace['ranges']:
            check(offset in ALL and offset not in starts and
                  size == min(SIZE - offset, CHUNK) and parts > 0 and
                  min(worker, flush, journal) >= 0, 'Invalid range')
            starts.add(offset)
        if trace is before:
            # A journal flush may cover more than one completion callback.
            check(len(starts) == row['cut'] and starts <= saved, 'Lost checkpoint')
        else:
            check(starts == ALL - saved and after['elapsedUs'] > 0,
                  'Restart skipped or repeated a saved range')
            check(after['workers'] == 2 * sum(r[2] for r in trace['ranges']),
                  'Unexpected native sender/receiver count')


def trial(binary, root, cut):
    source = root / 'payload.bin'
    with source.open('xb') as file:
        for block in blocks():
            file.write(block)
    with source.open('rb') as file:
        original = checksum(read_blocks(file))
    for arg, code in [(cut, 73), (0, 0)]:
        result = subprocess.run([binary, str(arg)], cwd=root, timeout=150,
                                env={**os.environ, 'BYTWEEN_RESUME_LAB': '1'})
        check(result.returncode == code, f'Phase {arg} exited {result.returncode}')
    target, = (root / 'inbox').glob('*/payload.bin')
    with target.open('rb') as file:
        received = checksum(read_blocks(file))
    count = 0
    with source.open('rb') as a, target.open('rb') as b:
        for block in read_blocks(a):
            check(block == b.read(len(block)), f'Different block at {count}')
            count += len(block)
        check(not b.read(1), 'Unexpected trailing bytes')
    # Negative control on a stream in memory. Leave the verified file untouched.
    with target.open('rb') as file:
        def changed():
            yield bytes([file.read(1)[0] ^ 1])
            yield from read_blocks(file)
        negative = checksum(changed())
    return dict(cut=cut, original=original, received=received, equalBytes=count,
                changedByte=negative, before=json.loads((root / 'cut.json').read_text()),
                after=json.loads((root / 'resume.json').read_text()))


def run(binary, output):
    expected = checksum(blocks())
    sha = subprocess.check_output(['git', 'rev-parse', 'HEAD'], text=True).strip()
    with output.open('w', encoding='utf-8') as out:
        for cut in CUTS:
            with tempfile.TemporaryDirectory() as folder:
                row = trial(binary, Path(folder), cut)
                row.update(commit=sha, system=platform.system(), arch=platform.machine())
                print(json.dumps(row), file=out, flush=True)
                verify(row, expected)
                resumed = sum(r[1] for r in row['after']['ranges'])
                print(f'PASS cut {cut}, saved {SIZE-resumed}, resumed {resumed} bytes '
                      f'in {row["after"]["elapsedUs"]} us, {expected}', flush=True)


if __name__ == '__main__':
    run(Path(sys.argv[1]).resolve(strict=True), Path(sys.argv[2]))
