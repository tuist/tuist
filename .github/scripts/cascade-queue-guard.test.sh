#!/usr/bin/env bash
# Tests cascade-queue-guard.sh against a fake `gh` that applies the script's
# own --jq filters to JSON fixtures: no credentials needed.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bin"

# runs.json answers the runs listing, jobs-<id>.json a run's jobs. A missing
# file fails the call, like an API error.
cat > "$work/bin/gh" <<'EOF'
#!/usr/bin/env bash
dir="$FAKE_GH_DIR"
path="$2"
filter="$4"
case "$path" in
  */workflows/server-production-deployment.yml/runs*) file="$dir/runs.json" ;;
  */actions/runs/*/jobs*) id="${path#*/actions/runs/}"; file="$dir/jobs-${id%%/*}.json" ;;
  *) exit 1 ;;
esac
[ -f "$file" ] || exit 1
jq -r "$filter" "$file"
EOF
chmod +x "$work/bin/gh"

fail=0
check() {
  local name=$1 want=$2
  : > "$work/out"
  PATH="$work/bin:$PATH" FAKE_GH_DIR="$work" GITHUB_OUTPUT="$work/out" \
    REPO=tuist/tuist RUN_ID=10 GH_TOKEN=x \
    bash "$here/cascade-queue-guard.sh" "Canary / " "Queue for canary" > /dev/null
  if [ "$(cat "$work/out")" = "proceed=$want" ]; then
    echo "ok - $name"
  else
    echo "not ok - $name: got '$(cat "$work/out")', want proceed=$want"
    fail=1
  fi
}
reset() { rm -f "$work"/*.json; }
runs() { printf '{"workflow_runs":[%s]}' "$1" > "$work/runs.json"; }
jobs() { printf '{"jobs":[%s]}' "$2" > "$work/jobs-$1.json"; }
run() { printf '{"id":%s,"status":"%s"}' "$1" "$2"; }
job() { printf '{"name":"%s","status":"%s","conclusion":%s}' "$1" "$2" "$(if [ -n "${3:-}" ]; then printf '"%s"' "$3"; else echo null; fi)"; }

reset
runs "$(run 10 in_progress),$(run 9 in_progress)"
jobs 10 "$(job 'Build server image' completed)"
jobs 9 "$(job 'Canary / canary / Guard production source' pending)"
check "an older run waiting for canary does not hold this one back" true

reset
runs "$(run 11 pending),$(run 10 in_progress)"
jobs 11 "$(job 'Canary / canary / Guard production source' pending)"
check "skips when a newer run is already waiting for canary" false

reset
runs "$(run 11 in_progress),$(run 10 in_progress)"
jobs 11 "$(job 'Canary / canary / Deploy to tuist-canary' in_progress)"
check "skips when a newer run holds canary" false

reset
runs "$(run 11 in_progress),$(run 10 in_progress)"
jobs 11 "$(job 'Canary / canary / Guard production source' completed),$(job 'Build server image' in_progress),$(job 'Production / order' pending)"
check "a newer run past canary or still building does not hold this one back" true

reset
runs "$(run 11 in_progress),$(run 10 in_progress)"
jobs 11 "$(job 'Queue for canary' completed success),$(job 'Build server image' completed success)"
check "skips when a newer run passed its queue and its canary jobs are not listed yet" false

reset
runs "$(run 11 in_progress),$(run 10 in_progress)"
jobs 11 "$(job 'Queue for canary' completed success),$(job 'Canary' completed skipped)"
check "a newer run that skipped canary does not hold this one back" true

reset
runs "$(run 11 in_progress),$(run 10 in_progress)"
jobs 11 "$(job 'Queue for canary' completed success),$(job 'Canary / canary / Guard production source' completed success),$(job 'Production / production / Deploy to tuist' pending)"
check "a newer run past canary does not hold this one back" true

reset
runs "$(run 11 in_progress),$(run 10 in_progress)"
jobs 11 "$(job 'Queue for canary' in_progress),$(job 'Build server image' completed success)"
check "a newer run still in its queue job does not hold this one back" true

reset
runs "$(run 11 completed),$(run 10 in_progress)"
jobs 11 "$(job 'Canary / canary / Guard production source' pending)"
check "ignores completed runs" true

reset
runs "$(run 11 pending)"
check "requests the lock when a newer run's jobs cannot be read" true

reset
check "requests the lock when runs cannot be listed" true

exit "$fail"
