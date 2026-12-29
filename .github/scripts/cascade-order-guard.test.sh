#!/usr/bin/env bash
# Tests cascade-order-guard.sh against a fake `gh`: no credentials needed.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bin"

# The fake answers from files: runs.txt ("<id> <sha>" lines), jobs-<id>.txt
# (the last successful deploy's completed_at, or empty), compare-<base>.txt
# (the compare status). A missing file fails the call, like an API error.
cat > "$work/bin/gh" <<'EOF'
#!/usr/bin/env bash
dir="$FAKE_GH_DIR"
case "$2" in
  */workflows/server-production-deployment.yml/runs*) cat "$dir/runs.txt" ;;
  */actions/runs/*/jobs*) id="${2#*/actions/runs/}"; cat "$dir/jobs-${id%%/*}.txt" ;;
  */compare/*) base="${2#*/compare/}"; cat "$dir/compare-${base%%...*}.txt" ;;
  *) exit 1 ;;
esac
EOF
chmod +x "$work/bin/gh"

fail=0
check() {
  local name=$1 want=$2
  : > "$work/out"
  PATH="$work/bin:$PATH" FAKE_GH_DIR="$work" GITHUB_OUTPUT="$work/out" \
    REPO=tuist/tuist RUN_ID=9 HEAD_SHA=head GH_TOKEN=x \
    bash "$here/cascade-order-guard.sh" "Deploy to tuist" > /dev/null
  if [ "$(cat "$work/out")" = "proceed=$want" ]; then
    echo "ok - $name"
  else
    echo "not ok - $name: got '$(cat "$work/out")', want proceed=$want"
    fail=1
  fi
}
reset() { rm -f "$work"/*.txt; }

reset
printf '9 head\n8 older\n' > "$work/runs.txt"
echo 2026-12-02T10:00:00Z > "$work/jobs-8.txt"
echo ahead > "$work/compare-older.txt"
check "deploys a commit that contains the last deploy" true

echo identical > "$work/compare-older.txt"
check "redeploys the same commit" true

echo behind > "$work/compare-older.txt"
check "skips a commit older than the last deploy" false

echo diverged > "$work/compare-older.txt"
check "skips a commit the last deploy does not descend from" false

# Run 7 is newer than 6 but deployed earlier: the last deploy is 6's.
reset
printf '9 head\n7 newer-run\n6 older-run\n' > "$work/runs.txt"
echo 2026-12-02T10:00:00Z > "$work/jobs-7.txt"
echo 2026-12-02T11:00:00Z > "$work/jobs-6.txt"
echo ahead > "$work/compare-newer-run.txt"
echo behind > "$work/compare-older-run.txt"
check "compares with the latest-finishing deploy, not the newest run" false

# This run's own deploy (a rerun) is not the last deploy.
reset
printf '9 head\n8 older\n' > "$work/runs.txt"
echo 2026-12-02T12:00:00Z > "$work/jobs-9.txt"
: > "$work/jobs-8.txt"
check "ignores its own run and deploys without any earlier deploy" true

reset
printf '9 head\n8 older\n' > "$work/runs.txt"
check "deploys when a run's jobs cannot be read" true

# Runs are read in parallel; one failed read among them still counts.
reset
printf '9 head\n8 a\n7 b\n6 c\n' > "$work/runs.txt"
echo 2026-12-02T10:00:00Z > "$work/jobs-8.txt"
echo 2026-12-02T11:00:00Z > "$work/jobs-6.txt"
echo behind > "$work/compare-c.txt"
check "deploys when one of several runs' jobs cannot be read" true

reset
check "deploys when runs cannot be listed" true

# Early-stop: once batch 1 finds a deploy at 11:00Z, runs in batch 2 whose
# updated_at <= 11:00Z are never fetched (their missing jobs-*.txt would have
# caused a failed fetch -> proceed=true if fetched).
reset
{
  echo "9 head 2026-12-02T12:00:00Z"
  for id in 20 19 18 17 16 15 14 13 12 11; do
    echo "$id sha-$id 2026-12-02T11:30:00Z"
  done
  echo "10 old-run 2026-12-02T10:30:00Z"
} > "$work/runs.txt"
for id in 20 19 18 17 16 15 14 13 12; do
  : > "$work/jobs-$id.txt"
done
echo 2026-12-02T11:00:00Z > "$work/jobs-11.txt"
echo behind > "$work/compare-sha-11.txt"
check "stops fetching older batches once updated_at <= last_at" false

exit "$fail"
