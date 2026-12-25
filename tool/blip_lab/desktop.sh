set -euo pipefail
[[ "$GITHUB_ACTIONS" == true && "$RUNNER_ENVIRONMENT" == github-hosted ]]
cd "$RUNNER_TEMP"
curl --retry 2 -fsSL --max-time 90 'https://static.blip.net/linux/blip-1.2.9-linux-amd64.tar.gz' -o desktop.tgz
echo '9309b9a8bc25f470eb26f8b3bc62d1e1780521b451d6f50e4b4c7b6923a91b1f  desktop.tgz' | sha256sum -c -
tar -xzf desktop.tgz --no-same-owner
sudo apt-get update -qq
sudo apt-get install -y -qq xvfb xauth tesseract-ocr scrot libgtk-3-0t64 libsecret-1-0 libayatana-appindicator3-1 dbus-x11 > /tmp/blip-deps.log
dbus-run-session -- xvfb-run -a bash -ec '
  ./blip-1.2.9/bin/blip >/tmp/blip-start.log 2>&1 &
  app=$!
  sleep 12
  kill -0 "$app" || { head -12 /tmp/blip-start.log; exit 1; }
  scrot screen.png
  tesseract screen.png stdout --psm 11 > first-screen.txt
  cat first-screen.txt
  kill "$app"
'
if grep -Eqi "sign in|email|log in|sign up|create an account" first-screen.txt; then
  echo '- Linux client opened at sign-in.' > blip-linux.txt
else
  echo '- Linux client launched. Inspect startup text for next steps.' > blip-linux.txt
fi
