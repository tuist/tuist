#!/usr/bin/env bash
set -euo pipefail
cd -- "$(dirname -- "$0")"

cargo hax extract memory-pressure
cd proofs/memory-pressure/lean

# Fetch only the Mathlib modules the extraction toolchains import. The default
# post-update hook downloads all of Mathlib, most of which we never build.
MATHLIB_NO_CACHE_ON_UPDATE=1 lake update
imports=$(
  grep -RhE '^import Mathlib\.' .lake/packages/aeneas/backends/lean/Aeneas .lake/packages/hax/CoreModels |
    awk '{print $2}' | sort -u
)
mapfile -t modules <<< "$imports"
lake exe cache get "${modules[@]}"
lake build MemoryPressure.Extraction
lake env lean -DwarningAsError=true ../../../MemoryPressureLaws.lean
lake env lean -DwarningAsError=true ../../../SpliceProgressLaws.lean
lake env lean -DwarningAsError=true ../../../OperationalLaws.lean
lake env lean -DwarningAsError=true ../../../CascadeLaws.lean
