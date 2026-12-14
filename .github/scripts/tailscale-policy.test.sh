#!/usr/bin/env bash
# Tests tailscale-policy.sh against a fake `curl` standing in for the Tailscale
# API and a throwaway git history: no credentials needed. Needs hujsonfmt
# (HUJSONFMT or on PATH) and jq.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
script="$here/tailscale-policy.sh"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bin" "$work/api"
hujsonfmt="${HUJSONFMT:-$(command -v hujsonfmt)}"

# The fake API keeps the live policy in api/live.hujson. GET /acl returns it
# with its SHA-256 as the ETag. POST /acl records its If-Match header and,
# unless api/post.code says otherwise, stores the body. /acl/validate answers
# with api/validate.json, or {}.
cat > "$work/bin/curl" <<'EOF'
#!/usr/bin/env bash
api="$FAKE_API"
method=GET out=/dev/null headers="" data="" format="" ifmatch="" url=""
while [ $# -gt 0 ]; do
  case "$1" in
    -X) method="$2"; shift ;;
    -o) out="$2"; shift ;;
    -D) headers="$2"; shift ;;
    -w) format="$2"; shift ;;
    --data-binary) data="${2#@}"; shift ;;
    -H) case "$2" in If-Match:*) ifmatch="${2#If-Match: }" ;; esac; shift ;;
    http*) url="$1" ;;
  esac
  shift
done
code=200
case "$url" in
  */acl/validate)
    if [ -f "$api/validate.json" ]; then cp "$api/validate.json" "$out"; else echo '{}' > "$out"; fi
    ;;
  */acl)
    if [ "$method" = POST ]; then
      echo "$ifmatch" > "$api/post.ifmatch"
      code="$(cat "$api/post.code" 2>/dev/null || echo 200)"
      if [ "$code" = 200 ]; then cp "$data" "$api/live.hujson"; fi
      echo '{}' > "$out"
    else
      printf 'HTTP/2 200\r\nETag: "%s"\r\n\r\n' "$(sha256sum < "$api/live.hujson" | cut -d' ' -f1)" > "$headers"
      cp "$api/live.hujson" "$out"
    fi
    ;;
  *) exit 22 ;;
esac
if [ -n "$format" ]; then printf '%s' "$code"; fi
EOF
chmod +x "$work/bin/curl"

# Three committed versions of the policy, the last one at HEAD.
repo="$work/repo"
mkdir -p "$repo/infra/tailscale"
git -C "$repo" init -q -b main
git -C "$repo" config user.email test@example.com
git -C "$repo" config user.name test
policy() { printf '// version %s\n{\n\t"grants": [\n\t\t{"src": ["tag:a"], "dst": ["tag:%s"], "ip": ["*"]},\n\t],\n}\n' "$1" "$1"; }
for v in one two three; do
  policy "$v" > "$repo/infra/tailscale/acls.json"
  git -C "$repo" add -A && git -C "$repo" commit -q -m "$v"
  git -C "$repo" rev-parse HEAD > "$work/sha-$v"
done
git -C "$repo" update-ref refs/remotes/origin/main HEAD

fail=0
run() {
  set +e
  (cd "$repo" && PATH="$work/bin:$PATH" FAKE_API="$work/api" TS_ACCESS_TOKEN=x \
    HUJSONFMT="$hujsonfmt" bash "$script" "$@") > "$work/output" 2>&1
  status=$?
  set -e
}
check() {
  local name=$1 ok=$2
  if [ "$ok" = true ]; then
    echo "ok - $name"
  else
    echo "not ok - $name"
    sed 's/^/    /' "$work/output"
    fail=1
  fi
}
reset() { rm -f "$work/api"/*; }
posted() { [ -f "$work/api/post.ifmatch" ]; }
live_is() { [ "$("$hujsonfmt" -s "$work/api/live.hujson" | jq -S -c .)" = "$("$hujsonfmt" -s "$1" | jq -S -c .)" ]; }

# The live copy differs from HEAD only in comments and layout.
reset
{ echo '// pasted by hand'; "$hujsonfmt" -s "$repo/infra/tailscale/acls.json"; } > "$work/api/live.hujson"
run drift
check "drift: comments and layout are not drift" "$([ $status = 0 ] && echo true || echo false)"

reset
git -C "$repo" show "$(cat "$work/sha-one"):infra/tailscale/acls.json" > "$work/api/live.hujson"
run drift
check "drift: an older committed version fails and names its commit" \
  "$([ $status = 1 ] && grep -q "$(cat "$work/sha-one")" "$work/output" && grep -q 'behind main' "$work/output" && echo true || echo false)"

# An incident edit. Its content must never reach the (public) log.
reset
policy SECRET-INCIDENT-EDIT > "$work/api/live.hujson"
run drift
check "drift: a console edit fails without printing the live policy" \
  "$([ $status = 1 ] && grep -q 'admin console' "$work/output" && ! grep -q SECRET "$work/output" && echo true || echo false)"

reset
git -C "$repo" show "$(cat "$work/sha-two"):infra/tailscale/acls.json" > "$work/api/live.hujson"
etag="\"$(sha256sum < "$work/api/live.hujson" | cut -d' ' -f1)\""
run apply
check "apply: replaces a committed version, guarded by its ETag" \
  "$([ $status = 0 ] && posted && [ "$(cat "$work/api/post.ifmatch")" = "$etag" ] && live_is "$repo/infra/tailscale/acls.json" && echo true || echo false)"

reset
cp "$repo/infra/tailscale/acls.json" "$work/api/live.hujson"
run apply
check "apply: does nothing when already in sync" "$([ $status = 0 ] && ! posted && echo true || echo false)"

reset
policy SECRET-INCIDENT-EDIT > "$work/api/live.hujson"
run apply
check "apply: refuses to overwrite an uncommitted console edit" \
  "$([ $status = 1 ] && ! posted && ! grep -q SECRET "$work/output" && echo true || echo false)"

reset
policy SECRET-INCIDENT-EDIT > "$work/api/live.hujson"
ALLOW_UNCOMMITTED_LIVE=true run apply
check "apply: overwrites a console edit when the dispatch asks to" \
  "$([ $status = 0 ] && posted && live_is "$repo/infra/tailscale/acls.json" && echo true || echo false)"

reset
git -C "$repo" show "$(cat "$work/sha-one"):infra/tailscale/acls.json" > "$work/api/live.hujson"
echo '{"message": "test(s) failed", "data": [{"user": "tag:a", "errors": ["tag:a cannot reach tag:b:22"]}]}' > "$work/api/validate.json"
run apply
check "apply: writes nothing when validation or tests fail" \
  "$([ $status = 1 ] && ! posted && grep -q 'cannot reach' "$work/output" && echo true || echo false)"

reset
git -C "$repo" show "$(cat "$work/sha-one"):infra/tailscale/acls.json" > "$work/api/live.hujson"
echo 412 > "$work/api/post.code"
run apply
check "apply: fails when the live policy changes underneath it" "$([ $status = 1 ] && grep -q 'changed while' "$work/output" && echo true || echo false)"

# A run approved late, after a newer change merged: applying it would roll
# main back.
reset
git -C "$repo" show "$(cat "$work/sha-one"):infra/tailscale/acls.json" > "$work/api/live.hujson"
git -C "$repo" checkout -q "$(cat "$work/sha-two")"
run apply
check "apply: refuses a commit older than main's latest policy" \
  "$([ $status = 1 ] && ! posted && grep -q 'newer' "$work/output" && echo true || echo false)"
git -C "$repo" checkout -q main

exit "$fail"
