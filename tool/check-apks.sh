#!/bin/bash
set -euo pipefail
export PATH="$ANDROID_HOME/cmdline-tools/latest/bin:$ANDROID_HOME/emulator:$ANDROID_HOME/platform-tools:$ANDROID_HOME/build-tools/36.0.0:$PATH"
cd signed
test "$(ls *.apk | wc -l)" = 5
for f in *.apk; do
  apksigner verify --print-certs "$f" | grep -F 'certificate SHA-256 digest: 32050cab66201c3295800cc599de694e609b13f2253e0682abc57da27b292df6'
  if [[ $f == *1.0.0* ]]; then continue; fi
  aapt dump badging "$f" > badging
  grep -F "name='io.github.appsformac.bytween' versionCode='7' versionName='1.0.1'" badging
  abi=${f#*Android-}
  abi=${abi%.apk}
  if [[ "$abi" == and-TV ]]; then
    abis='arm64-v8a armeabi-v7a x86_64'
    test "$(stat -c %s "$f")" -lt 46000000
  else
    abis=$abi
    test "$(stat -c %s "$f")" -lt 19000000
  fi
  unzip -Z1 "$f" > entries
  for arch in $abis; do
    for lib in libflutter libapp libbytween_lanes; do
      grep -Fx "lib/$arch/$lib.so" entries
    done
  done
  test "$(grep -c '/libflutter.so$' entries)" = "$(wc -w <<<"$abis")"
done
sudo chown "$USER" /dev/kvm
if [[ "$DEVICE" == tv ]]; then
  sdkmanager --list > images.txt
  grep -E 'system-images;android-[0-9]+;(android-tv|google-tv);x86_64' images.txt
  image=$(awk '/system-images;android-(30|31|32|33|34|35);(android-tv|google-tv);x86_64/{print $1}' images.txt | sort -Vr | head -1)
  test -n "$image"
  echo "$image"
  profile=tv_1080p
  gpu=swiftshader
else
  image='system-images;android-33;google_apis;x86_64'
  profile=pixel_4
  gpu=swiftshader
fi
sdkmanager "$image" emulator > sdk.log
export ANDROID_AVD_HOME="$RUNNER_TEMP/tv-images"
mkdir -p "$ANDROID_AVD_HOME" "$HOME/.android"
avdmanager create avd -n lab -k "$image" -d "$profile" <<< no
if [[ ! -s "$ANDROID_AVD_HOME/lab.ini" ]]; then
   export ANDROID_AVD_HOME="$(dirname "$(find "$HOME" -name lab.ini -print -quit)")"
fi
if [[ ! -s "$HOME/.android/adbkey" ]]; then adb keygen "$HOME/.android/adbkey"; fi
export ADB_VENDOR_KEYS="$HOME/.android/adbkey"
adb start-server
pkg=io.github.appsformac.bytween
emulator @lab -no-window -no-audio -no-boot-anim -gpu "$gpu" -feature -Vulkan -no-snapshot -memory 3072 -cores 2 >emulator.log 2>&1 &
emu=$!
trap 'tail -16 emulator.log; timeout 8 adb logcat -b crash -d | tail -40 || true; kill "$emu" || true' EXIT
timeout 210 bash -c 'until [[ $(adb shell getprop sys.boot_completed 2>/dev/null | tr -d "\r") == 1 ]]; do sleep 3; done'
if [[ "$DEVICE" == tv ]]; then adb shell pm list features | grep leanback; fi
adb shell input keyevent 82
adb shell settings put system screen_off_timeout 1800000
sleep 8

adb install *1.0.0*.apk | grep Success
for f in *1.0.1*and-TV.apk *1.0.1*x86_64.apk; do
  echo "$f"
  adb install -r "$f" | grep Success
  adb shell pm grant "$pkg" android.permission.POST_NOTIFICATIONS
  adb shell am start -W -n "$pkg/.MainActivity" | grep 'Status: ok'
  sleep 12
  timeout 20 adb wait-for-device
  kill -0 "$emu"
  adb shell input keyevent DPAD_RIGHT
  sleep 1
  adb shell pidof "$pkg"
  adb shell dumpsys activity activities | grep -i resumed | grep -F "$pkg"
  adb shell am force-stop "$pkg"
  adb shell sync
  sleep 2
done
