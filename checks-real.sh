#!/usr/bin/env bash
# One real step of a Mix project's checks, for a test of Checks on Linux and macOS.
# Usage: checks-real.sh <project> <step> <stamp>
set -euo pipefail
# An action gets no HOME, and macOS has no getent.
HOME="$(eval echo "~$(id -un)")"
root="$PWD"
stamp="$root/$3"
# Steps leave their work outside their outputs, so every stamp has the script's
# checksum: a change to this script runs them all again.
export HOME LANG=C.UTF-8 LC_ALL=C.UTF-8 MIX_ENV=test
export PATH="$HOME/.local/share/mise/shims:$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"

if [ "$1" = toolchain ]; then
  # Only Linux runners have a prepare script in tuist.toml.
  bash sandbox/checks-prepare
  uname -sm
  erl -noshell -eval 'io:format("Erlang/OTP ~s~n", [erlang:system_info(otp_release)]), halt().'
  elixir --version
  mix local.hex --force --if-missing
  mix local.rebar --force --if-missing
  { elixir --version; cksum checks-real.sh; } >"$stamp"
  exit 0
fi

export MISE_TRUSTED_CONFIG_PATHS="$root"
cd "$1"
case "$2" in
  deps) mix deps.get --check-locked && mix deps.compile ;;
  format) mix format --check-formatted && echo "Every file is formatted." ;;
  compile) mix compile --warnings-as-errors ;;
  test) mix test ;;
esac
{ echo "$1 $2 passed"; cksum "$root/checks-real.sh"; } >"$stamp"
