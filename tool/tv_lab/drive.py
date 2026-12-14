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
    return call('adb', 'shell', cmd)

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

def forward(port):
    call('adb','forward',f'tcp:{port}',f'tcp:{port}')
    sp.Popen(['socat',f'TCP4-LISTEN:{port},bind=10.71.0.2,reuseaddr,fork',f'TCP4:127.0.0.1:{port}'])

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
    until(lambda: sp.run(tx('probe'),stderr=sp.DEVNULL).returncode==0,75)

forward(47437)
launch()
capture('home')
path,checks=fixture(4,65536)
for action in ['decline','send']:
    proc=sp.Popen(tx(action,path))
    time.sleep(2)
    capture(action)
    shell('input keyevent '+('22 23' if action=='send' else '23'))
    assert proc.wait(timeout=20)==0
    if action=='decline':
        assert not app('find files/Bytween/Received -type f')
    time.sleep(1)
verify('files/Bytween/Received',checks)
capture('inbox')
print('PASS TV launch, remote decline, remote accept, folder and SHA-256')
shell(f'am force-stop {pkg}')
app('touch files/lab')
Path('tv.pin').unlink()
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
