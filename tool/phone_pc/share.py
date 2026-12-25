import re, subprocess, time, xml.etree.ElementTree as ET


def adb(*args):
    return subprocess.check_output(
        ["adb", *map(str, args)], timeout=90, text=True
    ).strip()


def screen():
    time.sleep(1.3)
    adb("shell", "uiautomator", "dump", "/sdcard/window.xml")
    nodes = list(
        ET.fromstring(adb("exec-out", "cat", "/sdcard/window.xml")).iter("node")
    )
    print(
        [
            (n.get("text")[:100], n.get("resource-id").split("/")[-1])
            for n in nodes
            if n.get("text") or n.get("clickable") == "true"
        ],
        flush=True,
    )
    return nodes


def tap(n):
    x, y, r, b = map(int, re.findall(r"\d+", n.get("bounds")))
    adb("shell", "input", "tap", (x + r) // 2, (y + b) // 2)


def start():
    selected = False
    for _ in range(7):
        nodes = screen()
        for n in nodes:
            m = re.search(r"ftp://[0-9.]+:(\d+)", n.get("text"), re.I)
            if m:
                return int(m[1])
        choices = {
            n.get("resource-id").split("/")[-1]: n
            for n in nodes
            if n.get("package") == "com.xiaomi.midrop"
        }
        if "anonymous_item" in choices and not selected:
            tap(choices["anonymous_item"])
            selected = True
            continue
        if "positive_btn" in choices and selected:
            tap(choices["positive_btn"])
            continue
        for t in ["start", "sign in anonymously", "anonymous login", "anonymous", "ok"]:
            match = next(
                (
                    n
                    for n in nodes
                    if n.get("text").lower() == t
                    and n.get("enabled") == "true"
                    and n.get("checked") != "true"
                    and n.get("package") == "com.xiaomi.midrop"
                ),
                None,
            )
            if match is not None:
                tap(match)
                break
        else:
            print(
                adb("shell", "dumpsys", "activity", "activities").split(
                    "mResumedActivity:"
                )[-1][:200]
            )
            break
    raise RuntimeError("No ShareMe FTP endpoint")


if __name__ == "__main__":
    print(start())
