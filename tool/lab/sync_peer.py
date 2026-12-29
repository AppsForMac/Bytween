"""Drive a pre-paired folder over static TCP with private local control sockets."""
import copy
import http.client
import json
import socket
import subprocess
import time
import xml.etree.ElementTree as ET
from pathlib import Path


class Control(http.client.HTTPConnection):
    def connect(self):
        self.sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.sock.settimeout(self.timeout)
        self.sock.connect(self.host)


class FolderPair:
    def __init__(self, endpoint, binary, addresses):
        self.keys = {}
        self.processes = []
        self.dirs = {side: Path.cwd() / side / 'share' for side in addresses}
        configs = {}
        for side, folder in self.dirs.items():
            folder.mkdir()
            home = folder.parent / 'node'
            subprocess.run(endpoint(side, binary, 'generate', '--home=' + str(home),
                                    '--skip-port-probing'), check=True, stdout=subprocess.DEVNULL)
            configs[side] = ET.parse(home / 'config.xml')
        for side, folder in self.dirs.items():
            other = 'rx' if side == 'tx' else 'tx'
            home = folder.parent / 'node'
            tree = configs[side]
            remote = copy.deepcopy(configs[other].find('device'))
            remote.find('address').text = addresses[other]
            tree.getroot().append(remote)
            share = tree.find('folder')
            share.set('path', str(folder))
            ET.SubElement(share, 'device', id=remote.get('id'))
            opts = tree.find('options')
            opts.find('listenAddress').text = addresses[side]
            for key in ['globalAnnounceEnabled', 'localAnnounceEnabled', 'natEnabled',
                        'relaysEnabled', 'crashReportingEnabled']:
                opts.find(key).text = 'false'
            opts.find('urAccepted').text = '-1'
            tree.find('gui/address').text = str(folder.parent / 'api.sock')
            self.keys[side] = tree.findtext('gui/apikey')
            tree.write(home / 'config.xml', encoding='utf-8')
            self.processes.append(subprocess.Popen(endpoint(
                side, binary, 'serve', '--home=' + str(home), '--no-browser',
                '--no-restart', '--no-upgrade')))
        deadline = time.monotonic() + 90
        while time.monotonic() < deadline:
            try:
                if all(self.connected(s) for s in addresses):
                    return
            except OSError:
                pass
            if any(p.poll() is not None for p in self.processes):
                raise RuntimeError('Sync peer exited at startup')
            time.sleep(.25)
        raise TimeoutError('No paired connection')

    def request(self, side, method, route):
        client = Control(str(self.dirs[side].parent / 'api.sock'), timeout=45)
        try:
            client.request(method, '/rest/' + route, headers={'Host': 'localhost', 'X-API-Key': self.keys[side]})
            response = client.getresponse()
            data = response.read()
            if response.status != 200:
                raise RuntimeError((route, response.status))
            return json.loads(data) if data else None
        finally:
            client.close()

    def connected(self, side):
        peers = self.request(side, 'GET', 'system/connections')['connections']
        return len(peers) == 1 and next(iter(peers.values()))['connected']

    def deliver(self, source, batch, names, size):
        target = self.dirs['rx'] / batch
        if target.exists() or not self.connected('tx'):
            raise RuntimeError('Expected fresh batch and active link')
        started = time.perf_counter()
        source.rename(self.dirs['tx'] / batch)
        self.request('tx', 'POST', 'db/scan?folder=default&sub=' + batch)
        files = [target / name for name in names]
        while not all(p.is_file() and p.stat().st_size == size for p in files):
            if time.perf_counter() - started > 120:
                raise TimeoutError(batch)
            time.sleep(.005)
        return target, time.perf_counter() - started
