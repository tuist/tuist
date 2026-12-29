#!/usr/bin/env bash
# Checks how much of Kubernetes' 1 MiB Secret limit a Helm release would use.
#
# Helm stores every release revision in a Secret: the rendered manifest, the
# hooks, the values and the whole packaged chart, as base64(gzip(json)). When
# that is over 1048576 bytes, `helm upgrade` fails creating the Secret
# ("data: Too long"), which is how the production deploys of 6 Dec 2026
# failed. This renders the release with a client-side dry run (no cluster
# needed), encodes it the way Helm's Secret driver does, and reports its size.
#
# Usage: helm-release-size.sh <release> <chart> [helm install args...]
#   WARN_PERCENT (default 85) warns above this share of the limit.
#   FAIL_PERCENT (default 95) fails above it. PR checks render with
#   placeholder values, so they fail with headroom; the deploy passes 100.
set -euo pipefail

release="$1"
chart="$2"
shift 2
warn_percent="${WARN_PERCENT:-85}"
fail_percent="${FAIL_PERCENT:-95}"
limit=1048576

rendered="$(mktemp)"
trap 'rm -f "$rendered"' EXIT
helm install "$release" "$chart" --dry-run=client -o json "$@" >"$rendered"

# Go's json.Marshal, which Helm uses, escapes <, > and & inside strings; those
# characters only occur inside strings, so replacing them matches it. Go's
# gzip at BestCompression, which Helm uses, comes out about 0.8% larger than
# GNU gzip -9 on this chart's releases, so add 1%.
gnu_size="$(jq -c . "$rendered" |
  sed -e 's/</\\u003c/g' -e 's/>/\\u003e/g' -e 's/&/\\u0026/g' |
  gzip -9 | base64 -w0 | wc -c)"
size=$((gnu_size * 101 / 100))
percent=$((size * 100 / limit))
message="Helm release ${release} from ${chart} needs ${size} of ${limit} bytes (${percent}%) in its release Secret."

if [ "$size" -gt $((limit * fail_percent / 100)) ]; then
  echo "::error title=Helm release too large::${message} Over ${fail_percent}% fails: move templates or files out of the chart (see .helmignore) or into another release."
  exit 1
elif [ "$size" -gt $((limit * warn_percent / 100)) ]; then
  echo "::warning title=Helm release near the Secret limit::${message} Over ${fail_percent}% fails."
else
  echo "$message"
fi
