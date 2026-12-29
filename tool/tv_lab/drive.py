"""Real Android TV Activity and production transfer core on an isolated CI cable."""
import os, subprocess as sp, time, json, random, hashlib, secrets, shutil
from pathlib import Path
from tempfile import TemporaryDirectory

base = Path('build/lab').resolve()
pkg = 'io.github.appsformac.bytween'
work = TemporaryDirectory()
os.chdir(work.name)
mib = 1048576

def call(*args, timeout=30):
    return sp.check_output(args, timeout=timeout, text=True).strip()

def shell(cmd):
    return call('adb', 'shell', cmd, timeout=90)

def app(cmd):
    return shell(f"run-as {pkg} sh -c '{cmd}'")

def capture(name):
    (base/f'{name}.png').write_bytes(sp.check_output(['adb','exec-out','screencap','-p']))
    try:
        shell('uiautomator dump /sdcard/view.xml')
        (base/f'{name}.xml').write_text(shell('cat /sdcard/view.xml'))
    except sp.CalledProcessError:
        pass

def until(fn, seconds=40):
    stop=time.monotonic()+seconds
    while time.monotonic()<stop:
        if fn(): return
        time.sleep(.5)
    capture('timeout')
    raise TimeoutError(fn)

# Keep the cable and guest ports fixed. Let ADB reserve a free loopback
# listener atomically, independent of other processes on the hosted runner.
forwards={}
def forward(port):
    if port in forwards:
        return forwards[port]
    local=int(call('adb','forward','tcp:0',f'tcp:{port}'))
    if not 0<local<65536:
        raise RuntimeError('Invalid ADB listener')
    sp.Popen(['socat',f'TCP4-LISTEN:{port},bind=10.71.0.2,reuseaddr,fork',f'TCP4:127.0.0.1:{local}'])
    forwards[port]=local
    return local

prefix=['sudo','-n','ip','netns','exec','bt-tx','setpriv','--reuid',str(os.getuid()),'--regid',str(os.getgid()),'--clear-groups','env','BYTWEEN_LAB=isolated']
def tx(mode,path='src/tree'):
    return prefix+[base/'send',mode,path]

def fixture(n,size):
    root=Path('src')
    if root.exists():shutil.rmtree(root)
    root.mkdir()
    rng=random.Random(877)
    checks={}
    for i in range(n):
        k='blob.bin' if n==1 else f'tree/d{i%4}/f{i}.bin'
        f=root/k
        f.parent.mkdir(exist_ok=True, parents=True)
        h=hashlib.sha256()
        with f.open('wb') as stream:
            for b in range(0,size,mib):
                data=rng.randbytes(min(mib,size-b))
                stream.write(data)
                h.update(data)
        checks[k]=h.hexdigest()
    return next(root.iterdir()),checks

def verify(folder,expected,external=False):
    cmd=f'cd "{folder}" && find . -type f -exec sha256sum {{}} \\;'
    text=shell(cmd) if external else app(cmd)
    found={}
    for row in text.splitlines():
        digest,path=row.split(None,1)
        path=path.removeprefix('./')
        if not external:
            assert not path.startswith('.incoming/'),path
            path=path.split('/',1)[1]
        assert path not in found
        found[path]=digest
    assert found==expected,(list(found)[:3],list(expected)[:3])

def launch():
    shell(f'am start -W -n {pkg}/.MainActivity')
    time.sleep(3)
    until(lambda: sp.run(tx('probe'),stderr=sp.DEVNULL).returncode==0,75)

for port in [47437,*range(47500,47512),47777]:
    forward(port)
failures=[]
try:
    launch()
    capture('home')
    path,checks=fixture(4,65536)
    for action in ['decline','send']:
        proc=sp.Popen(tx(action,path))
        time.sleep(2)
        capture(action)
        if action=='send':
            shell('input keyevent 22')
            time.sleep(.5)
        shell('input keyevent 23')
        try:
            assert proc.wait(timeout=12)==0
        except Exception:
            capture('failed-'+action)
            raise
        if action=='decline':
            assert not app('find files/Bytween/Received -type f')
            # An immediate repeat is declined by the app's 30 s cooldown.
            sp.run(tx('decline',path),check=True,timeout=10)
            print('PASS automatic repeat decline during cooldown')
            time.sleep(31)
        time.sleep(1)
    verify('files/Bytween/Received',checks)
    capture('inbox')
    print('PASS TV launch, remote decline, remote accept, folder and SHA-256')
except Exception as exc:
    import traceback
    traceback.print_exc()
    failures.append('remote control')
    if 'proc' in globals() and proc.poll() is None:
        proc.terminate()
    # An offline guest cannot supply a diagnostic screenshot. Keep the
    # original exception instead of hiding it behind a second ADB error.
    try:
        capture('ui-check')
    except sp.SubprocessError:
        raise exc from None
shell(f'am force-stop {pkg}')
app('touch files/lab')
Path('tv.pin').unlink(missing_ok=True)
launch()
forward(int(app('cat files/bench/port')))
sp.run(tx('send',path),check=True,timeout=30)
verify('files/bench/out',checks)
app('touch files/bench/export')
until(lambda: app('test -s files/bench/exported && echo done || true'))
verify('/sdcard/'+app('cat files/bench/exported'),checks,True)
print('PASS Android TV export to Downloads with independent folder hashes')
app('rm -rf files/bench/out/*')
sp.run(tx('plain',path),check=True,timeout=30)
verify('files/bench/out',checks)
app('rm -rf files/bench/out/*')
print('PASS benchmark adapter')

def shape(*params):
    for prefix_,dev in [(['sudo'],'labrx'),(['sudo','ip','netns','exec','bt-tx'],'labtx')]:
        call(*prefix_,'tc','qdisc','replace','dev',dev,'root','netem',*params)

# Isolate both directions, then restore the link. Interrupt a real sender
# after a durable TV checkpoint, never merely after a sparse write.
shape('loss','100%')
assert sp.run(tx('probe'),timeout=9,stderr=sp.DEVNULL).returncode!=0
shape('delay','10ms','rate','100mbit')
path,checks=fixture(1,48*mib)
Path('tx.pid').unlink(missing_ok=True)
def checkpoints():
    return set(app('find files/bench/state/transfers -name "*.offsets" -size +0c').splitlines())
prior=checkpoints()
proc=sp.Popen(tx('send',path))
until(lambda: (checkpoints()-prior) and app('find files/bench/out/.incoming -type f | head -1'),15)
pid=int(Path('tx.pid').read_text())
assert Path(f'/proc/{pid}/exe').resolve()==base/'send'
os.kill(pid,9)
assert proc.wait(timeout=10)!=0
assert not app('ls files/bench/out')
time.sleep(1)
sp.run(tx('resume'),check=True,timeout=50)
verify('files/bench/out',checks)
app('rm -rf files/bench/out/*')
print('PASS TV isolation, restore, interrupted transfer, resume, verified output')
for ns,device in [(['sudo'],'labrx'),(['sudo','ip','netns','exec','bt-tx'],'labtx')]:
    call(*ns,'tc','qdisc','del','dev',device,'root')
    state=call(*ns,'tc','qdisc','show','dev',device)
    assert 'netem' not in state and 'rate ' not in state,state
    print('Uncapped',device,state)

def guest(cmd):
    return ['adb','shell','cd /data/local/tmp && export HOME=/data/local/tmp TMPDIR=/data/local/tmp && '+cmd]

for port in range(9009,9014):
    call('adb','reverse',f'tcp:{port}',f'tcp:{port}')
relay=sp.Popen([base/'croc','relay'],stdout=sp.DEVNULL,stderr=sp.DEVNULL)
time.sleep(1)
assert relay.poll() is None
shell('mkdir -p /data/local/tmp/output')
# One preflight plus at most six cases with four transfers each. Reusing
# the guest listener immediately can fail with EADDRINUSE after a close.
archive_ports=iter(range(24777,24802))
def delivery(name,path,checks):
    if name=='croc':
        secret=secrets.token_hex(16)
        flags=['--relay6','','--yes','--no-compress','--disable-clipboard','--ignore-stdin','--no-update-check']
        command=prefix+['CROC_SECRET='+secret,base/'croc','--relay','10.71.0.2:9009',*flags,'send','--no-local','--transport','relay',path.name]
        get=guest("cd output && CROC_SECRET="+secret+" ../croc --relay 127.0.0.1:9009 --relay6 '' --yes --no-compress --disable-clipboard --ignore-stdin --no-update-check")
        start=time.perf_counter()
        sender=sp.Popen(command,cwd=path.parent,stdout=sp.DEVNULL,stderr=sp.DEVNULL)
        try:
            rx=sp.run(get,capture_output=True,timeout=180)
            if rx.returncode:
                print(rx.stderr[-480:].decode(errors='replace').replace(secret,'[test code]'))
                raise RuntimeError('guest croc failed')
            assert sender.wait(timeout=25)==0
        finally:
            if sender.poll() is None:sender.kill()
    elif name=='tar-TCP':
        # ADB forwarding does not guarantee TCP half-close semantics.
        # Keep nc's stdin open until the archive has been received.
        port=next(archive_ports)
        # Rebind only the guest side, keeping the same single host proxy.
        call('adb','forward',f'tcp:{forwards[47777]}',f'tcp:{port}')
        receiver=sp.Popen(guest(f'cd output && nc -l -s 127.0.0.1 -p {port} | tar xf -'), stdin=sp.PIPE)
        time.sleep(.4)
        start=time.perf_counter()
        sp.run(prefix+['bash','-o','pipefail','-c','tar --format=ustar -C src -cf - "$1" | socat -u - TCP:10.71.0.2:47777','tar',path.name],timeout=180,check=True)
        assert receiver.wait(timeout=15)==0
        receiver.stdin.close()
    else:
        start=time.perf_counter()
        sp.run(tx('send' if name=='Bytween' else 'plain',path),timeout=180,check=True)
    elapsed=time.perf_counter()-start
    if name in ('croc','tar-TCP'):
        verify('/data/local/tmp/output',checks,True)
        shell('rm -rf /data/local/tmp/output/*')
    else:
        verify('files/bench/out',checks)
        app('rm -rf files/bench/out/*')
    return round(elapsed,6)

tools=['Bytween','croc','clear','tar-TCP']
path,checks=fixture(8,65536)
for name in tools[:]:
    try:
        print('preflight',name,delivery(name,path,checks))
    except Exception as e:
        if name not in ('croc','tar-TCP'):raise
        print('Unavailable guest comparison',name,type(e).__name__)
        tools.remove(name)
        shell('rm -rf /data/local/tmp/output/*')
cases=[('uncapped',1,128*mib),('uncapped',1,512*mib),('uncapped',128,65536),('uncapped',4,64*mib),('constrained',1,32*mib),('constrained',32,65536)]
if os.getenv('GIB_TEST')=='true':
    cases=[('uncapped',1,1024*mib)]
for profile,n,size in cases:
    if profile=='constrained':
        shape('delay','10ms','rate','100mbit','loss','0.1%')
    path,checks=fixture(n,size)
    for i in range(4):
        off=i%len(tools)
        for tool in tools[off:]+tools[:off]:
            elapsed=delivery(tool,path,checks)
            row=dict(profile=profile,files=n,bytes=n*size,trial=i,tool=tool,seconds=elapsed,verified=True,layout='preserved')
            with (base/'tv.jsonl').open('a') as dest:
                print(json.dumps(row),file=dest)
            print('TV',tool,profile,n,size,i,elapsed)
relay.terminate()
assert len(tools)==4,tools
assert not failures,failures
