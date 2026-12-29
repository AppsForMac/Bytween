"""Exercise the installed APK and OS notification. Only synthetic test data."""
import os
from pathlib import Path
import re
import shlex
import subprocess as sp
import time
import xml.etree.ElementTree as ET

assert os.environ['GITHUB_ACTIONS'] == 'true'
pkg = 'io.github.appsformac.bytween'
component = pkg + '/.MainActivity'


def shell(cmd):
    return sp.check_output(['adb', 'shell', cmd], text=True, timeout=20).strip()


def ui():
    shell('uiautomator dump /sdcard/task-test.xml')
    return ET.fromstring(shell('cat /sdcard/task-test.xml'))


def labels(node):
    return [node.get(k, '').strip().lower() for k in ('text', 'content-desc')]


def tap(node):
    x, y, right, bottom = map(int, re.findall(r'\d+', node.get('bounds')))
    shell(f'input tap {(x+right)//2} {(y+bottom)//2}')


def find(label, click=False, notification=False):
    end = time.monotonic()+48
    expanded = False
    last = []
    while time.monotonic() < end:
        try:
            root = ui()
        except (sp.CalledProcessError, ET.ParseError):
            time.sleep(1)
            continue
        nodes = list(root.iter('node'))
        last = [v for n in nodes for v in labels(n) if v]
        for n in nodes:
            if label in labels(n) and (not notification or n.get('package') == 'com.android.systemui'):
                if click:
                    tap(n)
                return
        if notification and not expanded:
            for n in nodes:
                if any('expand' in v for v in labels(n)) and 'incoming transfer' in last:
                    tap(n)
                    expanded = True
                    break
        time.sleep(1)
    raise RuntimeError((label, last[:65]))


def single_task():
    activities = shell('dumpsys activity activities')
    tasks = set(re.findall(r'ActivityRecord\{(\w+) [^}\n]*?'+re.escape(component)+r' t(\d+)', activities))
    recents = [l for l in shell('dumpsys activity recents').splitlines() if 'Recent #' in l and pkg in l]
    assert len(tasks)==1 and len(recents)==1, (tasks,recents)
    return tasks.pop()


sp.run(['adb','forward','tcp:47437','tcp:47437'],check=True)
# Enable the normal opt-in notification preference before first launch.
shell(f'run-as {pkg} mkdir -p files/Bytween')
sp.run(['adb','shell',f"run-as {pkg} sh -c 'cat > files/Bytween/settings.json'"],
       input=b'{"notifications":true,"receive":true}',check=True)
shell(f'am start -W -a android.intent.action.MAIN -c android.intent.category.LAUNCHER -n {component}')
for _ in range(30):
    if sp.run(['build/task-send'],stderr=sp.DEVNULL,timeout=12).returncode == 0:
        break
    time.sleep(2)
else:
    raise RuntimeError('Receiver did not start')
original = single_task()
for i in range(2):
    shell('input keyevent KEYCODE_HOME')
    time.sleep(2)
    path = Path(f'Clipboard-testnote0{i}.txt')
    path.write_text(f'Bytween test {i}',encoding='utf-8')
    with sp.Popen(['build/task-send',str(path)]) as sender:
        time.sleep(4)
        shell('cmd statusbar expand-notifications')
        try:
            find('accept',click=True,notification=True)
        except Exception:
            sender.terminate()
            raise
        assert sender.wait(timeout=35)==0
    time.sleep(2)
    assert single_task()==original
    print(f'PASS notification Accept {i+1}, retained activity and task {original}')
    received = shell(f"run-as {pkg} find files/Bytween/Received -type f -name {path.name}")
    assert received.startswith('files/Bytween/Received/') and Path(received).name == path.name,received
    assert shell(f"run-as {pkg} cat {shlex.quote(received)}") == path.read_text(encoding='utf-8')
    find('copy text',click=True)
    find('copy to clipboard',click=True)
    time.sleep(1)
    print('PASS completed transfer preview and explicit copy')
shell(f'am start -W -a android.intent.action.SEND -t text/plain --es android.intent.extra.TEXT sample-note -n {component}')
find('sample-note')
find('add to transfer',click=True)
assert single_task()==original
print('PASS Android text share reused original task and opened the draft')
