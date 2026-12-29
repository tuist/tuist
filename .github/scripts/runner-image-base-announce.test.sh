#!/usr/bin/env bash
set -euo pipefail
script="$(cd "$(dirname "$0")" && pwd)/runner-image-base-announce.sh"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
export PROFILES_FILE="$scratch/profiles.json"
export PATH="$scratch:$PATH"
echo '["bundle-26", "bundle-27"]' > "$PROFILES_FILE"
base="ghcr.io/tuist/tuist-runner@sha256:$(printf 'a%.0s' {1..64})"
next="ghcr.io/tuist/tuist-runner@sha256:$(printf 'b%.0s' {1..64})"
cat > "$scratch/kubectl" <<BASH
#!/usr/bin/env bash
case " \$* " in
  *" get configmap tuist-upcoming-runner-bases "*) [ ! -f "$scratch/existing" ] || cat "$scratch/existing" ;;
  *" apply "*) cat > "$scratch/applied" ;;
  *) echo "Unexpected kubectl: \$*" >&2; exit 1 ;;
esac
BASH
chmod +x "$scratch/kubectl"

jq -n --arg base "$base" '{data: {"bundle-26.stacked": $base, "bundle-27.stacked": $base,
  "retired.stacked": $base}}' > "$scratch/existing"
GITHUB_SERVER_URL=https://github.com GITHUB_REPOSITORY=tuist/tuist GITHUB_RUN_ID=42 GITHUB_RUN_ATTEMPT=2 GITHUB_SHA=abc123 \
  bash "$script" tuist-runners "$(jq -cn --arg next "$next" '{"bundle-26.stacked": $next}')"
jq -e --arg next "$next" --arg base "$base" '
  .data == {"bundle-26.stacked": $next, "bundle-27.stacked": $base}
  and .metadata.name == "tuist-upcoming-runner-bases"
  and .metadata.namespace == "tuist-runners"
  and .metadata.labels["tuist.dev/upcoming-runner-bases"] == "true"
  and .metadata.annotations == {"tuist.dev/announced-by-run": "https://github.com/tuist/tuist/actions/runs/42/attempts/2",
    "tuist.dev/announced-from-commit": "abc123"}' "$scratch/applied" >/dev/null

# Reject moving tags, other repositories, standalone profiles and inactive keys
# before any write. A missing base keeps its previous entry, including on an
# all-missing pass; retirement alone removes entries.
for json in \
  '{"bundle-26.stacked":"ghcr.io/tuist/tuist-runner:base-bundle-26"}' \
  "$(jq -cn --arg base "$base" '{"bundle-26.stacked": ($base | sub("tuist-runner"; "other"))}')" \
  "$(jq -cn --arg base "$base" '{"bundle-26.standalone": $base}')" \
  "$(jq -cn --arg base "$base" '{"retired.stacked": $base}')"; do
  rm "$scratch/applied"
  if bash "$script" tuist-runners "$json"; then
    echo "Accepted invalid announcement: $json" >&2
    exit 1
  fi
  [ ! -f "$scratch/applied" ]
  touch "$scratch/applied"
done
bash "$script" tuist-runners '{}'
jq -e --arg base "$base" '.data == {"bundle-26.stacked": $base, "bundle-27.stacked": $base}' "$scratch/applied" >/dev/null
# A base the latest release is stacked on is never announced, whether the
# pass resolved it or an earlier pass did: hosts already hold it, and a plain
# pull would store a second copy. A changed base stays announced.
jq -n --arg base "$base" '{data: {"bundle-26.stacked": $base, "bundle-27.stacked": $base}}' > "$scratch/existing"
bash "$script" tuist-runners "$(jq -cn --arg next "$next" '{"bundle-26.stacked": $next}')" \
  "$(jq -cn --arg base "$base" '{"bundle-26.stacked": $base, "bundle-27.stacked": $base}')"
jq -e --arg next "$next" '.data == {"bundle-26.stacked": $next}' "$scratch/applied" >/dev/null
bash "$script" tuist-runners "$(jq -cn --arg next "$next" '{"bundle-26.stacked": $next}')" \
  "$(jq -cn --arg next "$next" '{"bundle-26.stacked": $next}')"
jq -e --arg base "$base" '.data == {"bundle-27.stacked": $base}' "$scratch/applied" >/dev/null

rm "$scratch/existing"
bash "$script" tuist-runners "$(jq -cn --arg base "$base" '{"bundle-26.stacked": $base}')"
jq -e --arg base "$base" '.data == {"bundle-26.stacked": $base}' "$scratch/applied" >/dev/null
echo 'runner-image-base-announce: ok'
