set -euo pipefail
[[ "$GITHUB_ACTIONS" == true && "$RUNNER_ENVIRONMENT" == github-hosted ]]
cd "$RUNNER_TEMP"
curl --retry 2 -fsSL --max-time 90 'https://static.blip.net/linux/blip-1.2.9-linux-amd64.tar.gz' -o desktop.tgz
echo '9309b9a8bc25f470eb26f8b3bc62d1e1780521b451d6f50e4b4c7b6923a91b1f  desktop.tgz' | sha256sum -c -
tar -xzf desktop.tgz --no-same-owner
echo "Desktop prerequisites"
command -v Xvfb || true
command -v import || true
command -v scrot || true
export DEBIAN_FRONTEND=noninteractive
sudo timeout 45 apt-get -o Acquire::Retries=0 -o Acquire::https::Timeout=8 -o Acquire::http::Timeout=8 update -qq || true
sudo timeout 55 apt-get -o Acquire::Retries=0 -o Acquire::https::Timeout=8 -o Acquire::http::Timeout=8 install -y -qq xvfb xauth scrot libgtk-3-0t64 libsecret-1-0 libayatana-appindicator3-1 dbus-x11 || true
echo "Starting Linux receiver"
timeout -k 5 38 dbus-run-session -- xvfb-run -a bash -ec '
  ./blip-1.2.9/bin/blip >/tmp/blip-start.log 2>&1 &
  app=$!
  sleep 12
  kill -0 "$app" || { head -12 /tmp/blip-start.log; exit 1; }
  if command -v scrot; then scrot screen.png; else import -window root screen.png; fi
  kill "$app"
'
test -s screen.png
echo '- Linux client opened. See the clean, signed-out screen in the run artifact.' > blip-linux.txt
