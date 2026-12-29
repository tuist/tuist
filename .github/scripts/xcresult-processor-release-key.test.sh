#!/usr/bin/env bash
set -euo pipefail

root="$(git rev-parse --show-toplevel)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

cd "$work"
git init -q -b main
git config user.name "test"
git config user.email "test@example.com"

mkdir -p \
  server/config server/lib server/native server/rel server/src \
  server/priv/docs/strings server/priv/docs/en server/priv/static server/priv/repo \
  server/test server/assets \
  condukt/lib condukt/priv \
  noora/lib noora/css noora/js \
  tuist_common/lib \
  mldsa/lib mldsa/c_src \
  tuist_ex/lib \
  .github/actions/xcresult-processor-release \
  .github/actions/mix-deps-get \
  .github/actions/mise-install

for f in \
  server/config/config.exs server/lib/a.ex server/mise.lock server/mise.toml \
  server/mix.exs server/mix.lock server/native/a.swift server/rel/env.sh server/src/a.erl \
  server/priv/docs/strings/en.yml server/priv/docs/en/guide.md server/priv/static/app.js \
  server/priv/repo/migrations.exs server/test/a_test.exs server/assets/app.css server/Dockerfile \
  condukt/mix.exs condukt/lib/a.ex condukt/priv/a.txt \
  noora/mix.exs noora/lib/a.ex noora/css/tokens.css noora/js/app.js \
  tuist_common/mix.exs tuist_common/lib/a.ex \
  mldsa/mix.exs mldsa/Makefile mldsa/lib/a.ex mldsa/c_src/a.c \
  tuist_ex/mix.exs tuist_ex/lib/a.ex \
  mise.toml mise.lock \
  .github/actions/xcresult-processor-release/action.yml \
  .github/actions/mix-deps-get/action.yml \
  .github/actions/mise-install/action.yml; do
  echo "v1" > "$f"
done

git add -A
git commit -q -m "initial"

base_key="$("$root/.github/scripts/xcresult-processor-release-key.sh" HEAD)"

# Editing excluded web/test/docs/docker files must keep the key identical.
echo "v2" > server/test/a_test.exs
echo "v2" > server/assets/app.css
echo "v2" > server/priv/static/app.js
echo "v2" > server/priv/docs/en/guide.md
echo "v2" > server/Dockerfile
echo "v2" > noora/js/app.js
git add -A
git commit -q -m "excluded edits"

after_excluded="$("$root/.github/scripts/xcresult-processor-release-key.sh" HEAD)"
if [[ "$base_key" != "$after_excluded" ]]; then
  echo "FAIL: excluded paths changed key ($base_key != $after_excluded)" >&2
  exit 1
fi

# Editing real inputs (server/lib, server/priv/docs/strings, new server/priv subdir) must change the key.
for path in server/lib/a.ex server/priv/docs/strings/en.yml server/priv/new_dir/data.json; do
  mkdir -p "$(dirname "$path")"
  echo "changed" > "$path"
  git add "$path"
  git commit -q -m "change $path"
  next_key="$("$root/.github/scripts/xcresult-processor-release-key.sh" HEAD)"
  if [[ "$next_key" == "$after_excluded" ]]; then
    echo "FAIL: editing $path did not change key" >&2
    exit 1
  fi
  after_excluded="$next_key"
done

# Sanity check against the real repository HEAD.
real_key="$(cd "$root" && "$root/.github/scripts/xcresult-processor-release-key.sh" HEAD)"
[[ "$real_key" =~ ^[a-f0-9]{32}$ ]]

echo "ok - xcresult-processor-release-key ignores non-release paths and invalidates on release inputs"
