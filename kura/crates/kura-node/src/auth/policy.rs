//! The cache authorization policy: what a credential may do to a target.
//!
//! The answer is worked out from the token itself whenever it can be, and from
//! Tuist's server only when it cannot. Either way it comes back as one access
//! level for the credential and target, which is the shape the engine caches.

use std::sync::Arc;
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use base64::Engine as _;
use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use serde_json::Value;
use tracing::warn;

use super::grants::CacheGrants;
use super::target::{Action, RequestTarget, Scope, request_action, request_target};
use super::tuist::{EXPIRY_LEEWAY, TuistBackend};
use crate::auth::{Access, DenyDecision, RequestContext};

/// What a request is asking, resolved once and then read by everything that
/// needs it. Resolving it per consumer is how the cache key and the policy came
/// to disagree about which project a request named.
#[derive(Clone, Debug)]
pub struct ResolvedRequest<'a> {
    pub target: RequestTarget<'a>,
    pub action: Action,
}

/// The credential check comes first: a request carrying none is refused for
/// that before its target matters.
pub fn resolve_request(ctx: &RequestContext) -> Result<ResolvedRequest<'_>, DenyDecision> {
    if authorization_header(ctx).is_none() {
        return Err(DenyDecision {
            status: 401,
            message: "Missing Authorization header".into(),
        });
    }

    Ok(ResolvedRequest {
        target: request_target(ctx)?,
        action: request_action(ctx),
    })
}

/// The 403 a target refusal answers with.
pub fn refusal(request: &ResolvedRequest<'_>) -> DenyDecision {
    if request.action == Action::Clean {
        return clean_refusal(&request.target);
    }

    DenyDecision {
        status: 403,
        message: format!(
            "Forbidden: {} '{}' is not granted to this principal for {}",
            request.target.scope.key(),
            request.target.identifier,
            request.action.key()
        ),
    }
}

/// The 403 a credential that may not clean answers with. The project message is
/// the one Tuist's server gives for its own clean route (`AuthorizationPlug`):
/// `tuist clean --remote` reaches either one and prints what it answers.
fn clean_refusal(target: &RequestTarget<'_>) -> DenyDecision {
    let identifier = &target.identifier;
    let message = match target.scope {
        Scope::Project => format!(
            "Cleaning the remote cache is not allowed: this credential cannot clean '{identifier}'. If this runs in CI, remove `tuist clean --remote` from the pipeline: `tuist cache` uploads only what is missing. To clean on purpose, use a project token, or an account token with the project:cache:write scope. Organization members with cache write access can also clean, unless the account only accepts uploads from CI and account tokens."
        ),
        Scope::Account => format!(
            "Cleaning the remote cache is not allowed: this credential cannot clean the account cache of '{identifier}'. If this runs in CI, remove `tuist clean --remote` from the pipeline: `tuist cache` uploads only what is missing. To clean on purpose, use an account token with the account:cache:write scope. Organization members with cache write access can also clean, unless the account only accepts uploads from CI and account tokens."
        ),
    };

    DenyDecision {
        status: 403,
        message,
    }
}

/// The 402 an account whose free tier is exhausted answers with. Distinct from
/// `refusal` because the caller can act on this one.
pub fn payment_required(request: &ResolvedRequest<'_>) -> DenyDecision {
    DenyDecision {
        status: 402,
        message: format!(
            "The account '{}' has reached the limits of the plan 'Tuist Air' and requires upgrading to the plan 'Tuist Pro'.",
            request.target.account
        ),
    }
}

/// The 402 an account answers with when it lost its paid plan to a failed
/// subscription payment. Upgrading does not fix that, settling the payment does.
pub fn payment_failed(request: &ResolvedRequest<'_>) -> DenyDecision {
    DenyDecision {
        status: 402,
        message: format!(
            "A payment for the subscription of the account '{}' failed, so the account is limited to the free tier of the 'Tuist Air' plan, which it has used up. Update the payment method and pay the open invoice on the account's billing page to restore access.",
            request.target.account
        ),
    }
}

/// The 402 for whichever billing refusal `access` is.
pub fn payment_refusal(access: Access, request: &ResolvedRequest<'_>) -> DenyDecision {
    if access == Access::PaymentFailed {
        payment_failed(request)
    } else {
        payment_required(request)
    }
}

/// The 401 an invalid credential answers with.
pub fn invalid_credential() -> DenyDecision {
    DenyDecision {
        status: 401,
        message: "Invalid or expired token".into(),
    }
}

#[derive(Clone, Debug, PartialEq)]
pub enum Authentication {
    /// An authoritative access level for this credential and target, from the
    /// token itself or from the server.
    Access(Access),
    /// An access level the server's action-aware grants settled after every
    /// other route had its say. Unlike `Access`, the refusals it implies for
    /// an action above it are final until the level is next revalidated, so a
    /// read-only credential that keeps writing is not sent back to the server
    /// every few seconds to hear the same answer.
    Settled(Access),
    /// A refusal that is not an access level: the node is not configured to
    /// answer this shape of request at all, so caching it buys nothing.
    Deny(DenyDecision),
    /// The backend could not be reached or could not answer, so this is not a
    /// verdict on the token. Kept apart from `Deny` because the engine may
    /// answer it from a level the backend already confirmed, which it must
    /// never do for a backend that did answer.
    Unavailable(DenyDecision),
}

impl Authentication {
    fn unavailable(reason: &str) -> Self {
        warn!(
            event.name = "kura.auth.backend_unavailable",
            error.reason = reason,
            "authentication backend unavailable"
        );
        Self::Unavailable(DenyDecision {
            status: 503,
            message: "Authentication backend unavailable".into(),
        })
    }
}

/// How much life the credential says it has left, read from an unverified
/// `exp` claim.
///
/// Only ever consulted for a credential the backend has just confirmed. A
/// forged `exp` breaks the signature the backend checks, so an `exp` read off
/// a confirmed credential is the one the issuer signed. A credential this
/// cannot be read from — an opaque project or account token, which the server
/// resolves against its own records — is bounded by the cache instead.
pub fn credential_expiry(ctx: &RequestContext) -> Option<Duration> {
    let (expires_at, now) = credential_deadline(ctx)?;
    Some(Duration::from_secs(expires_at.saturating_sub(now)))
}

/// Whether the credential is far enough past its own expiry that the verifier
/// would no longer read it either.
fn credential_expired(ctx: &RequestContext) -> bool {
    credential_deadline(ctx)
        .is_some_and(|(expires_at, now)| now.saturating_sub(expires_at) > EXPIRY_LEEWAY.as_secs())
}

/// The `exp` the credential carries and the time to judge it against, both in
/// seconds since the epoch. `None` when the credential names no deadline.
fn credential_deadline(ctx: &RequestContext) -> Option<(u64, u64)> {
    let expires_at = unverified_claims(ctx)?.get("exp")?.as_u64()?;
    let now = SystemTime::now().duration_since(UNIX_EPOCH).ok()?.as_secs();

    Some((expires_at, now))
}

/// Where the credential was issued, read from an unverified `cache_origin`
/// claim: an ISO 3166-1 country, narrowed to an ISO 3166-2 subdivision in the
/// countries holding more than one cache region.
///
/// Read on the same terms as `credential_expiry`, only off a credential the
/// backend has just confirmed. Coarse placement context, never authorization
/// evidence, and anything not shaped like that label is dropped rather than
/// carried into usage.
pub fn credential_origin(ctx: &RequestContext) -> Option<Arc<str>> {
    let claims = unverified_claims(ctx)?;
    let origin = claims.get("cache_origin")?.as_str()?;
    valid_origin(origin).then(|| Arc::from(origin))
}

fn valid_origin(origin: &str) -> bool {
    let (country, subdivision) = match origin.split_once('-') {
        Some((country, subdivision)) => (country, Some(subdivision)),
        None => (origin, None),
    };

    country.len() == 2
        && country.bytes().all(|byte| byte.is_ascii_uppercase())
        && subdivision.is_none_or(|code| {
            (1..=3).contains(&code.len())
                && code
                    .bytes()
                    .all(|byte| byte.is_ascii_uppercase() || byte.is_ascii_digit())
        })
}

fn unverified_claims(ctx: &RequestContext) -> Option<Value> {
    let token = bearer_token(authorization_header(ctx)?);
    let claims = URL_SAFE_NO_PAD.decode(token.split('.').nth(1)?).ok()?;
    serde_json::from_slice::<Value>(&claims).ok()
}

// Leading and trailing spaces and tabs are not part of a field value
// (RFC 9110 §5.5). An HTTP/1.1 server drops them, but an HTTP/2 server resets
// a request that carries them (RFC 9113 §8.2.1), so the credential is trimmed
// before it is fingerprinted or forwarded to the control plane.
pub(super) fn authorization_header(ctx: &RequestContext) -> Option<&str> {
    ctx.authorization
        .as_deref()
        .or_else(|| {
            ctx.headers
                .get("authorization")
                .or_else(|| ctx.headers.get("Authorization"))
                .map(String::as_str)
        })
        .map(trim_field_value)
        .filter(|header| !header.is_empty())
}

pub(super) fn trim_field_value(value: &str) -> &str {
    value.trim_matches([' ', '\t'])
}

fn bearer_token(authorization: &str) -> &str {
    authorization
        .strip_prefix("Bearer")
        .map(|token| token.trim_start())
        .unwrap_or(authorization)
}

fn normalized_handles(value: Option<&Value>) -> Vec<String> {
    let Some(Value::Array(items)) = value else {
        return Vec::new();
    };

    items
        .iter()
        .filter_map(Value::as_str)
        .filter(|handle| !handle.is_empty())
        .map(str::to_lowercase)
        .collect()
}

/// The cache-access route answers with projects as either bare names or
/// objects carrying `full_name`, depending on the server's age.
fn project_handles(body: &Value) -> Vec<String> {
    let Some(Value::Array(projects)) = body.get("projects") else {
        return Vec::new();
    };

    projects
        .iter()
        .filter_map(|project| match project {
            Value::String(name) => Some(name.as_str()),
            project => project.get("full_name").and_then(Value::as_str),
        })
        .filter(|name| !name.is_empty())
        .map(str::to_lowercase)
        .collect()
}

pub async fn authenticate(
    backend: &TuistBackend,
    ctx: &RequestContext,
    request: &ResolvedRequest<'_>,
) -> Authentication {
    let Some(authorization) = authorization_header(ctx) else {
        return Authentication::Access(Access::Invalid);
    };
    let token = bearer_token(authorization);
    let ResolvedRequest { target, action } = request;
    let required = Access::required(action);

    if let Some(Ok(claims)) = backend.verify_token(token)
        && let Some(level) = from_verified_claims(&claims, target, required)
    {
        return Authentication::Access(level);
    }

    // Past this point the credential is going to the server, and a credential
    // past its own expiry has nothing to gain there: the server validates `exp`
    // too and answers inactive. Refusing here keeps a client looping on a stale
    // token off the control plane, and keeps the engine from holding an entry
    // that is already dead on arrival. It refuses over the same window the
    // verifier above accepts over, or a credential inside that window would be
    // read from its own grants and refused everything they do not cover.
    if credential_expired(ctx) {
        return Authentication::Access(Access::Invalid);
    }

    if backend.introspection_configured() {
        return via_introspection(backend, token, authorization, target, required).await;
    }

    // Without introspection the only remaining answer is the legacy route, and
    // it only speaks about projects.
    if target.scope == Scope::Project {
        return via_cache_access(backend, authorization, target, Access::Refused).await;
    }

    // Not an outage: this node was never given the credentials that would let
    // it ask about an account-scoped request, so retrying cannot help.
    Authentication::Deny(DenyDecision {
        status: 503,
        message: "Authentication backend is not configured for account-scoped requests".into(),
    })
}

/// What a verified token alone can settle. `None` means the token was readable
/// but its own level does not reach what this action needs, so the caller keeps
/// looking: the server may allow it through a route the claims know nothing
/// about, and only an answer that settles the request is worth skipping the
/// server for.
fn from_verified_claims(
    claims: &Value,
    target: &RequestTarget<'_>,
    required: Access,
) -> Option<Access> {
    let level = CacheGrants::from_body(claims).level(target);
    if level >= required {
        return Some(level);
    }

    // Terminal, not inconclusive. The level is deliberately below `Read` so it
    // grants nothing, which means the check above rejects it exactly as it
    // rejects a credential the grants do not cover. Falling through would send
    // the caller to introspection, and a cache token is not an API credential
    // there, so the answer would come back 401 and the reason would be lost.
    if level.is_payment_refusal() {
        return Some(level);
    }

    // Terminal too: the token writes here and says its credential may not
    // clean. A cache token sent on would come back 401, which would also void
    // the reads and writes this level allows.
    if required == Access::Clean && level == Access::ReadWrite {
        return Some(level);
    }

    // Tokens minted before grants existed carry bare project handles instead.
    // The `scopes` claim marks the newer format, whose handles are not
    // authorization. A handle carries no action, so it answers as all of them,
    // which is exactly what it authorized on its own. Beside grants it never
    // allows cleaning, so that is asked of the server.
    if claims.get("scopes").is_none() && target.scope == Scope::Project {
        let projects = normalized_handles(claims.get("projects"));
        if projects.iter().any(|project| project == &target.identifier) {
            let level = if claims.get("cache_grants").is_some() {
                Access::ReadWrite
            } else {
                Access::Clean
            };
            if level >= required {
                return Some(level);
            }
        }
    }

    None
}

async fn via_introspection(
    backend: &TuistBackend,
    token: &str,
    authorization: &str,
    target: &RequestTarget<'_>,
    required: Access,
) -> Authentication {
    let response = match backend.introspect(token).await {
        Ok(response) => response,
        Err(error) => return Authentication::unavailable(&error),
    };

    if response.status != 200 {
        return Authentication::unavailable(&format!(
            "introspection returned status {}",
            response.status
        ));
    }

    if response.body.get("active") == Some(&Value::Bool(true)) {
        let level = CacheGrants::from_body(&response.body).level(target);

        // A token can be active and still not prove this project: its grants
        // may predate the project. The legacy route still answers for those,
        // and the level introspection did establish travels along so a route
        // that cannot widen it does not erase it either.
        // Terminal here for the same reason it is terminal on locally verified
        // claims: it sits below `Read`, so it would otherwise read as a level
        // that simply did not reach far enough and send the caller on again.
        if level.is_payment_refusal() {
            return Authentication::Access(level);
        }

        // Introspection resolves the credential afresh, so a reader or a writer
        // it does not let clean is refused here. A cache token would be answered
        // 401 by the legacy route.
        if required == Access::Clean && level >= Access::Read {
            return Authentication::Access(level);
        }

        if level < required && target.scope == Scope::Project {
            return via_cache_access(backend, authorization, target, level).await;
        }

        return Authentication::Access(level);
    }

    if target.scope == Scope::Project {
        return via_cache_access(backend, authorization, target, Access::Refused).await;
    }

    Authentication::Access(Access::Invalid)
}

/// `floor` is what an earlier route already established, so an answer here can
/// only raise the level, never lower it.
async fn via_cache_access(
    backend: &TuistBackend,
    authorization: &str,
    target: &RequestTarget<'_>,
    floor: Access,
) -> Authentication {
    let response = match backend.cache_access(authorization).await {
        Ok(response) => response,
        Err(error) => return Authentication::unavailable(&error),
    };

    match response.status {
        200 => {
            let grants = CacheGrants::from_body(&response.body);
            // `projects` names what the credential reaches, not what it may do
            // there, so a read-only token or a viewer is listed alongside
            // writers. A server that sends grants beside it is saying which
            // action each project allows, and they decide.
            let level = if response.body.get("cache_grants").is_some() {
                // `level` already answers a withheld account with its payment
                // refusal, so only a plain refusal falls back to the floor.
                let granted = grants.level(target);
                if granted >= Access::Read {
                    return Authentication::Settled(granted.max(floor));
                }
                if granted.is_payment_refusal() {
                    granted
                } else {
                    floor
                }
            } else if project_handles(&response.body)
                .iter()
                .any(|project| project == &target.identifier)
            {
                // A server older than the grants sends handles alone. A handle
                // carries no action, so it answers as all of them, exactly what
                // it authorized on its own; refusing it would stop every opaque
                // credential from writing until the server catches up.
                Access::Clean
            } else {
                grants.payment_refusal_for(target).unwrap_or(floor)
            };
            Authentication::Access(level)
        }
        401 => Authentication::Access(Access::Invalid),
        status => Authentication::unavailable(&format!("cache access returned status {status}")),
    }
}

#[cfg(test)]
mod tests {

    // An unscoped cache token carries no grant for the project, so the level
    // check reads it as a level that did not reach far enough and would send the
    // caller to introspection, where a cache token is not an API credential: the
    // answer comes back 401 and the reason for the refusal is lost.
    #[test]
    fn an_exhausted_plan_on_a_cache_token_is_terminal_without_a_round_trip() {
        let claims = serde_json::json!({
            "cache_grants": {
                "account": { "read": [], "write": [] },
                "project": { "read": [], "write": [] }
            },
            "cache_payment_required": ["acme"]
        });
        let target = RequestTarget {
            scope: Scope::Project,
            account: "acme".into(),
            namespace: Some("ios".into()),
            identifier: "acme/ios".into(),
        };

        assert_eq!(
            from_verified_claims(&claims, &target, Access::Read),
            Some(Access::PaymentRequired)
        );
        assert_eq!(
            from_verified_claims(&claims, &target, Access::ReadWrite),
            Some(Access::PaymentRequired)
        );
    }

    // A credential that simply does not reach the project must still fall
    // through to the routes that can answer for it.
    #[test]
    fn a_token_that_simply_does_not_reach_stays_inconclusive() {
        let claims = serde_json::json!({
            "cache_grants": {
                "account": { "read": [], "write": [] },
                "project": { "read": [], "write": [] }
            }
        });
        let target = RequestTarget {
            scope: Scope::Project,
            account: "acme".into(),
            namespace: Some("ios".into()),
            identifier: "acme/ios".into(),
        };

        assert_eq!(from_verified_claims(&claims, &target, Access::Read), None);
    }
    use std::collections::BTreeMap;

    use serde_json::json;

    use super::*;

    fn ctx() -> RequestContext {
        RequestContext {
            transport: "http".into(),
            method: "GET".into(),
            operation: "artifact.read".into(),
            server_tenant_id: "acme".into(),
            tenant_id: Some("acme".into()),
            namespace_id: Some("ios".into()),
            authorization: None,
            headers: BTreeMap::new(),
        }
    }

    fn target_of(ctx: &RequestContext) -> RequestTarget<'_> {
        request_target(ctx).expect("a resolvable target")
    }

    #[test]
    fn strips_the_bearer_prefix_and_leaves_a_bare_token_alone() {
        assert_eq!(bearer_token("Bearer abc"), "abc");
        assert_eq!(bearer_token("Bearer   abc"), "abc");
        assert_eq!(bearer_token("abc"), "abc");
    }

    // The credential is forwarded to Tuist's server over HTTP/2, which resets a
    // request whose field value starts or ends with a space or tab.
    #[test]
    fn forwards_the_credential_without_surrounding_whitespace() {
        let mut context = ctx();
        context.authorization = Some("Bearer abc \t".into());
        assert_eq!(authorization_header(&context), Some("Bearer abc"));

        context.authorization = None;
        context
            .headers
            .insert("authorization".into(), "\tBearer abc ".into());
        assert_eq!(authorization_header(&context), Some("Bearer abc"));

        context.headers.insert("authorization".into(), " \t".into());
        assert_eq!(authorization_header(&context), None);
    }

    #[test]
    fn reads_projects_as_names_or_objects() {
        let body = json!({ "projects": ["ACME/web", { "full_name": "ACME/iOS" }, { "id": 1 }] });

        assert_eq!(project_handles(&body), vec!["acme/web", "acme/ios"]);
    }

    #[test]
    fn a_token_whose_grants_cover_the_request_needs_no_backend() {
        let claims = json!({
            "sub": "user", "type": "user",
            "cache_grants": { "project": { "write": ["acme/ios"] } },
        });

        assert_eq!(
            from_verified_claims(&claims, &target_of(&ctx()), Access::Read),
            Some(Access::Clean)
        );
    }

    // The grants are the authority; a token that carries them but not for this
    // project has to go and ask, even though it names the project elsewhere.
    #[test]
    fn a_token_granting_another_project_does_not_settle_this_one() {
        let claims = json!({
            "sub": "user",
            "scopes": ["account_cache_read"],
            "cache_grants": { "project": { "write": ["acme/web"] } },
            "projects": ["acme/ios"],
        });

        assert_eq!(
            from_verified_claims(&claims, &target_of(&ctx()), Access::Read),
            None
        );
    }

    // A level below what the action needs settles nothing: the server may
    // allow the action through a route the claims know nothing about.
    #[test]
    fn a_read_only_token_does_not_settle_a_write() {
        let claims = json!({
            "sub": "user",
            "cache_grants": { "project": { "read": ["acme/ios"] } },
        });

        assert_eq!(
            from_verified_claims(&claims, &target_of(&ctx()), Access::Read),
            Some(Access::Read)
        );
        assert_eq!(
            from_verified_claims(&claims, &target_of(&ctx()), Access::ReadWrite),
            None
        );
    }

    // Tokens minted before grants existed carry bare handles and no `scopes`.
    #[test]
    fn falls_back_to_bare_handles_only_for_tokens_that_predate_scopes() {
        let legacy = json!({ "sub": "user", "projects": ["ACME/iOS"] });
        let scoped = json!({ "sub": "user", "scopes": [], "projects": ["ACME/iOS"] });
        let context = ctx();
        let target = target_of(&context);

        assert_eq!(
            from_verified_claims(&legacy, &target, Access::Read),
            Some(Access::Clean)
        );
        assert_eq!(from_verified_claims(&scoped, &target, Access::Read), None);
    }

    #[test]
    fn an_account_scoped_request_never_uses_the_project_handle_fallback() {
        let mut context = ctx();
        context.namespace_id = None;
        let claims = json!({ "sub": "user", "projects": ["acme"] });

        assert_eq!(
            from_verified_claims(&claims, &target_of(&context), Access::Read),
            None
        );
    }

    #[test]
    fn a_refusal_names_the_target_and_the_action() {
        let mut context = ctx();
        context.method = "PUT".into();
        context.operation = "artifact.write".into();
        let request = ResolvedRequest {
            target: target_of(&context),
            action: request_action(&context),
        };

        let deny = refusal(&request);

        assert_eq!(deny.status, 403);
        assert!(deny.message.contains("project 'acme/ios'"));
        assert!(deny.message.ends_with("for write"));
    }

    // A request naming a tenant this server does not serve is refused where the
    // target is resolved, before anything asks who is carrying it.
    #[test]
    fn refuses_a_request_naming_another_server_tenant() {
        let mut context = ctx();
        context.tenant_id = Some("other".into());
        context
            .headers
            .insert("authorization".into(), "Bearer token".into());

        let deny = resolve_request(&context).expect_err("expected a denial");

        assert_eq!(deny.status, 403);
        assert!(deny.message.contains("routed to server for"));
    }

    // And a request carrying no credential is refused for that first, whatever
    // its target would have resolved to.
    #[test]
    fn refuses_a_request_carrying_no_credential_before_resolving_its_target() {
        let mut context = ctx();
        context.headers.clear();
        context.tenant_id = None;

        let deny = resolve_request(&context).expect_err("expected a denial");

        assert_eq!(deny.status, 401);
        assert!(deny.message.contains("Missing Authorization"));
    }
    fn bearer_with_claims(claims: serde_json::Value) -> String {
        format!(
            "Bearer header.{}.signature",
            URL_SAFE_NO_PAD.encode(claims.to_string())
        )
    }

    #[test]
    fn reads_the_origin_the_credential_was_issued_from() {
        let mut context = ctx();
        context.authorization = Some(bearer_with_claims(json!({ "cache_origin": "US-IL" })));
        assert_eq!(credential_origin(&context).as_deref(), Some("US-IL"));

        context.authorization = Some(bearer_with_claims(json!({ "cache_origin": "NL" })));
        assert_eq!(credential_origin(&context).as_deref(), Some("NL"));
    }

    // Usage keys on the label, so anything a caller could inflate it with is
    // dropped rather than carried.
    #[test]
    fn drops_an_origin_that_is_not_a_country_or_subdivision_label() {
        let mut context = ctx();
        for origin in ["", "us", "USA", "US-", "US-ILLI", "US-il", "U1", "US IL"] {
            context.authorization = Some(bearer_with_claims(json!({ "cache_origin": origin })));
            assert_eq!(credential_origin(&context), None, "{origin:?}");
        }
    }

    #[test]
    fn has_no_origin_for_a_credential_that_carries_none() {
        let mut context = ctx();
        context.authorization = Some(bearer_with_claims(json!({ "sub": "user" })));
        assert_eq!(credential_origin(&context), None);

        context.authorization = Some("Bearer opaque-project-token".into());
        assert_eq!(credential_origin(&context), None);
    }
}
