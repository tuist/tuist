#!/usr/bin/env bash
# Prints the Debian suites (bookworm, trixie) the managed server image needs
# for the given environments, one per line, deduplicated. Each environment's
# suite is server.image.debianSuite from the chart's managed overlays (empty
# means bookworm), the same value the chart uses to pick the `-trixie` tag.
# DEBIAN_SUITE_OVERRIDE, when set, replaces it for every environment.
#
#   server-debian-suite.sh staging
#   server-debian-suite.sh canary production
set -euo pipefail

chart="${HELM_CHART_PATH:-infra/helm/tuist}"
[ "$#" -gt 0 ] || { echo "usage: $0 <environment>..." >&2; exit 64; }

for environment in "$@"; do
  suite="${DEBIAN_SUITE_OVERRIDE:-}"
  if [ -z "$suite" ]; then
    suite="$(yq ea '. as $item ireduce ({}; . * $item) | .server.image.debianSuite // ""' \
      "$chart/values-managed-common.yaml" "$chart/values-managed-$environment.yaml")"
  fi
  case "${suite:-bookworm}" in
    bookworm | trixie) echo "${suite:-bookworm}" ;;
    *)
      echo "server.image.debianSuite must be bookworm or trixie, not '$suite' ($environment)." >&2
      exit 1
      ;;
  esac
done | sort -u
