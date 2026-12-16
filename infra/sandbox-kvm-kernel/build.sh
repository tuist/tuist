#!/usr/bin/env bash
# Builds the sandbox guest kernel (Firecracker CI config and source) with kvm.conf.
# Usage: build.sh <output-dir>. Needs the kernel build dependencies installed
# (gcc, make, flex, bison, bc, libelf-dev, libssl-dev).
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
out="$(mkdir -p "$1" && cd "$1" && pwd)"
# shellcheck source=release.env
. "$here/release.env"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

src="$work/linux"
git clone --quiet --depth 1 --branch "$KERNEL_TAG" https://github.com/amazonlinux/linux.git "$src"
commit="$(git -C "$src" rev-parse HEAD)"
[ "$commit" = "$KERNEL_COMMIT" ] || { echo "$KERNEL_TAG is $commit, expected $KERNEL_COMMIT" >&2; exit 1; }
curl -fsSL --retry 3 -o "$work/base.config" "$BASE_CONFIG_URL"
echo "$BASE_CONFIG_SHA256  $work/base.config" | sha256sum -c -

cat "$work/base.config" "$here/kvm.conf" > "$src/.config"
make -C "$src" olddefconfig >/dev/null
# olddefconfig drops a symbol whose dependencies are unmet instead of failing,
# so a fragment that stops applying fails here rather than shipping a kernel
# without KVM.
for symbol in $(sed -n 's/^\(CONFIG_[A-Z0-9_]*\)=y$/\1/p' "$here/kvm.conf"); do
  grep -qx "$symbol=y" "$src/.config" || { echo "$symbol missing from the built kernel" >&2; exit 1; }
done
make -C "$src" -j"$(nproc)" vmlinux >/dev/null

version="$(make -C "$src" -s kernelversion)"
name="vmlinux-$version-kvm-$REVISION"
cp "$src/vmlinux" "$out/$name"
cp "$src/.config" "$out/$name.config"
(cd "$out" && sha256sum "$name" > "$name.sha256")
echo "built $name from $KERNEL_TAG and $(basename "$BASE_CONFIG_URL")"
cat "$out/$name.sha256"
