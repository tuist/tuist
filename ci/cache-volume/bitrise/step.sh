#!/usr/bin/env bash
# Bitrise step: attaches one Tuist cache volume at the `paths` input (one per
# line) under the `key` input, with an optional `size`. Inputs are arguments,
# never interpolated code. Compatible with macOS /bin/bash 3.2.
set -euo pipefail

trim() {
  local value=$1
  value=${value#"${value%%[![:space:]]*}"}
  printf '%s' "${value%"${value##*[![:space:]]}"}"
}

volume_key=$(trim "${key:-}")
case "$volume_key" in
  "")
    echo "Tuist cache volume: set the key input." >&2
    exit 1
    ;;
  [Tt][Uu][Ii][Ss][Tt]-*)
    echo "Tuist cache volume: keys starting with tuist- are reserved for Tuist ($volume_key). Choose another key." >&2
    exit 1
    ;;
esac

arguments=(--key "$volume_key")
path_count=0
while IFS= read -r volume_path || [ -n "$volume_path" ]; do
  volume_path=$(trim "$volume_path")
  if [ -n "$volume_path" ]; then
    arguments+=(--path "$volume_path")
    path_count=$((path_count + 1))
  fi
done <<< "${paths:-}"
if [ "$path_count" -eq 0 ] || [ "$path_count" -gt 16 ]; then
  echo "Tuist cache volume: the paths input needs one to sixteen paths, one per line." >&2
  exit 1
fi

volume_size=$(trim "${size:-}")
if [ -n "$volume_size" ]; then
  size_number=$(printf '%s' "$volume_size" | sed -n 's/^\([0-9]\{1,3\}\)[gG][bB]$/\1/p')
  if [ -z "$size_number" ] || [ "$size_number" -lt 1 ] || [ "$size_number" -gt 100 ]; then
    echo "Tuist cache volume: invalid size \"$volume_size\": use a whole number of GB from 1gb to 100gb, such as 50gb." >&2
    exit 1
  fi
fi

# The Linux runner stages its pod-local routing in the job env file its build
# start hook reads, since the Bitrise agent may not pass it through to builds.
# Take only those three variables from it, as data.
job_env=${TUIST_RUNNER_JOB_ENV:-${HOME:-}/.bitrise/tuist-runner-job.env}
if [ -r "$job_env" ]; then
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in
      TUIST_CACHE_VOLUME_URL=* | TUIST_CACHE_VOLUME_POD=* | TUIST_CACHE_VOLUME_UID=*)
        name=${line%%=*}
        if [ -z "${!name:-}" ]; then
          export "$line"
        fi
        ;;
    esac
  done < "$job_env"
fi

client=$(command -v tuist-cache-volume || true)
if [ -z "$client" ] && [ -x /usr/local/bin/tuist-cache-volume ]; then
  client=/usr/local/bin/tuist-cache-volume
fi
if [ -z "$client" ]; then
  echo "Tuist cache volume: this build is not running on a Tuist runner." >&2
  exit 1
fi

if [ -n "$volume_size" ]; then
  case "$("$client" -h 2>&1 || true)" in
    *-size*) arguments+=(--size "$volume_size") ;;
    *) echo "Tuist cache volume: this runner image does not support size yet; the volume keeps its current size." >&2 ;;
  esac
fi

"$client" "${arguments[@]}"
