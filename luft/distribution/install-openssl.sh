#!/usr/bin/env bash
# ML-DSA-65 signing needs OpenSSL 3.5 or later; Ubuntu runners ship 3.0. Build
# the pinned upstream LTS release into DESTINATION/bin/openssl, statically linked
# so it needs no library path.
set -euo pipefail
destination=${1:?Usage: install-openssl.sh DESTINATION}
version=3.5.10
temp=$(mktemp -d)
trap 'rm -rf -- "$temp"' EXIT
curl --fail --silent --show-error --location \
    "https://github.com/openssl/openssl/releases/download/openssl-$version/openssl-$version.tar.gz" \
    --output "$temp/openssl.tar.gz"
printf '%s  %s\n' 809c73022dfbda5dc7c6c6908cb838d59cbbace61c02f4e6b5cbf0b3c456ca03 "$temp/openssl.tar.gz" | sha256sum --check
tar -xzf "$temp/openssl.tar.gz" -C "$temp"
(
    cd "$temp/openssl-$version"
    ./Configure --prefix="$destination" --openssldir="$destination/ssl" no-shared no-tests no-docs >/dev/null
    make -j"$(nproc)" build_programs >/dev/null
    install -D -m 755 apps/openssl "$destination/bin/openssl"
)
"$destination/bin/openssl" list -signature-algorithms | grep -qi 'ML-DSA-65'
