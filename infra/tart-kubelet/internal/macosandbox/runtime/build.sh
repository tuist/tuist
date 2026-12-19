#!/bin/sh
# Content-addressed, host-local build; never replaces the installed CI runtime.
set -eu
root=${1:?build destination}
assets=${2:?source assets}
test ! -e "$root/ready"
mkdir -p "$root"
if [ ! -d "$root/source/.git" ]; then
  git clone --depth 1 --branch 2.42.0 https://github.com/cirruslabs/tart.git "$root/source"
fi
cd "$root/source"
test "$(git rev-parse HEAD)" = 6430e84ab0bb4f3fede93abb9a91402800b20e06
# Always start from the pinned sources after an interrupted build.
git checkout -- Sources/tart/CI/CI.swift Sources/tart/Commands/Run.swift Sources/tart/GuestAgentChannel.swift \
  Sources/tart/Commands/Set.swift Sources/tart/Platform/Darwin.swift Sources/tart/VMConfig.swift \
  Sources/tart/VMStorageOCI.swift
git apply "$assets/tart.patch"
cp "$assets/ResidentControl.swift" Sources/tart/ResidentControl.swift
swift build -c release --jobs 1
mkdir -p "$root/tart.app/Contents/MacOS"
cp .build/release/tart "$root/tart.app/Contents/MacOS/tart"
cp Resources/Info.plist "$root/tart.app/Contents/Info.plist"
codesign --force --sign - --entitlements Resources/tart-dev.entitlements "$root/tart.app"
touch "$root/ready"
