#!/bin/bash
#MISE description="Install all necessary dependencies"

set -eo pipefail

if [[ "$OSTYPE" == "darwin"* ]]; then
  # A Tuist macOS sandbox ships with both already done; its setup script and sessions run `tuist install` themselves.
  if [[ -z "$CI" && ! -f /opt/tuist/agent-guide.md ]]; then
    tuist install
    tuist setup
  fi
fi
