#!/usr/bin/env bash
# Tests runner-image-line-probes-plan.sh against synthetic RunnerPool and Node
# lists: which pools a deploy moved, and which of those a host can already run.
set -euo pipefail
cd "$(dirname "$0")"
plan="$PWD/runner-image-line-probes-plan.sh"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }

golden() {
  local sum
  if command -v sha256sum >/dev/null 2>&1; then sum="$(printf '%s' "$1" | sha256sum)"; else sum="$(printf '%s' "$1" | shasum -a 256)"; fi
  echo "tuist.dev/golden-${sum:0:16}"
}

# pool NAME IMAGE LABELS-JSON [OS] [DISPATCH]
pool() {
  jq -nc --arg name "$1" --arg image "$2" --argjson labels "$3" --arg os "${4:-darwin}" --arg dispatch "${5:-shape-macos-ber1-$1}" \
    '{metadata: {name: $name, namespace: "tuist-runners", labels: $labels}, spec: {os: $os, image: $image, dispatchLabel: $dispatch}}'
}
xcode() { jq -nc --arg x "$1" '{"tuist.dev/xcode-version": $x, "tuist.dev/runner-image-variant": "stacked", "tuist.dev/shape-default": "true"}'; }

old=ghcr.io/tuist/tuist-runner@sha256:old
new=ghcr.io/tuist/tuist-runner@sha256:new
unstaged=ghcr.io/tuist/tuist-runner@sha256:unstaged

jq -nc --argjson items "[
  $(pool p-26-6 "$old" "$(xcode 26.6)"),
  $(pool p-27-1 "$old" "$(xcode 27.1)"),
  $(pool p-27-2-macos-27 "$old" "$(xcode 27.2-macos-27)"),
  $(pool p-bundle-27 "$old" '{"tuist.dev/xcode-bundle": "bundle-27", "tuist.dev/runner-image-variant": "stacked", "tuist.dev/shape-default": "true"}'),
  $(pool p-26-6-16vcpu-48gb "$old" '{"tuist.dev/xcode-version": "26.6", "tuist.dev/runner-image-variant": "stacked"}'),
  $(pool p-26-3 "$old" "$(xcode 26.3)"),
  $(pool p-pinned "$old" '{"tuist.dev/xcode-version": "26.0.1", "tuist.dev/shape-default": "true"}'),
  $(pool p-linux "$old" "$(xcode 26.6)" linux)
]" '{items: $items}' > "$work/before.json"

jq -nc --argjson items "[
  $(pool p-26-6 "$new" "$(xcode 26.6)"),
  $(pool p-27-1 "$old" "$(xcode 27.1)"),
  $(pool p-27-2-macos-27 "$new" "$(xcode 27.2-macos-27)"),
  $(pool p-bundle-27 "$new" '{"tuist.dev/xcode-bundle": "bundle-27", "tuist.dev/runner-image-variant": "stacked", "tuist.dev/shape-default": "true"}'),
  $(pool p-26-6-16vcpu-48gb "$new" '{"tuist.dev/xcode-version": "26.6", "tuist.dev/runner-image-variant": "stacked"}'),
  $(pool p-26-3 "$unstaged" "$(xcode 26.3)"),
  $(pool p-pinned "$new" '{"tuist.dev/xcode-version": "26.0.1", "tuist.dev/shape-default": "true"}'),
  $(pool p-linux "$new" "$(xcode 26.6)" linux),
  $(pool p-27-3-beta "$new" "$(xcode 27.3-beta)")
]" '{items: $items}' > "$work/after.json"

jq -nc --arg held "$(golden "$new")" '{items: [{metadata: {name: "b03", labels: {($held): "true"}}}, {metadata: {name: "b04", labels: {}}}]}' > "$work/nodes.json"
echo '{"bundle-27": ["27.0", "27.1", "27.2"]}' > "$work/bundles.json"

got="$("$plan" "$work/before.json" "$work/after.json" "$work/nodes.json" "$work/bundles.json" 2>"$work/stderr")"

# Moved and held: the 26.6 pool, the macOS 27 line (its Xcode without the OS
# suffix), the bundle (its Xcodes from the values) and a pool new in this
# deploy. Unchanged (27.1), other shapes, unstaged images (26.3), pinned pools
# without a variant label and Linux pools are not probed.
want='[
  {"line":"bundle-27","pool":"p-bundle-27","dispatch_label":"shape-macos-ber1-p-bundle-27","image":"'"$new"'","xcodes":["27.0","27.1","27.2"]},
  {"line":"26.6","pool":"p-26-6","dispatch_label":"shape-macos-ber1-p-26-6","image":"'"$new"'","xcodes":["26.6"]},
  {"line":"27.2-macos-27","pool":"p-27-2-macos-27","dispatch_label":"shape-macos-ber1-p-27-2-macos-27","image":"'"$new"'","xcodes":["27.2"]},
  {"line":"27.3-beta","pool":"p-27-3-beta","dispatch_label":"shape-macos-ber1-p-27-3-beta","image":"'"$new"'","xcodes":["27.3-beta"]}
]'
[ "$(jq -S . <<< "$got")" = "$(jq -S 'sort_by(.pool)' <<< "$want")" ] || fail "plan: got $got"
grep -q "Not probing ${unstaged}: no host holds it yet" "$work/stderr" || fail "unstaged image not reported: $(cat "$work/stderr")"

# A deploy that moved nothing probes nothing.
[ "$("$plan" "$work/after.json" "$work/after.json" "$work/nodes.json" "$work/bundles.json" 2>/dev/null)" = "[]" ] || fail "unchanged deploy planned probes"

# A first install (no pools before) probes every catalog pool whose image a host
# holds; p-27-1 stays on the old, unheld image and p-26-3 is unstaged.
echo '{"items": []}' > "$work/empty.json"
first="$("$plan" "$work/empty.json" "$work/after.json" "$work/nodes.json" "$work/bundles.json" 2>/dev/null | jq -c '[.[].pool] | sort')"
[ "$first" = '["p-26-6","p-27-2-macos-27","p-27-3-beta","p-bundle-27"]' ] || fail "first install: got $first"

echo "ok: runner-image-line-probes-plan"
