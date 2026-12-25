#!/usr/bin/env bash
# Only for a fresh, disposable GitHub-hosted Linux VM.
set -euo pipefail
[[ "${GITHUB_ACTIONS:-}" == true && "${RUNNER_ENVIRONMENT:-}" == github-hosted ]]
umask 077
base=$PWD
root=$HOME
if [[ "${BYTWEEN_STORE:-}" == memory ]]; then root=/dev/shm; fi
work=$(mktemp -d "$root/bytween-lab.XXXXXXXX")
cd "$work"
cleanup() {
  for ns in bt-tx bt-rx; do
    sudo ip netns pids "$ns" | xargs -r sudo kill 2>/dev/null || true
    sudo ip netns del "$ns" || true
  done
  rm -rf -- "$work"
}
sudo ip netns add bt-tx
trap cleanup EXIT
sudo ip netns add bt-rx
sudo ip -n bt-tx link add name labtx type veth peer name labrx netns bt-rx
for side in tx rx; do
  n=1
  if [[ "$side" == rx ]]; then n=2; fi
  sudo ip -n bt-$side link set lo up
  sudo ip -n bt-$side addr add "10.71.0.$n/30" brd + dev "lab$side"
  sudo ip -n bt-$side link set dev "lab$side" up
  sudo ip netns exec bt-$side ethtool -K "lab$side" tso off gso off gro off
  # No default route. Limit IPv4 broadcast to the lab cable explicitly.
  sudo ip -n bt-$side route replace broadcast 255.255.255.255/32 dev "lab$side" table local
  sudo ip -n bt-$side route show table all
done

# The storage comparison uses no SSH tools or SSH credentials.
if [[ -n "${BYTWEEN_STORE:-}" || -n "${SPEED_TEST:-}" ]]; then
  python3 -u "$base/tool/lab/compare.py" "$base/build/lab"
  exit 0
fi

# Temporary keys and a pinned host, reachable only over the test cable.
ssh-keygen -q -t ed25519 -N '' -f host
ssh-keygen -q -t ed25519 -N '' -f client
echo "10.71.0.2 $(cat host.pub)" > known_hosts
cat > server.conf <<CONFIG
ListenAddress 10.71.0.2
HostKey $work/host
PidFile $work/server.pid
AuthorizedKeysFile $work/client.pub
AllowUsers $(id -un)
UsePAM yes
AuthenticationMethods publickey
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitRootLogin no
DisableForwarding yes
Subsystem sftp internal-sftp
CONFIG
cat > ssh.conf <<CONFIG
Host 10.71.0.2
  IdentityFile $work/client
  UserKnownHostsFile $work/known_hosts
  StrictHostKeyChecking yes
  IdentitiesOnly yes
  BatchMode yes
  Compression no
CONFIG
sudo mkdir -p /run/sshd
sudo ip netns exec bt-rx /usr/sbin/sshd -f "$work/server.conf" -E "$work/sshd.log"
python3 -u "$base/tool/lab/compare.py" "$base/build/lab" || {
  sudo tail -10 sshd.log
  exit 1
}
