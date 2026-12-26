set -euo pipefail
[[ "$GITHUB_ACTIONS" == true && "$RUNNER_ENVIRONMENT" == github-hosted ]]
id=$(xcrun simctl list devices available -j | python3 -c 'import json,sys; print(next(d["udid"] for k,v in json.load(sys.stdin)["devices"].items() if ".iOS-" in k for d in v if d["name"].startswith("iPhone")))')
trap 'xcrun simctl shutdown "$id" || true' EXIT
bundle=io.github.appsformac.bytween
root=$PWD
mkdir -p build/stable/tool/platform_lab
git archive d81d4b967b7259db728a39bf8ff2385c30cc2976 | tar -x -C build/stable
cp tool/platform_lab/mobile.dart build/stable/tool/platform_lab/
for variant in candidate stable; do
  cd "$root"
  if [[ $variant == stable ]]; then cd build/stable; fi
  # On both disposable checkouts retain the underlying probe exception in
  # the failure message. No timeout, retry or successful code path changes.
  python3 - <<'PYCODE'
from pathlib import Path
p = Path('lib/core/sender.dart')
s = p.read_text()
message = "'No reply from $host:$port."
assert s.count(message) == 1
p.write_text(s.replace(message, "'${error.runtimeType} ($error): No reply from $host:$port."))
PYCODE
  flutter pub get --enforce-lockfile
  flutter build ios --simulator --debug -t tool/platform_lab/mobile.dart --dart-define=PLATFORM_LAB=true
  # Start both variants on a fresh boot, outside the timed loop. The second
  # app must not inherit the previous run's active simulator session.
  xcrun simctl bootstatus "$id" -b
  xcrun simctl install "$id" build/ios/iphonesimulator/Runner.app
  xcrun simctl launch "$id" "$bundle"
  data=$(xcrun simctl get_app_container "$id" "$bundle" data)
  touch "$data/tmp/metrics.go"
  for ((n=0;n<240;n++)); do
    if [[ -f "$data/tmp/metrics.error" ]]; then cat "$data/tmp/metrics.error"; exit 1; fi
    if [[ -f "$data/tmp/metrics.done" ]]; then break; fi
    sleep 2
  done
  test -f "$data/tmp/metrics.done"
  cp "$data/tmp/metrics.jsonl" "$root/ios-$variant.jsonl"
  test "$(wc -l < "$root/ios-$variant.jsonl")" -eq 24
  xcrun simctl uninstall "$id" "$bundle"
  xcrun simctl shutdown "$id"
done
trap - EXIT
