#!/bin/bash
#MISE description="Install all necessary dependencies"

set -eo pipefail

if [[ "$OSTYPE" == "darwin"* ]]; then
  if [[ -z "$CI" ]]; then
    # A Tuist macOS sandbox's setup script and sessions run `tuist install` themselves.
    if [[ ! -f /opt/tuist/agent-guide.md ]]; then
      tuist install
    fi
    # Installs the compilation cache proxy's launch agent, which the sandbox
    # image does not ship; its repository snapshot builds need it to publish.
    tuist setup
  fi
fi
