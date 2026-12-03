#!/usr/bin/env bash
set -euo pipefail
script="$(cd "$(dirname "$0")" && pwd)/ghcr-mount-base.sh"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

a="sha256:$(printf 'a%.0s' {1..64})"
b="sha256:$(printf 'b%.0s' {1..64})"
c="sha256:$(printf 'c%.0s' {1..64})"
export a b c

# A fake GHCR: the target holds blob $a; MOUNT_CODE is what a mount answers;
# every request is logged.
cat > "$work/curl" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$CURL_LOG"
case "$*" in
  *'ghcr.io/token?'*)
    [ "$TOKEN_OK" = 1 ] || exit 22
    echo '{"token":"fake-token"}' ;;
  *'-X PUT'*)
    # Keep the body the tag was written with.
    args=("$@")
    for ((i = 0; i < ${#args[@]}; i++)); do
      [ "${args[$i]}" = --data-binary ] && cp "${args[$((i + 1))]#@}" "$PUT_BODY"
    done
    echo -n "$PUT_CODE" ;;
  *'/manifests/'*)
    [[ "$*" == *'/v2/tuist/macos-tahoe-xcode/manifests/'* ]] || exit 22
    printf '{\n  "config": {"digest": "%s"},\n  "layers": [\n    {"digest": "%s"},\n    {"digest":"%s"}\n  ],\n  "mediaType": "application\\/vnd.oci.image.manifest.v1+json"\n}\n' "$a" "$b" "$c" ;;
  *'--head'*)
    if [[ "$*" == *"/blobs/$a"* ]]; then echo -n 200; else echo -n 404; fi ;;
  *'-X POST'*)
    printf 'HTTP/2 %s\r\nLocation: /v2/tuist/tuist-runner/blobs/uploads/session-1\r\n\r\n' "$MOUNT_CODE" ;;
  *'-X DELETE'*) ;;
  *) echo "unexpected curl $*" >&2; exit 1 ;;
esac
STUB
chmod +x "$work/curl"
export PATH="$work:$PATH" CURL_LOG="$work/log" PUT_BODY="$work/put-body"
base="ghcr.io/tuist/macos-tahoe-xcode@$a"

run() { : > "$CURL_LOG"; rm -f "$PUT_BODY"; bash "$script" "$base" tuist/tuist-runner "$@" > "$work/out" 2>&1; }

# Mounts the blobs the target lacks, and only those.
TOKEN_OK=1 MOUNT_CODE=201 run
grep -q "Mounted 2 blobs" "$work/out"
grep -q "mount=$b&from=tuist/macos-tahoe-xcode" "$CURL_LOG"
grep -q "mount=$c&from=tuist/macos-tahoe-xcode" "$CURL_LOG"
if grep -q "mount=$a" "$CURL_LOG"; then echo 'Mounted a blob the target holds' >&2; exit 1; fi
grep -q 'scope=repository:tuist/tuist-runner:pull,push&scope=repository:tuist/macos-tahoe-xcode:pull' "$CURL_LOG"

# A refused mount cancels the upload session it opened and never fails the job.
TOKEN_OK=1 MOUNT_CODE=202 run
grep -q '::warning::' "$work/out"
grep -q -- '-X DELETE .* https://ghcr.io/v2/tuist/tuist-runner/blobs/uploads/session-1' "$CURL_LOG"
[ "$(grep -c -- '-X POST' "$CURL_LOG")" = 1 ]

# No credential: a warning, exit 0, nothing mounted.
TOKEN_OK=0 MOUNT_CODE=201 run
grep -q '::warning::.*no registry token' "$work/out"
if grep -q -- '-X POST' "$CURL_LOG"; then echo 'Mounted without a token' >&2; exit 1; fi

# A base given by tag resolves its repository the same way.
base="ghcr.io/tuist/macos-tahoe-xcode:bundle-26"
TOKEN_OK=1 MOUNT_CODE=201 run
grep -q '/v2/tuist/macos-tahoe-xcode/manifests/bundle-26' "$CURL_LOG"
grep -q "Mounted 2 blobs" "$work/out"
if grep -q -- '-X PUT' "$CURL_LOG"; then echo 'Tagged without a tag argument' >&2; exit 1; fi

# With a tag, the target gets the base's manifest byte for byte under it, with
# its trailing newline, which a command substitution would drop.
base="ghcr.io/tuist/macos-tahoe-xcode@$a"
TOKEN_OK=1 MOUNT_CODE=201 PUT_CODE=201 run base-bundle-26
grep -q -- '-X PUT .*https://ghcr.io/v2/tuist/tuist-runner/manifests/base-bundle-26' "$CURL_LOG"
printf '{\n  "config": {"digest": "%s"},\n  "layers": [\n    {"digest": "%s"},\n    {"digest":"%s"}\n  ],\n  "mediaType": "application\\/vnd.oci.image.manifest.v1+json"\n}\n' "$a" "$b" "$c" | cmp - "$PUT_BODY"
# Tart escapes the slashes of its JSON; the header must not carry the backslash.
grep -q 'Content-Type: application/vnd.oci.image.manifest.v1+json ' "$CURL_LOG"
grep -q 'Tagged .* as tuist/tuist-runner:base-bundle-26' "$work/out"

# A refused tag is a warning, not a failure.
TOKEN_OK=1 MOUNT_CODE=201 PUT_CODE=403 run base-bundle-26
grep -q '::warning::.*tagging' "$work/out"

# A mount that fails leaves the tag alone: its layers would be missing.
TOKEN_OK=1 MOUNT_CODE=202 PUT_CODE=201 run base-bundle-26
if grep -q -- '-X PUT' "$CURL_LOG"; then echo 'Tagged a base whose layers did not mount' >&2; exit 1; fi

echo 'ghcr-mount-base mounts missing base blobs, tags them on request, and degrades to a warning on failure.'
