"""Two isolated network stacks on one disposable Ubuntu runner."""
import hashlib
import json
import os
from pathlib import Path
import pty
import random
import shutil
import secrets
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
OLD = str(BIN / 'legacy')
CROC = str(BIN / 'croc')
TOOLS = ('Bytween', 'Bytween-1.0', 'LocalSend', 'SCP', 'rsync', 'tar-SSH', 'rclone', 'croc')
BT = {'Bytween', 'Bytween-1.0', 'old-tx', 'old-rx'}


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
            self.tail = (self.tail + chunk)[-4096:]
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


def source(count, size, seed=710):
    path = Path('src')
    if path.exists():
        shutil.rmtree(path)
    path.mkdir()
    rng = random.Random(seed)
    for i in range(count):
        file = path / ('blob.bin' if count == 1 else f'tree/d{i % 4}/f{i:03}.bin')
        file.parent.mkdir(exist_ok=True, parents=True)
        with file.open('wb') as out:
            for offset in range(0, size, MIB):
                out.write(rng.randbytes(min(MIB, size - offset)))
    return next(path.iterdir()), digest_tree(path)


def destination(tool):
    if tool == 'WireFerry':
        return Path(tool) / 'Sender'
    if tool == 'stable':
        root=Path('old-files')
        batches=[p for p in root.iterdir() if p.is_dir() and p.name!='.incoming']
        check(len(batches)==1,'stable batch missing')
        return batches[0]
    if tool not in BT:
        return Path(tool)
    root = Path('old-files') if tool in ('Bytween-1.0','previous', 'old-rx') else RX
    batches = [p for p in root.iterdir() if p.is_dir() and p.name != '.incoming']
    check(len(batches) == 1, f'Expected one batch, found {len(batches)}')
    return batches[0]


def verify(tool, expected):
    dest = destination(tool)
    if os.getenv('LANE_TEST'):
        # Same completion boundary across workflows, without changing the
        # reported foreground timer. Excludes directory lookup and hashing.
        files = [p for p in dest.rglob('*') if p.is_file()]
        begin = CLOCK()
        for file in files:
            with file.open('rb') as received:
                os.fsync(received.fileno())
        verify.sync = round(CLOCK()-begin,6)
    if os.getenv('BYTWEEN_STORE'):
        start = CLOCK()
        with (dest / 'blob.bin').open('rb') as received:
            os.fsync(received.fileno())
        verify.sync = CLOCK() - start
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
    if tool not in BT:
        dest.mkdir()
    return layout


def croc_copy(path):
    # Dedicated relay in the receiving namespace. No internet route.
    opts = ['CROC_SECRET=' + secrets.token_hex(16), CROC, '--relay', IP + ':9009',
            '--relay6', '', '--no-compress', '--yes', '--disable-clipboard',
            '--ignore-stdin', '--no-update-check']
    send = endpoint('tx', *opts, 'send', '--no-local', '--transport', 'relay', path.name)
    get = endpoint('rx', *opts)
    start = CLOCK()
    with sp.Popen(send, cwd=path.parent, stdout=sp.DEVNULL, stderr=sp.DEVNULL) as proc:
        try:
            result = sp.run(get, cwd='croc', capture_output=True, timeout=60)
            check(result.returncode == 0, f'croc receive failed: {result.stderr[-350:]!r}')
            check(proc.wait(timeout=15) == 0, 'croc send failed')
        finally:
            if proc.poll() is None:
                proc.kill()
    return CLOCK() - start


def startup_details(setup, launch, output):
    # Capture after verification. A PTY can split a line across reads.
    # An offer is printed only after the approval prompt has been answered.
    setup['launch'] = setup.pop('mainAt') - launch
    lines = [line.split() for line in output.splitlines()]
    offer, = [fields[1:] for fields in lines if fields[:1] == [b'OFFER_US']]
    setup['read'], setup['verify'], setup['prepare'] = map(int, offer)
    layouts = [fields[1:] for fields in lines if fields[:1] == [b'LAYOUT_US']]
    if layouts:
        layout, = layouts
        setup['layoutBytes'], setup['layoutMode'], setup['layoutUs'] = map(int, layout)
    return [list(map(int, fields[1:])) for fields in lines if fields[:1] == [b'RANGE_US']]


def transfer(tool, path, expected, *, blocked=False):
    # Reset before any fast return, including croc's separate command.
    transfer.setup_us = None
    transfer.native_ranges = 0
    dest = f'{IP}:{WORK}/{tool}/'
    commands = {
        'Bytween': [PEER, 'send', path],
        'WireFerry': [str(BIN/'wireferry'), 'send', IP, '41817', path],
        'stable': [str(BIN/'stable/peer'), 'send', path, '--old'],
        'clear': [PEER, 'plain', path],
        'previous': [OLD, 'send', path, '--old'],
        'tar-TCP': ['bash','-o','pipefail','-c','tar -C src -cf - "$1" | socat -u - TCP:10.71.0.2:49200','tar',path.name],
        'Bytween-1.0': [OLD, 'send', path, '--old'],
        'old-tx': [OLD, 'send', path],
        'old-rx': [PEER, 'send', path, '--old'],
        'tar-SSH': ['bash', '-o', 'pipefail', '-c',
                    'tar -C src -cf - "$1" | ssh -F ssh.conf 10.71.0.2 tar -C "$2" -xf -',
                    'tar-SSH', path.name, WORK / tool],
        'rclone': ['rclone', '--config', '/dev/null', '--sftp-host', IP,
                   '--sftp-user', os.environ['USER'], '--sftp-key-file', WORK / 'client',
                   '--sftp-known-hosts-file', WORK / 'known_hosts',
                   'copy', 'src', f':sftp:{WORK}/rclone'],
        'LocalSend': [LS, '--alias', 'Source', 'send', '--to', IP, path],
        'SCP': ['scp', '-F', 'ssh.conf', '-r', path, dest],
        'rsync': ['rsync', '-r', '-e', SSH, path, dest],
    }
    if tool == 'croc':
        elapsed = croc_copy(path)
        return round(elapsed, 6), None, verify(tool, expected)
    if tool=='tar-TCP':
        listener=sp.Popen(endpoint('rx','socat','-u','TCP-LISTEN:49200,bind=10.71.0.2,reuseaddr','EXEC:tar -C tar-TCP -xf -'))
        time.sleep(.1)
    receiver = receivers.get(tool)
    if receiver:
        receiver.approved = None
    command = endpoint('tx', *commands[tool])
    trace = tool == 'Bytween' and os.getenv('SPEED_TEST')
    if trace:
        receiver.tail = b''
    launch = time.time_ns() // 1000
    start = CLOCK()
    proc = sp.run(command, capture_output=True, timeout=90)
    if tool=='tar-TCP':
        check(listener.wait(timeout=45)==0,'tar receive failed')
    end = CLOCK()
    if proc.returncode or (receiver and not receiver.approved):
        if receiver:
            print(receiver.tail)
        raise RuntimeError(f'{tool}: {proc.stdout[-800:]!r} {proc.stderr[-800:]!r}')
    layout = verify(tool, expected)
    if tool == 'Bytween':
        for line in proc.stdout.splitlines():
            if line.startswith(b'WORKERS OK '):
                transfer.native_ranges = int(line.split()[-1])
            if line.startswith(b'SETUP_US '):
                transfer.setup_us = json.loads(line.split(None, 1)[1])
    if trace:
        transfer.range_us = startup_details(transfer.setup_us, launch, receiver.tail)
    if os.getenv('SPEED_TEST') and tool == 'Bytween' and len(expected) == 128:
        check(b'WORKERS OK 4' in proc.stdout.splitlines(), 'Expected four native bundles')
    if os.getenv('LANE_TEST') and tool in ('Bytween','clear') and len(expected)==1 and path.stat().st_size>=24*MIB:
        check((b'WORKERS OK' in proc.stdout) != blocked, 'Unexpected worker state '+str(proc.stdout))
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
    path, expected = source(1, 48 * MIB)
    checkpoints = Path('rx-state/transfers')
    previous = set(checkpoints.glob('*.offsets'))
    proc = sp.Popen(endpoint('tx', PEER, 'interrupt', path))
    deadline = CLOCK() + 15
    while CLOCK() < deadline and proc.poll() is None:
        # A parallel write can extend a sparse file before any chunk is saved.
        if any(f.stat().st_size >= 16 for f in set(checkpoints.glob('*.offsets')) - previous):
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
    try:
        sp.run(endpoint('tx', PEER, 'resume'), check=True, timeout=30)
    except Exception:
        print('Receiver after interruption',bt.proc.poll(),bt.tail)
        raise
    verify('Bytween', expected)
    print('PASS stopped sender, hidden partial, journal restart and full SHA-256')


def compare(profile, count, size):
    path, expected = source(count, size)
    print('Fixture', profile, count, size, hashlib.sha256(
        json.dumps(expected, sort_keys=True).encode()).hexdigest())
    for i in range(6):
        start = (3 * i) % len(TOOLS)
        for tool in TOOLS[start:] + TOOLS[:start]:
            elapsed, accepted, layout = transfer(tool, path, expected)
            row = dict(profile=profile, files=count, bytes=count * size, trial=i,
                       tool=tool, seconds=elapsed, after_approval=accepted, verified=True, layout=layout)
            if os.getenv('LANE_TEST'):
                row['sync']=verify.sync
            if transfer.setup_us:
                row['setup_us'] = transfer.setup_us
            if os.getenv('SPEED_TEST') and tool == 'Bytween':
                check(transfer.setup_us is not None, 'Missing setup trace')
                row['native_ranges'] = transfer.native_ranges
                row['range_us'] = transfer.range_us
            print('SAMPLE', json.dumps(row, separators=(',', ':')))


if os.getenv('EXTENDED_LAB'):
    rival = os.environ['EXTENDED_LAB']
    check(rival in ('LocalSend', 'Syncthing') and os.getenv('LANE_TEST')
          and os.getenv('SPEED_TEST'), 'Invalid comparison')
    for directory in ('tx', 'rx'):
        Path(directory).mkdir()
    receivers = {'Bytween': Receiver(PEER, 'receive', '--trace-setup')}
    check(receivers['Bytween'].ready.wait(12), 'Receiver not ready')
    if rival == 'LocalSend':
        Path(rival).mkdir()
        receivers[rival] = Receiver(LS, '--alias', 'Target', '--destination', str(WORK / rival))
        time.sleep(2)
        check(receivers[rival].proc.poll() is None, 'CLI startup failed')
    else:
        from sync_peer import FolderPair
        pair = FolderPair(endpoint, str(BIN / 'syncthing'),
                          dict(tx='tcp://10.71.0.1:22000', rx='tcp://10.71.0.2:22000'))

    # Distinct deterministic bytes prevent reuse of a prior sync's blocks.
    # One warm-up and six measured pairs, three starts per tool per case.
    for case, (count, size) in enumerate([(1, 8*MIB), (1, 64*MIB), (128, 65536)]):
        for trial in range(7):
            seed = 710 + 10*case + trial
            path, expected = source(count, size, seed)
            if rival == 'Syncthing':
                shutil.copytree('src', 'pending')
                check(digest_tree(Path('pending')) == expected, 'Staging mismatch')
            order = ['Bytween', rival]
            if trial % 2:
                order.reverse()
            for pos, tool in enumerate(order):
                row = dict(tool=tool, trial=trial, position=pos, files=count, each=size,
                           seed=seed, sha256=expected, revision=os.environ['GITHUB_SHA'])
                if tool == 'Syncthing':
                    # A running sync service has no sender return time. Include
                    # the move into the share, immediate rescan and visibility.
                    dest, elapsed = pair.deliver(Path('pending'), 'batch'+str(seed), expected, size)
                    files = [dest / name for name in expected]
                    start = CLOCK()
                    for file in files:
                        with file.open('rb') as received:
                            os.fsync(received.fileno())
                    sync = CLOCK() - start
                    check(digest_tree(dest) == expected, 'Folder tree or hash mismatch')
                    row.update(visible=elapsed, sync=sync, layout='preserved')
                else:
                    elapsed, after, layout = transfer(tool, path, expected)
                    row.update(seconds=elapsed, after=after, sync=verify.sync, layout=layout)
                    if tool == 'Bytween':
                        row.update(setup=transfer.setup_us, ranges=transfer.range_us,
                                   workers=transfer.native_ranges)
                row['verified'] = True
                print('SAMPLE', json.dumps(row, separators=(',', ':')))
    sys.exit(0)


if os.getenv('SPEED_TEST'):
    TOOLS=('Bytween','WireFerry','stable','croc')
    BT.add('stable')
    for directory in ('tx','rx','croc','WireFerry'):
        Path(directory).mkdir()
    receivers={
        'Bytween':Receiver(PEER,'receive','--trace-setup'),
        'stable':Receiver(str(BIN/'stable/peer'),'receive','--old'),
        'WireFerry':Receiver(str(BIN/'wireferry'),'receive',IP,'41817',str(WORK/'WireFerry')),
    }
    for server in receivers.values():
        check(server.ready.wait(12),server.tail)
    relay=sp.Popen(endpoint('rx', CROC,'relay'),stdout=sp.DEVNULL,stderr=sp.DEVNULL)
    time.sleep(1)
    if os.getenv('INCLUDE_LOCALSEND') == 'true':
        # All five tools see the same payloads and traffic shaping on this host.
        # The rotation moves three places each round, visiting every position.
        TOOLS += ('LocalSend',)
        Path('LocalSend').mkdir()
        receivers['LocalSend'] = Receiver(LS, '--alias', 'Target', '--destination', str(WORK / 'LocalSend'))
        time.sleep(1)
        check(receivers['LocalSend'].proc.poll() is None, 'LocalSend startup failed')
    for count,size in [(1,128*MIB),(1,512*MIB),(128,65536),(4,64*MIB),(1,1024*MIB)]:
        compare('uncapped',count,size)
    shape('delay','10ms','rate','100mbit','loss','0.1%')
    compare('constrained',1,32*MIB)
    compare('constrained',32,65536)
    sys.exit(0)

if os.getenv('LANE_TEST'):
    TOOLS=('Bytween','previous','croc','clear','tar-TCP','LocalSend','SCP','rsync','rclone','tar-SSH')
    BT.update(('clear','previous'))
for directory in ('tx', 'rx', *(t for t in TOOLS if t not in BT)):
    Path(directory).mkdir()
if not os.getenv('BYTWEEN_STORE'):
    sp.run(endpoint('tx', 'ssh', '-F', 'ssh.conf', IP, 'true'), check=True, timeout=10)
observer = sp.Popen(endpoint('rx', PEER, 'observe'), stdout=sp.PIPE, text=True)
check(observer.stdout.readline().strip() == 'Listening', 'Discovery observer failed')
sp.run(endpoint('tx', PEER, 'announce'), check=True, timeout=10)
announcement = observer.communicate(timeout=12)[0].strip()
print(announcement or 'No discovery broadcast observed, continuing with explicit addresses')
receivers = {'Bytween': Receiver(PEER, 'receive', *(['--test-plain'] if os.getenv('LANE_TEST') else []))}
check(receivers['Bytween'].ready.wait(10), receivers['Bytween'].tail)
receivers['Bytween-1.0'] = Receiver(OLD, 'receive', '--old')
check(receivers['Bytween-1.0'].ready.wait(10), receivers['Bytween-1.0'].tail)
receivers['old-tx'] = receivers['Bytween']
receivers['old-rx'] = receivers['Bytween-1.0']
relay = sp.Popen(endpoint('rx', CROC, 'relay'), stdout=sp.DEVNULL, stderr=sp.DEVNULL)
receivers['LocalSend'] = Receiver(LS, '--alias', 'Target', '--destination', str(WORK / 'LocalSend'))
time.sleep(1)
check(receivers['LocalSend'].proc.poll() is None, receivers['LocalSend'].tail)
check(relay.poll() is None, 'croc relay failed')
if os.getenv('BYTWEEN_STORE'):
    # Compare the same engine with and without early writeback. Keep the
    # normal completion timer separate from the extra file sync at the end.
    candidates = ['Bytween', 'Bytween-1.0', 'croc', 'LocalSend']
    for size in (128, 512):
        path, expected = source(1, size * MIB)
        with path.open('rb') as src:
            os.fsync(src.fileno())
        for i in range(5):
            start = i % len(candidates)
            for tool in candidates[start:] + candidates[:start]:
                elapsed, accepted, layout = transfer(tool, path, expected)
                print('STORAGE', json.dumps(dict(store=os.environ['BYTWEEN_STORE'],
                    tool='prior' if tool == 'Bytween-1.0' else tool, mib=size,
                    trial=i, seconds=elapsed, after=accepted, sync=round(verify.sync, 6),
                    verified=True), separators=(',', ':')))
    sys.exit(0)
if os.getenv('LANE_TEST'):
    receivers.update({'clear':receivers['Bytween'],'previous':receivers['Bytween-1.0']})
    if os.getenv('GIB_TEST') == 'true':
        # Restrict only the disposable sender namespace. Confirm that direct
        # HTTPS still works when the extra data ports cannot be reached.
        rule = ['-p','tcp','-d',IP,'!','--dport','47437','-j','REJECT','--reject-with','tcp-reset']
        firewall = ['sudo','ip','netns','exec','bt-tx','iptables']
        sp.run([*firewall,'-A','OUTPUT',*rule],check=True)
        try:
            transfer('Bytween', *source(1,128*MIB), blocked=True)
            print('PASS encrypted fallback when only port 47437 is reachable')
        finally:
            sp.run([*firewall,'-D','OUTPUT',*rule],check=True)
        compare('uncapped',1,1024*MIB)
        sys.exit(0)
    for name in ('Bytween','clear','croc','tar-TCP','previous'):
        for n,size in [(1,128*MIB),(8,65536)]:
            print('PREFLIGHT',name,n,transfer(name,*source(n,size)))
    network_checks()
    for role in ('old-tx','old-rx'):
        print('COMPAT',role,transfer(role,*source(1,128*MIB)))
    for side in ('tx','rx'):
        tc=['sudo','ip','netns','exec','bt-'+side,'tc','qdisc']
        sp.run([*tc,'del','dev','lab'+side,'root'],check=True)
        state=sp.check_output([*tc,'show','dev','lab'+side],text=True)
        check('netem' not in state and 'rate ' not in state, state)
        print('Uncapped',side,state.strip())
    compare('uncapped',1,128*MIB)
    compare('uncapped',1,512*MIB)
    compare('uncapped',128,65536)
    compare('uncapped',4,64*MIB)
    shape('delay','10ms','rate','100mbit','loss','0.1%')
    compare('constrained',1,32*MIB)
    compare('constrained',32,65536)
    check(observer.returncode==0 and 'parsed=true' in announcement,'Broadcast discovery missing')
    sys.exit(0)
for tool in ('croc', 'rclone', 'tar-SSH'):
    transfer(tool, *source(8, 65536))
    print('PASS', tool, 'folder preflight')
path, expected = source(1, 128 * MIB)
for i in range(4):
    for tool in ('old-tx', 'old-rx'):
        print('MIXED', tool, i, transfer(tool, path, expected))
compare('uncapped', 1, 128 * MIB)
compare('uncapped', 1, 512 * MIB)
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
