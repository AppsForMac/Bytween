set -euo pipefail
[[ "$GITHUB_ACTIONS" == true && "$RUNNER_ENVIRONMENT" == github-hosted ]]
id=$(xcrun simctl list devices available -j | python3 -c 'import json,sys; print(next(d["udid"] for k,v in json.load(sys.stdin)["devices"].items() if ".iOS-" in k for d in v if d["name"].startswith("iPhone")))')
trap 'xcrun simctl shutdown "$id" || true' EXIT
bundle=io.github.appsformac.bytween
root=$PWD
mkdir -p build/stable/tool/platform_lab
git archive d81d4b967b7259db728a39bf8ff2385c30cc2976 | tar -x -C build/stable
cp tool/platform_lab/{mobile,probe}.dart build/stable/tool/platform_lab/
for variant in candidate stable; do
  cd "$root"
  if [[ $variant == stable ]]; then cd build/stable; fi
  # Preserve typed probe timeouts for the same bounded retry policy on
  # both disposable builds. Do not change identity checks or deadlines.
  python3 - <<'PYCODE'
from pathlib import Path
p = Path('lib/core/sender.dart')
s = p.read_text()
guard = 'if (error is! SocketException && error is! TimeoutException) rethrow;'
assert s.count(guard) == 1
p.write_text(s.replace(guard, 'if (error is! SocketException) rethrow;'))
PYCODE
  flutter pub get --enforce-lockfile
  flutter build ios --simulator --debug -t tool/platform_lab/mobile.dart --dart-define=PLATFORM_LAB=true
  : > "$root/ios-$variant.jsonl"
done
# Each variant goes first for a single-file case and a multi-file case.
# Use fresh boots and installations outside the clock for all four blocks.
for block in 0:candidate 0:stable 1:stable 1:candidate; do
  group=${block%:*}
  variant=${block#*:}
  cd "$root"
  if [[ $variant == stable ]]; then cd build/stable; fi
  echo "iOS group $group, $variant"
  xcrun simctl bootstatus "$id" -b
  xcrun simctl install "$id" build/ios/iphonesimulator/Runner.app
  xcrun simctl launch "$id" "$bundle"
  data=$(xcrun simctl get_app_container "$id" "$bundle" data)
  printf '%s' "$group" > "$data/tmp/metrics.next"
  mv "$data/tmp/metrics.next" "$data/tmp/metrics.go"
  for ((n=0;n<240;n++)); do
    if [[ -f "$data/tmp/metrics.error" ]]; then
      if [[ -f "$data/tmp/metrics.jsonl" ]]; then
        cp "$data/tmp/metrics.jsonl" "$root/ios-$variant-partial.jsonl"
      fi
      cat "$data/tmp/metrics.error"
      exit 1
    fi
    if [[ -f "$data/tmp/metrics.done" ]]; then break; fi
    sleep 2
  done
  test -f "$data/tmp/metrics.done"
  test "$(wc -l < "$data/tmp/metrics.jsonl")" -eq 12
  cat "$data/tmp/metrics.jsonl" >> "$root/ios-$variant.jsonl"
  xcrun simctl uninstall "$id" "$bundle"
  xcrun simctl shutdown "$id"
done
trap - EXIT
for variant in candidate stable; do
  test "$(wc -l < "$root/ios-$variant.jsonl")" -eq 24
done
