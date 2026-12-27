#!/usr/bin/env bash
# One real step of a Mix project's checks, for the Checks staging test.
# Usage: checks-real.sh <project> <step> <stamp>
set -euo pipefail
HOME="$(getent passwd "$(id -u)" | cut -d: -f6)"
root="$PWD"
stamp="$root/$3"
export HOME LANG=C.UTF-8 LC_ALL=C.UTF-8 MIX_ENV=test
export PATH="$HOME/.local/share/mise/shims:$HOME/.local/bin:/usr/local/bin:/usr/bin:/bin"

if [ "$1" = toolchain ]; then
  # What tuist.toml's [checks.linux] prepare does once it is on main.
  bash sandbox/checks-prepare
  erl -noshell -eval 'io:format("Erlang/OTP ~s~n", [erlang:system_info(otp_release)]), halt().'
  elixir --version
  mix local.hex --force --if-missing
  mix local.rebar --force --if-missing
  elixir --version >"$stamp"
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
echo "$1 $2 passed" >"$stamp"
