#!/usr/bin/env bash
# Proves a runner image's pre-booted simulators survive parallel testing.
# xcodebuild clones the device it tests on, and a clone that copies the source's
# LaunchServices database has its test runner launch refused
# (`Busy ("Application failed preflight checks")`), in 7 of 36 runs on bundle-26.
# The image build prevents it with a link in place of that database (see
# "re-home" in infra/runner-image/runner.pkr.hcl), so this checks that:
#
# 1. every pre-booted device's database is a link that resolves,
# 2. every pre-booted device the selected Xcode sees boots warm,
# 3. 32 UI tests pass on 4 clones, RUNS times over those devices, unrefused.
#
# Runs on the image's own runner, with the Xcode already selected. bash 3.2.
#
# Env: RUNS (6), BOOT_SECONDS (30).
set -euo pipefail

runs="${RUNS:-6}"
boot_limit="${BOOT_SECONDS:-30}"
devices="$HOME/Library/Developer/CoreSimulator/Devices"
work="$(mktemp -d)"
failed=0

fail() {
  echo "::error title=Parallel simulators::$1"
  failed=1
}

# A never-booted device holds about 18 MB, a pre-booted one about 2 GB.
warm=""
for dir in "$devices"/*/; do
  [ -d "$dir/data" ] || continue
  [ "$(du -sk "$dir/data" | cut -f1)" -gt 512000 ] || continue
  udid="$(basename "$dir")"
  warm="$warm $udid"
  linked=0
  # The SystemDataOnly store beside it stays a plain file.
  for store in "$dir"data/var/db/lsd/com.apple.LaunchServices-*.csstore; do
    if [ -L "$store" ] && [ -f "$store" ]; then linked=1; else linked=0; break; fi
  done
  echo "$udid: LaunchServices database linked=$linked"
  [ "$linked" = 1 ] || fail "$udid keeps its LaunchServices database where xcodebuild's clones copy it"
done
[ -n "$warm" ] || { fail "the image holds no pre-booted simulator"; exit 1; }

usable=()
while IFS='|' read -r udid name; do
  case " $warm " in *" $udid "*) usable+=("$udid|$name") ;; esac
done < <(xcrun simctl list devices available -j | jq -r '.devices | to_entries[]
  | select(.key | contains("SimRuntime.iOS-")) | (.key | sub(".*SimRuntime."; "")) as $rt
  | .value[] | "\(.udid)|\(.name) (\($rt))"')
echo "$(xcodebuild -version | tr '\n' ' ')sees ${#usable[@]} of $(wc -w <<< "$warm" | tr -d ' ') pre-booted devices"
[ "${#usable[@]}" -gt 0 ] || { fail "$(xcode-select -p) sees no pre-booted simulator"; exit 1; }

# Every boot and run starts from the device as the image ships it.
xcrun simctl shutdown all >/dev/null 2>&1 || true
for entry in "${usable[@]}"; do cp -c -R "$devices/${entry%%|*}" "$work/${entry%%|*}"; done
restore() {
  xcrun simctl shutdown all >/dev/null 2>&1 || true
  # A simulator that is still stopping writes into a folder being deleted.
  for _ in 1 2 3 4 5 6; do
    rm -rf "$HOME/Library/Developer/XCTestDevices" "${devices:?}/$1" 2>/dev/null && break
    sleep 5
  done
  [ ! -e "$devices/$1" ] || { fail "could not delete $1 to restore it"; exit 1; }
  cp -c -R "$work/$1" "$devices/$1"
}

for entry in "${usable[@]}"; do
  started=$(date +%s)
  xcrun simctl bootstatus "${entry%%|*}" -b >/dev/null
  seconds=$(($(date +%s) - started))
  echo "${entry#*|}: booted in ${seconds}s"
  [ "$seconds" -le "$boot_limit" ] || fail "${entry#*|} took ${seconds}s to boot, over ${boot_limit}s"
  restore "${entry%%|*}"
done

project="$work/project"
mkdir -p "$project/App" "$project/UITests"
cd "$project"
cat > Project.swift <<'SWIFT'
import ProjectDescription
let project = Project(name: "Probe", targets: [
    .target(name: "App", destinations: .iOS, product: .app, bundleId: "dev.tuist.probe", deploymentTargets: .iOS("26.0"), infoPlist: .extendingDefault(with: ["UILaunchScreen": [:]]), sources: ["App/**"]),
    .target(name: "AppUITests", destinations: .iOS, product: .uiTests, bundleId: "dev.tuist.probe.uitests", deploymentTargets: .iOS("26.0"), sources: ["UITests/**"], dependencies: [.target(name: "App")]),
])
SWIFT
printf 'import ProjectDescription\nlet tuist = Tuist()\n' > Tuist.swift
cat > App/App.swift <<'SWIFT'
import SwiftUI
@main struct ProbeApp: App { var body: some Scene { WindowGroup { Text("Hello").accessibilityIdentifier("hello") } } }
SWIFT
for i in $(seq 1 32); do
  cat > "UITests/T$i.swift" <<SWIFT
import XCTest
final class T$i: XCTestCase {
    func testLaunch() { let app = XCUIApplication(); app.launch(); XCTAssertTrue(app.staticTexts["hello"].waitForExistence(timeout: 30)) }
}
SWIFT
done
/opt/tuist/cli/bin/tuist generate --no-open > generate.log 2>&1 || { tail -40 generate.log; fail "could not generate the test project"; exit 1; }
xcodebuild build-for-testing -project Probe.xcodeproj -scheme App -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath dd CODE_SIGNING_ALLOWED=NO > build.log 2>&1 || { tail -40 build.log; fail "could not build the test project"; exit 1; }
xctestrun="$(ls dd/Build/Products/*.xctestrun)"

for run in $(seq 1 "$runs"); do
  entry="${usable[$(((run - 1) % ${#usable[@]}))]}"
  restore "${entry%%|*}"
  log="$work/run-$run.log"
  started=$(date +%s)
  status=0
  xcodebuild test-without-building -xctestrun "$xctestrun" -destination "id=${entry%%|*}" \
    -parallel-testing-enabled YES -parallel-testing-worker-count 4 -maximum-parallel-testing-workers 4 > "$log" 2>&1 || status=$?
  busy=$(grep -c 'preflight checks' "$log" || true)
  clones=$({ grep -oE 'Clone [0-9]+ of' "$log" || true; } | sort -u | wc -l | tr -d ' ')
  passed=$({ grep -oE "'T[0-9]+\.testLaunch\(\)' passed|\[AppUITests\.T[0-9]+ testLaunch\]' passed" "$log" || true; } | sort -u | wc -l | tr -d ' ')
  echo "run $run on ${entry#*|}: $(($(date +%s) - started))s status=$status clones=$clones passed=$passed refused=$busy"
  if [ "$busy" -gt 0 ]; then
    fail "run $run on ${entry#*|}: a clone refused to launch the test runner"
  elif [ "$status" -ne 0 ]; then
    fail "run $run on ${entry#*|}: the UI tests failed"
  elif [ "$clones" -lt 2 ] || [ "$passed" -ne 32 ]; then
    fail "run $run on ${entry#*|}: ran $passed of 32 tests on $clones clones, so it proves nothing"
  fi
  [ "$status" -eq 0 ] || tail -60 "$log"
done

exit "$failed"
