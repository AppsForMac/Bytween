"""CI only. Fixed input files. No deadlines or user interaction in timed section."""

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
group = os.environ.get("PHONE_GROUP", "all")
assert group in ("regular", "large", "all", "compact-a", "compact-b")
order = [name for name in cases if name != "warm" and
         (group == "all" or (name == "big") == (group == "large"))]
if group.startswith("compact-"):
    order = [k for k,(n,b) in cases.items() if k != "warm" and n*b <= 8*MiB]
expected = {}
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
            # Keep the compact subset identical to the regular job.
            if group.startswith("compact-") and name != "big":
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
    def makepasv(self):
        _, port = super().makepasv()
        adb("forward", "tcp:48903", f"tcp:{port}")
        return "127.0.0.1", 48903

    def makeport(self):
        s = socket.create_server(("127.0.0.1", 0))
        s.settimeout(15)
        self.sendport("10.0.2.2", s.getsockname()[1])
        return s


passive = False


def connect():
    f = Active(timeout=30)
    print(f.connect("127.0.0.1", 48901))
    print(f.login())
    f.set_pasv(passive)
    f.voidcmd("TYPE I")
    f.cwd("Download")
    return f


def fetch(f, name):
    t = now()
    for filename in expected[name]:
        with (output / filename).open("wb") as out:
            with f.transfercmd("RETR " + name + "/" + filename) as sock:
                while data := sock.recv(256 * 1024):
                    out.write(data)
            f.voidresp()
    return {"seconds": now() - t}


def send(mode, name):
    if mode == 'wireferry':
        phone.stdin.write(name+'\n')
        phone.stdin.flush()
        return {'seconds':float(phone.stdout.readline().strip())}
    try:
        with urlopen(f"http://127.0.0.1:48888/{mode}/{name}", timeout=150) as r:
            return json.load(r)
    except HTTPError as e:
        raise RuntimeError(e.read()) from e


def measure(mode, name, rep, f=None):
    assert not list(output.iterdir())
    global passive
    if f and rep == 0:
        try:
            r = fetch(f, name)
        except ftplib.all_errors as error:
            print("Active transfer unavailable", error)
            f.close()
            passive = True
            with connect() as alt:
                r = fetch(alt, name)
    else:
        r = fetch(f, name) if f else send(mode, name)
    if f:
        r["ftp_mode"] = "passive-adb" if passive else "active"

    if group.startswith("compact-") and mode == "tls":
        assert r["workers"] == 0, "Unexpected extra connection for compact transfer"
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
    row = dict(
        r,
        mode=mode,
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
    print(adb("install", "-t", lab / "phone.apk"))
    adb("shell", "appops", "set", app, "MANAGE_EXTERNAL_STORAGE", "allow")
    adb("forward", "tcp:48888", "tcp:48888")
    server = subprocess.Popen(["./pc"], cwd=lab, stdout=subprocess.PIPE, text=True)
    atexit.register(server.terminate)
    assert server.stdout.readline().strip() == "Ready"
    for rep in range(6):
        print("Round",rep)
        modes = ['shareme','tls','wireferry']
        modes = modes[rep%3:]+modes[:rep%3]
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
            elif mode == "tls":
                adb("shell", "am", "start", "-W", "-n", app + "/.MainActivity")
                for _ in range(30):
                    try:
                        urlopen("http://127.0.0.1:48888/ping", timeout=3)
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
    server.terminate()
    rows = [json.loads(x) for x in evidence.read_text().splitlines()]
    assert len(rows) == 3 + 15 * len(order) and not passive
    with open(os.environ["GITHUB_STEP_SUMMARY"], "a") as summary:
        print(
            "Android 11 emulator to Linux, warm runs only. See source for timing and caveats.\n\n|Case|Mode|Median MiB/s after file sync|Median seconds|\n|---|---|---|---|",
            file=summary,
        )
        for case in order:
            for mode in ["shareme", "tls", "wireferry"]:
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
