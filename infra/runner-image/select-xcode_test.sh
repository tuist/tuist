#!/bin/bash
# Sources select-xcode.sh and runs it against Xcode bundles laid out in a
# temporary directory. `sudo`, `xcode-select`, `xcodebuild` and `xcrun` are
# stand-ins that record their calls, so the test runs on macOS and Linux alike.
# shellcheck disable=SC2034,SC2329
set -uo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
fail() { echo "FAIL: $*" >&2; exit 1; }
eq() { [ "$1" = "$2" ] || fail "expected [$1], got [$2]"; }

# shellcheck source=select-xcode.sh
source "$ROOT/select-xcode.sh"
base=$(mktemp -d)
trap 'rm -rf "$base"' EXIT

sudo() {
  [ "$1" = -n ] || fail "sudo without -n: $*"
  shift
  echo "sudo $*" >>"${work}/calls"
  "$@"
}

xcode-select() {
  case "$1" in
    -s) printf '%s' "$2" >"${work}/selected" ;;
    -p) printf '%s/Contents/Developer\n' "$(cat "${work}/selected")" ;;
  esac
}

xcodebuild() {
  echo "xcodebuild $* ${DEVELOPER_DIR}" >>"${work}/calls"
  if [ -n "${STOP_AFTER_FIRST:-}" ]; then : >"${XCODE_WARM_STOP_FILE}"; fi
}
xcrun() { echo "xcrun $* ${DEVELOPER_DIR}" >>"${work}/calls"; }

setup() {
  work=$(mktemp -d "$base/test.XXXXXX")
  XCODE_APPS_DIR="${work}/Applications"
  XCODE_WARM_STOP_FILE="${work}/claimed"
  STOP_AFTER_FIRST=
  mkdir -p "${XCODE_APPS_DIR}"
  : >"${work}/calls"
  printf '%s' /Applications/Xcode_default.app >"${work}/selected"
}

# install_xcode lays down a bundle, plus its major-minor alias for a patch or a
# beta, as the base image does.
install_xcode() {
  mkdir -p "${XCODE_APPS_DIR}/Xcode_$1.app/Contents/Developer"
  if [ -n "${2:-}" ]; then ln -s "${XCODE_APPS_DIR}/Xcode_$1.app" "${XCODE_APPS_DIR}/Xcode_$2.app"; fi
}

calls() { cat "${work}/calls"; }

test_a_stable_xcode_is_selected_and_linked() {
  setup
  install_xcode 26.4.1 26.4
  install_xcode 27.2
  out=$(select_xcode 26.4.1) || fail "select failed: ${out}"
  eq "${XCODE_APPS_DIR}/Xcode_26.4.1.app" "$(cat "${work}/selected")"
  eq "${XCODE_APPS_DIR}/Xcode_26.4.1.app" "$(readlink "${XCODE_APPS_DIR}/Xcode.app")"
  [[ "$(calls)" != *xcodebuild* ]] || fail "the claim path launched xcodebuild"
}

test_a_beta_channel_selects_the_newest_beta() {
  setup
  install_xcode 27.3-beta-2
  install_xcode 27.3-beta-10 27.3
  select_xcode 27.3-beta >/dev/null || fail "select failed"
  eq "${XCODE_APPS_DIR}/Xcode_27.3-beta-10.app" "$(cat "${work}/selected")"
}

test_an_rc_channel_selects_rc_1_or_a_numbered_rc() {
  setup
  install_xcode 27.3-rc 27.3
  select_xcode 27.3-rc >/dev/null || fail "select failed"
  eq "${XCODE_APPS_DIR}/Xcode_27.3-rc.app" "$(cat "${work}/selected")"
  setup
  install_xcode 27.3-rc-2 27.3
  select_xcode 27.3-rc >/dev/null || fail "select failed"
  eq "${XCODE_APPS_DIR}/Xcode_27.3-rc-2.app" "$(cat "${work}/selected")"
}

test_an_xcode_the_image_lacks_changes_nothing() {
  setup
  install_xcode 27.2
  out=$(select_xcode 27.1)
  eq 1 "$?"
  [[ "${out}" == *"WARNING no Xcode 27.1"* ]] || fail "unexpected output: ${out}"
  eq /Applications/Xcode_default.app "$(cat "${work}/selected")"
  [ ! -e "${XCODE_APPS_DIR}/Xcode.app" ] || fail "linked Xcode.app"
  eq "" "$(calls)"
}

test_a_version_cannot_leave_the_applications_directory() {
  setup
  mkdir -p "${work}/Xcode_evil.app"
  select_xcode "../../Xcode_evil" >/dev/null && fail "selected a path outside ${XCODE_APPS_DIR}"
  eq /Applications/Xcode_default.app "$(cat "${work}/selected")"
}

test_a_real_xcode_app_bundle_is_left_alone() {
  setup
  install_xcode 27.2
  mkdir -p "${XCODE_APPS_DIR}/Xcode.app/Contents"
  select_xcode 27.2 >/dev/null || fail "select failed"
  [ ! -L "${XCODE_APPS_DIR}/Xcode.app" ] || fail "replaced the image's Xcode.app"
  [ -d "${XCODE_APPS_DIR}/Xcode.app/Contents" ] || fail "removed the image's Xcode.app"
}

test_an_existing_xcode_app_link_moves() {
  setup
  install_xcode 27.1
  install_xcode 27.2
  select_xcode 27.1 >/dev/null || fail "select failed"
  select_xcode 27.2 >/dev/null || fail "select failed"
  eq "${XCODE_APPS_DIR}/Xcode_27.2.app" "$(readlink "${XCODE_APPS_DIR}/Xcode.app")"
  [ ! -e "${XCODE_APPS_DIR}/Xcode_27.1.app/Xcode_27.2.app" ] || fail "ln followed the old link"
}

test_up_to_three_xcodes_are_all_warmed_once() {
  setup
  install_xcode 26.4.1 26.4
  install_xcode 27.1
  install_xcode 27.2
  select_xcode 27.2 >/dev/null
  : >"${work}/calls"
  warm_xcodes >/dev/null
  eq "sudo xcode-select -p" "$(head -1 "${work}/calls")"
  eq 3 "$(grep -c '^xcodebuild -version' "${work}/calls")"
  for v in 26.4.1 27.1 27.2; do
    grep -qx "xcodebuild -version ${XCODE_APPS_DIR}/Xcode_${v}.app/Contents/Developer" "${work}/calls" || fail "did not warm ${v}"
    grep -qx "xcodebuild -showsdks ${XCODE_APPS_DIR}/Xcode_${v}.app/Contents/Developer" "${work}/calls" || fail "no SDKs for ${v}"
    grep -qx "xcrun swift --version ${XCODE_APPS_DIR}/Xcode_${v}.app/Contents/Developer" "${work}/calls" || fail "no swift for ${v}"
  done
  [[ "$(calls)" != *"xcode-select -s"* ]] || fail "warm-up changed the selection"
  eq "${XCODE_APPS_DIR}/Xcode_27.2.app" "$(cat "${work}/selected")"
}

test_more_than_three_xcodes_warm_the_default_and_the_preferred() {
  setup
  for v in 26.3 26.5 26.6 27.0; do install_xcode "$v"; done
  # The default is reached through the Xcode.app link the image may carry.
  ln -s "${XCODE_APPS_DIR}/Xcode_26.6.app" "${XCODE_APPS_DIR}/Xcode.app"
  printf '%s' "${XCODE_APPS_DIR}/Xcode.app" >"${work}/selected"
  warm_xcodes 26.3 >/dev/null
  eq "xcodebuild -version ${XCODE_APPS_DIR}/Xcode_26.6.app/Contents/Developer
xcodebuild -version ${XCODE_APPS_DIR}/Xcode_26.3.app/Contents/Developer" "$(grep '^xcodebuild -version' "${work}/calls")"
}

test_more_than_three_xcodes_without_a_preference_warm_the_default() {
  setup
  for v in 26.3 26.5 26.6 27.0; do install_xcode "$v"; done
  printf '%s' "${XCODE_APPS_DIR}/Xcode_26.5.app" >"${work}/selected"
  warm_xcodes 26.5 >/dev/null
  eq "xcodebuild -version ${XCODE_APPS_DIR}/Xcode_26.5.app/Contents/Developer" "$(grep '^xcodebuild -version' "${work}/calls")"
}

test_the_warm_up_stops_at_the_claim() {
  setup
  install_xcode 27.1
  install_xcode 27.2
  STOP_AFTER_FIRST=1
  out=$(warm_xcodes)
  eq 1 "$(grep -c '^xcodebuild -version' "${work}/calls")"
  [[ "${out}" == *"warm-up stopped: claimed"* ]] || fail "unexpected output: ${out}"
}

test_a_select_reports_its_outcome_when_asked() {
  setup
  install_xcode 26.6
  XCODE_SELECTION_REPORT="${work}/report"
  select_xcode 26.6 >/dev/null || fail "select failed"
  eq selected "$(cat "${work}/report")"
  # A later select overwrites the earlier report rather than appending.
  select_xcode 27.2 >/dev/null && fail "selected an Xcode the image lacks"
  eq missing "$(cat "${work}/report")"
  XCODE_SELECTION_REPORT=
}

test_a_failed_switch_reports_failed() {
  setup
  install_xcode 26.6
  XCODE_SELECTION_REPORT="${work}/report"
  sudo() { return 1; }
  select_xcode 26.6 >/dev/null && fail "a refused xcode-select succeeded"
  eq failed "$(cat "${work}/report")"
  unset -f sudo
  sudo() {
    [ "$1" = -n ] || fail "sudo without -n: $*"
    shift
    echo "sudo $*" >>"${work}/calls"
    "$@"
  }
  XCODE_SELECTION_REPORT=
}

test_a_select_without_a_report_path_writes_nothing() {
  setup
  install_xcode 26.6
  XCODE_SELECTION_REPORT=
  select_xcode 26.6 >/dev/null || fail "select failed"
  [ ! -e "${work}/report" ] || fail "wrote a report without a path"
}

# Simulator runtimes. The stand-in images.plist holds one entry per line,
# `<runtime identifier> <disk image URL>`, and `plutil` reads and edits it the
# way the trim uses the real one.
plutil() {
  local file=${*: -1} line
  case "$1 $2" in
    "-extract images") grep -c . "${file}" ;;
    -extract*)
      line=$(sed -n "$(($(cut -d. -f2 <<<"$2") + 1))p" "${file}")
      case "$2" in
        *bundleIdentifier) cut -f1 <<<"${line}" ;;
        *path.relative) cut -f2 <<<"${line}" ;;
      esac
      ;;
    "-remove images."*) sed -i.bak "$(($(cut -d. -f2 <<<"$2") + 1))d" "${file}" && rm -f "${file}.bak" ;;
  esac
}
pgrep() { [ -n "${SIMDISKIMAGED_RUNNING:-}" ]; }

setup_runtimes() {
  setup
  SIMULATOR_RUNTIMES_FILE="${work}/simulator-runtimes.txt"
  SIMULATOR_IMAGES_PLIST="${work}/images.plist"
  SIMULATOR_TRIMMED_DIR="${work}/trimmed"
  SIMDISKIMAGED_RUNNING=
  cat >"${SIMULATOR_RUNTIMES_FILE}" <<'EOF'
# comment
26.3 iOS-26-3 tvOS-26-2
26.6 iOS-26-5 tvOS-26-5
EOF
  : >"${SIMULATOR_IMAGES_PLIST}"
  # tvOS 26.5 sits between two runtimes the trim drops, so a removal that
  # shifted the indexes it still has to visit would drop the wrong one.
  for rt in iOS-26-3 tvOS-26-5 tvOS-26-2 iOS-26-5; do
    mkdir -p "${work}/assets/${rt} x"
    : >"${work}/assets/${rt} x/${rt}.dmg"
    printf 'com.apple.CoreSimulator.SimRuntime.%s\tfile://%s/assets/%s%%20x/%s.dmg\n' \
      "${rt}" "${work}" "${rt}" "${rt}" >>"${SIMULATOR_IMAGES_PLIST}"
  done
}

registered() { cut -f1 "${SIMULATOR_IMAGES_PLIST}" | sed 's/.*SimRuntime\.//' | tr '\n' ' '; }

test_a_trim_keeps_only_the_xcodes_runtimes() {
  setup_runtimes
  out=$(trim_runtimes 26.6) || fail "trim failed: ${out}"
  eq "tvOS-26-5 iOS-26-5 " "$(registered)"
  for rt in iOS-26-3 tvOS-26-2; do
    [ ! -e "${work}/assets/${rt} x/${rt}.dmg" ] || fail "left ${rt}'s disk image in place"
    [ -e "${SIMULATOR_TRIMMED_DIR}/${rt}-${rt}.dmg" ] || fail "did not move ${rt}'s disk image aside"
  done
  [ -e "${work}/assets/iOS-26-5 x/iOS-26-5.dmg" ] || fail "moved a kept runtime's disk image"
  [[ "${out}" == *"kept Xcode 26.6's 2 simulator runtimes, unregistered 2"* ]] || fail "unexpected output: ${out}"
}

test_a_trim_without_a_list_changes_nothing() {
  setup_runtimes
  rm "${SIMULATOR_RUNTIMES_FILE}"
  before=$(cat "${SIMULATOR_IMAGES_PLIST}")
  trim_runtimes 26.6 >/dev/null || fail "trim failed"
  eq "${before}" "$(cat "${SIMULATOR_IMAGES_PLIST}")"
}

test_a_trim_keeps_every_runtime_when_it_cannot_apply() {
  setup_runtimes
  before=$(cat "${SIMULATOR_IMAGES_PLIST}")
  # An Xcode the list does not name.
  out=$(trim_runtimes 26.5) && fail "trimmed for an unlisted Xcode"
  [[ "${out}" == *"no simulator runtimes listed for Xcode 26.5"* ]] || fail "unexpected output: ${out}"
  # CoreSimulator already running would never see the change.
  SIMDISKIMAGED_RUNNING=1
  trim_runtimes 26.6 >/dev/null && fail "trimmed with simdiskimaged running"
  SIMDISKIMAGED_RUNNING=
  # None of the Xcode's runtimes registered: dropping the rest would leave none.
  printf '26.6 iOS-27-0\n' >"${SIMULATOR_RUNTIMES_FILE}"
  trim_runtimes 26.6 >/dev/null && fail "trimmed every runtime"
  eq "${before}" "$(cat "${SIMULATOR_IMAGES_PLIST}")"
  [ ! -e "${SIMULATOR_TRIMMED_DIR}" ] || fail "moved disk images aside"
}

test_the_runtime_check_matches_the_list_against_the_image() {
  setup_runtimes
  install_xcode 26.3
  install_xcode 26.6
  check_runtimes 2>/dev/null || fail "check failed on a matching image"
  # A runtime the image registers but the list does not name.
  printf 'com.apple.CoreSimulator.SimRuntime.watchOS-26-5\tfile:///w.dmg\n' >>"${SIMULATOR_IMAGES_PLIST}"
  check_runtimes 2>/dev/null && fail "passed with an unlisted runtime"
  sed -i.bak '$d' "${SIMULATOR_IMAGES_PLIST}" && rm -f "${SIMULATOR_IMAGES_PLIST}.bak"
  # An installed Xcode the list does not name.
  install_xcode 26.5
  check_runtimes 2>/dev/null && fail "passed with an unlisted Xcode"
  true
}

for test in $(declare -F | awk '{print $3}' | grep '^test_'); do
  "$test"
  echo "ok: $test"
done
