#!/usr/bin/env bash
set -euo pipefail

source_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
fixture=$(mktemp -d)
trap 'rm -rf "$fixture"' EXIT
export CALL_LOG="$fixture/calls" PATH="$fixture:$PATH"
cat > "$fixture/tuist-cache-volume" <<'CLIENT'
#!/bin/bash
if [ "$1" = -h ]; then
  echo 'Usage of tuist-cache-volume:' >&2
  echo '  -key string' >&2
  echo '  -path value' >&2
  if [ -n "${CLIENT_SUPPORTS_SIZE-1}" ]; then
    echo '  -size string' >&2
    exit 0
  fi
  exit 2
fi
jq -cn --args '$ARGS.positional' -- "$@" >> "$CALL_LOG"
if [ -n "${ROUTING_LOG:-}" ]; then
  printf '%s|%s|%s|%s\n' "${TUIST_CACHE_VOLUME_URL-}" "${TUIST_CACHE_VOLUME_POD-}" "${TUIST_CACHE_VOLUME_UID-}" \
    "${TUIST_RUNNER_REPORT_TOKEN-}" >> "$ROUTING_LOG"
fi
exit "${CLIENT_EXIT:-0}"
CLIENT
chmod +x "$fixture/tuist-cache-volume"
cd "$fixture"
export BUILDKITE_PLUGIN_CONFIGURATION='{"volumes":[{"key":"gradle;$(touch should-not-exist)","path":"cache directory"},{"key":"npm","path":".npm"}]}'
bash "$source_dir/buildkite/hooks/pre-command"
jq -se '.[0] == ["--key","gradle;$(touch should-not-exist)","--path","cache directory"] and .[1] == ["--key","npm","--path",".npm"] and length == 2' "$CALL_LOG" >/dev/null
[[ ! -e should-not-exist ]]
echo 'ok: Buildkite mounts multiple volumes with literal arguments'

rm "$CALL_LOG"
export BUILDKITE_PLUGIN_CONFIGURATION='{"volumes":[{"key":"shared","path":[".npm","cache $(literal)","~/.cache/pip"]},{"key":"single","path":["only"]}]}'
bash "$source_dir/buildkite/hooks/pre-command"
jq -se '.[0] == ["--key","shared","--path",".npm","--path","cache $(literal)","--path","~/.cache/pip"] and .[1] == ["--key","single","--path","only"] and length == 2' "$CALL_LOG" >/dev/null
echo 'ok: Buildkite passes every path of a volume to one client call'

rm "$CALL_LOG"
for config in '{}' '{"volumes":[]}' '{"volumes":[{"path":"p"}]}' '{"volumes":[{"key":"ok","path":".ok"},{"key":"bad"}]}' '{"volumes":[{"key":"x","path":"a\nb"}]}' '{"volumes":[{"key":"x","path":[]}]}' '{"volumes":[{"key":"x","path":["a",""]}]}' '{"volumes":[{"key":"x","path":["a","b\nc"]}]}' '{"volumes":[{"key":"x","path":[1]}]}' '{"volumes":[{"key":"x","path":{"a":"b"}}]}' "$(jq -cn '{volumes: [range(9) | {key:"x",path:"p"}]}')" '{"volumes":[{"key":"ok","path":".ok"},{"key":"","path":"p"}]}' '{"volumes":[{"key":"ok","path":".ok"},{"path":"p","cache":"x"}]}' "$(jq -cn '{volumes: [{path: [range(17) | "p\(.)"]}]}')" '{"volumes":[{"key":"ok","path":".ok"},{"path":"p","size":50}]}' '{"volumes":[{"key":"ok","path":".ok"},{"key":"tuist-gradle","path":"p"}]}' '{"volumes":[{"key":"ok","path":".ok"},{"key":"Tuist-Mine","path":"p"}]}' '{"volumes":[{"key":"ok","path":".ok"},{"path":"p","size":"0gb"}]}' '{"volumes":[{"key":"ok","path":".ok"},{"path":"p","size":"101gb"}]}' '{"volumes":[{"key":"ok","path":".ok"},{"path":"p","size":"50"}]}' '{"volumes":[{"key":"ok","path":".ok"},{"path":"p","size":"50gib"}]}' '{"volumes":[{"key":"ok","path":".ok"},{"path":"p","size":"2.5gb"}]}'; do
  if BUILDKITE_PLUGIN_CONFIGURATION="$config" bash "$source_dir/buildkite/hooks/pre-command" > "$fixture/error" 2>&1; then
    echo 'FAIL: accepted invalid Buildkite configuration' >&2; exit 1
  fi
  [[ ! -e "$CALL_LOG" ]]
done
echo 'ok: Buildkite validates every entry before attachment'

for key in tuist-gradle Tuist-Mine; do
  BUILDKITE_PLUGIN_CONFIGURATION="{\"volumes\":[{\"key\":\"$key\",\"path\":\"p\"}]}" bash "$source_dir/buildkite/hooks/pre-command" > "$fixture/error" 2>&1 && exit 1
  grep -q 'reserved for Tuist' "$fixture/error"
done
BUILDKITE_PLUGIN_CONFIGURATION='{"volumes":[{"key":"k","path":"p","size":"50"}]}' bash "$source_dir/buildkite/hooks/pre-command" > "$fixture/error" 2>&1 && exit 1
grep -q 'invalid cache volume size "50": use a whole number of GB from 1gb to 100gb, such as 50gb' "$fixture/error"
[[ ! -e "$CALL_LOG" ]]
echo 'ok: Buildkite explains reserved keys and invalid sizes'

export BUILDKITE_PLUGIN_CONFIGURATION="$(jq -cn '{volumes: [{key: "deps", path: [range(16) | "p\(.)"], size: "50GB"}, {key: "npm", path: ".npm", size: "5gb"}, {key: "pip", path: "pip"}]}')"
bash "$source_dir/buildkite/hooks/pre-command" > "$fixture/log" 2>&1
jq -se '.[0] == (["--key","deps"] + [range(16) | "--path", "p\(.)"] + ["--size","50GB"]) and .[1] == ["--key","npm","--path",".npm","--size","5gb"] and .[2] == ["--key","pip","--path","pip"] and length == 3' "$CALL_LOG" >/dev/null
if grep -q 'does not support size' "$fixture/log"; then echo 'FAIL: unexpected warning' >&2; exit 1; fi
echo 'ok: Buildkite passes each volume size'

rm "$CALL_LOG"
CLIENT_SUPPORTS_SIZE= bash "$source_dir/buildkite/hooks/pre-command" > "$fixture/log" 2>&1
jq -se '.[0] == (["--key","deps"] + [range(16) | "--path", "p\(.)"]) and .[1] == ["--key","npm","--path",".npm"] and length == 3' "$CALL_LOG" >/dev/null
[[ $(grep -c 'does not support size' "$fixture/log") == 1 ]]
echo 'ok: Buildkite warns once and attaches without sizes on an older client'
rm "$CALL_LOG"

export BUILDKITE_PLUGIN_CONFIGURATION='{"volumes":[{"key":"one","path":".one"},{"key":"two","path":".two"}]}'
status=0
CLIENT_EXIT=7 bash "$source_dir/buildkite/hooks/pre-command" || status=$?
[[ "$status" == 7 && $(jq -s length "$CALL_LOG") == 1 ]]
echo 'ok: a client failure stops later mounts'

bash "$source_dir/buildkite/package.sh" "$fixture/package"
[[ -x "$fixture/package/hooks/pre-command" ]]
[[ $(cat "$fixture/package/SOURCE_COMMIT") == "$(git -C "$source_dir" rev-parse HEAD)" ]]
rm "$CALL_LOG"
bash "$fixture/package/hooks/pre-command"
[[ -s "$CALL_LOG" ]]
echo 'ok: Buildkite package runs independently with an executable hook'

# Run the shell block from the actual distributed GitLab template.
sed -n 's/^      //p' "$source_dir/gitlab/cache-volume.yml" > "$fixture/gitlab.sh"
[[ -s "$fixture/gitlab.sh" ]]
rm "$CALL_LOG"
TUIST_VOLUME_KEY=cache TUIST_VOLUME_PATH='cache $(literal)' bash -e "$fixture/gitlab.sh"
jq -se 'length == 1 and .[0] == ["--key","cache","--path","cache $(literal)"]' "$CALL_LOG" >/dev/null
echo 'ok: GitLab passes literal key and path arguments'

rm "$CALL_LOG"
if TUIST_VOLUME_KEY=cache TUIST_VOLUME_PATH='' bash -e "$fixture/gitlab.sh" > "$fixture/error" 2>&1; then
  echo 'FAIL: GitLab accepted missing inputs' >&2; exit 1
fi
[[ ! -e "$CALL_LOG" ]]
echo 'ok: GitLab rejects missing inputs before calling the client'

for key in '' ' '; do
  if TUIST_VOLUME_KEY="$key" TUIST_VOLUME_PATH=cache bash -e "$fixture/gitlab.sh" > "$fixture/error" 2>&1; then
    echo 'FAIL: GitLab accepted a missing key' >&2; exit 1
  fi
  grep -q 'Set TUIST_VOLUME_KEY' "$fixture/error"
done
if (unset TUIST_VOLUME_KEY; TUIST_VOLUME_PATH=cache bash -e "$fixture/gitlab.sh") > "$fixture/error" 2>&1; then
  echo 'FAIL: GitLab accepted an unset key' >&2; exit 1
fi
[[ ! -e "$CALL_LOG" ]]
echo 'ok: GitLab requires a key'

for key in tuist-gradle TUIST-mine; do
  if TUIST_VOLUME_KEY="$key" TUIST_VOLUME_PATH=cache bash -e "$fixture/gitlab.sh" > "$fixture/error" 2>&1; then
    echo 'FAIL: GitLab accepted a reserved key' >&2; exit 1
  fi
  grep -q 'reserved for Tuist' "$fixture/error"
done
[[ ! -e "$CALL_LOG" ]]
echo 'ok: GitLab rejects reserved keys before calling the client'

TUIST_VOLUME_KEY=cache TUIST_VOLUME_PATH=cache TUIST_VOLUME_SIZE=' 50gb ' bash -e "$fixture/gitlab.sh" > "$fixture/log" 2>&1
CLIENT_SUPPORTS_SIZE= TUIST_VOLUME_KEY=cache TUIST_VOLUME_PATH=cache TUIST_VOLUME_SIZE=50gb bash -e "$fixture/gitlab.sh" > "$fixture/log" 2>&1
jq -se 'length == 2 and .[0] == ["--key","cache","--path","cache","--size","50gb"] and .[1] == ["--key","cache","--path","cache"]' "$CALL_LOG" >/dev/null
grep -q 'does not support size' "$fixture/log"
echo 'ok: GitLab passes the size only to a client that supports it'

rm -f "$CALL_LOG"
TUIST_VOLUME_KEY=shared TUIST_VOLUME_PATH=$'  .npm\n\n\t~/.cache/pip  \r\n   \n cache $(literal) \n' bash -e "$fixture/gitlab.sh"
jq -se 'length == 1 and .[0] == ["--key","shared","--path",".npm","--path","~/.cache/pip","--path","cache $(literal)"]' "$CALL_LOG" >/dev/null
echo 'ok: GitLab passes each nonblank line as one trimmed path'

rm "$CALL_LOG"
if TUIST_VOLUME_KEY=cache TUIST_VOLUME_PATH=$' \n\t\n' bash -e "$fixture/gitlab.sh" > "$fixture/error" 2>&1; then
  echo 'FAIL: GitLab accepted blank paths' >&2; exit 1
fi
[[ ! -e "$CALL_LOG" ]]
grep -q 'at least one path' "$fixture/error"
echo 'ok: GitLab rejects blank paths before calling the client'

# Run the actual distributed Bitrise step with its inputs as Bitrise passes
# them: one environment variable per input.
bitrise_step() { env -u TUIST_CACHE_VOLUME_URL -u TUIST_CACHE_VOLUME_POD -u TUIST_CACHE_VOLUME_UID \
  TUIST_RUNNER_JOB_ENV="${BITRISE_JOB_ENV:-$fixture/no-job-env}" "$@" bash "$source_dir/bitrise/step.sh"; }
rm -f "$CALL_LOG"
bitrise_step key='gradle;$(touch should-not-exist)' paths=$'  $HOME/.gradle/caches \n\n\tcache $(literal)\r\n  '
jq -se 'length == 1 and .[0] == ["--key","gradle;$(touch should-not-exist)","--path","$HOME/.gradle/caches","--path","cache $(literal)"]' "$CALL_LOG" >/dev/null
[[ ! -e should-not-exist ]]
echo 'ok: Bitrise passes the key and each nonblank trimmed line as literal arguments'

rm "$CALL_LOG"
for inputs in 'key= paths=p' 'key=x paths=' $'key=x paths=\n \t\n' 'key=tuist-gradle paths=p' 'key=TUIST-mine paths=p' \
  'key=x paths=p size=0gb' 'key=x paths=p size=101gb' 'key=x paths=p size=50' 'key=x paths=p size=50gib' 'key=x paths=p size=2.5gb'; do
  # shellcheck disable=SC2086
  if bitrise_step $inputs > "$fixture/error" 2>&1; then
    echo "FAIL: Bitrise accepted invalid inputs: $inputs" >&2; exit 1
  fi
done
if bitrise_step key=x paths="$(printf 'p%s\n' $(seq 17))" > "$fixture/error" 2>&1; then
  echo 'FAIL: Bitrise accepted seventeen paths' >&2; exit 1
fi
grep -q 'one to sixteen paths' "$fixture/error"
bitrise_step key=tuist-gradle paths=p > "$fixture/error" 2>&1 && exit 1
grep -q 'reserved for Tuist' "$fixture/error"
[[ ! -e "$CALL_LOG" ]]
echo 'ok: Bitrise validates its inputs before calling the client'

bitrise_step key=deps paths="$(printf 'p%s\n' $(seq 16))" size=' 50GB ' > "$fixture/log" 2>&1
CLIENT_SUPPORTS_SIZE= bitrise_step key=deps paths=p size=50gb > "$fixture/log" 2>&1
jq -se 'length == 2 and .[0] == (["--key","deps"] + [range(1; 17) | "--path", "p\(.)"] + ["--size","50GB"]) and .[1] == ["--key","deps","--path","p"]' "$CALL_LOG" >/dev/null
grep -q 'does not support size' "$fixture/log"
echo 'ok: Bitrise passes up to sixteen paths and the size only to a client that supports it'

rm "$CALL_LOG"
cat > "$fixture/job.env" <<'ENV'
TUIST_RUNNER_REPORT_TOKEN=report-token
TUIST_CACHE_VOLUME_URL=http://10.0.0.1:8080
TUIST_CACHE_VOLUME_POD=pod-1
TUIST_CACHE_VOLUME_UID=$(touch should-not-exist)
ENV
ROUTING_LOG="$fixture/routing" BITRISE_JOB_ENV="$fixture/job.env" bitrise_step key=k paths=p
ROUTING_LOG="$fixture/routing" BITRISE_JOB_ENV="$fixture/job.env" bitrise_step TUIST_CACHE_VOLUME_POD=from-agent key=k paths=p
[[ "$(sed -n 1p "$fixture/routing")" == 'http://10.0.0.1:8080|pod-1|$(touch should-not-exist)|' ]]
[[ "$(sed -n 2p "$fixture/routing")" == 'http://10.0.0.1:8080|from-agent|$(touch should-not-exist)|' ]]
[[ ! -e should-not-exist ]]
echo "ok: Bitrise reads only the routing from the job env file, as data, and keeps the build's own"

rm "$CALL_LOG"
status=0
CLIENT_EXIT=7 bitrise_step key=k paths=p || status=$?
[[ "$status" == 7 ]]
echo 'ok: Bitrise propagates a client failure'

bash "$source_dir/bitrise/package.sh" "$fixture/bitrise-package"
[[ -x "$fixture/bitrise-package/step.sh" && -s "$fixture/bitrise-package/step.yml" ]]
[[ $(cat "$fixture/bitrise-package/SOURCE_COMMIT") == "$(git -C "$source_dir" rev-parse HEAD)" ]]
rm "$CALL_LOG"
env TUIST_RUNNER_JOB_ENV="$fixture/no-job-env" key=k paths=p bash "$fixture/bitrise-package/step.sh"
[[ -s "$CALL_LOG" ]]
echo 'ok: Bitrise package runs independently with an executable step'
