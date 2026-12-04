#!/usr/bin/env bash
# Validates, checks and applies the tailnet policy file through the Tailscale
# API. Run by .github/workflows/tailscale-policy.yml; see
# infra/tailscale/README.md.
#
#   tailscale-policy.sh validate  Validate the file and run its tests on
#                                 Tailscale's side.
#   tailscale-policy.sh drift     Compare the live policy with the file.
#   tailscale-policy.sh apply     Validate, then replace the live policy with
#                                 the file, refusing to overwrite a console
#                                 edit nobody committed.
#
# The repository is public, so nothing here prints the live policy: during an
# incident it can hold an edit that main does not. Policies are compared as
# plain JSON (`hujsonfmt -s | jq -S`), so comments and formatting are never
# drift.
#
# A live policy counts as committed when it equals the file at one of the last
# HISTORY_DEPTH commits on MAIN_REF that touched it. That keeps the check
# stateless: a rejected apply, a revert and a run approved late all leave the
# live policy at some committed version, and only a console edit leaves it at
# none.
set -euo pipefail

POLICY_FILE="${POLICY_FILE:-infra/tailscale/acls.json}"
TS_API="${TS_API:-https://api.tailscale.com}"
HUJSONFMT="${HUJSONFMT:-hujsonfmt}"
MAIN_REF="${MAIN_REF:-origin/main}"
HISTORY_DEPTH="${HISTORY_DEPTH:-50}"
ALLOW_UNCOMMITTED_LIVE="${ALLOW_UNCOMMITTED_LIVE:-false}"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

summary() {
  echo "$1"
  if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then
    echo "$1" >> "$GITHUB_STEP_SUMMARY"
  fi
}

fail() {
  echo "::error title=Tailnet policy::$1"
  if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then
    echo "$1" >> "$GITHUB_STEP_SUMMARY"
  fi
  exit 1
}

# Sets TOKEN to a short-lived Tailscale API token. The job's GitHub OIDC token
# is exchanged through the federated identity TS_CLIENT_ID names, so no
# Tailscale secret is stored anywhere. TS_ACCESS_TOKEN short-circuits this for
# the tests.
TOKEN=""
authenticate() {
  if [[ -n "${TS_ACCESS_TOKEN:-}" ]]; then
    TOKEN="$TS_ACCESS_TOKEN"
    return
  fi
  : "${TS_CLIENT_ID:?TS_CLIENT_ID is not set}" "${TS_AUDIENCE:?TS_AUDIENCE is not set}"
  : "${ACTIONS_ID_TOKEN_REQUEST_URL:?no GitHub OIDC token; the job needs permissions: id-token: write}"
  local id_token
  id_token="$(curl -fsS --get --data-urlencode "audience=$TS_AUDIENCE" \
    -H "Authorization: bearer $ACTIONS_ID_TOKEN_REQUEST_TOKEN" \
    "$ACTIONS_ID_TOKEN_REQUEST_URL" | jq -r '.value')"
  echo "::add-mask::$id_token"
  TOKEN="$(curl -fsS \
    --data-urlencode "grant_type=authorization_code" \
    --data-urlencode "client_id=$TS_CLIENT_ID" \
    --data-urlencode "jwt=$id_token" \
    "$TS_API/api/v2/oauth/token-exchange" | jq -r '.access_token')"
  [[ -n "$TOKEN" && "$TOKEN" != "null" ]] || fail "Tailscale refused the token exchange for $TS_CLIENT_ID."
  echo "::add-mask::$TOKEN"
}

standardize() {
  "$HUJSONFMT" -s "$1" | jq -S -c .
}

# Writes the live policy, standardized, to $work/live.json and sets LIVE_ETAG.
LIVE_ETAG=""
fetch_live() {
  curl -fsS -H "Authorization: Bearer $TOKEN" -H "Accept: application/hujson" \
    -D "$work/live.headers" -o "$work/live.hujson" \
    "$TS_API/api/v2/tailnet/-/acl"
  LIVE_ETAG="$(tr -d '\r' < "$work/live.headers" | awk 'tolower($1) == "etag:" { print $2 }' | tail -n 1)"
  standardize "$work/live.hujson" > "$work/live.json"
}

# Sets LIVE_STATE to `head`, `committed <sha>` or `uncommitted`.
LIVE_STATE=""
classify_live() {
  standardize "$POLICY_FILE" > "$work/head.json"
  if cmp -s "$work/live.json" "$work/head.json"; then
    LIVE_STATE="head"
    return
  fi
  local sha
  for sha in $(git log --format=%H -n "$HISTORY_DEPTH" "$MAIN_REF" -- "$POLICY_FILE"); do
    git show "$sha:$POLICY_FILE" > "$work/old.hujson" 2>/dev/null || continue
    standardize "$work/old.hujson" > "$work/old.json" 2>/dev/null || continue
    if cmp -s "$work/live.json" "$work/old.json"; then
      LIVE_STATE="committed $sha"
      return
    fi
  done
  LIVE_STATE="uncommitted"
}

# Tailscale validates the syntax and runs the file's `tests` and `sshTests`.
# Its errors describe the file, which is public, so they are printed.
validate() {
  "$HUJSONFMT" -s "$POLICY_FILE" > "$work/candidate.json"
  local code
  code="$(curl -sS -o "$work/validate.json" -w '%{http_code}' \
    -H "Authorization: Bearer $TOKEN" -H "Content-Type: application/hujson" \
    --data-binary "@$work/candidate.json" \
    "$TS_API/api/v2/tailnet/-/acl/validate")"
  if [[ "$code" != "200" ]] || jq -e '(.message // "") != "" or ((.data // []) | length) > 0' "$work/validate.json" > /dev/null 2>&1; then
    jq -r '
      (.message // empty),
      ((.data // [])[] | (if (.user // "") != "" then "For \(.user):" else empty end), ((.errors // [])[] | "- \(.)"))
    ' "$work/validate.json" 2>/dev/null || true
    fail "$POLICY_FILE failed Tailscale's validation or its tests (HTTP $code)."
  fi
  summary "$POLICY_FILE is valid and its tests pass."
}

drift() {
  fetch_live
  classify_live
  case "$LIVE_STATE" in
    head)
      summary "The live tailnet policy matches $POLICY_FILE on main." ;;
    committed*)
      fail "The live tailnet policy is $POLICY_FILE as of ${LIVE_STATE#committed }, behind main. Approve the waiting Tailnet policy apply run, or dispatch the workflow on main." ;;
    *)
      fail "The live tailnet policy matches no version of $POLICY_FILE committed on main. Someone changed it in the admin console: commit the same change to $POLICY_FILE." ;;
  esac
}

apply() {
  # A run that waited for approval may be older than main. Applying it would
  # roll main back, so only the run carrying main's current file applies.
  if [[ "$(git rev-parse "$MAIN_REF:$POLICY_FILE")" != "$(git rev-parse "HEAD:$POLICY_FILE")" ]]; then
    fail "main has a newer $POLICY_FILE than this run's commit. Approve the run for main's latest change instead."
  fi
  validate
  fetch_live
  classify_live
  case "$LIVE_STATE" in
    head)
      summary "The live tailnet policy already matches $POLICY_FILE. Nothing to apply."
      return ;;
    committed*)
      summary "The live tailnet policy is $POLICY_FILE as of ${LIVE_STATE#committed }. Applying main's version." ;;
    *)
      if [[ "$ALLOW_UNCOMMITTED_LIVE" != "true" ]]; then
        fail "The live tailnet policy matches no version of $POLICY_FILE committed on main, so someone changed it in the admin console. Commit that change first, or dispatch this workflow with overwrite_console_edits to discard it."
      fi
      summary "The live tailnet policy holds an uncommitted console edit. Overwriting it, as the dispatch asked." ;;
  esac
  [[ -n "$LIVE_ETAG" ]] || fail "Tailscale returned no ETag for the live policy, so the apply cannot guard against a concurrent edit."

  local code
  code="$(curl -sS -o "$work/apply.json" -w '%{http_code}' -X POST \
    -H "Authorization: Bearer $TOKEN" -H "Content-Type: application/hujson" \
    -H "If-Match: $LIVE_ETAG" \
    --data-binary "@$POLICY_FILE" \
    "$TS_API/api/v2/tailnet/-/acl")"
  case "$code" in
    200) ;;
    412) fail "The live tailnet policy changed while this run applied it. Nothing was written; rerun the job." ;;
    *)
      jq -r '.message // empty' "$work/apply.json" 2>/dev/null || true
      fail "Tailscale refused the policy (HTTP $code). Nothing was written." ;;
  esac

  fetch_live
  standardize "$POLICY_FILE" > "$work/head.json"
  cmp -s "$work/live.json" "$work/head.json" ||
    fail "Tailscale accepted the policy, but the live policy read back differs from $POLICY_FILE."
  summary "Applied $POLICY_FILE at $(git rev-parse --short HEAD) to the tailnet."
}

case "${1:-}" in
  validate) authenticate; validate ;;
  drift) authenticate; drift ;;
  apply) authenticate; apply ;;
  *) echo "usage: $0 validate|drift|apply" >&2; exit 2 ;;
esac
