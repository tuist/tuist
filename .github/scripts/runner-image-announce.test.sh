#!/usr/bin/env bash
# Test what a runner image release's announcement names while its images resolve.

set -euo pipefail

SCRIPT="$(cd "$(dirname "$0")" && pwd)/runner-image-announce.sh"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT

repo=ghcr.io/tuist/tuist-runner
image() { echo "$repo@sha256:$(printf "$1%.0s" {1..64})"; }
now=2026-12-03T15:51:33Z

# get prints the fixture (nothing when it is absent); apply records its flags
# and the object it was given.
# The run that writes the announcement, as GitHub Actions sets it.
export GITHUB_SERVER_URL=https://github.com GITHUB_REPOSITORY=tuist/tuist GITHUB_RUN_ID=42 GITHUB_RUN_ATTEMPT=2 GITHUB_SHA=abc123
cat > "$scratch/kubectl" <<BASH
#!/usr/bin/env bash
case " \$* " in
  *" get configmap tuist-upcoming-runner-images "*) [ -f "$scratch/existing.json" ] && cat "$scratch/existing.json" || true ;;
  *" apply "*) echo "\$*" > "$scratch/apply.args"; cat > "$scratch/applied.json" ;;
  *) exit 1 ;;
esac
BASH
chmod +x "$scratch/kubectl"
echo '["26.6", "27.2"]' > "$scratch/profiles.json"

fail() { echo "FAIL: $*" >&2; exit 1; }
announce() {
  PATH="$scratch:$PATH" PROFILES_FILE="$scratch/profiles.json" NOW="$now" \
    bash "$SCRIPT" tuist-runners "$1" 0.71.0 wait > /dev/null
}

# The previous release named every key; this run has resolved 26.6's new
# standalone image, 27.2's unchanged standalone one and 27.2's new stacked one.
# 99.9 left profiles.json.
jq -n --arg a "$(image a)" --arg s "$(image c)" --arg u "$(image e)" --arg r "$(image f)" --arg old "$(image 9)" '{
  metadata: {annotations: {"tuist.dev/runner-image-announced-at-by-image": ({
    "26.6.standalone": "2026-12-03T15:04:41Z", "26.6.stacked": "2026-12-03T15:04:41Z",
    "27.2.standalone": "2026-12-02T09:00:00Z", "27.2.stacked": "2026-12-02T09:00:00Z",
    "99.9.stacked": "2026-11-01T00:00:00Z"} | tojson)}},
  data: {"26.6.standalone": $a, "26.6.stacked": $s, "27.2.standalone": $u, "27.2.stacked": $old, "99.9.stacked": $r}}' \
  > "$scratch/existing.json"
announce "$(jq -cn --arg a "$(image b)" --arg u "$(image e)" --arg t "$(image d)" \
  '{"26.6.standalone": $a, "27.2.standalone": $u, "27.2.stacked": $t}')"

expected="$(jq -cn --arg a "$(image b)" --arg s "$(image c)" --arg u "$(image e)" --arg t "$(image d)" \
  '{"26.6.standalone": $a, "26.6.stacked": $s, "27.2.standalone": $u, "27.2.stacked": $t}')"
[ "$(jq -c .data "$scratch/applied.json")" = "$expected" ] ||
  fail "an unresolved key must keep its image and a retired profile's key must go: $(jq -c .data "$scratch/applied.json")"
times="$(jq -r '.metadata.annotations["tuist.dev/runner-image-announced-at-by-image"]' "$scratch/applied.json")"
[ "$times" = "$(jq -cn --arg now "$now" '{"26.6.standalone": $now, "26.6.stacked": "2026-12-03T15:04:41Z",
  "27.2.standalone": "2026-12-02T09:00:00Z", "27.2.stacked": $now}')" ] ||
  fail "a key keeps its time only while it names the same image: $times"
jq -e --arg now "$now" '.metadata.labels["tuist.dev/upcoming-runner-images"] == "true"
  and .metadata.namespace == "tuist-runners" and .metadata.name == "tuist-upcoming-runner-images"
  and .metadata.annotations["tuist.dev/runner-image-release"] == "0.71.0"
  and .metadata.annotations["tuist.dev/runner-image-announced-at"] == $now
  and .metadata.annotations["tuist.dev/runner-image-staging"] == "wait"
  and .metadata.annotations["tuist.dev/announced-by-run"] == "https://github.com/tuist/tuist/actions/runs/42/attempts/2"
  and .metadata.annotations["tuist.dev/announced-from-commit"] == "abc123"' "$scratch/applied.json" > /dev/null ||
  fail "announcement metadata: $(jq -c .metadata "$scratch/applied.json")"
grep -q -- '--server-side --field-manager=runner-image-release --force-conflicts' "$scratch/apply.args" ||
  fail "apply flags: $(cat "$scratch/apply.args")"

# A line the server holds (its annotation) keeps the image the server staged
# for it, and the annotation is not the apply's to write.
jq -n --arg s "$(image c)" '{
  metadata: {annotations: {"tuist.dev/runner-image-held-lines": ({"26.6.stacked": "rolled back"} | tojson)}},
  data: {"26.6.stacked": $s}}' > "$scratch/existing.json"
announce "$(jq -cn --arg a "$(image b)" --arg t "$(image d)" '{"26.6.standalone": $a, "26.6.stacked": $t}')"
[ "$(jq -c .data "$scratch/applied.json")" = "$(jq -cn --arg a "$(image b)" --arg s "$(image c)" \
  '{"26.6.stacked": $s, "26.6.standalone": $a}')" ] ||
  fail "a line the server holds must keep its image: $(jq -c .data "$scratch/applied.json")"
jq -e '.metadata.annotations | has("tuist.dev/runner-image-held-lines") | not' "$scratch/applied.json" > /dev/null ||
  fail "the apply must leave the server's hold annotation alone"

# The first announcement names only what the release resolved.
rm "$scratch/existing.json"
announce "$(jq -cn --arg a "$(image b)" '{"26.6.standalone": $a}')"
[ "$(jq -c .data "$scratch/applied.json")" = "$(jq -cn --arg a "$(image b)" '{"26.6.standalone": $a}')" ] ||
  fail "first announcement: $(jq -c .data "$scratch/applied.json")"

echo "runner-image-announce: ok"
