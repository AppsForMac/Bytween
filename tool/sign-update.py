"""Sign a completed distribution folder with an external Ed25519 PEM key."""
import base64
import hashlib
import json
from pathlib import Path
import re
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
folder, key = map(Path, sys.argv[1:])
version = re.search(r'^version: (\S+)\+', (root / 'pubspec.yaml').read_text(), re.M)[1]
pub = subprocess.check_output(['openssl','pkey','-in',key,'-pubout','-outform','DER'])
assert base64.b64encode(pub[-32:]).decode() in (root / 'lib/core/updates.dart').read_text()
files = {}
for item in sorted(folder.glob(f'Bytween-{version}-*')):
    if item.name.endswith(('.zsync','Simulator.zip')):
        continue
    with item.open('rb') as f:
        h = hashlib.sha256()
        for chunk in iter(lambda: f.read(1024*1024), b''):
            h.update(chunk)
    files[item.name] = dict(size=item.stat().st_size, sha256=h.hexdigest())
assert len(files)==17, 'Check release contents'
payload = json.dumps(dict(version=version,files=files),separators=(',',':')).encode()
with tempfile.TemporaryDirectory() as d:
    f = Path(d)/'manifest'
    f.write_bytes(payload)
    sig = subprocess.check_output(['openssl','pkeyutl','-sign','-rawin','-inkey',key,'-in',f])
print(json.dumps(dict(payload=base64.b64encode(payload).decode(),signature=base64.b64encode(sig).decode())))
