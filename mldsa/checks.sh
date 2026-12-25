#!/usr/bin/env bash
# The checks of mldsa/, as an action of the root struo.star. An action gets
# no environment, so it finds the user's home and mise's tools itself.
set -euo pipefail
HOME="$(getent passwd "$(id -u)" | cut -d: -f6)"
export HOME LANG=C.UTF-8 PATH="$HOME/.local/share/mise/shims:$HOME/.local/bin:/usr/local/bin:/usr/bin:/bin"
cd "$(dirname "$0")"

mix local.hex --force --if-missing
mix deps.get --check-locked
mix format --check-formatted
mix compile --warnings-as-errors
mix test --warnings-as-errors
