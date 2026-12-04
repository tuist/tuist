#!/usr/bin/env bash
# Builds the Firecracker release sandboxd ships (FIRECRACKER_VERSION in
# ../Dockerfile) with this directory's patches applied, runs the patched
# memory unit tests, and writes a static x86_64 musl `firecracker` binary to
# OUT_DIR. Validation only (sandbox-orbs-validation.yml, diff_freed_pages):
# production still installs the release binaries.
#
#   build-patched.sh OUT_DIR
set -euo pipefail
out=$(realpath -m "${1:?usage: build-patched.sh OUT_DIR}")
here=$(cd "$(dirname "$0")" && pwd)
version=v1.16.2
commit=911f019ed7bbe99798729632b75f90982227c541
mkdir -p "$out"

docker run --rm -v "$here:/patches:ro" -v "$out:/out" -e version="$version" -e commit="$commit" \
  rust:1.95.0-bookworm bash -euc '
    apt-get update -qq
    apt-get install -y -qq --no-install-recommends musl-tools cmake clang libclang-dev linux-libc-dev libseccomp-dev >/dev/null
    # musl-gcc does not search the kernel headers userfaultfd-sys needs;
    # Firecracker'"'"'s dev container links them in the same way.
    for dir in linux asm asm-generic; do
      src=/usr/include/$dir; [[ -d $src ]] || src=/usr/include/x86_64-linux-gnu/$dir
      ln -s "$src" "/usr/include/x86_64-linux-musl/$dir"
    done
    git clone -q --depth 1 --branch "$version" https://github.com/firecracker-microvm/firecracker /fc
    cd /fc
    [[ $(git rev-parse HEAD) == "$commit" ]] || { echo "tag $version moved: $(git rev-parse HEAD)"; exit 1; }
    git apply --verbose /patches/*.patch
    target=x86_64-unknown-linux-musl
    cargo test -q --target "$target" -p vmm --lib vstate::memory::tests::test_discard_range
    cargo build --release --target "$target" -p firecracker
    install -m 0755 "build/cargo_target/$target/release/firecracker" /out/firecracker
    /out/firecracker --version
  '
