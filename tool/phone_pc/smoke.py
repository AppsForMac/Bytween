from measure import adb, start, connect, fetch, output, expected, MiB
from pathlib import Path
import os

output.mkdir(exist_ok=True, parents=True)
p = Path("000.bin")
p.write_bytes(os.urandom(MiB))
adb("shell", "mkdir", "-p", "/sdcard/Download/warm")
adb("push", p, "/sdcard/Download/warm/")
expected["warm"] = ["000.bin"]
port = start()
adb("forward", "tcp:48901", f"tcp:{port}")
with connect() as f:
    print(fetch(f, "warm"))
    assert (output / p).read_bytes() == p.read_bytes()
