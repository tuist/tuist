#!/bin/bash
# Builds libTuistNetwork.dylib, the network recorder the server injects into a
# cloud simulator's apps, for the arm64 iOS simulator. The lowest deployment
# target arm64 simulators have, so it loads into every runtime an image holds:
# dyld ends an app whose inserted library does not load.
set -euo pipefail
out="${1:?usage: build.sh <output dylib>}"
src="$(cd "$(dirname "$0")" && pwd)/TuistNetwork.m"
xcrun --sdk iphonesimulator clang -dynamiclib -fobjc-arc -O2 -Wall -Werror \
  -target arm64-apple-ios14.0-simulator -isysroot "$(xcrun --sdk iphonesimulator --show-sdk-path)" \
  -framework Foundation -install_name /opt/simstream/libTuistNetwork.dylib \
  -o "$out" "$src"
codesign --force --sign - --identifier dev.tuist.network --timestamp=none "$out"
