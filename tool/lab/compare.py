"""Two isolated network stacks on one disposable Ubuntu runner."""
import hashlib
import json
import os
from pathlib import Path
import pty
import random
import shutil
import subprocess as sp
import sys
import termios
import threading
import time

BIN = Path(sys.argv[1])
IP = '10.71.0.2'
MIB = 1024**2
CLOCK = time.perf_counter
WORK = Path.cwd()
PEER = str(BIN / 'peer')
LS = str(BIN / 'ls-cli')
SSH = f'ssh -F {WORK}/ssh.conf'
RX = Path('rx-files')
TOOLS = ('Bytween', 'LocalSend', 'SCP', 'rsync')


def check(ok, message):
    if not ok:
        raise RuntimeError(message)


def endpoint(side, *cmd):
    # Only the namespace switch needs privilege. The clients run as the runner.
    return ['sudo', '-n', 'ip', 'netns', 'exec', 'bt-' + side, 'setpriv',
            '--reuid', str(os.getuid()), '--regid', str(os.getgid()), '--clear-groups',
            'env', 'BYTWEEN_LAB=isolated', 'TERM=xterm-256color',
            f'HOME={WORK}/{side}', f'XDG_CONFIG_HOME={WORK}/{side}/config', *cmd]


def shape(*args):
    for side in ('tx', 'rx'):
        tc = ['sudo', 'ip', 'netns', 'exec', 'bt-' + side, 'tc']
        sp.run([*tc, 'qdisc', 'replace', 'dev', 'lab' + side, 'root', 'netem', *args], check=True)
        sp.run([*tc, 'qdisc', 'show', 'dev', 'lab' + side], check=True)


class Receiver:
    """Drive only the official approval prompt, on the two-peer test cable."""
    def __init__(self, *cmd):
        self.answer = b'y'
        self.approved = None
        self.tail = b''
        self.ready = threading.Event()
        master, slave = pty.openpty()
        termios.tcsetwinsize(slave, (50, 160))
        self.proc = sp.Popen(endpoint('rx', *cmd), stdin=slave, stdout=slave, stderr=slave)
        os.close(slave)
        self.fd = master
        threading.Thread(target=self.read, daemon=True).start()

    def read(self):
        buf = b''
        while True:
            try:
                chunk = os.read(self.fd, 8192)
            except OSError:
                break
            if not chunk:
                break
            self.tail = (self.tail + chunk)[-1200:]
            buf = (buf + chunk)[-4096:]
            if b'Ready' in buf:
                self.ready.set()
            if b'Accept? Y/N' in buf:
                buf = b''
                self.approved = CLOCK()
                os.write(self.fd, self.answer + b'\n')


def digest_tree(root):
    return {str(f.relative_to(root)): hashlib.file_digest(f.open('rb'), 'sha256').hexdigest()
            for f in sorted(root.rglob('*')) if f.is_file()}


def source(count, size):
    path = Path('src')
    if path.exists():
        shutil.rmtree(path)
    path.mkdir()
    rng = random.Random(710)
    for i in range(count):
        file = path / ('blob.bin' if count == 1 else f'tree/d{i % 4}/f{i:03}.bin')
        file.parent.mkdir(exist_ok=True, parents=True)
        with file.open('wb') as out:
            for offset in range(0, size, MIB):
                out.write(rng.randbytes(min(MIB, size - offset)))
    return next(path.iterdir()), digest_tree(path)


def destination(tool):
    if tool != 'Bytween':
        return Path(tool)
    batches = [p for p in RX.iterdir() if p.is_dir() and p.name != '.incoming']
    check(len(batches) == 1, f'Expected one batch, found {len(batches)}')
    return batches[0]


def verify(tool, expected):
    dest = destination(tool)
    actual = digest_tree(dest)
    layout = 'preserved'
    if tool == 'LocalSend' and actual != expected and len(expected) > 1:
        # The v1.19.1 CLI receiver strips directories. Require unique basenames
        # and an exact mapping of each one to its original file digest.
        flat = {Path(k).name: v for k, v in expected.items()}
        check(len(flat) == len(expected) and flat == actual, 'LocalSend: name or SHA-256 mismatch')
        layout = 'flat'
    else:
        check(actual == expected, f'{tool}: file tree or SHA-256 mismatch')
    shutil.rmtree(dest)
    if tool != 'Bytween':
        dest.mkdir()
    return layout


def transfer(tool, path, expected):
    dest = f'{IP}:{WORK}/{tool}/'
    commands = {
        'Bytween': [PEER, 'send', path],
        'LocalSend': [LS, '--alias', 'Source', 'send', '--to', IP, path],
        'SCP': ['scp', '-F', 'ssh.conf', '-r', path, dest],
        'rsync': ['rsync', '-r', '-e', SSH, path, dest],
    }
    receiver = receivers.get(tool)
    if receiver:
        receiver.approved = None
    command = endpoint('tx', *commands[tool])
    start = CLOCK()
    proc = sp.run(command, capture_output=True, timeout=90)
    end = CLOCK()
    if proc.returncode or (receiver and not receiver.approved):
        if receiver:
            print(receiver.tail)
        raise RuntimeError(f'{tool}: {proc.stdout[-800:]!r} {proc.stderr[-800:]!r}')
    layout = verify(tool, expected)
    return round(end - start, 6), round(end - receiver.approved, 6) if receiver else None, layout


def network_checks():
    path, expected = source(1, MIB)
    bt = receivers['Bytween']
    sp.run(endpoint('tx', PEER, 'mismatch'), check=True, timeout=10)
    bt.answer = b'n'
    sp.run(endpoint('tx', PEER, 'decline', path), check=True, timeout=10)
    bt.answer = b'y'
    check(not digest_tree(RX), 'Unexpected received files after rejection')
    print('PASS identity change and declined send')
    shape('loss', '100%')
    start = CLOCK()
    sp.run(endpoint('tx', PEER, 'blocked'), check=True, timeout=12)
    check(not digest_tree(RX), 'Received data during isolation')
    print('PASS isolation, probe failure in %.3f s' % (CLOCK() - start))
    shape('delay', '10ms', 'rate', '100mbit')
    transfer('Bytween', path, expected)
    print('PASS reconnect and hash check')
    # Abrupt sender interruption after a checkpoint, then reload its journal.
    path, expected = source(1, 32 * MIB)
    proc = sp.Popen(endpoint('tx', PEER, 'interrupt', path))
    deadline = CLOCK() + 15
    while CLOCK() < deadline and proc.poll() is None:
        if any(f.stat().st_size >= 8 * MIB for f in RX.rglob('blob.bin')):
            break
        time.sleep(.02)
    else:
        raise RuntimeError('No partial file observed')
    sender_pid = int(Path('sender.pid').read_text())
    check(Path(f'/proc/{sender_pid}/exe').resolve() == Path(PEER), 'Unexpected process')
    os.kill(sender_pid, 9)
    check(proc.wait(timeout=10) != 0, 'Sender did not stop')
    check(all(p.name == '.incoming' for p in RX.iterdir()), 'Partial published')
    time.sleep(.5)
    sp.run(endpoint('tx', PEER, 'resume'), check=True, timeout=30)
    verify('Bytween', expected)
    print('PASS stopped sender, hidden partial, journal restart and full SHA-256')


def compare(profile, count, size):
    path, expected = source(count, size)
    print('Fixture', profile, count, size, hashlib.sha256(
        json.dumps(expected, sort_keys=True).encode()).hexdigest())
    for i in range(6):
        for tool in TOOLS[i % 4:] + TOOLS[:i % 4]:
            elapsed, accepted, layout = transfer(tool, path, expected)
            row = dict(profile=profile, files=count, bytes=count * size, trial=i,
                       tool=tool, seconds=elapsed, after_approval=accepted, verified=True, layout=layout)
            print('SAMPLE', json.dumps(row, separators=(',', ':')))


for directory in ('tx', 'rx', 'LocalSend', 'SCP', 'rsync'):
    Path(directory).mkdir()
sp.run(endpoint('tx', 'ssh', '-F', 'ssh.conf', IP, 'true'), check=True, timeout=10)
observer = sp.Popen(endpoint('rx', PEER, 'observe'), stdout=sp.PIPE, text=True)
check(observer.stdout.readline().strip() == 'Listening', 'Discovery observer failed')
sp.run(endpoint('tx', PEER, 'announce'), check=True, timeout=10)
announcement = observer.communicate(timeout=12)[0].strip()
print(announcement or 'No discovery broadcast observed, continuing with explicit addresses')
receivers = {'Bytween': Receiver(PEER, 'receive')}
check(receivers['Bytween'].ready.wait(10), receivers['Bytween'].tail)
receivers['LocalSend'] = Receiver(LS, '--alias', 'Target', '--destination', str(WORK / 'LocalSend'))
time.sleep(1)
check(receivers['LocalSend'].proc.poll() is None, receivers['LocalSend'].tail)
compare('uncapped', 1, 128 * MIB)
compare('uncapped', 128, 65536)
network_checks()
shape('delay', '10ms', 'rate', '100mbit', 'loss', '0.1%')
compare('constrained', 1, 32 * MIB)
compare('constrained', 32, 65536)
for side in ('tx', 'rx'):
    sp.run(['sudo', 'ip', 'netns', 'exec', 'bt-' + side, 'tc', '-s',
            'qdisc', 'show', 'dev', 'lab' + side], check=True)
check(observer.returncode == 0 and 'parsed=true' in announcement,
      'Expected the receiver to parse the live broadcast')
