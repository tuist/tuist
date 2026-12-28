//! The policy, driven end to end against a stand-in for Tuist's server.
//!
//! Each test builds an engine pointed at a mock and asserts the decision a real
//! request would get, so the fallbacks between verifying a token, introspecting
//! it, and asking the legacy route are exercised as a whole rather than
//! separately. The engine is configured directly rather than through process
//! environment variables, which are shared with every other test in the
//! binary.

use std::collections::BTreeMap;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::Duration;

use axum::{
    Json, Router,
    http::{HeaderMap, StatusCode},
    routing::{get, post},
};
use jsonwebtoken::Algorithm;
use serde_json::{Map, Value, json};

use super::config::AuthConfig;
use super::tuist::test_keys::{
    PUBLIC_KEY as CACHE_TOKEN_PUBLIC_KEY, ROTATED_SIGNING_KEY, SIGNING_KEY,
};
use super::tuist::{IntrospectionCredentials, JwtVerifier};
use super::{AccessDecision, AuthEngine, DenyDecision, RequestContext, SharedAuth};
use crate::metrics::Metrics;

const GUARDIAN_SECRET: &str = "tuist-guardian-secret";

use std::sync::Mutex;

#[tokio::test]
async fn network_cache_policy_authorizes_http_but_not_credentials_or_other_operations() {
    use axum::{body::Body, http::Request};
    use http_body_util::BodyExt;
    use tower::ServiceExt;

    let enabled = Arc::new(AtomicBool::new(true));
    let calls = Arc::new(std::sync::atomic::AtomicUsize::new(0));
    let app = Router::new().route("/_internal/kura/cache-policy", get({
        let enabled = enabled.clone();
        let calls = calls.clone();
        move |headers: HeaderMap, axum::extract::Query(query): axum::extract::Query<BTreeMap<String, String>>| {
            let enabled = enabled.clone();
            let calls = calls.clone();
            async move {
                use base64::Engine as _;
                assert_eq!(headers["authorization"], format!("Basic {}", base64::engine::general_purpose::STANDARD.encode("00000000-0000-0000-0000-000000000001:kura-secret")));
                assert_eq!(query["tenant_id"], "acme");
                calls.fetch_add(1, Ordering::SeqCst);
                Json(json!({"tenant_id": "acme", "network_trusted_cache_access": enabled.load(Ordering::SeqCst)}))
            }
        }
    }));
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let base = format!("http://{}", listener.local_addr().unwrap());
    let server = tokio::spawn(async move { axum::serve(listener, app).await.unwrap() });
    let engine = engine_introspection_only(&base);
    let mut request = ctx();
    request.tenant_id = Some("acme".into());
    let decisions =
        futures_util::future::join_all((0..16).map(|_| engine.evaluate_access(&request))).await;
    assert!(
        decisions
            .iter()
            .all(|decision| matches!(decision, AccessDecision::Allow))
    );
    let context = crate::test_support::test_context_with_auth(
        |config| config.tenant_id = "acme".into(),
        Some(engine.clone()),
    )
    .await;
    let http = crate::http::router(context.state.clone());
    let uri = "/api/cache/gradle/network-key?tenant_id=acme&namespace_id=widgets";
    let response = http
        .clone()
        .oneshot(
            Request::builder()
                .method("PUT")
                .uri(uri)
                .body(Body::from("network cache bytes"))
                .unwrap(),
        )
        .await
        .unwrap();
    assert!(response.status().is_success());
    let response = http
        .clone()
        .oneshot(Request::builder().uri(uri).body(Body::empty()).unwrap())
        .await
        .unwrap();
    assert_eq!(response.status(), StatusCode::OK);
    assert_eq!(
        response.into_body().collect().await.unwrap().to_bytes(),
        "network cache bytes"
    );

    for value in ["", "Bearer ", "Bearer rejected"] {
        let response = http
            .clone()
            .oneshot(
                Request::builder()
                    .uri(uri)
                    .header("authorization", value)
                    .body(Body::empty())
                    .unwrap(),
            )
            .await
            .unwrap();
        assert!(!response.status().is_success(), "supplied {value:?}");
    }
    let response = http
        .clone()
        .oneshot(
            Request::builder()
                .uri(uri)
                .header("authorization", "one")
                .header("authorization", "two")
                .body(Body::empty())
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(response.status(), StatusCode::UNAUTHORIZED);
    let response = http
        .oneshot(
            Request::builder()
                .uri("/api/cache/gradle/network-key?tenant_id=other&namespace_id=widgets")
                .body(Body::empty())
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(response.status(), StatusCode::UNAUTHORIZED);

    // The same policy over gRPC is covered by kura-reapi's auth_policy_tests, which owns those routes.
    for operation in [
        "asset.read",
        "asset.write",
        "namespace.delete",
        "build_event_stream",
    ] {
        let mut request = ctx();
        request.tenant_id = Some("acme".into());
        request.operation = operation.into();
        assert!(matches!(
            engine.evaluate_access(&request).await,
            AccessDecision::Deny(_)
        ));
    }
    assert_eq!(calls.load(Ordering::SeqCst), 1);
    enabled.store(false, Ordering::SeqCst);
    engine.clear_caches().await;
    let mut request = ctx();
    request.tenant_id = Some("acme".into());
    assert!(matches!(
        engine.evaluate_access(&request).await,
        AccessDecision::Deny(_)
    ));
    server.abort();
}

#[tokio::test]
async fn network_cache_policy_fails_closed_for_missing_wrong_tenant_and_failed_responses() {
    for (status, body) in [
        (
            StatusCode::OK,
            json!({"tenant_id": "other", "network_trusted_cache_access": true}),
        ),
        (
            StatusCode::OK,
            json!({"tenant_id": "acme", "network_trusted_report_publishing": true}),
        ),
        (
            StatusCode::OK,
            json!({"tenant_id": "acme", "network_trusted_cache_access": "true"}),
        ),
        (StatusCode::NOT_FOUND, json!({})),
        (
            StatusCode::SERVICE_UNAVAILABLE,
            json!({"tenant_id": "acme", "network_trusted_cache_access": true}),
        ),
    ] {
        let app = Router::new().route(
            "/_internal/kura/cache-policy",
            get(move || {
                let body = body.clone();
                async move { (status, Json(body)) }
            }),
        );
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let base = format!("http://{}", listener.local_addr().unwrap());
        let server = tokio::spawn(async move { axum::serve(listener, app).await.unwrap() });
        let engine = engine_introspection_only(&base);
        let mut request = ctx();
        request.tenant_id = Some("acme".into());
        assert!(matches!(
            engine.evaluate_access(&request).await,
            AccessDecision::Deny(_)
        ));
        server.abort();
    }
}

#[tokio::test]
async fn renamed_account_authorizes_current_grants_without_changing_stored_artifacts() {
    use axum::body::Body;
    use axum::http::Request;
    use tower::ServiceExt;

    let base = spawn_tuist_auth_mock(
        |_headers, payload| {
            let project = if payload["token"] == "original-token" {
                "original/ios"
            } else {
                "renamed/ios"
            };
            (
                StatusCode::OK,
                introspection_payload(cache_grants_payload(&[], &[], &[project], &[project])),
            )
        },
        |_| (StatusCode::OK, cache_access_payload(&[], &[])),
    )
    .await;
    let engine = engine_introspection_only(&base);
    let context = crate::test_support::test_context_with_auth(
        |config| config.tenant_id = "original".into(),
        Some(engine.clone()),
    )
    .await;
    let app = crate::http::router(context.state.clone());
    let response = app
        .clone()
        .oneshot(
            Request::builder()
                .method("PUT")
                .uri("/api/cache/gradle/rename-key?tenant_id=original&namespace_id=ios")
                .header("authorization", "Bearer original-token")
                .body(Body::from("cached bytes"))
                .unwrap(),
        )
        .await
        .unwrap();
    assert!(response.status().is_success());
    context
        .state
        .update_account_identity(Some("renamed-again"), None, None);
    // An old control plane omitting the additive field must not undo a learned rename.
    context.state.update_account_identity(None, None, None);
    assert_eq!(
        context.state.account_identity.load().handle.as_str(),
        "renamed-again"
    );
    // Return to the handle for which our credential has grants; no disk/key rewrite occurs.
    context
        .state
        .update_account_identity(Some("renamed"), None, None);
    for handle in ["renamed", "original", "renamed-again"] {
        let response = app
            .clone()
            .oneshot(
                Request::builder()
                    .uri(format!(
                        "/api/cache/gradle/rename-key?tenant_id={handle}&namespace_id=ios"
                    ))
                    .header("authorization", "Bearer valid-token")
                    .body(Body::empty())
                    .unwrap(),
            )
            .await
            .unwrap();
        assert_eq!(response.status(), StatusCode::OK);
        assert_eq!(
            crate::test_support::response_text(response).await,
            "cached bytes"
        );
    }
    assert_eq!(context.state.config.tenant_id, "original");
    for (handle, namespace) in [("unrelated", "ios"), ("renamed", "other-project")] {
        let response = app
            .clone()
            .oneshot(
                Request::builder()
                    .uri(format!(
                        "/api/cache/gradle/rename-key?tenant_id={handle}&namespace_id={namespace}"
                    ))
                    .header("authorization", "Bearer valid-token")
                    .body(Body::empty())
                    .unwrap(),
            )
            .await
            .unwrap();
        assert_eq!(response.status(), StatusCode::FORBIDDEN);
    }
    let mut grpc = ctx();
    grpc.transport = "grpc".into();
    grpc.tenant_id = Some("renamed".into());
    grpc.namespace_id = Some("ios".into());
    grpc.authorization = Some("Bearer valid-token".into());
    context.state.canonicalize_auth_context(&mut grpc);
    assert!(matches!(
        engine.evaluate_access(&grpc).await,
        AccessDecision::Allow
    ));
}

#[tokio::test]
async fn endpoint_redirects_preserve_requests_and_require_explicit_capability() {
    use axum::body::Body;
    use axum::http::Request;
    use tower::ServiceExt;
    let context = crate::test_support::test_context_with_auth(
        |config| config.tenant_id = "original".into(),
        None,
    )
    .await;
    context.state.update_account_identity(
        Some("renamed"),
        Some(&["original".into()]),
        Some(&BTreeMap::from([
            (
                "original.example.com".into(),
                "https://renamed.example.com".into(),
            ),
            (
                "bad.example.com".into(),
                "https://user:password@elsewhere.example.com/path".into(),
            ),
        ])),
    );
    let app = crate::http::router(context.state.clone());
    let path = "/api/cache/gradle/redirect-key?tenant_id=original&namespace_id=ios&opaque=a%2Fb";
    // Legacy clients can still upload to an alias without replaying the body.
    let response = app
        .clone()
        .oneshot(
            Request::builder()
                .method("PUT")
                .uri(path)
                .header("host", "original.example.com")
                .body(Body::from("unchanged bytes"))
                .unwrap(),
        )
        .await
        .unwrap();
    assert!(response.status().is_success());
    for method in ["GET", "HEAD", "PUT", "DELETE"] {
        let response = app
            .clone()
            .oneshot(
                Request::builder()
                    .method(method)
                    .uri(path)
                    .header("host", "original.example.com")
                    .header("x-tuist-accept-endpoint-redirect", "1")
                    .body(Body::from("must not be consumed"))
                    .unwrap(),
            )
            .await
            .unwrap();
        assert_eq!(response.status(), StatusCode::TEMPORARY_REDIRECT);
        assert_eq!(
            response.headers()["location"],
            format!("https://renamed.example.com{path}")
        );
        assert_eq!(response.headers()["cache-control"], "no-store");
    }
    // Redirected DELETE did not mutate the old artifact; ordinary reads keep working.
    for (host, content_type) in [
        ("original.example.com", "application/grpc"),
        ("bad.example.com", ""),
        ("unknown.example.com", ""),
    ] {
        let response = app
            .clone()
            .oneshot(
                Request::builder()
                    .uri(path)
                    .header("host", host)
                    .header("content-type", content_type)
                    .header("x-tuist-accept-endpoint-redirect", "1")
                    .body(Body::empty())
                    .unwrap(),
            )
            .await
            .unwrap();
        assert_eq!(response.status(), StatusCode::OK);
        assert_eq!(
            crate::test_support::response_text(response).await,
            "unchanged bytes"
        );
    }
    let response = app
        .clone()
        .oneshot(
            Request::builder()
                .uri("/up")
                .header("host", "original.example.com")
                .header("x-tuist-accept-endpoint-redirect", "1")
                .body(Body::empty())
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(response.status(), StatusCode::OK);
    context.state.update_account_identity(None, None, None);
    assert_eq!(
        context
            .state
            .account_identity
            .load()
            .endpoint_redirects
            .len(),
        1
    );
    context
        .state
        .update_account_identity(Some("original"), None, None);
    assert!(
        context
            .state
            .account_identity
            .load()
            .endpoint_redirects
            .is_empty()
    );
    let mut grpc = ctx();
    grpc.tenant_id = Some("renamed".into());
    context.state.canonicalize_auth_context(&mut grpc);
    assert_eq!(grpc.tenant_id.as_deref(), Some("original"));
}

async fn spawn_tuist_auth_mock<FIntrospect, FCache>(
    introspect_handler: FIntrospect,
    cache_access_handler: FCache,
) -> String
where
    FIntrospect: Fn(HeaderMap, Value) -> (StatusCode, Value) + Send + Sync + 'static,
    FCache: Fn(HeaderMap) -> (StatusCode, Value) + Send + Sync + 'static,
{
    let introspect_handler = Arc::new(introspect_handler);
    let cache_access_handler = Arc::new(cache_access_handler);
    let app = Router::new()
        .route(
            "/oauth2/introspect",
            post(move |headers: HeaderMap, Json(payload): Json<Value>| {
                let introspect_handler = introspect_handler.clone();
                async move {
                    let (status, payload) = introspect_handler(headers, payload);
                    (status, Json(payload))
                }
            }),
        )
        .route(
            "/api/cache/access",
            get(move |headers: HeaderMap| {
                let cache_access_handler = cache_access_handler.clone();
                async move {
                    let (status, payload) = cache_access_handler(headers);
                    (status, Json(payload))
                }
            }),
        );

    let listener = tokio::net::TcpListener::bind("127.0.0.1:0")
        .await
        .expect("bind tuist auth mock");
    let address = listener.local_addr().expect("tuist auth mock addr");
    tokio::spawn(async move {
        axum::serve(listener, app)
            .await
            .expect("tuist auth mock serve");
    });
    format!("http://{address}")
}

fn engine_pointing_at(base_url: &str, introspection_client: bool) -> SharedAuth {
    engine_pointing_at_with_timeout(base_url, introspection_client, 4000)
}

fn engine_pointing_at_with_timeout(
    base_url: &str,
    introspection_client: bool,
    request_timeout_ms: u64,
) -> SharedAuth {
    engine(AuthConfig {
        base_url: base_url.to_owned(),
        connect_timeout: Duration::from_millis(500),
        request_timeout: Duration::from_millis(request_timeout_ms),
        verifier: Some(JwtVerifier {
            algorithm: Algorithm::HS512,
            keys: JwtVerifier::secret_keys(GUARDIAN_SECRET).expect("a usable secret"),
            issuer: Some("tuist".into()),
            audiences: Vec::new(),
        }),
        introspection: introspection_client.then(introspection_credentials),
        cache_max_entries: 1000,
    })
}

// A node holding no verification key has to ask about every token it sees.
fn engine_introspection_only(base_url: &str) -> SharedAuth {
    engine(AuthConfig {
        base_url: base_url.to_owned(),
        connect_timeout: Duration::from_millis(500),
        request_timeout: Duration::from_millis(5000),
        verifier: None,
        introspection: Some(introspection_credentials()),
        cache_max_entries: 1000,
    })
}

fn introspection_credentials() -> IntrospectionCredentials {
    IntrospectionCredentials {
        client_id: "00000000-0000-0000-0000-000000000001".into(),
        client_secret: "kura-secret".into(),
    }
}

fn engine(config: AuthConfig) -> SharedAuth {
    engine_with_metrics(config, Metrics::new("test".into(), "tenant".into()))
}

fn engine_with_metrics(config: AuthConfig, metrics: Metrics) -> SharedAuth {
    Arc::new(AuthEngine::new(config, metrics).expect("build the authorization engine"))
}

fn ctx() -> RequestContext {
    RequestContext {
        transport: "http".into(),
        method: "GET".into(),
        operation: "artifact.read".into(),
        server_tenant_id: "acme".into(),
        tenant_id: None,
        namespace_id: None,
        authorization: None,
        headers: BTreeMap::new(),
    }
}

fn cache_access_payload(accounts: &[&str], projects: &[&str]) -> Value {
    json!({
        "accounts": accounts,
        "projects": projects,
    })
}

fn cache_grants_payload(
    account_read: &[&str],
    account_write: &[&str],
    project_read: &[&str],
    project_write: &[&str],
) -> Value {
    json!({
        "account": {
            "read": account_read,
            "write": account_write,
        },
        "project": {
            "read": project_read,
            "write": project_write,
        },
    })
}

fn introspection_payload(grants: Value) -> Value {
    json!({
        "active": true,
        "sub": "subject-1",
        "principal_kind": "account",
        "cache_grants": grants,
    })
}

fn guardian_jwt(claims: Value) -> String {
    let mut claims = match claims {
        Value::Object(map) => map,
        _ => Map::new(),
    };
    claims.insert("sub".into(), json!("user-1"));
    claims.insert("iss".into(), json!("tuist"));
    claims.insert("exp".into(), json!(4_000_000_000u64));

    jsonwebtoken::encode(
        &jsonwebtoken::Header::new(Algorithm::HS512),
        &Value::Object(claims),
        &jsonwebtoken::EncodingKey::from_secret(GUARDIAN_SECRET.as_bytes())
            .expect("a usable secret"),
    )
    .expect("failed to sign guardian test token")
}

#[tokio::test]
async fn denies_when_authorization_header_is_missing() {
    let engine = engine_pointing_at("http://127.0.0.1:1", true);

    let decision = engine.evaluate_access(&ctx()).await;

    let deny = expect_deny(decision);
    assert_eq!(deny.status, 401);
    assert!(deny.message.contains("Missing Authorization"));
}

#[tokio::test]
async fn self_hosted_introspection_only_loads_and_denies_without_authorization() {
    // A node with no verifier configured still fails closed
    // on an unauthenticated request.
    let engine = engine_introspection_only("http://127.0.0.1:1");

    let deny = expect_deny(engine.evaluate_access(&ctx()).await);
    assert_eq!(deny.status, 401);
    assert!(deny.message.contains("Missing Authorization"));
}

#[tokio::test]
async fn self_hosted_introspection_only_allows_valid_token() {
    let base = spawn_tuist_auth_mock(
        |_headers, _payload| {
            (
                StatusCode::OK,
                introspection_payload(cache_grants_payload(&[], &[], &["acme/ios"], &["acme/ios"])),
            )
        },
        |_| (StatusCode::OK, cache_access_payload(&[], &[])),
    )
    .await;
    let engine = engine_introspection_only(&base);

    let mut context = ctx();
    context.tenant_id = Some("acme".into());
    context.namespace_id = Some("ios".into());
    context
        .headers
        .insert("authorization".into(), "Bearer opaque-token".into());

    let decision = engine.evaluate_access(&context).await;
    assert!(matches!(decision, AccessDecision::Allow));
}

#[tokio::test]
async fn self_hosted_introspection_only_denies_inactive_token() {
    // A token the tenant-scoped introspection rejects (inactive, e.g. a
    // foreign tenant's token) is denied with no verifier in play.
    let base = spawn_tuist_auth_mock(
        |_headers, _payload| (StatusCode::OK, json!({ "active": false })),
        |_| (StatusCode::UNAUTHORIZED, json!({})),
    )
    .await;
    let engine = engine_introspection_only(&base);

    let mut context = ctx();
    context.tenant_id = Some("acme".into());
    context.namespace_id = Some("ios".into());
    context
        .headers
        .insert("authorization".into(), "Bearer opaque-token".into());

    assert!(matches!(
        engine.evaluate_access(&context).await,
        AccessDecision::Deny(_)
    ));
}

#[tokio::test]
async fn allows_when_introspection_returns_project_grants() {
    let base = spawn_tuist_auth_mock(
        |_headers, _payload| {
            (
                StatusCode::OK,
                introspection_payload(cache_grants_payload(&[], &[], &["acme/ios"], &["acme/ios"])),
            )
        },
        |_| (StatusCode::OK, cache_access_payload(&[], &[])),
    )
    .await;
    let engine = engine_pointing_at(&base, true);

    let mut context = ctx();
    context.tenant_id = Some("acme".into());
    context
        .headers
        .insert("authorization".into(), "Bearer opaque-token".into());
    context.tenant_id = Some("acme".into());
    context.namespace_id = Some("ios".into());

    let decision = engine.evaluate_access(&context).await;
    assert!(matches!(decision, AccessDecision::Allow));
}

#[tokio::test]
async fn allows_namespace_only_grpc_requests_for_bazel() {
    let base = spawn_tuist_auth_mock(
        |_headers, _payload| {
            (
                StatusCode::OK,
                introspection_payload(cache_grants_payload(
                    &[],
                    &[],
                    &["acme/bazel"],
                    &["acme/bazel"],
                )),
            )
        },
        |_| (StatusCode::OK, cache_access_payload(&[], &[])),
    )
    .await;
    let engine = engine_pointing_at(&base, true);

    let mut context = ctx();
    context.transport = "grpc".into();
    context.method = "RPC".into();
    context.tenant_id = None;
    context.namespace_id = Some("bazel".into());
    context
        .headers
        .insert("authorization".into(), "Bearer opaque-token".into());

    let decision = engine.evaluate_access(&context).await;
    assert!(matches!(decision, AccessDecision::Allow));
}

#[tokio::test]
async fn denies_namespace_only_http_project_requests() {
    let base = spawn_tuist_auth_mock(
        |_headers, _payload| {
            (
                StatusCode::OK,
                introspection_payload(cache_grants_payload(&[], &[], &["acme/ios"], &["acme/ios"])),
            )
        },
        |_| (StatusCode::OK, cache_access_payload(&[], &["acme/ios"])),
    )
    .await;
    let engine = engine_pointing_at(&base, true);

    let mut context = ctx();
    context.tenant_id = None;
    context.namespace_id = Some("ios".into());
    context
        .headers
        .insert("authorization".into(), "Bearer opaque-token".into());

    let deny = expect_deny(engine.evaluate_access(&context).await);
    assert_eq!(deny.status, 400);
    assert!(deny.message.contains("Missing tenant_id"));
}

#[tokio::test]
async fn allows_when_introspection_returns_account_grants() {
    let base = spawn_tuist_auth_mock(
        |_headers, _payload| {
            (
                StatusCode::OK,
                introspection_payload(cache_grants_payload(&["acme"], &["acme"], &[], &[])),
            )
        },
        |_| (StatusCode::OK, cache_access_payload(&[], &[])),
    )
    .await;
    let engine = engine_pointing_at(&base, true);

    let mut context = ctx();
    context.tenant_id = Some("acme".into());
    context
        .headers
        .insert("authorization".into(), "Bearer opaque-token".into());

    let decision = engine.evaluate_access(&context).await;
    assert!(matches!(decision, AccessDecision::Allow));
}

#[tokio::test]
async fn allows_account_writes_when_introspection_returns_write_grants() {
    let base = spawn_tuist_auth_mock(
        |_headers, _payload| {
            (
                StatusCode::OK,
                introspection_payload(cache_grants_payload(&[], &["acme"], &[], &[])),
            )
        },
        |_| (StatusCode::OK, cache_access_payload(&[], &[])),
    )
    .await;
    let engine = engine_pointing_at(&base, true);

    let mut context = ctx();
    context.method = "POST".into();
    context.operation = "artifact.write".into();
    context.tenant_id = Some("acme".into());
    context
        .headers
        .insert("authorization".into(), "Bearer opaque-token".into());

    let decision = engine.evaluate_access(&context).await;
    assert!(matches!(decision, AccessDecision::Allow));
}

#[tokio::test]
async fn denies_project_writes_when_introspection_only_returns_read_grants() {
    let base = spawn_tuist_auth_mock(
        |_headers, _payload| {
            (
                StatusCode::OK,
                introspection_payload(cache_grants_payload(&[], &[], &["acme/ios"], &[])),
            )
        },
        |_| (StatusCode::OK, cache_access_payload(&[], &[])),
    )
    .await;
    let engine = engine_pointing_at(&base, true);

    let mut context = ctx();
    context.method = "POST".into();
    context.operation = "artifact.write".into();
    context.tenant_id = Some("acme".into());
    context.namespace_id = Some("ios".into());
    context
        .headers
        .insert("authorization".into(), "Bearer opaque-token".into());

    let deny = expect_deny(engine.evaluate_access(&context).await);
    assert_eq!(deny.status, 403);
    assert!(deny.message.contains("project 'acme/ios'"));
}

#[tokio::test]
async fn authorizes_from_local_jwt_cache_grants_without_introspection() {
    let engine = engine_pointing_at("http://127.0.0.1:1", false);
    let token = guardian_jwt(json!({
        "type": "account",
        "cache_grants": cache_grants_payload(&[], &[], &["acme/ios"], &["acme/ios"]),
        "scopes": ["project:cache:read"],
    }));

    let mut context = ctx();
    context.tenant_id = Some("acme".into());
    context
        .headers
        .insert("authorization".into(), format!("Bearer {token}"));
    context.namespace_id = Some("ios".into());

    let decision = engine.evaluate_access(&context).await;
    assert!(matches!(decision, AccessDecision::Allow));
}

#[tokio::test]
async fn falls_back_to_introspection_when_jwt_cache_grants_do_not_cover_requested_project() {
    let calls = Arc::new(Mutex::new(0usize));
    let calls_for_handler = calls.clone();
    let base = spawn_tuist_auth_mock(
        move |_headers, _payload| {
            *calls_for_handler.lock().unwrap() += 1;
            (
                StatusCode::OK,
                introspection_payload(cache_grants_payload(&[], &[], &["acme/ios"], &["acme/ios"])),
            )
        },
        |_| (StatusCode::OK, cache_access_payload(&[], &[])),
    )
    .await;
    let engine = engine_pointing_at(&base, true);
    let token = guardian_jwt(json!({
        "type": "account",
        "cache_grants": cache_grants_payload(&[], &[], &["acme/android"], &["acme/android"]),
        "scopes": ["project:cache:read"],
    }));

    let mut context = ctx();
    context.tenant_id = Some("acme".into());
    context
        .headers
        .insert("authorization".into(), format!("Bearer {token}"));
    context.namespace_id = Some("ios".into());

    let decision = engine.evaluate_access(&context).await;
    assert!(matches!(decision, AccessDecision::Allow));
    assert_eq!(*calls.lock().unwrap(), 1);
}

#[tokio::test]
async fn falls_back_to_legacy_cache_access_when_active_introspection_grants_do_not_cover_project() {
    let calls = Arc::new(Mutex::new(0usize));
    let calls_for_handler = calls.clone();
    let base = spawn_tuist_auth_mock(
        |_headers, _payload| {
            (
                StatusCode::OK,
                introspection_payload(cache_grants_payload(
                    &[],
                    &[],
                    &["acme/android"],
                    &["acme/android"],
                )),
            )
        },
        move |_| {
            *calls_for_handler.lock().unwrap() += 1;
            (StatusCode::OK, cache_access_payload(&[], &["acme/ios"]))
        },
    )
    .await;
    let engine = engine_pointing_at(&base, true);

    let mut context = ctx();
    context.tenant_id = Some("acme".into());
    context
        .headers
        .insert("authorization".into(), "Bearer opaque-token".into());
    context.namespace_id = Some("ios".into());

    let decision = engine.evaluate_access(&context).await;
    assert!(matches!(decision, AccessDecision::Allow));
    assert_eq!(*calls.lock().unwrap(), 1);
}

// The first attempt is failed by dropping the connection rather than by
// letting a timeout expire, so the retry is proven without racing the clock.
async fn spawn_introspection_mock_that_drops_its_first_connection(
    body: Value,
) -> (String, Arc<Mutex<usize>>) {
    use tokio::io::{AsyncReadExt, AsyncWriteExt};

    let listener = tokio::net::TcpListener::bind("127.0.0.1:0")
        .await
        .expect("bind introspection mock");
    let address = listener.local_addr().expect("introspection mock addr");
    let connections = Arc::new(Mutex::new(0usize));
    let connections_for_server = connections.clone();

    tokio::spawn(async move {
        loop {
            let Ok((mut stream, _)) = listener.accept().await else {
                return;
            };
            let attempt = {
                let mut connections = connections_for_server.lock().expect("mock counter");
                *connections += 1;
                *connections
            };
            if attempt == 1 {
                drop(stream);
                continue;
            }

            let mut request = vec![0_u8; 8192];
            let _ = stream.read(&mut request).await;
            let payload = serde_json::to_vec(&body).expect("encode mock body");
            let head = format!(
                "HTTP/1.1 200 OK\r\ncontent-type: application/json\r\ncontent-length: {}\r\nconnection: close\r\n\r\n",
                payload.len()
            );
            let _ = stream.write_all(head.as_bytes()).await;
            let _ = stream.write_all(&payload).await;
            let _ = stream.shutdown().await;
        }
    });

    (format!("http://{address}"), connections)
}

#[tokio::test]
async fn retries_introspection_transport_failures_once() {
    let (base, connections) = spawn_introspection_mock_that_drops_its_first_connection(
        introspection_payload(cache_grants_payload(&[], &[], &["acme/ios"], &["acme/ios"])),
    )
    .await;
    let engine = engine_pointing_at(&base, true);

    let mut context = ctx();
    context.tenant_id = Some("acme".into());
    context.namespace_id = Some("ios".into());
    context
        .headers
        .insert("authorization".into(), "Bearer opaque-token".into());

    let decision = engine.evaluate_access(&context).await;

    assert!(matches!(decision, AccessDecision::Allow));
    assert_eq!(*connections.lock().expect("mock counter"), 2);
}

#[tokio::test]
async fn falls_back_to_legacy_cache_access_for_project_requests_when_introspection_client_is_missing()
 {
    let calls = Arc::new(Mutex::new(0usize));
    let calls_for_handler = calls.clone();
    let base = spawn_tuist_auth_mock(
        |_headers, _payload| {
            (
                StatusCode::OK,
                introspection_payload(cache_grants_payload(&[], &[], &[], &[])),
            )
        },
        move |_| {
            *calls_for_handler.lock().unwrap() += 1;
            (StatusCode::OK, cache_access_payload(&[], &["acme/ios"]))
        },
    )
    .await;
    let engine = engine_pointing_at(&base, false);

    let mut context = ctx();
    context.tenant_id = Some("acme".into());
    context
        .headers
        .insert("authorization".into(), "Bearer opaque-token".into());
    context.namespace_id = Some("ios".into());

    let decision = engine.evaluate_access(&context).await;
    assert!(matches!(decision, AccessDecision::Allow));
    assert_eq!(*calls.lock().unwrap(), 1);
}

// A burst of requests carrying the same credentials must cost one
// introspection, not one per request. The requests are polled on a
// single task, so the leader reaches its backend call and yields before
// the rest join as followers.
#[tokio::test]
async fn concurrent_requests_with_the_same_credentials_introspect_once() {
    let calls = Arc::new(Mutex::new(0usize));
    let calls_for_handler = calls.clone();
    let base = spawn_tuist_auth_mock(
        move |_headers, _payload| {
            *calls_for_handler.lock().unwrap() += 1;
            (
                StatusCode::OK,
                introspection_payload(cache_grants_payload(&["acme"], &["acme"], &[], &[])),
            )
        },
        |_| (StatusCode::OK, cache_access_payload(&[], &[])),
    )
    .await;
    let engine = engine_pointing_at(&base, true);

    let requests = (0..25).map(|_| {
        let engine = engine.clone();
        async move {
            let mut context = ctx();
            context.tenant_id = Some("acme".into());
            context
                .headers
                .insert("authorization".into(), "Bearer opaque-token".into());
            engine.evaluate_access(&context).await
        }
    });
    let decisions = futures_util::future::join_all(requests).await;

    assert_eq!(decisions.len(), 25);
    for decision in decisions {
        assert!(matches!(decision, AccessDecision::Allow));
    }
    assert_eq!(*calls.lock().unwrap(), 1);
}

// The legacy route only speaks about projects, so what it settles cannot
// answer an account request. It must not answer one just because a project
// request carrying the same token resolved first: this node has no
// introspection credentials, and that is the answer either way.
#[tokio::test]
async fn does_not_reuse_legacy_project_fallback_for_account_requests() {
    let calls = Arc::new(Mutex::new(0usize));
    let calls_for_handler = calls.clone();
    let base = spawn_tuist_auth_mock(
        |_headers, _payload| {
            (
                StatusCode::OK,
                introspection_payload(cache_grants_payload(&[], &[], &[], &[])),
            )
        },
        move |_| {
            *calls_for_handler.lock().unwrap() += 1;
            (
                StatusCode::OK,
                cache_access_payload(&["acme"], &["acme/ios"]),
            )
        },
    )
    .await;
    let engine = engine_pointing_at(&base, false);

    let mut project_context = ctx();
    project_context.tenant_id = Some("acme".into());
    project_context.namespace_id = Some("ios".into());
    project_context
        .headers
        .insert("authorization".into(), "Bearer opaque-token".into());

    let project_decision = engine.evaluate_access(&project_context).await;
    assert!(matches!(project_decision, AccessDecision::Allow));

    let mut account_context = ctx();
    account_context.tenant_id = Some("acme".into());
    account_context
        .headers
        .insert("authorization".into(), "Bearer opaque-token".into());

    let deny = expect_deny(engine.evaluate_access(&account_context).await);
    assert_eq!(deny.status, 503);
    assert!(deny.message.contains("account-scoped"));
    assert_eq!(*calls.lock().unwrap(), 1);
}

#[tokio::test]
async fn denies_account_scoped_requests_when_introspection_client_is_missing() {
    let base = spawn_tuist_auth_mock(
        |_headers, _payload| {
            (
                StatusCode::OK,
                introspection_payload(cache_grants_payload(&["acme"], &["acme"], &[], &[])),
            )
        },
        |_| (StatusCode::OK, cache_access_payload(&["acme"], &[])),
    )
    .await;
    let engine = engine_pointing_at(&base, false);

    let mut context = ctx();
    context.tenant_id = Some("acme".into());
    context
        .headers
        .insert("authorization".into(), "Bearer opaque-token".into());

    let deny = expect_deny(engine.evaluate_access(&context).await);
    assert_eq!(deny.status, 503);
}

#[tokio::test]
async fn forwards_introspection_credentials_and_token() {
    let captured = Arc::new(Mutex::new(None::<Value>));
    let captured_for_handler = captured.clone();
    let base = spawn_tuist_auth_mock(
        move |_headers, payload| {
            *captured_for_handler.lock().unwrap() = Some(payload);
            (
                StatusCode::OK,
                introspection_payload(cache_grants_payload(&[], &[], &["acme/ios"], &["acme/ios"])),
            )
        },
        |_| (StatusCode::OK, cache_access_payload(&[], &[])),
    )
    .await;
    let engine = engine_pointing_at(&base, true);

    let mut context = ctx();
    context.tenant_id = Some("acme".into());
    context
        .headers
        .insert("authorization".into(), "Bearer opaque-token".into());
    context.namespace_id = Some("ios".into());

    let _ = engine.evaluate_access(&context).await;

    assert_eq!(
        *captured.lock().unwrap(),
        Some(json!({
            "client_id": "00000000-0000-0000-0000-000000000001",
            "client_secret": "kura-secret",
            "token": "opaque-token",
        }))
    );
}

#[tokio::test]
async fn falls_back_to_legacy_cache_access_when_introspection_marks_project_token_inactive() {
    let calls = Arc::new(Mutex::new(0usize));
    let calls_for_handler = calls.clone();
    let base = spawn_tuist_auth_mock(
        |_headers, _payload| (StatusCode::OK, json!({ "active": false })),
        move |_| {
            *calls_for_handler.lock().unwrap() += 1;
            (StatusCode::OK, cache_access_payload(&[], &["acme/ios"]))
        },
    )
    .await;
    let engine = engine_pointing_at(&base, true);

    let mut context = ctx();
    context.tenant_id = Some("acme".into());
    context
        .headers
        .insert("authorization".into(), "Bearer legacy-token".into());
    context.namespace_id = Some("ios".into());

    let decision = engine.evaluate_access(&context).await;
    assert!(matches!(decision, AccessDecision::Allow));
    assert_eq!(*calls.lock().unwrap(), 1);
}

#[tokio::test]
async fn denies_when_introspection_returns_inactive() {
    let base = spawn_tuist_auth_mock(
        |_headers, _payload| (StatusCode::OK, json!({ "active": false })),
        |_| {
            (
                StatusCode::UNAUTHORIZED,
                json!({ "message": "Invalid or expired token" }),
            )
        },
    )
    .await;
    let engine = engine_pointing_at(&base, true);

    let mut context = ctx();
    context.tenant_id = Some("acme".into());
    context
        .headers
        .insert("authorization".into(), "Bearer bad-token".into());
    context.namespace_id = Some("ios".into());

    let deny = expect_deny(engine.evaluate_access(&context).await);
    assert_eq!(deny.status, 401);
}

#[tokio::test]
async fn denies_when_introspection_backend_is_unavailable() {
    let base = spawn_tuist_auth_mock(
        |_headers, _payload| (StatusCode::INTERNAL_SERVER_ERROR, json!({})),
        |_| (StatusCode::OK, cache_access_payload(&[], &[])),
    )
    .await;
    let engine = engine_pointing_at(&base, true);

    let mut context = ctx();
    context.tenant_id = Some("acme".into());
    context
        .headers
        .insert("authorization".into(), "Bearer bad-token".into());
    context.namespace_id = Some("ios".into());

    let deny = expect_deny(engine.evaluate_access(&context).await);
    assert_eq!(deny.status, 503);
}

#[tokio::test]
async fn authorizes_case_insensitively_like_current_cache_nodes() {
    let base = spawn_tuist_auth_mock(
        |_headers, _payload| {
            (
                StatusCode::OK,
                introspection_payload(cache_grants_payload(&[], &[], &["Acme/iOS"], &["Acme/iOS"])),
            )
        },
        |_| (StatusCode::OK, cache_access_payload(&[], &[])),
    )
    .await;
    let engine = engine_pointing_at(&base, true);

    let mut context = ctx();
    context
        .headers
        .insert("authorization".into(), "Bearer opaque-token".into());
    context.tenant_id = Some("ACME".into());
    context.namespace_id = Some("IOS".into());

    let decision = engine.evaluate_access(&context).await;
    assert!(matches!(decision, AccessDecision::Allow));
}

#[tokio::test]
async fn denies_when_request_tenant_does_not_match_server_tenant() {
    let base = spawn_tuist_auth_mock(
        |_headers, _payload| {
            (
                StatusCode::OK,
                introspection_payload(cache_grants_payload(
                    &["someone-else"],
                    &["someone-else"],
                    &["someone-else/ios"],
                    &["someone-else/ios"],
                )),
            )
        },
        |_| {
            (
                StatusCode::OK,
                cache_access_payload(&["someone-else"], &["someone-else/ios"]),
            )
        },
    )
    .await;
    let engine = engine_pointing_at(&base, true);

    let mut context = ctx();
    context
        .headers
        .insert("authorization".into(), "Bearer opaque-token".into());
    context.tenant_id = Some("someone-else".into());
    context.namespace_id = Some("ios".into());

    let deny = expect_deny(engine.evaluate_access(&context).await);
    assert_eq!(deny.status, 403);
    assert!(deny.message.contains("server for"));
}

// A control-plane blip must not become a cache outage. Revalidation asks the
// backend again; a backend that cannot answer knows nothing new about the
// credential, so the level it did confirm keeps serving. Without this the
// deny is cached for seconds and re-derived unchanged for as long as the
// outage lasts, and every client sharing the token 5xxes for all of it.
#[tokio::test]
async fn an_unreachable_backend_keeps_serving_the_level_it_last_confirmed() {
    let reachable = Arc::new(AtomicBool::new(true));
    let reachable_for_handler = reachable.clone();
    let base = spawn_tuist_auth_mock(
        move |_headers, _payload| {
            if reachable_for_handler.load(Ordering::SeqCst) {
                (
                    StatusCode::OK,
                    introspection_payload(cache_grants_payload(&["acme"], &["acme"], &[], &[])),
                )
            } else {
                (StatusCode::INTERNAL_SERVER_ERROR, json!({}))
            }
        },
        |_| (StatusCode::OK, cache_access_payload(&[], &[])),
    )
    .await;
    let engine = engine_pointing_at(&base, true);

    let mut context = ctx();
    context.tenant_id = Some("acme".into());
    context
        .headers
        .insert("authorization".into(), "Bearer opaque-token".into());

    assert!(matches!(
        engine.evaluate_access(&context).await,
        AccessDecision::Allow
    ));

    engine.expire_serving_deadline(&context).await;
    reachable.store(false, Ordering::SeqCst);

    assert!(matches!(
        engine.evaluate_access(&context).await,
        AccessDecision::Allow
    ));
}

// An outage costs one probe per credential per backoff window. The probe that
// failed marks the credential, and until the window passes even a cold target
// is answered from the marker rather than dialing a backend that just failed
// to answer.
#[tokio::test]
async fn an_outage_is_probed_once_per_credential_per_backoff_window() {
    let calls = Arc::new(Mutex::new(0usize));
    let calls_for_handler = calls.clone();
    let base = spawn_tuist_auth_mock(
        move |_headers, _payload| {
            *calls_for_handler.lock().unwrap() += 1;
            (StatusCode::INTERNAL_SERVER_ERROR, json!({}))
        },
        |_| (StatusCode::OK, cache_access_payload(&[], &[])),
    )
    .await;
    let engine = engine_pointing_at(&base, true);

    let project = |name: &str| {
        let mut context = ctx();
        context.tenant_id = Some("acme".into());
        context.namespace_id = Some(name.into());
        context
            .headers
            .insert("authorization".into(), "Bearer opaque-token".into());
        context
    };

    let deny = expect_deny(engine.evaluate_access(&project("ios")).await);
    assert_eq!(deny.status, 503);
    assert_eq!(*calls.lock().unwrap(), 1);

    // A different target of the same credential inside the window: cold, but
    // not worth another dial.
    let deny = expect_deny(engine.evaluate_access(&project("android")).await);
    assert_eq!(deny.status, 503);
    assert_eq!(*calls.lock().unwrap(), 1);

    // Once the window passes, the next request asks again.
    engine.clear_unavailable_backoff(&project("android")).await;
    let deny = expect_deny(engine.evaluate_access(&project("android")).await);
    assert_eq!(deny.status, 503);
    assert_eq!(*calls.lock().unwrap(), 2);
}

// The reuse above covers a backend that did not answer. One that did — even to
// reject the token — is taken at its word, and the entry goes with it.
#[tokio::test]
async fn a_backend_that_rejects_the_token_is_taken_at_its_word() {
    let active = Arc::new(AtomicBool::new(true));
    let active_for_handler = active.clone();
    let base = spawn_tuist_auth_mock(
        move |_headers, _payload| {
            if active_for_handler.load(Ordering::SeqCst) {
                (
                    StatusCode::OK,
                    introspection_payload(cache_grants_payload(&["acme"], &["acme"], &[], &[])),
                )
            } else {
                (StatusCode::OK, json!({ "active": false }))
            }
        },
        |_| (StatusCode::OK, cache_access_payload(&[], &[])),
    )
    .await;
    let engine = engine_pointing_at(&base, true);

    let mut context = ctx();
    context.tenant_id = Some("acme".into());
    context
        .headers
        .insert("authorization".into(), "Bearer opaque-token".into());

    assert!(matches!(
        engine.evaluate_access(&context).await,
        AccessDecision::Allow
    ));

    engine.expire_serving_deadline(&context).await;
    active.store(false, Ordering::SeqCst);

    let deny = expect_deny(engine.evaluate_access(&context).await);
    assert_eq!(deny.status, 401);

    // And it stays rejected: the entry the reuse would have drawn on is gone.
    let deny = expect_deny(engine.evaluate_access(&context).await);
    assert_eq!(deny.status, 401);
}

// A credential in use near its serving deadline is asked about again in the
// background, so no request of a steady build waits a backend round trip at
// the deadline. Past the old answer's deadline it is served from the new one.
#[tokio::test]
async fn a_level_in_use_is_refreshed_before_its_serving_deadline() {
    let calls = Arc::new(Mutex::new(0usize));
    let calls_for_handler = calls.clone();
    let base = spawn_tuist_auth_mock(
        move |_headers, _payload| {
            *calls_for_handler.lock().unwrap() += 1;
            (
                StatusCode::OK,
                introspection_payload(cache_grants_payload(&["acme"], &["acme"], &[], &[])),
            )
        },
        |_| (StatusCode::OK, cache_access_payload(&[], &[])),
    )
    .await;
    let engine = engine_pointing_at(&base, true);

    let mut context = ctx();
    context.tenant_id = Some("acme".into());
    context
        .headers
        .insert("authorization".into(), "Bearer opaque-token".into());

    assert!(matches!(
        engine.evaluate_access(&context).await,
        AccessDecision::Allow
    ));
    assert_eq!(*calls.lock().unwrap(), 1);

    // Nine minutes in: still served, and the backend is asked off the path.
    engine
        .age_entry(&context, Duration::from_secs(9 * 60))
        .await;
    assert!(matches!(
        engine.evaluate_access(&context).await,
        AccessDecision::Allow
    ));
    tokio::time::timeout(Duration::from_secs(5), async {
        while *calls.lock().unwrap() < 2 {
            tokio::time::sleep(Duration::from_millis(10)).await;
        }
    })
    .await
    .expect("the level is refreshed in the background");
    // The refresh holds the consultation lock until it has written its answer.
    drop(engine.hold_consultation(&context).await);

    // Eleven minutes after the first answer is two after the refresh: served
    // without another call.
    engine
        .age_entry(&context, Duration::from_secs(2 * 60))
        .await;
    assert!(matches!(
        engine.evaluate_access(&context).await,
        AccessDecision::Allow
    ));
    assert_eq!(*calls.lock().unwrap(), 2);
}

// A check that was in flight when another target learned the credential is
// dead may come back with the backend's earlier answer. That answer predates
// the revocation, so it is void however late it lands: what counts is when the
// check started, not when it wrote.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn an_answer_asked_for_before_a_revocation_is_void_when_it_lands_after() {
    let calls = Arc::new(Mutex::new(0usize));
    let calls_for_handler = calls.clone();
    let (release, held) = std::sync::mpsc::channel::<()>();
    let held = Mutex::new(held);
    let base = spawn_tuist_auth_mock(
        move |_headers, _payload| {
            let call = {
                let mut calls = calls_for_handler.lock().unwrap();
                *calls += 1;
                *calls
            };
            match call {
                // The background refresh of `ios`: asked while the token was
                // live, answered only after `android` has learned it is not.
                3 => {
                    // Off the worker, or the held call would stall the timers.
                    tokio::task::block_in_place(|| held.lock().unwrap().recv().unwrap());
                    (
                        StatusCode::OK,
                        introspection_payload(cache_grants_payload(
                            &[],
                            &[],
                            &["acme/ios", "acme/android"],
                            &["acme/ios", "acme/android"],
                        )),
                    )
                }
                call if call > 3 => (StatusCode::OK, json!({ "active": false })),
                _ => (
                    StatusCode::OK,
                    introspection_payload(cache_grants_payload(
                        &[],
                        &[],
                        &["acme/ios", "acme/android"],
                        &["acme/ios", "acme/android"],
                    )),
                ),
            }
        },
        // Reached only once introspection has called the token inactive.
        |_| (StatusCode::UNAUTHORIZED, json!({})),
    )
    .await;
    let engine = engine_pointing_at(&base, true);

    let project = |name: &str| {
        let mut context = ctx();
        context.tenant_id = Some("acme".into());
        context.namespace_id = Some(name.into());
        context
            .headers
            .insert("authorization".into(), "Bearer opaque-token".into());
        context
    };
    let (ios, android) = (project("ios"), project("android"));

    for context in [&ios, &android] {
        assert!(matches!(
            engine.evaluate_access(context).await,
            AccessDecision::Allow
        ));
    }
    assert_eq!(*calls.lock().unwrap(), 2);

    // `ios` is in use near its deadline, so its refresh starts and is held.
    engine.age_entry(&ios, Duration::from_secs(9 * 60)).await;
    assert!(matches!(
        engine.evaluate_access(&ios).await,
        AccessDecision::Allow
    ));
    tokio::time::timeout(Duration::from_secs(5), async {
        while *calls.lock().unwrap() < 3 {
            tokio::time::sleep(Duration::from_millis(10)).await;
        }
    })
    .await
    .expect("the refresh of ios reaches the backend");

    // Meanwhile `android` reaches its deadline and learns the token is dead.
    engine.expire_serving_deadline(&android).await;
    let deny = expect_deny(engine.evaluate_access(&android).await);
    assert_eq!(deny.status, 401);

    // The held refresh now lands with the answer it was given before that.
    release.send(()).unwrap();
    drop(engine.hold_consultation(&ios).await);

    let deny = expect_deny(engine.evaluate_access(&ios).await);
    assert_eq!(deny.status, 401);
}

// Revalidation happens off a cache hit, which moka's own coalescing does not
// cover. One request asks the backend and the rest take its answer, or a
// control plane that is already struggling gets a burst at the moment the
// serving deadline passes.
#[tokio::test]
async fn concurrent_revalidations_of_the_same_credentials_introspect_once() {
    let calls = Arc::new(Mutex::new(0usize));
    let calls_for_handler = calls.clone();
    let base = spawn_tuist_auth_mock(
        move |_headers, _payload| {
            *calls_for_handler.lock().unwrap() += 1;
            (
                StatusCode::OK,
                introspection_payload(cache_grants_payload(&["acme"], &["acme"], &[], &[])),
            )
        },
        |_| (StatusCode::OK, cache_access_payload(&[], &[])),
    )
    .await;
    let engine = engine_pointing_at(&base, true);

    let mut context = ctx();
    context.tenant_id = Some("acme".into());
    context
        .headers
        .insert("authorization".into(), "Bearer opaque-token".into());

    assert!(matches!(
        engine.evaluate_access(&context).await,
        AccessDecision::Allow
    ));
    assert_eq!(*calls.lock().unwrap(), 1);

    engine.expire_serving_deadline(&context).await;

    let requests = (0..25).map(|_| {
        let engine = engine.clone();
        let context = context.clone();
        async move { engine.evaluate_access(&context).await }
    });
    for decision in futures_util::future::join_all(requests).await {
        assert!(matches!(decision, AccessDecision::Allow));
    }

    assert_eq!(*calls.lock().unwrap(), 2);
}

// The level is about the credential and target, not about one action. The
// level confirmed for a read also answers the write the build issues next,
// without a second call — and that is what lets a build's first write
// mid-outage be served from the read it did a minute earlier. A second
// project is a second question: it costs its own call, once.
#[tokio::test]
async fn a_write_is_answered_from_the_level_confirmed_for_a_read() {
    let calls = Arc::new(Mutex::new(0usize));
    let calls_for_handler = calls.clone();
    let base = spawn_tuist_auth_mock(
        move |_headers, _payload| {
            *calls_for_handler.lock().unwrap() += 1;
            (
                StatusCode::OK,
                introspection_payload(cache_grants_payload(
                    &[],
                    &[],
                    &["acme/ios", "acme/android"],
                    &["acme/ios", "acme/android"],
                )),
            )
        },
        |_| (StatusCode::OK, cache_access_payload(&[], &[])),
    )
    .await;
    let engine = engine_pointing_at(&base, true);

    let mut ios = ctx();
    ios.tenant_id = Some("acme".into());
    ios.namespace_id = Some("ios".into());
    ios.headers
        .insert("authorization".into(), "Bearer opaque-token".into());

    let mut android = ios.clone();
    android.namespace_id = Some("android".into());

    let mut ios_write = ios.clone();
    ios_write.method = "PUT".into();
    ios_write.operation = "artifact.write".into();

    assert!(matches!(
        engine.evaluate_access(&ios).await,
        AccessDecision::Allow
    ));
    assert_eq!(*calls.lock().unwrap(), 1);

    // The write rides the read's answer.
    assert!(matches!(
        engine.evaluate_access(&ios_write).await,
        AccessDecision::Allow
    ));
    assert_eq!(*calls.lock().unwrap(), 1);

    // The second project is asked about once, and then it too is settled.
    for _ in 0..2 {
        assert!(matches!(
            engine.evaluate_access(&android).await,
            AccessDecision::Allow
        ));
    }
    assert_eq!(*calls.lock().unwrap(), 2);
}

// A project the grants do not cover is a different question, and the level
// held for another target settles nothing about it: the legacy route may still
// allow it. So it costs a call, and its refusal is held against that project
// alone.
#[tokio::test]
async fn a_project_the_grants_do_not_cover_is_asked_about_on_its_own() {
    let calls = Arc::new(Mutex::new(0usize));
    let calls_for_handler = calls.clone();
    let base = spawn_tuist_auth_mock(
        move |_headers, _payload| {
            *calls_for_handler.lock().unwrap() += 1;
            (
                StatusCode::OK,
                introspection_payload(cache_grants_payload(&[], &[], &["acme/ios"], &["acme/ios"])),
            )
        },
        |_| (StatusCode::OK, cache_access_payload(&[], &[])),
    )
    .await;
    let engine = engine_pointing_at(&base, true);

    let mut ios = ctx();
    ios.tenant_id = Some("acme".into());
    ios.namespace_id = Some("ios".into());
    ios.headers
        .insert("authorization".into(), "Bearer opaque-token".into());

    let mut android = ios.clone();
    android.namespace_id = Some("android".into());

    assert!(matches!(
        engine.evaluate_access(&ios).await,
        AccessDecision::Allow
    ));
    assert_eq!(*calls.lock().unwrap(), 1);

    let deny = expect_deny(engine.evaluate_access(&android).await);
    assert_eq!(deny.status, 403);
    assert_eq!(*calls.lock().unwrap(), 2);

    // And the refusal did not cost the project that was allowed.
    assert!(matches!(
        engine.evaluate_access(&ios).await,
        AccessDecision::Allow
    ));
    assert_eq!(*calls.lock().unwrap(), 2);
}

// Nothing to fall back to means the node still fails closed.
#[tokio::test]
async fn counts_and_denies_when_the_backend_is_unavailable_and_nothing_is_known_yet() {
    let base = spawn_tuist_auth_mock(
        |_headers, _payload| (StatusCode::INTERNAL_SERVER_ERROR, json!({})),
        |_| (StatusCode::OK, cache_access_payload(&[], &[])),
    )
    .await;
    let metrics = Metrics::new("test".into(), "tenant".into());
    let engine = engine_with_metrics(
        AuthConfig {
            base_url: base.clone(),
            connect_timeout: Duration::from_millis(500),
            request_timeout: Duration::from_millis(4000),
            verifier: Some(JwtVerifier {
                algorithm: Algorithm::HS512,
                keys: JwtVerifier::secret_keys(GUARDIAN_SECRET).expect("a usable secret"),
                issuer: Some("tuist".into()),
                audiences: Vec::new(),
            }),
            introspection: Some(introspection_credentials()),
            cache_max_entries: 1000,
        },
        metrics.clone(),
    );

    let mut context = ctx();
    context.tenant_id = Some("acme".into());
    context.namespace_id = Some("ios".into());
    context
        .headers
        .insert("authorization".into(), "Bearer opaque-token".into());

    let deny = expect_deny(engine.evaluate_access(&context).await);
    assert_eq!(deny.status, 503);

    let rendered = metrics.render();
    assert!(
        rendered
            .lines()
            .any(|line| line.starts_with("kura_auth_decisions_total")
                && line.contains("stage=\"authenticate\"")
                && line.contains("result=\"unavailable\"")),
        "expected an unavailable authenticate decision, got:\n{rendered}"
    );
}

/// A node given the public half of the cache-token keypair: it reads the tokens
/// the server signs and cannot mint one.
fn engine_verifying_cache_tokens(base_url: &str) -> SharedAuth {
    engine(AuthConfig {
        base_url: base_url.to_owned(),
        connect_timeout: Duration::from_millis(500),
        request_timeout: Duration::from_millis(4000),
        verifier: Some(JwtVerifier {
            algorithm: Algorithm::ES256,
            keys: JwtVerifier::public_keys(CACHE_TOKEN_PUBLIC_KEY)
                .expect("a readable cache-token public key"),
            issuer: Some("tuist".into()),
            audiences: Vec::new(),
        }),
        introspection: Some(introspection_credentials()),
        cache_max_entries: 1000,
    })
}

fn cache_token(signing_key: &str) -> String {
    jsonwebtoken::encode(
        &jsonwebtoken::Header::new(Algorithm::ES256),
        &json!({
            "sub": "1",
            "iss": "tuist",
            "typ": "cache",
            "exp": 4_000_000_000u64,
            "scopes": ["account_cache_read"],
            "cache_grants": { "project": { "write": ["acme/ios"] } },
        }),
        &jsonwebtoken::EncodingKey::from_ec_pem(signing_key.as_bytes())
            .expect("a readable cache-token signing key"),
    )
    .expect("a signed cache token")
}

fn cache_token_issued_in(signing_key: &str, origin: &str) -> String {
    jsonwebtoken::encode(
        &jsonwebtoken::Header::new(Algorithm::ES256),
        &json!({
            "sub": "1",
            "iss": "tuist",
            "typ": "cache",
            "exp": 4_000_000_000u64,
            "scopes": ["account_cache_read"],
            "cache_grants": { "project": { "write": ["acme/ios"] } },
            "cache_origin": origin,
        }),
        &jsonwebtoken::EncodingKey::from_ec_pem(signing_key.as_bytes())
            .expect("a readable cache-token signing key"),
    )
    .expect("a signed cache token")
}

// Usage attribution reads the origin back for a credential the engine allowed,
// and never for one it refused: a request that reaches usage was authorized by
// the credential its origin came from.
#[tokio::test]
async fn keeps_the_origin_of_a_confirmed_credential_only() {
    let base = spawn_tuist_auth_mock(
        |_headers, _payload| {
            (
                StatusCode::OK,
                introspection_payload(cache_grants_payload(&[], &[], &[], &[])),
            )
        },
        |_| (StatusCode::OK, cache_access_payload(&[], &[])),
    )
    .await;
    let engine = engine_verifying_cache_tokens(&base);
    let allowed = format!("Bearer {}", cache_token_issued_in(SIGNING_KEY, "US-IL"));

    assert_eq!(engine.origin(&allowed), None);
    let decision = engine.evaluate_access(&project_request(&allowed)).await;
    assert!(matches!(decision, AccessDecision::Allow));
    assert_eq!(engine.origin(&allowed).as_deref(), Some("US-IL"));

    let refused = format!("Bearer {}", cache_token_issued_in(SIGNING_KEY, "NL"));
    let mut other_project = project_request(&refused);
    other_project.namespace_id = Some("android".into());
    let decision = engine.evaluate_access(&other_project).await;
    assert!(matches!(decision, AccessDecision::Deny(_)));
    assert_eq!(engine.origin(&refused), None);
}

fn project_request(authorization: &str) -> RequestContext {
    let mut context = ctx();
    context.tenant_id = Some("acme".into());
    context.namespace_id = Some("ios".into());
    context.authorization = Some(authorization.to_owned());
    context
}

// The whole point of handing a node a key: a token it can read is answered
// where it lands, and the control plane never enters the serving path.
#[tokio::test]
async fn a_cache_token_the_node_can_read_never_reaches_the_server() {
    let asked = Arc::new(AtomicBool::new(false));
    let asked_by_handler = asked.clone();
    let base = spawn_tuist_auth_mock(
        move |_headers, _payload| {
            asked_by_handler.store(true, Ordering::SeqCst);
            (
                StatusCode::OK,
                introspection_payload(cache_grants_payload(&[], &[], &[], &[])),
            )
        },
        |_| (StatusCode::OK, cache_access_payload(&[], &[])),
    )
    .await;
    let engine = engine_verifying_cache_tokens(&base);

    let decision = engine
        .evaluate_access(&project_request(&format!(
            "Bearer {}",
            cache_token(SIGNING_KEY)
        )))
        .await;

    assert!(matches!(decision, AccessDecision::Allow));
    assert!(
        !asked.load(Ordering::SeqCst),
        "the server was asked about a token the node could read for itself"
    );
}

// The rollout hazard this shape exists to avoid. A key that cannot read a token
// is not a verdict on it: the node asks the server exactly as it did before it
// held any key. A node handed the wrong material therefore loses the saving and
// keeps the answers, rather than refusing every tenant on it at once — which
// would then replay under the engine's refusal window.
#[tokio::test]
async fn a_token_the_configured_key_cannot_read_falls_back_to_the_server() {
    let base = spawn_tuist_auth_mock(
        |_headers, _payload| {
            (
                StatusCode::OK,
                introspection_payload(cache_grants_payload(&[], &[], &["acme/ios"], &["acme/ios"])),
            )
        },
        |_| (StatusCode::OK, cache_access_payload(&[], &[])),
    )
    .await;
    let engine = engine_verifying_cache_tokens(&base);

    // Signed with another algorithm entirely, and signed with the right
    // algorithm under a key this node was not given: a stale rotation.
    for token in [guardian_jwt(json!({})), cache_token(ROTATED_SIGNING_KEY)] {
        let decision = engine
            .evaluate_access(&project_request(&format!("Bearer {token}")))
            .await;

        assert!(matches!(decision, AccessDecision::Allow));
    }
}

fn expect_deny(decision: AccessDecision) -> DenyDecision {
    match decision {
        AccessDecision::Deny(deny) => deny,
        AccessDecision::Allow => panic!("expected deny, got allow"),
    }
}

// The headline of the outage story. A build reads a project for its whole
// serving window, then issues its first upload while the control plane is
// down. The level confirmed for the read answers the write, so the upload is
// served from it instead of being refused for being shaped differently from
// the traffic that came before it.
#[tokio::test]
async fn an_outage_serves_a_write_from_the_level_confirmed_for_a_read() {
    let reachable = Arc::new(AtomicBool::new(true));
    let reachable_for_handler = reachable.clone();
    let base = spawn_tuist_auth_mock(
        move |_headers, _payload| {
            if reachable_for_handler.load(Ordering::SeqCst) {
                (
                    StatusCode::OK,
                    introspection_payload(cache_grants_payload(
                        &[],
                        &[],
                        &["acme/ios"],
                        &["acme/ios"],
                    )),
                )
            } else {
                (StatusCode::INTERNAL_SERVER_ERROR, json!({}))
            }
        },
        |_| (StatusCode::OK, cache_access_payload(&[], &[])),
    )
    .await;
    let engine = engine_pointing_at(&base, true);

    let mut read = ctx();
    read.tenant_id = Some("acme".into());
    read.namespace_id = Some("ios".into());
    read.headers
        .insert("authorization".into(), "Bearer opaque-token".into());

    let mut write = read.clone();
    write.method = "PUT".into();
    write.operation = "artifact.write".into();

    assert!(matches!(
        engine.evaluate_access(&read).await,
        AccessDecision::Allow
    ));

    engine.expire_serving_deadline(&read).await;
    reachable.store(false, Ordering::SeqCst);

    assert!(matches!(
        engine.evaluate_access(&write).await,
        AccessDecision::Allow
    ));
}

// A request that cannot take the consultation lock must not queue behind the
// probe that holds it. Against a control plane that black holes rather than
// refuses, that probe runs for as long as the timeouts allow, and parking every
// request for it to learn something the node is already holding helps nobody.
// It is served from what the node holds, and it asks nothing of the backend.
#[tokio::test]
async fn a_request_is_served_from_what_the_node_holds_rather_than_queueing_behind_a_probe() {
    let calls = Arc::new(Mutex::new(0usize));
    let calls_for_handler = calls.clone();
    let base = spawn_tuist_auth_mock(
        move |_headers, _payload| {
            *calls_for_handler.lock().unwrap() += 1;
            (
                StatusCode::OK,
                introspection_payload(cache_grants_payload(&["acme"], &["acme"], &[], &[])),
            )
        },
        |_| (StatusCode::OK, cache_access_payload(&[], &[])),
    )
    .await;
    let engine = engine_pointing_at(&base, true);

    let mut context = ctx();
    context.tenant_id = Some("acme".into());
    context
        .headers
        .insert("authorization".into(), "Bearer opaque-token".into());

    assert!(matches!(
        engine.evaluate_access(&context).await,
        AccessDecision::Allow
    ));
    assert_eq!(*calls.lock().unwrap(), 1);

    engine.expire_serving_deadline(&context).await;
    let probing = engine.hold_consultation(&context).await;

    assert!(matches!(
        engine.evaluate_access(&context).await,
        AccessDecision::Allow
    ));
    assert_eq!(*calls.lock().unwrap(), 1);

    drop(probing);
}

// A credential past its own expiry has nothing to gain from the server: it
// validates `exp` too and would answer inactive. Refusing here keeps a client
// looping on a stale token off the control plane.
#[tokio::test]
async fn an_expired_credential_is_refused_without_asking_the_backend() {
    let calls = Arc::new(Mutex::new(0usize));
    let calls_for_handler = calls.clone();
    let base = spawn_tuist_auth_mock(
        move |_headers, _payload| {
            *calls_for_handler.lock().unwrap() += 1;
            (
                StatusCode::OK,
                introspection_payload(cache_grants_payload(&["acme"], &["acme"], &[], &[])),
            )
        },
        |_| (StatusCode::OK, cache_access_payload(&[], &[])),
    )
    .await;
    let engine = engine_pointing_at(&base, true);

    let expired = jsonwebtoken::encode(
        &jsonwebtoken::Header::new(Algorithm::HS512),
        &json!({
            "sub": "user-1",
            "iss": "tuist",
            "exp": seconds_since_epoch() - 3600,
        }),
        &jsonwebtoken::EncodingKey::from_secret(GUARDIAN_SECRET.as_bytes())
            .expect("a usable secret"),
    )
    .expect("sign an expired token");

    let mut context = ctx();
    context.tenant_id = Some("acme".into());
    context
        .headers
        .insert("authorization".into(), format!("Bearer {expired}"));

    let deny = expect_deny(engine.evaluate_access(&context).await);
    assert_eq!(deny.status, 401);
    assert_eq!(*calls.lock().unwrap(), 0);
}

fn seconds_since_epoch() -> u64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .expect("a clock after the epoch")
        .as_secs()
}

// A server that narrows a token reports it still active with the project gone
// from its grants. The fresh answer replaces the level the node held — nothing
// of the old one survives — so the refusal sticks for every request after the
// first rather than being re-granted from what was held before.
#[tokio::test]
async fn a_grant_the_server_has_withdrawn_stays_withdrawn() {
    let narrowed = Arc::new(AtomicBool::new(false));
    let narrowed_for_handler = narrowed.clone();
    let base = spawn_tuist_auth_mock(
        move |_headers, _payload| {
            let grants = if narrowed_for_handler.load(Ordering::SeqCst) {
                cache_grants_payload(&[], &[], &[], &[])
            } else {
                cache_grants_payload(&[], &[], &["acme/ios"], &["acme/ios"])
            };
            (StatusCode::OK, introspection_payload(grants))
        },
        |_| (StatusCode::OK, cache_access_payload(&[], &[])),
    )
    .await;
    let engine = engine_pointing_at(&base, true);

    let mut context = ctx();
    context.tenant_id = Some("acme".into());
    context.namespace_id = Some("ios".into());
    context
        .headers
        .insert("authorization".into(), "Bearer opaque-token".into());

    assert!(matches!(
        engine.evaluate_access(&context).await,
        AccessDecision::Allow
    ));
    engine.expire_serving_deadline(&context).await;
    narrowed.store(true, Ordering::SeqCst);

    // The first refusal is judged on the server's answer; the ones after it
    // replay the entry that answer replaced the old level with.
    for _ in 0..3 {
        let deny = expect_deny(engine.evaluate_access(&context).await);
        assert_eq!(deny.status, 403);
    }
}

// The sibling of the narrowing above: the server drops one project while the
// credential stays in daily use on another. The revalidation the surviving
// project triggers writes only its own entry, so the dropped project's answer
// ages out on its own schedule and is refused when it is next asked about —
// nothing carries it forward.
#[tokio::test]
async fn a_project_the_server_has_dropped_is_not_kept_alive_by_its_sibling() {
    let narrowed = Arc::new(AtomicBool::new(false));
    let narrowed_for_handler = narrowed.clone();
    let base = spawn_tuist_auth_mock(
        move |_headers, _payload| {
            let grants = if narrowed_for_handler.load(Ordering::SeqCst) {
                cache_grants_payload(&[], &[], &["acme/ios"], &["acme/ios"])
            } else {
                cache_grants_payload(
                    &[],
                    &[],
                    &["acme/ios", "acme/android"],
                    &["acme/ios", "acme/android"],
                )
            };
            (StatusCode::OK, introspection_payload(grants))
        },
        |_| (StatusCode::OK, cache_access_payload(&[], &[])),
    )
    .await;
    let engine = engine_pointing_at(&base, true);

    let project = |name: &str| {
        let mut context = ctx();
        context.tenant_id = Some("acme".into());
        context.namespace_id = Some(name.into());
        context
            .headers
            .insert("authorization".into(), "Bearer opaque-token".into());
        context
    };

    for name in ["android", "ios"] {
        assert!(matches!(
            engine.evaluate_access(&project(name)).await,
            AccessDecision::Allow
        ));
    }

    // The server drops android; ios keeps being used and revalidates.
    narrowed.store(true, Ordering::SeqCst);
    engine.expire_serving_deadline(&project("ios")).await;
    assert!(matches!(
        engine.evaluate_access(&project("ios")).await,
        AccessDecision::Allow
    ));

    // When android's own deadline passes, its next request is refused.
    engine.expire_serving_deadline(&project("android")).await;
    let deny = expect_deny(engine.evaluate_access(&project("android")).await);
    assert_eq!(deny.status, 403);
}

// A read-only credential attempting an upload must not hammer the backend: a
// fresh evaluation is authoritative for the refusal too, for the same short
// window a refused entry stands. And the refused write must not cost the read
// the level it legitimately holds.
#[tokio::test]
async fn a_refused_write_neither_hammers_the_backend_nor_costs_the_read() {
    let calls = Arc::new(Mutex::new(0usize));
    let calls_for_handler = calls.clone();
    let base = spawn_tuist_auth_mock(
        move |_headers, _payload| {
            *calls_for_handler.lock().unwrap() += 1;
            (
                StatusCode::OK,
                introspection_payload(cache_grants_payload(&[], &[], &["acme/ios"], &[])),
            )
        },
        |_| (StatusCode::OK, cache_access_payload(&[], &[])),
    )
    .await;
    let engine = engine_pointing_at(&base, true);

    let mut read = ctx();
    read.tenant_id = Some("acme".into());
    read.namespace_id = Some("ios".into());
    read.headers
        .insert("authorization".into(), "Bearer opaque-token".into());

    let mut write = read.clone();
    write.method = "PUT".into();
    write.operation = "artifact.write".into();

    assert!(matches!(
        engine.evaluate_access(&read).await,
        AccessDecision::Allow
    ));
    assert_eq!(*calls.lock().unwrap(), 1);

    // Inside the settled window the write is refused from the entry alone.
    let deny = expect_deny(engine.evaluate_access(&write).await);
    assert_eq!(deny.status, 403);
    assert_eq!(*calls.lock().unwrap(), 1);

    // Past it the server is asked — the legacy route might have allowed the
    // write — and its answer keeps the read grant it reports.
    engine.expire_serving_deadline(&write).await;
    let deny = expect_deny(engine.evaluate_access(&write).await);
    assert_eq!(deny.status, 403);
    assert_eq!(*calls.lock().unwrap(), 2);

    assert!(matches!(
        engine.evaluate_access(&read).await,
        AccessDecision::Allow
    ));
    assert_eq!(*calls.lock().unwrap(), 2);
}

// A token can be withdrawn entirely, and the server says so with a 401 rather
// than by narrowing. That is not about one project, so every entry the
// credential has goes with it — otherwise the other projects it covers keep
// being served.
#[tokio::test]
async fn a_revoked_credential_stops_serving_the_projects_it_still_covers() {
    let revoked = Arc::new(AtomicBool::new(false));
    let revoked_for_introspect = revoked.clone();
    let revoked_for_cache = revoked.clone();
    let base = spawn_tuist_auth_mock(
        move |_headers, _payload| {
            if revoked_for_introspect.load(Ordering::SeqCst) {
                (StatusCode::OK, json!({ "active": false }))
            } else {
                (
                    StatusCode::OK,
                    introspection_payload(cache_grants_payload(
                        &[],
                        &[],
                        &["acme/ios"],
                        &["acme/ios"],
                    )),
                )
            }
        },
        move |_| {
            if revoked_for_cache.load(Ordering::SeqCst) {
                (StatusCode::UNAUTHORIZED, json!({}))
            } else {
                (StatusCode::OK, cache_access_payload(&[], &[]))
            }
        },
    )
    .await;
    let engine = engine_pointing_at(&base, true);

    let project = |name: &str| {
        let mut context = ctx();
        context.tenant_id = Some("acme".into());
        context.namespace_id = Some(name.into());
        context
            .headers
            .insert("authorization".into(), "Bearer opaque-token".into());
        context
    };

    assert!(matches!(
        engine.evaluate_access(&project("ios")).await,
        AccessDecision::Allow
    ));
    revoked.store(true, Ordering::SeqCst);

    assert_eq!(
        expect_deny(engine.evaluate_access(&project("android")).await).status,
        401
    );

    // The 401 voids every entry the credential has, so the answer already
    // worked out for `ios` does not stand even for its few seconds.
    assert_eq!(
        expect_deny(engine.evaluate_access(&project("ios")).await).status,
        401
    );
}

// The verifier reads a credential for a minute past its own expiry, so the
// refusal in front of the backend has to hold off for exactly as long. Inside
// that window the two disagreeing meant a credential was read from its own
// grants and refused everything they did not cover, without the server ever
// being asked whether the legacy route would have allowed it.
#[tokio::test]
async fn a_credential_inside_the_verifier_leeway_still_reaches_the_backend() {
    let base = spawn_tuist_auth_mock(
        |_headers, _payload| {
            (
                StatusCode::OK,
                introspection_payload(cache_grants_payload(&[], &[], &["acme/ios"], &["acme/ios"])),
            )
        },
        |_| (StatusCode::OK, cache_access_payload(&[], &["acme/android"])),
    )
    .await;
    let engine = engine_pointing_at(&base, true);

    let token = jsonwebtoken::encode(
        &jsonwebtoken::Header::new(Algorithm::HS512),
        &json!({
            "sub": "user-1",
            "iss": "tuist",
            "exp": seconds_since_epoch() - 30,
            "cache_grants": cache_grants_payload(&[], &[], &["acme/ios"], &["acme/ios"]),
        }),
        &jsonwebtoken::EncodingKey::from_secret(GUARDIAN_SECRET.as_bytes())
            .expect("a usable secret"),
    )
    .expect("sign a just-expired token");

    let project = |name: &str| {
        let mut context = ctx();
        context.tenant_id = Some("acme".into());
        context.namespace_id = Some(name.into());
        context
            .headers
            .insert("authorization".into(), format!("Bearer {token}"));
        context
    };

    for name in ["ios", "android"] {
        assert!(
            matches!(
                engine.evaluate_access(&project(name)).await,
                AccessDecision::Allow
            ),
            "{name} should be allowed inside the verifier's leeway"
        );
    }
}

#[tokio::test]
async fn resolved_targets_are_authorized_independently() {
    let base = spawn_tuist_auth_mock(
        |_headers, _payload| {
            (
                StatusCode::OK,
                introspection_payload(cache_grants_payload(&[], &[], &[], &[])),
            )
        },
        |_| (StatusCode::OK, cache_access_payload(&[], &["acme/ios"])),
    )
    .await;

    let resolved_context = |project: &str| {
        let mut context = ctx();
        context
            .headers
            .insert("authorization".into(), "Bearer opaque-token".into());
        context.tenant_id = Some("acme".into());
        context.namespace_id = Some(project.into());
        context
    };

    let engine = engine_pointing_at(&base, false);

    assert!(matches!(
        engine.evaluate_access(&resolved_context("ios")).await,
        AccessDecision::Allow
    ));

    let deny = expect_deny(engine.evaluate_access(&resolved_context("android")).await);
    assert_eq!(deny.status, 403);
    assert!(deny.message.contains("acme/android"));
}

// The fast path is one lookup: the entry is the answer, and nothing behind it
// is read or worked out again.
#[tokio::test]
async fn a_repeat_of_a_request_already_answered_is_answered_from_that() {
    let calls = Arc::new(Mutex::new(0usize));
    let calls_for_handler = calls.clone();
    let base = spawn_tuist_auth_mock(
        move |_headers, _payload| {
            *calls_for_handler.lock().unwrap() += 1;
            (
                StatusCode::OK,
                introspection_payload(cache_grants_payload(&["acme"], &["acme"], &[], &[])),
            )
        },
        |_| (StatusCode::OK, cache_access_payload(&[], &[])),
    )
    .await;
    let metrics = Metrics::new("test".into(), "tenant".into());
    let engine = engine_with_metrics(
        AuthConfig {
            base_url: base.clone(),
            connect_timeout: Duration::from_millis(500),
            request_timeout: Duration::from_millis(4000),
            verifier: None,
            introspection: Some(introspection_credentials()),
            cache_max_entries: 1000,
        },
        metrics.clone(),
    );

    let mut context = ctx();
    context.tenant_id = Some("acme".into());
    context
        .headers
        .insert("authorization".into(), "Bearer opaque-token".into());

    for _ in 0..3 {
        assert!(matches!(
            engine.evaluate_access(&context).await,
            AccessDecision::Allow
        ));
    }
    assert_eq!(*calls.lock().unwrap(), 1);

    let rendered = metrics.render();
    assert!(
        rendered
            .lines()
            .any(|line| line.starts_with("kura_auth_cache_total")
                && line.contains("cache=\"access\"")
                && line.contains("result=\"hit\"")),
        "expected the repeats to be answered from the access cache, got:\n{rendered}"
    );
}

// A burst that spreads over several targets and actions is one question per
// target: the level answers both actions, and concurrent requests for the same
// target coalesce behind one consultation. Two targets, two calls — however
// many requests carry them.
#[tokio::test]
async fn a_burst_spread_over_targets_and_actions_costs_one_call_per_target() {
    let calls = Arc::new(Mutex::new(0usize));
    let calls_for_handler = calls.clone();
    let base = spawn_tuist_auth_mock(
        move |_headers, _payload| {
            *calls_for_handler.lock().unwrap() += 1;
            (
                StatusCode::OK,
                introspection_payload(cache_grants_payload(
                    &[],
                    &[],
                    &["acme/ios", "acme/android"],
                    &["acme/ios", "acme/android"],
                )),
            )
        },
        |_| (StatusCode::OK, cache_access_payload(&[], &[])),
    )
    .await;
    let engine = engine_pointing_at(&base, true);

    let request = |project: &str, write: bool| {
        let mut context = ctx();
        context.tenant_id = Some("acme".into());
        context.namespace_id = Some(project.into());
        context
            .headers
            .insert("authorization".into(), "Bearer opaque-token".into());
        if write {
            context.method = "PUT".into();
            context.operation = "artifact.write".into();
        }
        context
    };

    let contexts = [
        request("ios", false),
        request("ios", true),
        request("android", false),
        request("android", true),
    ];
    let requests = (0..40).map(|index| {
        let engine = engine.clone();
        let context = contexts[index % contexts.len()].clone();
        async move { engine.evaluate_access(&context).await }
    });

    let decisions = futures_util::future::join_all(requests).await;
    assert_eq!(decisions.len(), 40);
    for decision in decisions {
        assert!(matches!(decision, AccessDecision::Allow));
    }
    assert_eq!(*calls.lock().unwrap(), 2);
}

// A consultation holds up only the requests asking its own question. A target
// already settled is answered from its entry without any lock being touched,
// so a build reading a project it is granted is not held up by a sibling
// request asking about one it is not.
#[tokio::test]
async fn a_settled_target_is_answered_while_another_is_being_consulted() {
    let calls = Arc::new(Mutex::new(0usize));
    let calls_for_handler = calls.clone();
    let base = spawn_tuist_auth_mock(
        move |_headers, _payload| {
            *calls_for_handler.lock().unwrap() += 1;
            (
                StatusCode::OK,
                introspection_payload(cache_grants_payload(&[], &[], &["acme/ios"], &["acme/ios"])),
            )
        },
        |_| (StatusCode::OK, cache_access_payload(&[], &[])),
    )
    .await;
    let engine = engine_pointing_at(&base, true);

    let project = |name: &str| {
        let mut context = ctx();
        context.tenant_id = Some("acme".into());
        context.namespace_id = Some(name.into());
        context
            .headers
            .insert("authorization".into(), "Bearer opaque-token".into());
        context
    };

    assert!(matches!(
        engine.evaluate_access(&project("ios")).await,
        AccessDecision::Allow
    ));
    assert_eq!(*calls.lock().unwrap(), 1);

    // A consultation for some other target is under way; the lock is per
    // question, so a target already settled never so much as touches it.
    let consulting = engine.hold_consultation(&project("android")).await;

    let served = tokio::time::timeout(
        Duration::from_secs(5),
        engine.evaluate_access(&project("ios")),
    )
    .await
    .expect("a covered target must not wait on a consultation about another");

    assert!(matches!(served, AccessDecision::Allow));
    assert_eq!(*calls.lock().unwrap(), 1);

    drop(consulting);
}

// The legacy route's `projects` names what a credential reaches, not what it
// may do there: a read-only token, a viewer, or a member of an account that
// keeps writes to tokens is listed too. A server that sends `cache_grants`
// beside it is saying which action each project allows, and they decide. A
// server older than the grants sends `projects` alone, which keeps answering
// as before so opaque credentials can still write while the server catches up.
#[tokio::test]
async fn the_legacy_route_grants_only_the_actions_its_cache_grants_allow() {
    for introspection_client in [true, false] {
        let base = spawn_tuist_auth_mock(
            |_headers, _payload| {
                (
                    StatusCode::OK,
                    introspection_payload(cache_grants_payload(&[], &[], &["acme/ios"], &[])),
                )
            },
            |headers| {
                let mut body = cache_access_payload(&["acme"], &["acme/ios"]);
                if headers["authorization"] != "Bearer opaque-token-from-older-server" {
                    body["cache_grants"] = cache_grants_payload(&["acme"], &[], &["acme/ios"], &[]);
                }
                (StatusCode::OK, body)
            },
        )
        .await;
        let engine = engine_pointing_at(&base, introspection_client);

        let mut read = ctx();
        read.tenant_id = Some("acme".into());
        read.namespace_id = Some("ios".into());
        read.headers
            .insert("authorization".into(), "Bearer opaque-token".into());

        let mut write = read.clone();
        write.method = "PUT".into();
        write.operation = "artifact.write".into();

        assert!(matches!(
            engine.evaluate_access(&read).await,
            AccessDecision::Allow
        ));
        let deny = expect_deny(engine.evaluate_access(&write).await);
        assert_eq!(deny.status, 403, "introspection: {introspection_client}");

        let mut older_server_write = write.clone();
        older_server_write.headers.insert(
            "authorization".into(),
            "Bearer opaque-token-from-older-server".into(),
        );
        assert!(matches!(
            engine.evaluate_access(&older_server_write).await,
            AccessDecision::Allow
        ));
    }
}

// A read-only credential keeps uploading for its whole build. Once the
// server's grants have said read-only, its writes are refused from what the
// node holds until the level is revalidated, rather than every few seconds
// costing another round trip to hear the same answer.
#[tokio::test]
async fn a_write_the_server_grants_refuse_is_held_past_the_short_refusal_window() {
    let cache_access_calls = Arc::new(Mutex::new(0usize));
    let calls_for_handler = cache_access_calls.clone();
    let base = spawn_tuist_auth_mock(
        |_headers, _payload| {
            (
                StatusCode::OK,
                introspection_payload(cache_grants_payload(&[], &[], &["acme/ios"], &[])),
            )
        },
        move |_| {
            *calls_for_handler.lock().unwrap() += 1;
            let mut body = cache_access_payload(&[], &["acme/ios"]);
            body["cache_grants"] = cache_grants_payload(&[], &[], &["acme/ios"], &[]);
            (StatusCode::OK, body)
        },
    )
    .await;
    let engine = engine_pointing_at(&base, true);

    let mut write = ctx();
    write.tenant_id = Some("acme".into());
    write.namespace_id = Some("ios".into());
    write.method = "PUT".into();
    write.operation = "artifact.write".into();
    write
        .headers
        .insert("authorization".into(), "Bearer opaque-token".into());

    assert_eq!(
        expect_deny(engine.evaluate_access(&write).await).status,
        403
    );
    assert_eq!(*cache_access_calls.lock().unwrap(), 1);

    engine.age_entry(&write, Duration::from_secs(5)).await;

    assert_eq!(
        expect_deny(engine.evaluate_access(&write).await).status,
        403
    );
    assert_eq!(*cache_access_calls.lock().unwrap(), 1);
}

// The control: a refusal no route has settled, here an account-scoped write a
// read-only introspection answer leaves inconclusive, is asked about again once
// the short window passes, so a permission just granted is picked up.
#[tokio::test]
async fn a_refusal_no_route_settled_is_asked_about_again_after_the_short_window() {
    let introspections = Arc::new(Mutex::new(0usize));
    let calls_for_handler = introspections.clone();
    let base = spawn_tuist_auth_mock(
        move |_headers, _payload| {
            *calls_for_handler.lock().unwrap() += 1;
            (
                StatusCode::OK,
                introspection_payload(cache_grants_payload(&["acme"], &[], &[], &[])),
            )
        },
        |_| (StatusCode::OK, cache_access_payload(&[], &[])),
    )
    .await;
    let engine = engine_pointing_at(&base, true);

    let mut write = ctx();
    write.tenant_id = Some("acme".into());
    write.method = "PUT".into();
    write.operation = "artifact.write".into();
    write
        .headers
        .insert("authorization".into(), "Bearer opaque-token".into());

    assert_eq!(
        expect_deny(engine.evaluate_access(&write).await).status,
        403
    );
    engine.age_entry(&write, Duration::from_secs(5)).await;
    assert_eq!(
        expect_deny(engine.evaluate_access(&write).await).status,
        403
    );

    assert_eq!(*introspections.lock().unwrap(), 2);
}

// What introspection already established survives a grants answer that does
// not name the project: the write is refused, and the read it allowed is still
// answered from what the node holds.
#[tokio::test]
async fn the_legacy_route_keeps_the_level_introspection_established() {
    let base = spawn_tuist_auth_mock(
        |_headers, _payload| {
            (
                StatusCode::OK,
                introspection_payload(cache_grants_payload(&[], &[], &["acme/ios"], &[])),
            )
        },
        |_| {
            let mut body = cache_access_payload(&[], &[]);
            body["cache_grants"] = cache_grants_payload(&[], &[], &[], &[]);
            (StatusCode::OK, body)
        },
    )
    .await;
    let engine = engine_pointing_at(&base, true);

    let mut read = ctx();
    read.tenant_id = Some("acme".into());
    read.namespace_id = Some("ios".into());
    read.headers
        .insert("authorization".into(), "Bearer opaque-token".into());

    let mut write = read.clone();
    write.method = "PUT".into();
    write.operation = "artifact.write".into();

    assert_eq!(
        expect_deny(engine.evaluate_access(&write).await).status,
        403
    );
    assert!(matches!(
        engine.evaluate_access(&read).await,
        AccessDecision::Allow
    ));
}

// An account withheld for payment is absent from the grants, which alone reads
// as never having had access. The refusal names the plan instead.
#[tokio::test]
async fn the_legacy_route_answers_payment_required_beside_its_grants() {
    let base = spawn_tuist_auth_mock(
        |_headers, _payload| (StatusCode::OK, json!({ "active": false })),
        |_| {
            let mut body = cache_access_payload(&[], &[]);
            body["cache_grants"] = cache_grants_payload(&[], &[], &[], &[]);
            body["payment_required"] = json!(["acme"]);
            (StatusCode::OK, body)
        },
    )
    .await;
    let engine = engine_pointing_at(&base, true);

    let mut read = ctx();
    read.tenant_id = Some("acme".into());
    read.namespace_id = Some("ios".into());
    read.headers
        .insert("authorization".into(), "Bearer opaque-token".into());

    assert_eq!(expect_deny(engine.evaluate_access(&read).await).status, 402);
}

// A read-only credential's writes stay refused while the server is down, past
// the point where its level is revalidated. Answered unavailable instead, a
// Gradle build retries the store, gives up, and stops reading the cache too.
#[tokio::test]
async fn a_settled_refusal_holds_while_the_backend_is_down() {
    let down = Arc::new(AtomicBool::new(false));
    let down_for_introspection = down.clone();
    let down_for_access = down.clone();
    let base = spawn_tuist_auth_mock(
        move |_headers, _payload| {
            if down_for_introspection.load(Ordering::SeqCst) {
                return (StatusCode::SERVICE_UNAVAILABLE, json!({}));
            }
            (
                StatusCode::OK,
                introspection_payload(cache_grants_payload(&[], &[], &["acme/ios"], &[])),
            )
        },
        move |_| {
            if down_for_access.load(Ordering::SeqCst) {
                return (StatusCode::SERVICE_UNAVAILABLE, json!({}));
            }
            let mut body = cache_access_payload(&[], &["acme/ios"]);
            body["cache_grants"] = cache_grants_payload(&[], &[], &["acme/ios"], &[]);
            (StatusCode::OK, body)
        },
    )
    .await;
    let engine = engine_pointing_at(&base, true);

    let mut read = ctx();
    read.tenant_id = Some("acme".into());
    read.namespace_id = Some("ios".into());
    read.headers
        .insert("authorization".into(), "Bearer opaque-token".into());
    let mut write = read.clone();
    write.method = "PUT".into();
    write.operation = "artifact.write".into();

    assert_eq!(
        expect_deny(engine.evaluate_access(&write).await).status,
        403
    );

    down.store(true, Ordering::SeqCst);
    engine.age_entry(&write, Duration::from_secs(11 * 60)).await;

    assert_eq!(
        expect_deny(engine.evaluate_access(&write).await).status,
        403
    );
    assert!(matches!(
        engine.evaluate_access(&read).await,
        AccessDecision::Allow
    ));
}

#[tokio::test]
async fn grpc_fast_allow_matches_policy_boundaries_and_falls_back_when_refresh_or_revoked() {
    let revoked = Arc::new(AtomicBool::new(false));
    let revoked_for_introspection = revoked.clone();
    let revoked_for_access = revoked.clone();
    let base = spawn_tuist_auth_mock(
        move |_headers, _payload| {
            if revoked_for_introspection.load(Ordering::SeqCst) {
                return (StatusCode::OK, json!({ "active": false }));
            }
            (
                StatusCode::OK,
                introspection_payload(cache_grants_payload(&[], &[], &["acme/ios"], &[])),
            )
        },
        move |_| {
            if revoked_for_access.load(Ordering::SeqCst) {
                return (StatusCode::UNAUTHORIZED, json!({}));
            }
            let mut body = cache_access_payload(&[], &["acme/ios"]);
            body["cache_grants"] = cache_grants_payload(&[], &[], &["acme/ios"], &[]);
            (StatusCode::OK, body)
        },
    )
    .await;
    let engine = engine_pointing_at(&base, true);

    let mut read = ctx();
    read.transport = "grpc".into();
    read.method = "RPC".into();
    read.tenant_id = Some("acme".into());
    read.namespace_id = Some("ios".into());
    read.headers
        .insert("authorization".into(), "Bearer opaque-token".into());

    // Cold cache must miss the fast path.
    assert!(!engine.try_fast_allow_grpc(
        "Bearer opaque-token",
        "acme",
        Some("ios"),
        "artifact.read"
    ));

    // Warm the cache via the normal evaluation path.
    assert!(matches!(
        engine.evaluate_access(&read).await,
        AccessDecision::Allow
    ));

    // Steady-state allowed read hits the fast path; write exceeds the Read grant.
    assert!(engine.try_fast_allow_grpc(
        "Bearer opaque-token",
        "acme",
        Some("ios"),
        "artifact.read"
    ));
    assert!(!engine.try_fast_allow_grpc(
        "Bearer opaque-token",
        "acme",
        Some("ios"),
        "artifact.write"
    ));
    // Non-normalized or empty inputs fall back to the full path.
    assert!(!engine.try_fast_allow_grpc(
        "Bearer opaque-token",
        "ACME",
        Some("ios"),
        "artifact.read"
    ));
    assert!(!engine.try_fast_allow_grpc("   ", "acme", Some("ios"), "artifact.read"));
    // Account scope does not alias a project grant.
    assert!(!engine.try_fast_allow_grpc("Bearer opaque-token", "acme", None, "capabilities.read"));

    // Entering the refresh-ahead window falls back so background refresh fires.
    engine.age_entry(&read, Duration::from_secs(9 * 60)).await;
    assert!(!engine.try_fast_allow_grpc(
        "Bearer opaque-token",
        "acme",
        Some("ios"),
        "artifact.read"
    ));

    // Re-warm, then revoke via a cold sibling target: revocation must block
    // the fast path on `acme/ios` immediately.
    engine.age_entry(&read, Duration::from_secs(11 * 60)).await;
    assert!(matches!(
        engine.evaluate_access(&read).await,
        AccessDecision::Allow
    ));
    assert!(engine.try_fast_allow_grpc(
        "Bearer opaque-token",
        "acme",
        Some("ios"),
        "artifact.read"
    ));
    revoked.store(true, Ordering::SeqCst);
    let mut sibling = read.clone();
    sibling.namespace_id = Some("android".into());
    assert_eq!(
        expect_deny(engine.evaluate_access(&sibling).await).status,
        401
    );
    assert!(!engine.try_fast_allow_grpc(
        "Bearer opaque-token",
        "acme",
        Some("ios"),
        "artifact.read"
    ));
}

/// Sends a clean or an upload for `acme/ios` through the public routes.
async fn send_to_ios(
    context: &crate::test_support::TestContext,
    method: &str,
    path: &str,
    token: &str,
) -> (StatusCode, String) {
    use axum::{body::Body, http::Request};
    use tower::ServiceExt;
    let response = crate::http::router(context.state.clone())
        .oneshot(
            Request::builder()
                .method(method)
                .uri(format!("{path}?tenant_id=acme&namespace_id=ios"))
                .header("authorization", format!("Bearer {token}"))
                .body(Body::from("bytes"))
                .unwrap(),
        )
        .await
        .unwrap();
    let status = response.status();
    let body = axum::body::to_bytes(response.into_body(), usize::MAX)
        .await
        .unwrap();
    (status, String::from_utf8_lossy(&body).into_owned())
}

fn grants_with_clean(clean: Option<bool>) -> Value {
    let mut grants = cache_grants_payload(&[], &[], &["acme/ios"], &["acme/ios"]);
    if let Some(clean) = clean {
        grants["project"]["clean"] = json!(clean);
    }
    grants
}

// Any CI run holds a credential that writes, so writing must not be enough to
// empty the cache. The legacy route answers a cache token 401 here, as the
// server does: reaching it would lose the reason and void the credential.
#[tokio::test]
async fn cleaning_takes_more_than_write_access() {
    for (clean, expected) in [
        (Some(false), StatusCode::FORBIDDEN),
        (Some(true), StatusCode::NO_CONTENT),
        // A server older than the flag let every writer clean.
        (None, StatusCode::NO_CONTENT),
    ] {
        let base = spawn_tuist_auth_mock(
            move |_headers, _payload| {
                (
                    StatusCode::OK,
                    introspection_payload(grants_with_clean(clean)),
                )
            },
            |_| (StatusCode::UNAUTHORIZED, json!({})),
        )
        .await;
        let read_by_the_node = guardian_jwt(json!({ "cache_grants": grants_with_clean(clean) }));

        for token in [read_by_the_node.as_str(), "opaque-token"] {
            let context = crate::test_support::test_context_with_auth(
                |config| config.tenant_id = "acme".into(),
                Some(engine_pointing_at(&base, true)),
            )
            .await;

            let (status, body) = send_to_ios(&context, "DELETE", "/api/cache/clean", token).await;
            assert_eq!(
                status, expected,
                "clean={clean:?} token={token} body={body}"
            );
            if expected == StatusCode::FORBIDDEN {
                assert!(body.contains("this credential cannot clean 'acme/ios'"));

                // The refusal does not cost the credential its writes. Not
                // checked after an allowed clean, whose tombstone rejects an
                // upload made in the same millisecond.
                let (status, body) =
                    send_to_ios(&context, "PUT", "/api/cache/gradle/key", token).await;
                assert!(status.is_success(), "token={token} PUT={status} {body}");
            }
        }
    }
}

// A login token names only a few recent projects. The flag speaks for the
// caches it names, so any other project is still asked about.
#[tokio::test]
async fn cleaning_a_project_the_token_does_not_name_is_asked_of_the_server() {
    use std::sync::atomic::{AtomicUsize, Ordering};

    let calls = Arc::new(AtomicUsize::new(0));
    let seen = calls.clone();
    let base = spawn_tuist_auth_mock(
        move |_headers, _payload| {
            seen.fetch_add(1, Ordering::SeqCst);
            (
                StatusCode::OK,
                introspection_payload(grants_with_clean(Some(true))),
            )
        },
        |_| (StatusCode::UNAUTHORIZED, json!({})),
    )
    .await;
    let context = crate::test_support::test_context_with_auth(
        |config| config.tenant_id = "acme".into(),
        Some(engine_pointing_at(&base, true)),
    )
    .await;
    let token = guardian_jwt(json!({
        "projects": ["acme/ios"],
        "cache_grants": {
            "account": { "read": [], "write": [], "clean": false },
            "project": { "read": [], "write": [], "clean": false },
        },
    }));

    let (status, body) = send_to_ios(&context, "DELETE", "/api/cache/clean", &token).await;
    assert_eq!(status, StatusCode::NO_CONTENT, "{body}");
    assert_eq!(calls.load(Ordering::SeqCst), 1);
}

// Nodes without introspection credentials authorize through the legacy route.
#[tokio::test]
async fn the_legacy_route_refuses_a_clean_its_grants_do_not_allow() {
    for (body, expected) in [
        (
            json!({ "projects": ["acme/ios"], "cache_grants": grants_with_clean(Some(false)) }),
            StatusCode::FORBIDDEN,
        ),
        (
            json!({ "projects": ["acme/ios"], "cache_grants": grants_with_clean(Some(true)) }),
            StatusCode::NO_CONTENT,
        ),
        (json!({ "projects": ["acme/ios"] }), StatusCode::NO_CONTENT),
    ] {
        let base = spawn_tuist_auth_mock(
            |_headers, _payload| (StatusCode::OK, json!({ "active": false })),
            move |_| (StatusCode::OK, body.clone()),
        )
        .await;
        let context = crate::test_support::test_context_with_auth(
            |config| config.tenant_id = "acme".into(),
            Some(engine_pointing_at(&base, false)),
        )
        .await;

        let (status, body) =
            send_to_ios(&context, "DELETE", "/api/cache/clean", "opaque-token").await;
        assert_eq!(status, expected, "{body}");
    }
}

// A level learned for one action answers the others, so a clean that follows a
// read or a write is decided by what the node already holds.
#[tokio::test]
async fn a_level_confirmed_for_a_read_or_a_write_decides_a_later_clean() {
    use std::sync::atomic::{AtomicUsize, Ordering};

    // Account and project flags are opposite, so reading the wrong one shows.
    for project_clean in [true, false] {
        for namespace in [Some("ios"), None] {
            for first in ["artifact.read", "artifact.write"] {
                let calls = Arc::new(AtomicUsize::new(0));
                let seen = calls.clone();
                let base = spawn_tuist_auth_mock(
                    move |_headers, _payload| {
                        seen.fetch_add(1, Ordering::SeqCst);
                        let mut grants = cache_grants_payload(
                            &["acme"],
                            &["acme"],
                            &["acme/ios"],
                            &["acme/ios"],
                        );
                        grants["project"]["clean"] = json!(project_clean);
                        grants["account"]["clean"] = json!(!project_clean);
                        (StatusCode::OK, introspection_payload(grants))
                    },
                    |_| (StatusCode::UNAUTHORIZED, json!({})),
                )
                .await;
                let engine = engine_pointing_at(&base, true);
                let request = |operation: &str| {
                    let mut context = ctx();
                    context.tenant_id = Some("acme".into());
                    context.namespace_id = namespace.map(Into::into);
                    context.operation = operation.into();
                    context
                        .headers
                        .insert("authorization".into(), "Bearer opaque-token".into());
                    context
                };
                let case = format!("clean={project_clean} namespace={namespace:?} first={first}");

                assert!(
                    matches!(
                        engine.evaluate_access(&request(first)).await,
                        AccessDecision::Allow
                    ),
                    "{case}"
                );
                let allowed = if namespace.is_some() {
                    project_clean
                } else {
                    !project_clean
                };
                match engine.evaluate_access(&request("namespace.delete")).await {
                    AccessDecision::Allow => assert!(allowed, "{case}"),
                    AccessDecision::Deny(deny) => {
                        assert!(!allowed, "{case}");
                        assert_eq!(deny.status, 403);
                        assert!(deny.message.contains("Cleaning the remote cache"));
                    }
                }
                // The refusal costs neither the reads nor the writes.
                assert!(
                    matches!(
                        engine.evaluate_access(&request("artifact.write")).await,
                        AccessDecision::Allow
                    ),
                    "{case}"
                );
                assert_eq!(calls.load(Ordering::SeqCst), 1, "{case}");
            }
        }
    }
}

// The token says all there is to know, so the server is never asked.
#[tokio::test]
async fn a_cache_token_the_node_can_read_settles_a_clean_by_itself() {
    let engine = engine_pointing_at("http://127.0.0.1:1", true);
    for (clean, status) in [(false, Some(403)), (true, None)] {
        let mut context = ctx();
        context.tenant_id = Some("acme".into());
        context.namespace_id = Some("ios".into());
        context.operation = "namespace.delete".into();
        let token = guardian_jwt(json!({ "cache_grants": grants_with_clean(Some(clean)) }));
        context
            .headers
            .insert("authorization".into(), format!("Bearer {token}"));

        let refused = match engine.evaluate_access(&context).await {
            AccessDecision::Allow => None,
            AccessDecision::Deny(deny) => Some(deny.status),
        };
        assert_eq!(refused, status);
    }
}
