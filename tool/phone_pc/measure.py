"""CI only. Fixed input files. No deadlines or user interaction in timed section."""

import queue
import threading
import atexit
import ftplib, http.client, hashlib, json, os, random, shutil, socket, statistics, subprocess
from pathlib import Path
from time import monotonic as now, sleep
from urllib.request import urlopen
from urllib.error import HTTPError
from share import adb, start

MiB = 1024**2
cases = {
    "warm": (1, MiB),
    "medium": (1, 8 * MiB),
    "large": (1, 64 * MiB),
    "batch": (16, 512 * 1024),
    "batch64": (64, 128 * 1024),
    "docs": (256, 32 * 1024),
    "photos": (32, 2 * MiB),
    "big": (1, 256 * MiB),
}
group = os.getenv("PHONE_GROUP", "compact")
order = {
    "compact": ["medium", "batch", "batch64", "docs"],
    "medium": ["large", "photos"],
    "large": ["big"],
}[group]
tools = ["tls", "wireferry", "stable", "shareme"]
expected = {}
# Read only completed HTTPS bundles from the candidate receiver. The
# harness runs one transfer at a time. Drain outside the measurement clock.
checkpoints = queue.Queue()


def read_checkpoints(stream):
    for line in stream:
        checkpoints.put(line)

lab = Path("build/lab").resolve()
output = lab / "inbox"
app = "io.github.appsformac.bytween"
evidence = Path("samples.jsonl")


def digest(p):
    with p.open("rb") as f:
        return hashlib.file_digest(f, "sha256").hexdigest()


def fixtures():
    rng = random.Random(102)
    for name, (count, size) in cases.items():
        if name != "warm" and name not in order:
            # Same deterministic data across splits and reruns.
            for _ in range(count):
                for pos in range(0, size, MiB):
                    rng.randbytes(min(size - pos, MiB))
            continue
        d = lab / "src" / name
        d.mkdir(parents=True)
        for i in range(count):
            with (d / f"{i:03}.bin").open("wb") as f:
                for pos in range(0, size, MiB):
                    f.write(rng.randbytes(min(size - pos, MiB)))
        expected[name] = {p.name: digest(p) for p in sorted(d.iterdir())}
        print(adb("push", d, "/sdcard/Download/"))
    Path("fixtures.json").write_text(json.dumps(expected, indent=2))


class Active(ftplib.FTP):
    # Emulator alias for the host loopback, same outbound route as Bytween.
    active_connections = 0

    def makepasv(self):
        raise RuntimeError("Only active FTP is comparable")

    def makeport(self):
        s = socket.create_server(("127.0.0.1", 0))
        s.settimeout(15)
        self.sendport("10.0.2.2", s.getsockname()[1])
        self.active_connections += 1
        return s


def connect():
    f = Active(timeout=30)
    print(f.connect("127.0.0.1", 48901))
    print(f.login())
    f.set_pasv(False)
    f.voidcmd("TYPE I")
    f.cwd("Download")
    return f


def fetch(f, name):
    before = f.active_connections
    replies = []
    total = 0
    t = now()
    for filename in expected[name]:
        with (output / filename).open("wb") as out:
            with f.transfercmd("RETR " + name + "/" + filename) as sock:
                while data := sock.recv(256 * 1024):
                    out.write(data)
                    total += len(data)
            replies.append(f.voidresp()[:3])
    elapsed = now() - t
    assert len(replies) == f.active_connections - before == len(expected[name])
    assert set(replies) <= {"226", "250"}
    return {"seconds": elapsed, "ftp_mode": "active", "bytes": total,
            "ftp_completed": len(replies), "ftp_codes": sorted(set(replies))}


def send(mode, name):
    if mode == 'wireferry':
        phone.stdin.write(name+'\n')
        phone.stdin.flush()
        return {'seconds':float(phone.stdout.readline().strip())}
    try:
        port = 48889 if mode == "stable" else 48888
        with urlopen(f"http://127.0.0.1:{port}/tls/{name}", timeout=200) as r:
            data = json.load(r)
        assert data["baseline"] is (mode == "stable")
        assert 0 <= data["scan_us"] <= data["created_us"] <= data["ready_us"] <= round(data["seconds"]*1e6)
        return data
    except HTTPError as e:
        raise RuntimeError(e.read()) from e


def measure(mode, name, rep, f=None):
    assert not list(output.iterdir())
    assert (mode == "shareme") == (f is not None)
    r = fetch(f, name) if mode == "shareme" else send(mode, name)
    t = now()
    files = sorted(p for p in output.rglob("*") if p.is_file())
    for p in files:
        with p.open("rb") as stream:
            os.fsync(stream.fileno())
    synced = r["seconds"] + now() - t
    total = sum(p.stat().st_size for p in files)
    assert total == r.get("bytes", total) and total == cases[name][0] * cases[name][1]
    assert (
        len(files) == len(expected[name])
        and {p.name: digest(p) for p in files} == expected[name]
    )
    # Validate the actual files even on a rejected transport sample.
    if mode == "tls" and rep:
        assert r["worker_failures"] == [], (name, "SHA-256 verified, worker failure", r)
        if name == "photos":
            assert r["workers"] == 4 and r["uploads"] == {"workerBundle": 4}, (name, "SHA-256 verified, unexpected transport", r)
        elif name in ("medium", "batch", "batch64", "docs"):
            route = "short" if name == "medium" else "bundle"
            assert r["workers"] == 0 and r["uploads"] == {route: 4}, (name, "SHA-256 verified, unexpected transport", r)
        else:
            assert r["workers"] == (4 if name == "large" else 8), (name, "SHA-256 verified, unexpected transport", r)
    if mode == "tls" and r["uploads"].get("bundle"):
        details = [json.loads(checkpoints.get(timeout=5)) for _ in range(r["uploads"]["bundle"])]
        assert sum(item[0] for item in details) == len(files)
        r["bundle_save_us"] = details
    row = dict(
        r,
        mode=mode,
        commit=os.environ["GITHUB_SHA"],
        fixture_sha256=hashlib.sha256(json.dumps(expected[name],sort_keys=True).encode()).hexdigest(),
        case=name,
        rep=rep,
        bytes=total,
        files=len(files),
        synced_s=synced,
        MiB_s=total / MiB / synced,
        sha256_ok=True,
    )
    print("RESULT", json.dumps(row))
    with evidence.open("a") as log:
        print(json.dumps(row), file=log)
    for p in output.iterdir():
        if p.is_dir():
            shutil.rmtree(p)
        else:
            p.unlink()


def main():
    assert os.getenv("GITHUB_ACTIONS") == "true" and not evidence.exists()
    global phone
    fixtures()
    targets=Path('build/wireferry/target').resolve()
    adb('shell','mkdir','-p','/data/local/tmp/wflab/data','/data/local/tmp/wflab/logs')
    adb('push',targets/'x86_64-linux-android/release/examples/phone_lab','/data/local/tmp/wflab/send')
    adb('shell','chmod','700','/data/local/tmp/wflab/send')
    output.mkdir(exist_ok=True)
    def launch(*args):
        proc=subprocess.Popen(args,stdin=subprocess.PIPE,stdout=subprocess.PIPE,text=True)
        atexit.register(proc.terminate)
        assert proc.stdout.readline().strip()=='Ready'
        return proc
    receiver=launch(targets/'release/examples/bench_peer','receive','127.0.0.1','41817',output)
    def accept():
        for line in receiver.stdout:
            assert line.strip()=='Accept? Y/N'
            receiver.stdin.write('y\n')
            receiver.stdin.flush()
    threading.Thread(target=accept,daemon=True).start()
    phone=launch('adb','shell','-T','/data/local/tmp/wflab/send')
    servers = []
    for base, package, port in [(lab, app, 48888), (lab/"stable", app+"stable", 48889)]:
        print(adb("install", "-t", base / "phone.apk"))
        adb("shell", "appops", "set", package, "MANAGE_EXTERNAL_STORAGE", "allow")
        adb("forward", f"tcp:{port}", f"tcp:{port}")
        server = subprocess.Popen([base / "pc"], cwd=lab, stdout=subprocess.PIPE, text=True)
        atexit.register(server.terminate)
        servers.append(server)
        assert server.stdout.readline().strip() == "Ready"
        if base == lab:
            threading.Thread(target=read_checkpoints, args=(server.stdout,), daemon=True).start()
    for rep in range(6):
        print("Round",rep)
        modes = tools[rep%4:]+tools[:rep%4]
        for mode in modes:
            f = None
            if mode == "shareme":
                adb(
                    "shell",
                    "am",
                    "start",
                    "-W",
                    "-a",
                    "com.xiaomi.midrop.action.FTP",
                    "-p",
                    "com.xiaomi.midrop",
                )
                port = start()
                adb("forward", "tcp:48901", f"tcp:{port}")
                f = connect()
            elif mode in ("tls","stable"):
                package = app + ("stable" if mode == "stable" else "")
                port = 48889 if mode == "stable" else 48888
                adb("shell", "am", "start", "-W", "-n", package + "/" + app + ".MainActivity")
                for _ in range(30):
                    try:
                        urlopen(f"http://127.0.0.1:{port}/ping", timeout=3)
                    except HTTPError as e:
                        if e.code == 400:
                            break
                        raise
                    except (OSError, http.client.HTTPException):
                        sleep(1)
                else:
                    raise RuntimeError("No phone response")
            sleep(0.5)
            pivot = rep % len(order)
            for name in ["warm"] if rep == 0 else order[pivot :] + order[: pivot]:
                measure(mode, name, rep, f)
            if f and f.sock:
                f.quit()
    for server in servers:
        server.terminate()
    rows = [json.loads(x) for x in evidence.read_text().splitlines()]
    assert len(rows) == 4 + 20 * len(order)
    with open(os.environ["GITHUB_STEP_SUMMARY"], "a") as summary:
        print(
            "Android 11 emulator to Linux, warm runs only. See source for timing and caveats.\n\n|Case|Mode|Median MiB/s after file sync|Median seconds|\n|---|---|---|---|",
            file=summary,
        )
        for case in order:
            for mode in tools:
                data = [r for r in rows if r["case"] == case and r["mode"] == mode]
                assert len(data) == 5
                print(
                    case,
                    mode,
                    *[
                        round(statistics.median(x[k] for x in data), 4)
                        for k in ["MiB_s", "synced_s"]
                    ],
                    sep=" | ",
                    file=summary,
                )


if __name__ == "__main__":
    main()
