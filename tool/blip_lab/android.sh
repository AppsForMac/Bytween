set -euo pipefail
[[ "$GITHUB_ACTIONS" == true && "$RUNNER_ENVIRONMENT" == github-hosted ]]
export PATH="$ANDROID_HOME/cmdline-tools/latest/bin:$ANDROID_HOME/platform-tools:$PATH"
echo "$ANDROID_HOME/platform-tools" >> "$GITHUB_PATH"
sudo chown "$USER" /dev/kvm
[[ "$1" == 33 || "$1" == 36 ]]
image="system-images;android-$1;google_apis;x86_64"
sdkmanager "$image" "emulator" > /tmp/sdk.log &
sdk=$!
cd "$RUNNER_TEMP"
curl -fsSL --max-time 60 --retry 2 'https://d.apkpure.net/b/XAPK/net.blip.android?version=latest' -o blip.xapk
apks=(net.blip.android.apk config.arm64_v8a.apk config.en.apk config.xhdpi.apk)
unzip -q blip.xapk "${apks[@]}"
sha256sum -c "$GITHUB_WORKSPACE/tool/blip_lab/android.sha256"
bt=$(ls -d "$ANDROID_HOME"/build-tools/* | sort -V | tail -1)
for apk in "${apks[@]}"; do
  "$bt/apksigner" verify --print-certs "$apk" | grep 'certificate SHA-256 digest: 01352ede0d91d7aa1170126a2ea9189ce1dcc221e1d144449f1326baba7f2d48'
done
wait "$sdk"
export ANDROID_AVD_HOME="$RUNNER_TEMP/avd"
mkdir -p "$ANDROID_AVD_HOME"
avdmanager create avd -n phone -k "$image" -d pixel_3 <<< no >/tmp/avd.log
if [[ ! -s "$ANDROID_AVD_HOME/phone.ini" ]]; then
  ini=$(find "$HOME" -name phone.ini -print -quit)
  test -s "$ini"
  export ANDROID_AVD_HOME="$(dirname "$ini")"
fi
"$ANDROID_HOME/emulator/emulator" -list-avds | grep -x phone
mkdir -p "$HOME/.android"
if [[ ! -s "$HOME/.android/adbkey" ]]; then adb keygen "$HOME/.android/adbkey"; fi
export ADB_VENDOR_KEYS="$HOME/.android/adbkey"
adb start-server
nohup "$ANDROID_HOME/emulator/emulator" -avd phone -no-window -no-audio -no-boot-anim -no-snapshot -gpu swiftshader -cores 2 -memory 3072 -partition-size 4096 -netdelay none -netspeed full >/tmp/emu.log 2>&1 </dev/null &
emu=$!
for i in {1..55}; do
  kill -0 "$emu" || { tail -30 /tmp/emu.log | grep -vi key; exit 1; }
  if [[ "$(timeout 5 adb shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" == 1 ]]; then break; fi
  sleep 2
done
adb shell getprop ro.product.cpu.abilist || { tail -40 /tmp/emu.log | grep -vi key; exit 1; }
adb shell input keyevent 82
adb shell svc wifi enable
adb shell df -h /data
for i in {1..30}; do adb shell test -d /storage/emulated/0 && break; sleep 1; done
adb shell mkdir -p /sdcard/Download
adb install-multiple "${apks[@]}"
adb logcat -c
adb shell am start -W -n net.blip.android/.MainActivity
sleep 10
adb logcat -b crash -d | head -60 || true
adb exec-out screencap -p > android.png
adb shell uiautomator dump /sdcard/start.xml
adb exec-out cat /sdcard/start.xml > start.xml
python3 - <<'PY'
import xml.etree.ElementTree as ET, re
from pathlib import Path
nodes=ET.parse('start.xml').iter('node')
labels=[a for n in nodes if n.get('package')=='net.blip.android' for a in (n.get('text'),n.get('content-desc')) if a]
print(labels)
if not labels:
    Path('blip-android.txt').write_text('- No visible Blip controls. Sender unavailable on this emulator.\n')
    raise SystemExit('No visible Blip controls')
result='opened at sign-in' if re.search('sign in|email|log in|sign up|create an account',' '.join(labels),re.I) else 'opened, inspect initial labels'
Path('blip-android.txt').write_text(f'- Android client {result}.\n')
PY
