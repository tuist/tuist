#!/bin/bash
set -euo pipefail

# Builds `xcresult-worker`, which opens uploaded result bundles apart from the
# server (see Sources/XCResultWorker/Isolation.swift). It only ships in the
# macOS release of the xcresult processor: it leans on `xcresulttool` from
# Xcode, which has no Linux equivalent.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PRIV_DIR="${SCRIPT_DIR}/../../priv/native"

cd "$SCRIPT_DIR"

# CI checks out onto a persistent workspace and `actions/checkout` runs
# `git clean -ffdx`, which deletes an in-tree .build and forces a cold Swift
# compile on every run. TUIST_NIF_BUILD_ROOT moves the scratch directory
# outside the workspace so it survives the clean.
if [ -n "${TUIST_NIF_BUILD_ROOT:-}" ]; then
    SCRATCH_PATH="${TUIST_NIF_BUILD_ROOT}/xcresult_nif"
else
    SCRATCH_PATH="${SCRIPT_DIR}/.build"
fi

EXECUTABLE_NAME="xcresult-worker"

echo "==> Building ${EXECUTABLE_NAME}..."
swift build -c release --replace-scm-with-registry --scratch-path "$SCRATCH_PATH" \
    --product "$EXECUTABLE_NAME" 2>&1

SWIFT_BUILD_DIR="${SCRATCH_PATH}/release"

if [ ! -f "$SWIFT_BUILD_DIR/$EXECUTABLE_NAME" ]; then
    echo "ERROR: Could not find $EXECUTABLE_NAME in $SWIFT_BUILD_DIR"
    exit 1
fi

mkdir -p "$PRIV_DIR"
# The isolated accounts execute it, so everyone may.
install -m 0755 "$SWIFT_BUILD_DIR/$EXECUTABLE_NAME" "$PRIV_DIR/$EXECUTABLE_NAME"

echo "==> Signing ${EXECUTABLE_NAME}..."
codesign -s - -f "$PRIV_DIR/$EXECUTABLE_NAME"

echo "==> Built $PRIV_DIR/$EXECUTABLE_NAME"
