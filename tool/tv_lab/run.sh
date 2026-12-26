set -euo pipefail
[[ "$GITHUB_ACTIONS" == true && "$RUNNER_ENVIRONMENT" == github-hosted ]]
export PATH="$ANDROID_HOME/platform-tools:$ANDROID_HOME/emulator:$PATH"
# Create the disposable runner's ADB identity before the guest reads it.
mkdir -p "$HOME/.android"
if [[ ! -s "$HOME/.android/adbkey" ]]; then
  adb keygen "$HOME/.android/adbkey"
fi
export ADB_VENDOR_KEYS="$HOME/.android/adbkey"
adb start-server
emulator @lab -no-window -no-audio -no-boot-anim -gpu swiftshader -no-snapshot -memory 3072 -partition-size 6144 -cores 2 -camera-back none >build/lab/emulator.log 2>&1 &
emu=$!
cleanup(){
  timeout 5 adb logcat -d -s flutter AndroidRuntime | tail -35 || true
  tail -8 build/lab/emulator.log | grep -vi "key" || true
  kill "$emu" || true
  sudo ip netns del bt-tx || true
}
trap cleanup EXIT
sleep 3
kill -0 "$emu" || exit 1
timeout 180 bash -c 'until [[ $(adb shell getprop sys.boot_completed 2>/dev/null | tr -d "\r") == 1 ]]; do sleep 3; done'
# sys.boot_completed can precede package manager readiness after ADB reconnects.
timeout 60 bash -c 'until adb shell pm list features | grep leanback; do sleep 2; done'
adb shell getprop ro.build.fingerprint
adb shell df -h /data
adb shell input keyevent 82
adb install -r -t build/app/outputs/flutter-apk/app-profile.apk
adb shell pm grant io.github.appsformac.bytween android.permission.POST_NOTIFICATIONS
adb push build/lab/croc /data/local/tmp/croc
adb shell 'chmod 755 /data/local/tmp/croc; HOME=/data/local/tmp /data/local/tmp/croc --version' || echo 'Check guest binary'
sudo ip netns add bt-tx
sudo ip link add labrx type veth peer name labtx netns bt-tx
sudo ip addr add 10.71.0.2/30 dev labrx
sudo ip link set labrx up
sudo ip -n bt-tx link set lo up
sudo ip -n bt-tx addr add 10.71.0.1/30 dev labtx
sudo ip -n bt-tx link set labtx up
sudo ethtool -K labrx tso off gso off gro off
sudo ip netns exec bt-tx ethtool -K labtx tso off gso off gro off
python3 -u tool/tv_lab/drive.py
