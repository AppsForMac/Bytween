set -euo pipefail
[[ "$GITHUB_ACTIONS" == true && "$RUNNER_ENVIRONMENT" == github-hosted ]]
export PATH="$ANDROID_HOME/cmdline-tools/latest/bin:$ANDROID_HOME/platform-tools:$PATH"
echo "$ANDROID_HOME/platform-tools" >> "$GITHUB_PATH"
sudo chown "$USER" /dev/kvm
image="system-images;android-30;google_apis;x86_64"
sdkmanager "$image" "emulator" > /tmp/sdk.log &
sdk=$!
cd "$RUNNER_TEMP"
curl -fLsS --max-time 75 --retry 1 'https://pool.apk.aptoide.com/appupdater/com-xiaomi-midrop-34806-77592635-8c09e058ab65313cad9241c6aab86182.apk' -o share.apk || curl -fLsS --max-time 75 'https://d.apkpure.net/b/APK/com.xiaomi.midrop?version=34806' -o share.apk
echo '0bddb051cfa74a4b06bd9a6973425037122f8a53d40c93c86b671fd43f4fa909  share.apk' | sha256sum -c -
bt=$(ls -d "$ANDROID_HOME"/build-tools/* | sort -V | tail -1)
"$bt/apksigner" verify --print-certs share.apk | grep 'certificate SHA-256 digest: c9009d01ebf9f5d0302bc71b2fe9aa9a47a432bba17308a3111b75d7b2149025'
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
# Android may mark boot complete before the /sdcard alias is mounted.
# Check a write on the actual target, not just the backing directory.
ready=false
for i in {1..60}; do
  if timeout 6 adb shell 'test -d /sdcard && mkdir -p /sdcard/Download && mkdir -p /sdcard/Download/.bytween-lab-ready && rmdir /sdcard/Download/.bytween-lab-ready'; then
    ready=true
    break
  fi
  sleep 1
done
if [[ "$ready" != true ]]; then
  echo "Emulated downloads directory is not writable" >&2
  exit 1
fi
adb install -g share.apk
adb shell appops set com.xiaomi.midrop MANAGE_EXTERNAL_STORAGE allow
adb shell am start -W -a com.xiaomi.midrop.action.FTP -p com.xiaomi.midrop
