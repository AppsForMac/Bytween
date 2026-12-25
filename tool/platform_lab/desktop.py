"""Ephemeral CI only. Separate processes, loopback, equal synthetic inputs."""
import hashlib
import json
import os
from pathlib import Path
import random
import secrets
import shutil
import subprocess as sp
import sys
import tempfile
import threading
import time

import psutil

assert not sys.flags.optimize
assert os.environ['GITHUB_ACTIONS']=='true' and os.environ['RUNNER_ENVIRONMENT']=='github-hosted'
root = Path.cwd()
bindir = root/'build/platform'
ext = '.exe' if os.name=='nt' else ''
def binary(name):
    return str(bindir/(name+ext))

address='127.0.0.1'
agents=[]
clock=time.perf_counter
os.environ['BYTWEEN_LAB']='isolated'
class Listener:
    def __init__(self,*cmd):
        self.proc=sp.Popen(cmd,stdin=sp.PIPE,stdout=sp.PIPE,text=True,bufsize=1)
        agents.append(self.proc)
        self.ready=threading.Event()
        self.approval=None
        threading.Thread(target=self.read,daemon=True).start()
        assert self.ready.wait(35),cmd[0]
    def read(self):
        for line in self.proc.stdout:
            if 'Ready' in line:
                self.ready.set()
            if 'Accept? Y/N' in line:
                self.approval=clock()
                self.proc.stdin.write('y\n')
                self.proc.stdin.flush()

def digest(path):
    with path.open('rb') as f:
        return hashlib.file_digest(f,'sha256').hexdigest()

class Resources:
    """Sample both endpoints and the local relay. Short processes can be missed."""
    def __init__(self, tool):
        self.name = (tool+ext).casefold()
        self.parent = psutil.Process()
        self.done = threading.Event()
        self.peak = self.samples = 0
        self.baseline = {}
        self.latest = {}
        self.sample()
        self.baseline = self.latest.copy()
        self.thread = threading.Thread(target=self.run, daemon=True)
        self.thread.start()

    def sample(self):
        rss = 0
        for proc in self.parent.children():
            try:
                with proc.oneshot():
                    if proc.name().casefold() != self.name:
                        continue
                    usage = proc.cpu_times()
                    self.latest[proc.pid] = usage.user + usage.system
                    rss += proc.memory_info().rss
            except (psutil.NoSuchProcess, psutil.AccessDenied):
                continue
        if rss:
            self.samples += 1
            self.peak = max(self.peak, rss)

    def run(self):
        while not self.done.wait(0.05):
            self.sample()

    def finish(self):
        self.done.set()
        self.thread.join()
        return dict(samples=self.samples, sampled_rss_bytes=self.peak or None,
                    sampled_cpu_s=sum(v-self.baseline.get(k,0) for k,v in self.latest.items())
                    if self.samples>1 else None)


def transfer(tool,src,expected,trial,size):
    target=Path(tool)
    setup=None
    usage=Resources(tool)
    if tool=='croc':
        config=dict(os.environ,CROC_SECRET=secrets.token_hex(16))
        args=[binary('croc'),'--relay',address+':9009','--relay6','','--no-compress',
              '--yes','--disable-clipboard','--ignore-stdin','--no-update-check']
        start=clock()
        with sp.Popen([*args,'send','--no-local','--transport','relay',src.name],cwd=src.parent,
                      env=config,stdout=sp.DEVNULL,stderr=sp.DEVNULL) as sender:
            try:
                sp.run(args,env=config,cwd=target,timeout=100,check=True,capture_output=True)
                assert sender.wait(timeout=20)==0
            finally:
                if sender.poll() is None: sender.kill()
        seconds=clock()-start
    else:
        server=servers[tool]
        server.approval=None
        cmd=[binary(tool),'send']
        if tool=='WireFerry':
            cmd += [address,'41817']
        cmd.append(src)
        if tool=='stable':
            cmd.append('--old')
        start=clock()
        sp.run(cmd,check=True,timeout=100)
        seconds=clock()-start
        assert server.approval is not None
        setup=server.approval-start
        if tool=='WireFerry':
            target=target/'Sender'
        else:
            folder=Path('rx-files' if tool=='Bytween' else 'old-files')
            target,=[d for d in folder.iterdir() if d.is_dir() and d.name!='.incoming']
    files=[f for f in target.rglob('*') if f.is_file()]
    tick=clock()
    for file in files:
        with file.open('r+b') as f:
            os.fsync(f.fileno())
    sync=clock()-tick
    counters=usage.finish()
    assert {p.relative_to(target).as_posix():digest(p) for p in files}==expected,tool
    shutil.rmtree(target)
    if tool=='croc': target.mkdir()
    sample=dict(platform=sys.platform,engine=tool,trial=trial,files=len(files),size=size,
                reported=seconds,external_sync=sync,synced=seconds+sync,setup=setup,
                checked=len(files),sha256_ok=True,commit=os.environ['GITHUB_SHA'],**counters)
    print(sample,flush=True)
    with (root/'desktop.jsonl').open('a') as log: print(json.dumps(sample),file=log)

with tempfile.TemporaryDirectory() as tmp:
    os.chdir(tmp)
    try:
        for folder in ('croc','WireFerry'): Path(folder).mkdir()
        servers={'Bytween': Listener(binary('Bytween'),'receive'),
                 'stable': Listener(binary('stable'),'receive','--old'),
                 'WireFerry':Listener(binary('WireFerry'),'receive',address,'41817',str(Path('WireFerry').absolute()))}
        relay=sp.Popen([binary('croc'),'relay'],stdout=sp.DEVNULL,stderr=sp.DEVNULL)
        agents.append(relay)
        time.sleep(2)
        assert relay.poll() is None
        tools=[*servers,'croc']
        for n,size in [(1,8<<20),(1,64<<20),(1,256<<20),(32,2<<20),(128,64<<10)]:
            rng=random.Random(274)
            base=Path('src')
            base.mkdir()
            for i in range(n):
                file=base/('data.bin' if n==1 else f'tree/d{i%4}/f{i:03}.bin')
                file.parent.mkdir(parents=True,exist_ok=True)
                with file.open('wb') as fp:
                    for j in range(0,size,1<<20):
                        fp.write(rng.randbytes(min(size-j,1<<20)))
            src=next(base.iterdir()).absolute()
            expected={p.relative_to(base).as_posix():digest(p) for p in base.rglob('*') if p.is_file()}
            for trial in range(6):
                idx=(3*trial)%len(tools)
                for engine in tools[idx:]+tools[:idx]:
                    transfer(engine,src,expected,trial,size)
            shutil.rmtree(base)
    finally:
        for proc in agents:
            if proc.poll() is None: proc.kill()
            proc.wait()
        os.chdir(root)
