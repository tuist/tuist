#!/usr/bin/env bash
set -euo pipefail

# Use the last image-input change reachable from the checked-out deployment,
# not the server commit: unrelated deploys must not replace every sandboxd Pod.
# Documentation is not an input either: a new tag makes every repository disk
# snapshot unusable (the server only offers ones whose tag a node runs). Other
# Markdown, such as agent-home's SKILL.md, is guest content and still counts.
source_sha=$(git log -1 --format=%H HEAD -- \
  infra/sandbox-image \
  infra/amp-orbs \
  infra/claude-code-runners \
  .github/workflows/sandbox-image.yml \
  .github/scripts/sandbox-image-version.sh \
  .github/scripts/sandbox-rootfs-source.sh \
  ':(exclude,glob)**/AGENTS.md' \
  ':(exclude,glob)**/CLAUDE.md' \
  ':(exclude,glob)**/README.md' \
  ':(exclude)infra/sandbox-image/remote-execution.md')
if [[ ! "$source_sha" =~ ^[0-9a-f]{40}$ ]]; then
  echo "Cannot resolve sandbox template source commit" >&2
  exit 1
fi
printf 'sha-%s\n' "${source_sha:0:12}"
