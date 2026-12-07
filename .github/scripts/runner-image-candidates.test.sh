#!/usr/bin/env bash
# Test how a production deploy rolls a runner image release out through
# candidate pools.

set -euo pipefail

SCRIPT="$(cd "$(dirname "$0")" && pwd)/runner-image-candidates.sh"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT

repo=ghcr.io/tuist/tuist-runner
old="sha256:$(printf 'a%.0s' {1..64})"
new="sha256:$(printf 'b%.0s' {1..64})"
newer="sha256:$(printf 'c%.0s' {1..64})"
bundle_old="sha256:$(printf 'd%.0s' {1..64})"
bundle_new="sha256:$(printf 'e%.0s' {1..64})"
started=1792670400

# Reads come from the fixtures; writes are appended to writes.log and
# applied to records.json, so consecutive deploys see what earlier ones wrote.
cat > "$scratch/kubectl" <<BASH
#!/usr/bin/env bash
case " \$* " in
  *" get runnerpools.tuist.dev "*) cat "$scratch/pools.json" ;;
  *" get configmaps "*"upcoming-runner-images"*) cat "$scratch/announcements.json" ;;
  *" get configmaps "*"runner-image-candidates"*) cat "$scratch/records.json" ;;
  *" patch configmap tuist-runner-image-candidates "*)
    echo "patch \${@: -1}" >> "$scratch/writes.log"
    jq --argjson p "\${@: -1}" '.items[0] *= \$p' "$scratch/records.json" > "$scratch/records.next"
    mv "$scratch/records.next" "$scratch/records.json" ;;
  *" exec deploy/tuist-tuist-server "*)
    echo "exec \${@: -1}" >> "$scratch/writes.log"
    [ -s "$scratch/outcomes.json" ] || exit 1
    echo "boot chatter"
    echo "OUTCOMES=\$(cat "$scratch/outcomes.json")" ;;
  *" create -f - "*)
    object="\$(cat)"
    echo "create \$object" >> "$scratch/writes.log"
    jq -n --argjson o "\$object" '{items: [\$o]}' > "$scratch/records.json" ;;
  *) exit 1 ;;
esac
BASH
chmod +x "$scratch/kubectl"

# 26.6 runs its standalone image on two pools (two shapes), bundle-27 its
# stacked image, and the line's candidate pool from an earlier deploy is
# ignored. 26.5 pins a tag and follows no release.
cat > "$scratch/pools.json" <<JSON
{"items": [
  {"metadata": {"namespace": "tuist-runners", "labels": {"tuist.dev/xcode-version": "26.6", "tuist.dev/runner-image-variant": "standalone"}}, "spec": {"image": "$repo@$old"}},
  {"metadata": {"namespace": "tuist-runners", "labels": {"tuist.dev/xcode-version": "26.6", "tuist.dev/runner-image-variant": "standalone"}}, "spec": {"image": "$repo@$old"}},
  {"metadata": {"namespace": "tuist-runners", "name": "pool-26-6-candidate", "labels": {"tuist.dev/xcode-version": "26.6", "tuist.dev/runner-image-variant": "standalone", "tuist.dev/runner-image-candidate": "true"}}, "spec": {"image": "$repo@$newer"}},
  {"metadata": {"namespace": "tuist-runners", "labels": {"tuist.dev/xcode-bundle": "bundle-27", "tuist.dev/runner-image-variant": "stacked"}}, "spec": {"image": "$repo@$bundle_old"}},
  {"metadata": {"namespace": "tuist-runners", "labels": {"tuist.dev/xcode-version": "26.5", "tuist.dev/runner-image-variant": "standalone"}}, "spec": {"image": "$repo:macos-26-5-pinned"}}
]}
JSON
echo '{"items": []}' > "$scratch/announcements.json"
echo '{"items": []}' > "$scratch/records.json"

# $1 the deploy's 26.6 digest, $2 its bundle-27 stacked digest, $3 seconds
# since $started, $4 the expected output, $5 description.
expect() {
  local actual
  : > "$scratch/writes.log"
  actual="$(PATH="$scratch:$PATH" NOW=$((started + $3)) bash "$SCRIPT" \
    "{\"26.6\": \"$1\", \"26.5\": \"$new\"}" "{\"bundle-27\": \"$2\"}" 2>/dev/null)"
  if [ "$actual" != "$(jq -c . <<< "$4")" ]; then
    echo "Expected $(jq -c . <<< "$4") for $5, got $actual." >&2
    exit 1
  fi
}

# A release that moves both lines: they stay where they are and the release's
# digests become their candidates, recorded from now.
expect "$new" "$bundle_new" 0 "{
  \"digests\": {\"26.6\": \"$old\", \"26.5\": \"$new\"}, \"stacked\": {\"bundle-27\": \"$bundle_old\"},
  \"candidates\": {\"26.6\": \"$new\"}, \"candidates_stacked\": {\"bundle-27\": \"$bundle_new\"}}" \
  "a release's first deploy"
jq -e --arg at "$(jq -rn --argjson t "$started" '$t | todate')" '.items[0]
  | .data["26.6.standalone"] != null and .data["bundle-27.stacked"] != null
  and (.metadata.annotations["tuist.dev/runner-image-candidate-since"] | fromjson
       | .["26.6.standalone"] == $at and .["bundle-27.stacked"] == $at)' "$scratch/records.json" >/dev/null \
  || { echo "Expected both candidates recorded at the first deploy, got $(cat "$scratch/records.json")" >&2; exit 1; }

# Inside the soak a deploy keeps them, and leaves their start alone.
expect "$new" "$bundle_new" 7199 "{
  \"digests\": {\"26.6\": \"$old\", \"26.5\": \"$new\"}, \"stacked\": {\"bundle-27\": \"$bundle_old\"},
  \"candidates\": {\"26.6\": \"$new\"}, \"candidates_stacked\": {\"bundle-27\": \"$bundle_new\"}}" \
  "a deploy inside the soak"
[ ! -s "$scratch/writes.log" ] || { echo "Expected no write inside the soak, got $(cat "$scratch/writes.log")" >&2; exit 1; }

# A newer release supersedes 26.6's candidate and starts its soak over, while
# bundle-27, whose digest did not change, is promoted.
expect "$newer" "$bundle_new" 7200 "{
  \"digests\": {\"26.6\": \"$old\", \"26.5\": \"$new\"}, \"stacked\": {\"bundle-27\": \"$bundle_new\"},
  \"candidates\": {\"26.6\": \"$newer\"}, \"candidates_stacked\": {}}" \
  "a newer release after bundle-27's soak"

# That deploy moved bundle-27's pool.
sed -i "s/$bundle_old/$bundle_new/" "$scratch/pools.json"

# A hold keeps every candidate past its soak.
jq '.items[0].metadata.annotations["tuist.dev/runner-image-candidates-hold"] = "true"' "$scratch/records.json" > "$scratch/held.json"
cp "$scratch/records.json" "$scratch/unheld.json"
mv "$scratch/held.json" "$scratch/records.json"
expect "$newer" "$bundle_new" 20000 "{
  \"digests\": {\"26.6\": \"$old\", \"26.5\": \"$new\"}, \"stacked\": {\"bundle-27\": \"$bundle_new\"},
  \"candidates\": {\"26.6\": \"$newer\"}, \"candidates_stacked\": {}}" \
  "held promotions"
mv "$scratch/unheld.json" "$scratch/records.json"

# Past its soak, a candidate whose outcomes cannot be read stays the candidate.
keep_newer="{
  \"digests\": {\"26.6\": \"$old\", \"26.5\": \"$new\"}, \"stacked\": {\"bundle-27\": \"$bundle_new\"},
  \"candidates\": {\"26.6\": \"$newer\"}, \"candidates_stacked\": {}}"
expect "$newer" "$bundle_new" 14400 "$keep_newer" "unreadable outcomes"
grep -qF 'outcomes("pool-26-6-candidate", DateTime.from_unix!(1792677600))' "$scratch/writes.log" \
  || { echo "Expected the outcomes of the candidate pool since its start, got $(cat "$scratch/writes.log")" >&2; exit 1; }

# 10 of 40 jobs failing on the candidate against 1 of 40 on the line's
# runners is a regression; it stays the candidate.
echo '{"candidate": {"jobs": 40, "failures": 10}, "control": {"jobs": 40, "failures": 1}}' > "$scratch/outcomes.json"
expect "$newer" "$bundle_new" 14400 "$keep_newer" "a regressed failure rate"

# Too few jobs to compare, and none failed on the candidate: the line probes
# alone promote it once it soaked, as on a line flagged accounts barely use.
echo '{"candidate": {"jobs": 1, "failures": 0}, "control": {"jobs": 0, "failures": 0}}' > "$scratch/outcomes.json"
cp "$scratch/records.json" "$scratch/before-promotion.json"
expect "$newer" "$bundle_new" 14400 "{
  \"digests\": {\"26.6\": \"$newer\", \"26.5\": \"$new\"}, \"stacked\": {\"bundle-27\": \"$bundle_new\"},
  \"candidates\": {}, \"candidates_stacked\": {}}" \
  "too few jobs with no failures"
cp "$scratch/before-promotion.json" "$scratch/records.json"

# Too few jobs to compare, but the candidate already failed MIN_EXCESS of
# them: it keeps soaking, until the longest soak is over.
echo '{"candidate": {"jobs": 6, "failures": 5}, "control": {"jobs": 0, "failures": 0}}' > "$scratch/outcomes.json"
expect "$newer" "$bundle_new" 14400 "$keep_newer" "too few jobs with failures on the candidate"
echo '{"candidate": {"jobs": 40, "failures": 6}, "control": {"jobs": 12, "failures": 1}}' > "$scratch/outcomes.json"
expect "$newer" "$bundle_new" 14400 "$keep_newer" "too few control jobs"
expect "$newer" "$bundle_new" $((7200 + 86400)) "{
  \"digests\": {\"26.6\": \"$newer\", \"26.5\": \"$new\"}, \"stacked\": {\"bundle-27\": \"$bundle_new\"},
  \"candidates\": {}, \"candidates_stacked\": {}}" \
  "too few jobs after the longest soak"

# A failure rate within chance of the control's promotes it: customers'
# failures are mostly their own code, so 6 of 40 against 3 of 40 is noise.
echo '{"candidate": {"jobs": 40, "failures": 6}, "control": {"jobs": 40, "failures": 3}}' > "$scratch/outcomes.json"
expect "$newer" "$bundle_new" 14400 "{
  \"digests\": {\"26.6\": \"$newer\", \"26.5\": \"$new\"}, \"stacked\": {\"bundle-27\": \"$bundle_new\"},
  \"candidates\": {}, \"candidates_stacked\": {}}" \
  "the newer release after its own soak"

# A release that skips staging promotes at once.
echo '{"items": []}' > "$scratch/records.json"
jq -n --arg image "$repo@$new" '{items: [{metadata: {namespace: "tuist-runners",
  annotations: {"tuist.dev/runner-image-staging": "skip"}}, data: {"26.6.standalone": $image}}]}' > "$scratch/announcements.json"
expect "$new" "$bundle_new" 0 "{
  \"digests\": {\"26.6\": \"$new\", \"26.5\": \"$new\"}, \"stacked\": {\"bundle-27\": \"$bundle_new\"},
  \"candidates\": {}, \"candidates_stacked\": {}}" \
  "an urgent release"

# A cluster it cannot read fails it, so the deploy moves the pools as before.
printf '#!/usr/bin/env bash\nexit 1\n' > "$scratch/kubectl"
if PATH="$scratch:$PATH" bash "$SCRIPT" "{\"26.6\": \"$new\"}" '{}' >/dev/null 2>&1; then
  echo "Expected the rollout to fail when the cluster cannot be read." >&2
  exit 1
fi

echo "All runner image candidate tests passed."
