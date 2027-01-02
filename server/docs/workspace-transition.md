# Identity compatibility release

Keep existing accounts and new signups linked. This build accepts the public
verification key only. It ignores migration settings and contains no operator
commands to prepare, repair or detach workspaces. Do not distribute a private
key. Stop after client rollout. A later release must qualify its own recovery
image before enabling new writes. This build cannot refresh personal grants
and must not be used for rollback once personal issuance starts.

`users.id` identifies a person. The existing account ID and handle identify the
organization. A person may belong to no organizations, and an organization may have several
admins. Never restore ownership by matching numbers, email, handle or the first
membership. No migration runs the conversion.

## Rehearse rollback locally

From `server/`, run `mise exec -- python3 verification/workspace_transition.py OLD`.
Use a trusted Git revision for `OLD` that already reads OAuth state from
PostgreSQL. The candidate is the working tree. Record the resolved revision
and candidate changes with the result. Use a disposable development
machine with server dependencies installed, Python 3.10+, OpenSSL, PostgreSQL
on localhost:5432 (local `postgres` database creation rights) and ClickHouse
on 127.0.0.1:8123. Never forward those ports to a shared environment.

The driver compiles the archived server separately with the candidate's
test dependencies. It rejects different server Mix manifests or locks. It creates
random `tuist_identity_` databases, runs the candidate migrations, then boots
independent test VMs on ephemeral loopback ports. It drops only the databases it
created on normal exit or failure. Use synthetic data only. Keep logs private.

The rehearsal deliberately supplies migration settings and synthetic keys to
the candidate. It checks that verified signup stays linked, rotates account
tokens across versions, retries lost responses and checks revocation. It then
restarts `OLD` alone, signs in the new user and drains a queued agent expiry.
Any failure blocks release. A pass does not qualify packaged images or clients.

## Deploy readers before changing any grant

1. Apply the additive PostgreSQL and ClickHouse migrations on every shard.
   Leave staging's earlier `20261231270000` entry alone. Check the preview
   author constraint uses `SET NULL` and the project constraint still cascades.
   Retry a lock timeout later. Keep both generations of columns and views
   through rollback. Do not run the down migrations on customer data.
2. Deploy compatible readers, writers, workers, gateways and recovery images.
   Set `TUIST_PERSONAL_GRANT_PUBLIC_KEY` to a dedicated Ed25519 public key
   (32 bytes, unpadded base64url). Keep signing disabled. Test old browser
   cookies, device codes, CLI and OAuth refreshes, OpenID UserInfo, scoped
   cache exchange, SSH and agent revocation. Compare login, refresh, denied
   requests, missing authors and lock failures with the preceding deployment.
   Stop on unexplained changes. An old Guardian rejecting the new signature
   is insufficient: an old UserInfo endpoint can trust a stored Boruta bearer.
   Upgrade Tuist and Luft together before detachment. Verify that a fresh
   sign-in without a handle can reach personal settings and subscribe to
   AI subscription updates through `GET /api/me/luft-context`. Only sessions
   with a handle can fall back to the old route when Tuist returns 404.
3. Release the compatible CLI and companion apps separately. Test each against
   both server generations. The old CLI can crash on a missing username and
   older Swift apps route a personal refresh to the CLI endpoint. Confirm
   adoption for all affected clients, including integrations and self-hosted
   installations. A release alone is not evidence of adoption. Keep legacy
   issuance and links if this cannot be established. Avoid
   logging out or in with the CLI while Mix refreshes the same session: the
   refresh can restore the earlier one, as it does today.

## Check agent key enrollment before detachment

For a person without a linked account, the anonymous browser claim asks for
the organization handle. For API keys, send `account_handle` with the email or
anonymous claim completion (`/agent/auth/claim/complete`) or the provider
assertion (`/agent/auth`). Missing selection returns `organization_required`;
an unauthorized organization returns `organization_denied`. A provider retry needs
a new signed assertion. Check that any clients still using these endpoints
support selection before detaching their users. Linked clients can keep
omitting the handle. Access tokens do not require one.

The organization stores the key. The claimed agent still acts as the person on
MCP. Choosing an organization does not limit the person's other memberships.

## Negotiate each sign-in and refresh

Send `X-Tuist-Identity: user-v1` on token requests only if the client accepts
an absent `preferred_username` and refreshes both `account` and `personal`
OAuth grants through `/oauth2/token` with the issuing client ID. Continue to
refresh API sessions through `/api/auth/refresh_token`. Older servers ignore
the header. Read the returned token type on every rotation, including retries.
The header grants no scopes or access. Missing, duplicate and unknown values
keep linked users on the legacy format even when linked rotation is enabled,
except for dynamically registered clients granted only `mcp`. Those clients
treat tokens as opaque and need no Tuist header for exchange, refresh or retry.
Static clients still negotiate even when they request only `mcp`.

After publishing a compatible CLI, set `TUIST_PERSONAL_GRANT_CLI_UPDATE_VERSION`
to its exact release version to suggest an update on successful legacy API
login or the next refresh. The signed session remembers the suggested version.
Unset it to stop reminders. Background helpers may hide warnings. Neither the
reminder nor one client's opt-in proves every reader of a shared file upgraded.

Every live API user refresh token must have `user_v1: true` and a `user_v1_jti`
matching its own token ID. Older servers can copy the opt-in when rotating a
session, but the copied ID no longer matches. A missing or stale ID blocks
detachment until a compatible client refreshes on an upgraded server or the
token expires. Keep the session usable while waiting. Check every consumer
of shared credentials before enabling rotation, including pinned CLIs and build
plugins. A released CLI cannot renew a personal OAuth grant another client
wrote. The API returns 426 instead of 401 for that valid misrouted grant so
the CLI leaves it for the issuing client. Never redirect an API refresh into
OAuth without the client checks. After detachment a legacy client must update;
the server cannot supply an organization handle or recreate a personal account.
