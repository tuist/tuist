#!/usr/bin/env bash
# Tests which commit messages cascade-hotfix.sh sends straight to production.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
workflow="$here/../workflows/server-production-deployment.yml"
out="$(mktemp)"
trap 'rm -f "$out"' EXIT

fail=0
check() {
  local name=$1 message=$2 want=$3
  : > "$out"
  HEAD_MESSAGE="$message" GITHUB_OUTPUT="$out" bash "$here/cascade-hotfix.sh"
  if [ "$(cat "$out")" = "is-hotfix=$want" ]; then
    echo "ok - $name"
  else
    echo "not ok - $name: got '$(cat "$out")', want is-hotfix=$want"
    fail=1
  fi
}

check "a marker at the end of the subject" "fix(server): restore downloads (hotfix)" true
check "a marker before a squash merge's number" $'fix(server): restore downloads (hotfix) (#15070)\n\nBody.' true
check "a marker in another case" "fix(server): restore downloads (Hotfix)" true
check "a marker with Windows line endings" $'fix(server): restore downloads (hotfix)\r\n\r\nBody.' true
check "a marker only in the body" $'fix(server): limit pushes\n\nAgents never use (hotfix).' false
check "a marker on the line after the subject" $'fix(server): limit pushes\n(hotfix)' false
check "the word without parentheses" "fix(server): describe the hotfix path" false
check "a subject with shell syntax" "fix: \$(touch $out.ran) \`touch $out.ran\` * \"x\"" false
check "a dispatch, which has no commit message" "" false
if [ -e "$out.ran" ]; then echo "not ok - a subject ran as code"; rm -f "$out.ran"; fail=1; fi

# The script decides only if the workflow asks it, and nothing else reads the message.
wired() { grep -qxF -- "$1" "$workflow" || { echo "not ok - the workflow lacks: $1"; fail=1; }; }
wired '      is-hotfix: ${{ steps.hotfix.outputs.is-hotfix }}'
wired '      - id: hotfix'
wired '          HEAD_MESSAGE: ${{ github.event.head_commit.message }}'
wired '        run: bash .github/scripts/cascade-hotfix.sh'
if [ "$(grep -cF 'head_commit.message' "$workflow")" != 1 ]; then
  echo "not ok - the workflow reads the commit message elsewhere"
  fail=1
fi

exit "$fail"
