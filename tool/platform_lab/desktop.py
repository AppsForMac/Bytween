"""Ephemeral CI only. Separate processes, loopback, equal synthetic inputs."""
import hashlib
import json
import os
from pathlib import Path
import queue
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
        env=os.environ.copy()
        if cmd[0] == binary('Bytween'):
            env['BYTWEEN_BUNDLE_TIMING']='1'
        self.offers=queue.Queue()
        self.ranges=queue.Queue()
        self.layouts=queue.Queue()
        self.outputs=queue.Queue()
        self.bundle=queue.Queue()
        self.stream=queue.Queue()
        self.prefix=queue.Queue()
        self.checkpoint=queue.Queue()
        self.journal=queue.Queue()
        self.proc=sp.Popen(cmd,env=env,stdin=sp.PIPE,stdout=sp.PIPE,text=True,bufsize=1)
        agents.append(self.proc)
        self.ready=threading.Event()
        self.approval=None
        threading.Thread(target=self.read,daemon=True).start()
        assert self.ready.wait(35),cmd[0]
    def read(self):
        for line in self.proc.stdout:
            if line.startswith('OFFER_US '):
                self.offers.put(line)
            if line.startswith('LAYOUT_US '):
                self.layouts.put(line)
            if line.startswith('OUTPUT_IO '):
                self.outputs.put(line)
            if line.startswith('RANGE_US '):
                self.ranges.put(line)
            if line.startswith('PREFIX_US '):
                self.prefix.put(line)
            if line.startswith('STREAM_US '):
                self.stream.put(line)
            if line.startswith('BUNDLE_US '):
                self.bundle.put(line)
            if line.startswith('JOURNAL_US '):
                self.journal.put(line)
            if line.startswith('CHECKPOINT_US '):
                self.checkpoint.put(line)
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


def croc_failure(error, sender, count, size, trial):
    # Relay output can include a transfer secret. Emit fixed labels only.
    stderr = (error.stderr or b'').lower()
    reasons = (b'rate limited', b'connection refused', b'connection reset', b'broken pipe',
               b'timeout', b'timed out', b'unexpected eof', b'no such file',
               b'no space left', b'permission denied', b'room not ready',
               b'could not connect', b'could not secure', b'checksum mismatch')
    reason = next((s.decode('ascii') for s in reasons if s in stderr), 'unclassified')
    receiver = getattr(error, 'returncode', 'timeout')
    status = sender.poll()
    return RuntimeError(f'croc receiver={receiver} reason={reason} '
                        f'sender={status if status is not None else "running"} '
                        f'files={count} bytes_each={size} trial={trial}')


def range_timings(channel,workers,size):
    # A request can use multiple sockets. Check both independently so a
    # missing or duplicated trace cannot roll over to the next transfer.
    traces=[]
    sockets=total=0
    while sockets<workers:
        values=channel.get(timeout=2).split()[1:]
        row=dict(zip(('parts','bytes','worker','flush','journal','initial','started','group','offset','sync_start','sync_end'),map(int,values),strict=True))
        assert min(row.values())>=0 and row['parts']>0 and row['bytes']>0
        assert row['initial']<=size
        sockets+=row['parts']
        total+=row['bytes']
        traces.append(row)
    assert sockets==workers and total==size and channel.empty()
    return traces


def transfer(tool,src,expected,trial,size):
    target=Path(tool)
    setup=None
    diagnostics={}
    usage=Resources(tool)
    if tool=='croc':
        config=dict(os.environ,CROC_SECRET=secrets.token_hex(16))
        args=[binary('croc'),'--relay',address+':9009','--relay6','','--no-compress',
              '--yes','--disable-clipboard','--ignore-stdin','--no-update-check']
        start=clock()
        with sp.Popen([*args,'send','--no-local','--transport','relay',src.name],cwd=src.parent,
                      env=config,stdout=sp.DEVNULL,stderr=sp.DEVNULL) as sender:
            try:
                try:
                    sp.run(args,env=config,cwd=target,timeout=100,check=True,capture_output=True)
                except (sp.CalledProcessError, sp.TimeoutExpired) as error:
                    raise croc_failure(error, sender, len(expected), size, trial) from None
                code = sender.wait(timeout=20)
                if code:
                    raise RuntimeError(f'croc sender={code} files={len(expected)} '
                                       f'bytes_each={size} trial={trial}')
            except Exception:
                usage.finish()
                raise
            finally:
                if sender.poll() is None: sender.kill()
        seconds=clock()-start
    else:
        server=servers[tool]
        server.approval=None
        if tool=='Bytween':
            assert server.stream.empty() and server.bundle.empty() and server.checkpoint.empty() and server.journal.empty()
        cmd=[binary(tool),'send']
        if tool=='WireFerry':
            cmd += [address,'41817']
        cmd.append(src)
        if tool=='stable':
            cmd.append('--old')
        launch=time.time_ns()//1000
        start=clock()
        proc=sp.run(cmd,check=True,timeout=100,stdout=sp.PIPE)
        seconds=clock()-start
        assert server.approval is not None
        setup=server.approval-start
        if tool=='Bytween':
            diagnostics['native_ranges']=0
            for line in proc.stdout.splitlines():
                if line.startswith(b'WORKERS OK '):
                    diagnostics['native_ranges']=int(line.split()[-1])
                if line.startswith(b'WINDOW '):
                    diagnostics['window']=json.loads(line.split(None,1)[1])
                if line.startswith(b'SETUP_US '):
                    diagnostics['setup_us']=json.loads(line.split(None,1)[1])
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
    if tool=='Bytween':
        phases=diagnostics['setup_us']
        phases['launch']=phases.pop('mainAt')-launch
        fields=server.offers.get(timeout=2).split()[1:]
        phases['read'],phases['verify'],phases['prepare']=map(int,fields)
        assert server.offers.empty()
    if tool=='Bytween' and len(files)>1:
        # Read diagnostics after both clocks. The reader thread is shared
        # with the approval prompt, so no extra traffic goes over the wire.
        for key,channel,fields in [
            ('stream_us',server.stream,'files bytes writes elapsed ordered open write sync queued close'),
            ('bundle_us',server.bundle,'files elapsed wait open write sync close queued direct open_wait handle_wait write_queue ordered_wait before_sync publish through'),
            ('prefix_us',server.prefix,'files advances total longest'),
            ('checkpoint_us',server.checkpoint,'files batches journal tail snapshots refreshed'),
        ]:
            if key=='stream_us' and size<=65536:
                continue
            if key=='bundle_us' and size>65536:
                continue
            traces=diagnostics[key]=[]
            for _ in range(diagnostics['native_ranges']):
                try:
                    parts=channel.get(timeout=2).split()[1:]
                except queue.Empty:
                    print('Missing receiver diagnostic',key,flush=True)
                    break
                if key=='stream_us':
                    base=len(fields.split())
                    assert len(parts)==base+3*int(parts[0])
                    intervals=diagnostics.setdefault('stream_flush_us',[])
                    for i in range(base,len(parts),3):
                        request,start,end=map(int,parts[i:i+3])
                        assert 0<request<=start<=end
                        intervals.append([request,start,end])
                    parts=parts[:base]
                traces.append(dict(zip(fields.split(),map(int,parts),strict=True)))
            # Traces are unordered within one transfer. Never assign a late
            # result to the following trial.
            assert channel.empty()

        # One physical journal write can serve multiple concurrent bundles.
        records=0
        batches=diagnostics['journal_batches_us']=[]
        while records<len(files):
            parts=server.journal.get(timeout=2).split()[1:]
            entry=dict(zip(('records','wait','flush','elapsed','added','shared','start','end'),map(int,parts),strict=True))
            assert 0<entry['start']<=entry['end']
            assert min(entry['shared'],entry['added'])>=0 and entry['shared']+entry['added']<entry['records'] and entry['elapsed']>=entry['flush']>=0 and entry['wait']>=0
            records+=entry['records']
            batches.append(entry)
        assert records==len(files) and server.journal.empty()
    assert {p.relative_to(target).as_posix():digest(p) for p in files}==expected,tool
    if tool=='Bytween' and len(files)==1:
        if sys.platform=='win32' and size>=64<<20:
            layout=server.layouts.get(timeout=2).split()[1:]
            diagnostics['setup_us'].update(zip(('layoutBytes','layoutMode','layoutUs'),map(int,layout),strict=True))
        assert server.layouts.empty()
        outputs=diagnostics['output_io']=[]
        for _ in range(diagnostics['native_ranges']):
            _,amount,direct,writes,offset,total,start,end=server.outputs.get(timeout=2).split()
            assert direct in ('true','false') and int(amount)>0
            assert 0<int(writes)<=int(amount)
            assert int(offset)>=0 and int(end)>=int(start)>0 and int(total)>=int(end)-int(start)
            outputs.append(dict(bytes=int(amount),direct=direct=='true',writes=int(writes),
                                offset=int(offset),write_us=int(total),longest_start=int(start),longest_end=int(end)))
        assert sum(o['bytes'] for o in outputs)==size and server.outputs.empty()
        diagnostics['range_us']=range_timings(server.ranges,diagnostics['native_ranges'],size)
    shutil.rmtree(target)
    if tool=='croc': target.mkdir()
    sample=dict(platform=sys.platform,engine=tool,trial=trial,files=len(files),size=size,
                reported=seconds,external_sync=sync,synced=seconds+sync,setup=setup,
                checked=len(files),sha256_ok=True,commit=os.environ['GITHUB_SHA'],**diagnostics,**counters)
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
        cases = [(1,8<<20),(1,64<<20),(1,256<<20),(32,2<<20),(128,64<<10)]
        for case_number, (n, size) in enumerate(cases):
            # The pinned croc relay allows 30 joins per source per minute.
            # Both loopback endpoints share a source. Each case needs 12
            # joins (six transfers). Keep the relay defaults and let the
            # window expire after each pair, before ALL engines warm up.
            if case_number and case_number % 2 == 0:
                print('Between workloads: waiting for the relay admission window', flush=True)
                time.sleep(61)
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
