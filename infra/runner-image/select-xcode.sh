#!/bin/bash
# Selects the Xcode a job or sandbox asked for, and warms the guest's Xcodes
# while a runner waits idle.
#
#   select-xcode.sh select <catalog-version>
#     Points `xcode-select` and `/Applications/Xcode.app` at the Xcode the
#     runner profile (or the sandbox create) names. dispatch-poll.sh runs it
#     on the claim path, so it never launches `xcodebuild`; measured on a
#     fresh clone, the switch takes about 50 ms. Exits 1 and changes nothing
#     when the image has no such Xcode. With XCODE_SELECTION_REPORT set, it
#     also writes the outcome there (`selected`, `missing` or `failed`):
#     dispatch-poll.sh points it at the status share, and tart-kubelet counts
#     it per pool (`tart_kubelet_runner_xcode_selection_total`), which is how
#     a runner image release that dropped or misnamed an Xcode shows up.
#
#   select-xcode.sh warm [<preferred-version>]
#     Launches each Xcode once while the VM is idle (`xcodebuild -version`
#     and `-showsdks`, `xcrun swift`), so a job's first `xcodebuild` takes
#     about 0.1 s instead of about 8 s on a cold boot.
#     Warms every Xcode in an image with up to XCODE_WARM_ALL_MAX (3) of
#     them, and otherwise only the image's default and <preferred-version>:
#     each extra warmed Xcode keeps about 360 MB of clean file cache. Stops
#     before the next Xcode once XCODE_WARM_STOP_FILE exists (the claim).
#
#   select-xcode.sh trim-runtimes <catalog-version>
#     Unregisters the simulator runtimes the selected Xcode did not install,
#     in an image that lists them per Xcode (SIMULATOR_RUNTIMES_FILE, only
#     bundle-26's today): removes their entries from CoreSimulator's
#     images.plist and moves their disk images aside. CoreSimulator's first
#     call on a VM mounts and walks every registered runtime, which took 51 to
#     54 s for bundle-26's 16 and 11 to 13 s for one Xcode's 4, against
#     xcodebuild's 60 s destination timeout. dispatch-poll.sh runs it on the
#     claim, after `select`; it must run before anything starts CoreSimulator,
#     because a running simdiskimaged never picks up the change. Does nothing
#     in an image without the list.
#
#   select-xcode.sh check-runtimes
#     For the image build: fails unless the runtimes the list names are
#     exactly the registered ones and it lists every installed Xcode.
#
# `DEVELOPER_DIR` is deliberately not set for the job: it overrides
# `xcode-select`, so a workflow that switches Xcode the GitHub-hosted way
# (`sudo xcode-select -s`, setup-xcode, fastlane) would silently keep ours.
#
# Catalog versions are the image's bundle names (`26.4.1` is
# `/Applications/Xcode_26.4.1.app`), except a beta or RC channel
# (`27.3-beta`, `27.3-rc`), whose image holds the exact build
# (`Xcode_27.3-beta-2.app`, `Xcode_27.3-rc-2.app`); see
# infra/macos-xcode-image/AGENTS.md.
set -uo pipefail

XCODE_APPS_DIR="${XCODE_APPS_DIR:-/Applications}"
XCODE_WARM_ALL_MAX="${XCODE_WARM_ALL_MAX:-3}"
XCODE_WARM_STOP_FILE="${XCODE_WARM_STOP_FILE:-}"
XCODE_SELECTION_REPORT="${XCODE_SELECTION_REPORT:-}"
SIMULATOR_RUNTIMES_FILE="${SIMULATOR_RUNTIMES_FILE:-/opt/tuist/simulator-runtimes.txt}"
SIMULATOR_IMAGES_PLIST="${SIMULATOR_IMAGES_PLIST:-/Library/Developer/CoreSimulator/Images/images.plist}"
SIMULATOR_TRIMMED_DIR="${SIMULATOR_TRIMMED_DIR:-/var/tmp/simulator-runtimes-trimmed}"
RUNTIME_ID_PREFIX=com.apple.CoreSimulator.SimRuntime.

xcode_log() { echo "$(date -u +%FT%TZ) select-xcode: $*"; }

# report_selection writes a select's outcome for the host. Best-effort: a
# report that cannot be written never changes the selection or its exit code.
report_selection() {
  [ -n "${XCODE_SELECTION_REPORT}" ] || return 0
  printf '%s' "$1" >"${XCODE_SELECTION_REPORT}" 2>/dev/null || true
}

# resolved prints a path with every symlink resolved, so an alias
# (`Xcode_26.4.app`) and its bundle compare equal.
resolved() { (cd -P "$1" 2>/dev/null && pwd -P); }

# installed_xcodes prints each Xcode bundle once: the real `Xcode_*.app`
# directories, not the major-minor aliases or `Xcode.app`.
installed_xcodes() {
  local app
  for app in "${XCODE_APPS_DIR}"/Xcode_*.app; do
    if [ -d "${app}" ] && [ ! -L "${app}" ]; then printf '%s\n' "${app}"; fi
  done
}

# xcode_app prints the bundle of a catalog version, or fails without one.
xcode_app() {
  local version=$1 app best="" best_n=-1 n
  case "${version}" in "" | */* | *..*) return 1 ;; esac
  if [ -d "${XCODE_APPS_DIR}/Xcode_${version}.app" ]; then
    printf '%s\n' "${XCODE_APPS_DIR}/Xcode_${version}.app"
    return 0
  fi
  # A beta or RC channel names the newest numbered build the image holds.
  case "${version}" in *-beta | *-rc) ;; *) return 1 ;; esac
  for app in "${XCODE_APPS_DIR}/Xcode_${version}"-*.app; do
    [ -d "${app}" ] || continue
    n=${app##*-}
    n=${n%.app}
    case "${n}" in "" | *[!0-9]*) continue ;; esac
    if [ "${n}" -gt "${best_n}" ]; then best=${app} best_n=${n}; fi
  done
  [ -n "${best}" ] || return 1
  printf '%s\n' "${best}"
}

select_xcode() {
  local version=$1 app link
  if ! app=$(xcode_app "${version}"); then
    xcode_log "WARNING no Xcode ${version} in ${XCODE_APPS_DIR}; keeping $(xcode-select -p 2>/dev/null)"
    report_selection missing
    return 1
  fi
  if ! sudo -n xcode-select -s "${app}"; then
    xcode_log "WARNING xcode-select -s ${app} failed; keeping $(xcode-select -p 2>/dev/null)"
    report_selection failed
    return 1
  fi
  report_selection selected
  # Scripts that hard-code /Applications/Xcode.app follow the selection. A
  # real bundle at that path is the image's own and is left alone.
  link="${XCODE_APPS_DIR}/Xcode.app"
  if [ -L "${link}" ] || [ ! -e "${link}" ]; then
    sudo -n ln -sfn "${app}" "${link}" || xcode_log "WARNING could not link ${link} to ${app}"
  else
    xcode_log "${link} is not a symlink; left as is"
  fi
  xcode_log "selected Xcode ${version} at ${app}"
}

# warm_one launches one Xcode's tools the way a job's first build does.
# `-showsdks` loads the SDK and platform metadata a build reads first: on a
# cold larch Mac it brought `xcodebuild test` to its first suite in 1.13 to
# 1.17 s, as on a warm Mac, against 1.55 s after `-version` alone and 2.2 to
# 2.6 s without a warm-up.
warm_one() {
  local developer="$1/Contents/Developer"
  DEVELOPER_DIR="${developer}" xcodebuild -version >/dev/null 2>&1
  DEVELOPER_DIR="${developer}" xcodebuild -showsdks >/dev/null 2>&1
  DEVELOPER_DIR="${developer}" xcrun --find swift >/dev/null 2>&1
  DEVELOPER_DIR="${developer}" xcrun swift --version >/dev/null 2>&1
}

warm_xcodes() {
  local preferred=${1:-} apps count default preferred_app app real seen="" started
  apps=$(installed_xcodes)
  count=$(printf '%s' "${apps}" | grep -c .)
  if [ "${count}" -gt "${XCODE_WARM_ALL_MAX}" ]; then
    default=$(xcode-select -p 2>/dev/null)
    apps=${default%/Contents/Developer}
    if [ -n "${preferred}" ] && preferred_app=$(xcode_app "${preferred}"); then
      apps=$(printf '%s\n%s' "${apps}" "${preferred_app}")
    fi
  fi
  # The first sudo and xcode-select of a boot took 3.2 s; the claim's switch
  # should not pay it. `-p` warms them without changing the selection, so a
  # claim that switches while this runs is never overwritten.
  sudo -n xcode-select -p >/dev/null 2>&1
  while IFS= read -r app; do
    [ -n "${app}" ] || continue
    if [ -n "${XCODE_WARM_STOP_FILE}" ] && [ -e "${XCODE_WARM_STOP_FILE}" ]; then
      xcode_log "warm-up stopped: claimed"
      return 0
    fi
    real=$(resolved "${app}") || continue
    case "${real}" in *.app) ;; *) continue ;; esac
    case "${seen}" in *"|${real}|"*) continue ;; esac
    seen="${seen}|${real}|"
    started=${SECONDS}
    warm_one "${real}"
    xcode_log "warmed $(basename "${real}") in $((SECONDS - started)) s"
  done <<EOF
${apps}
EOF
}

# listed_runtimes prints the runtimes SIMULATOR_RUNTIMES_FILE lists for a
# catalog version, one per line, or fails when it lists none.
listed_runtimes() {
  awk -v v="$1" '$1 == v { for (i = 2; i <= NF; i++) print $i; found = 1 } END { exit !found }' \
    "${SIMULATOR_RUNTIMES_FILE}"
}

# registered_runtimes prints `<index> <runtime> <disk image>` for each entry of
# an images.plist copy, the runtime without its identifier prefix.
registered_runtimes() {
  local plist=$1 count i id path
  count=$(plutil -extract images raw -o - "${plist}" 2>/dev/null) || return 1
  case "${count}" in "" | *[!0-9]*) return 1 ;; esac
  for ((i = 0; i < count; i++)); do
    id=$(plutil -extract "images.${i}.runtimeInfo.bundleIdentifier" raw -o - "${plist}" 2>/dev/null)
    path=$(plutil -extract "images.${i}.path.relative" raw -o - "${plist}" 2>/dev/null)
    path=${path#file://}
    printf '%s\t%s\t%b\n' "${i}" "${id#"${RUNTIME_ID_PREFIX}"}" "${path//%/\\x}"
  done
}

trim_runtimes() {
  local version=$1 keep copy entries i id image kept=0 removed=0 images=()
  [ -f "${SIMULATOR_RUNTIMES_FILE}" ] || return 0
  if ! keep=$(listed_runtimes "${version}"); then
    xcode_log "WARNING no simulator runtimes listed for Xcode ${version}; keeping every runtime"
    return 1
  fi
  if pgrep -x simdiskimaged >/dev/null 2>&1; then
    xcode_log "WARNING simdiskimaged is already running; keeping every simulator runtime"
    return 1
  fi
  copy=$(mktemp) || return 1
  if ! sudo -n cat "${SIMULATOR_IMAGES_PLIST}" >"${copy}" || ! entries=$(registered_runtimes "${copy}"); then
    xcode_log "WARNING could not read ${SIMULATOR_IMAGES_PLIST}; keeping every simulator runtime"
    rm -f "${copy}"
    return 1
  fi
  # Highest index first, so a removal leaves the indexes still to visit alone.
  while IFS=$'\t' read -r i id image; do
    [ -n "${i}" ] || continue
    if printf '%s\n' "${keep}" | grep -qxF "${id}"; then
      kept=$((kept + 1))
      continue
    fi
    plutil -remove "images.${i}" "${copy}" >/dev/null || {
      xcode_log "WARNING could not unregister ${id}; keeping every simulator runtime"
      rm -f "${copy}"
      return 1
    }
    images+=("${id}"$'\t'"${image}")
    removed=$((removed + 1))
  done < <(printf '%s\n' "${entries}" | sort -t $'\t' -k1,1nr)
  if [ "${kept}" -eq 0 ]; then
    xcode_log "WARNING none of Xcode ${version}'s simulator runtimes is registered; keeping every runtime"
    rm -f "${copy}"
    return 1
  fi
  # The registry first: a disk image moved while still registered would leave
  # CoreSimulator a runtime it cannot mount. `cp` onto the file keeps its owner
  # and mode.
  if ! sudo -n cp "${copy}" "${SIMULATOR_IMAGES_PLIST}"; then
    xcode_log "WARNING could not write ${SIMULATOR_IMAGES_PLIST}; keeping every simulator runtime"
    rm -f "${copy}"
    return 1
  fi
  rm -f "${copy}"
  # Moved aside too, so nothing rediscovers them. A rename on the same volume.
  # (The `+` form: bash 3.2 calls an empty array unbound under `set -u`.)
  for i in ${images[@]+"${images[@]}"}; do
    id=${i%%$'\t'*}
    image=${i#*$'\t'}
    [ -f "${image}" ] || continue
    sudo -n mkdir -p "${SIMULATOR_TRIMMED_DIR}" &&
      sudo -n mv "${image}" "${SIMULATOR_TRIMMED_DIR}/${id}-$(basename "${image}")" ||
      xcode_log "WARNING could not move ${image} aside"
  done
  xcode_log "kept Xcode ${version}'s ${kept} simulator runtimes, unregistered ${removed}"
}

check_runtimes() {
  local copy listed registered app version missing=0
  copy=$(mktemp) || return 1
  sudo -n cat "${SIMULATOR_IMAGES_PLIST}" >"${copy}" || return 1
  registered=$(registered_runtimes "${copy}" | cut -f2 | sort -u)
  rm -f "${copy}"
  listed=$(awk '!/^#/ && NF > 1 { for (i = 2; i <= NF; i++) print $i }' "${SIMULATOR_RUNTIMES_FILE}" | sort -u)
  if [ "${listed}" != "${registered}" ]; then
    echo "simulator runtimes listed in ${SIMULATOR_RUNTIMES_FILE} and registered differ:" >&2
    diff <(printf '%s\n' "${listed}") <(printf '%s\n' "${registered}") >&2
    return 1
  fi
  while IFS= read -r app; do
    version=$(basename "${app}" .app)
    version=${version#Xcode_}
    if ! listed_runtimes "${version}" >/dev/null; then
      echo "${SIMULATOR_RUNTIMES_FILE} lists no simulator runtimes for Xcode ${version}" >&2
      missing=1
    fi
  done < <(installed_xcodes)
  return "${missing}"
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  case "${1:-}" in
    select) select_xcode "${2:-}" ;;
    warm) warm_xcodes "${2:-}" ;;
    trim-runtimes) trim_runtimes "${2:-}" ;;
    check-runtimes) check_runtimes ;;
    *)
      echo "usage: $0 select <version> | warm [<preferred-version>] | trim-runtimes <version> | check-runtimes" >&2
      exit 64
      ;;
  esac
fi
