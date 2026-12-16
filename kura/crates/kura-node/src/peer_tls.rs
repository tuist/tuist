use std::{
    collections::HashMap,
    future::Future,
    io::BufReader,
    net::{IpAddr, SocketAddr},
    pin::Pin,
    sync::{Arc, Mutex},
    task::{Context, Poll},
    time::{Duration, Instant},
};

use arc_swap::ArcSwapOption;
use axum_server::{
    accept::Accept,
    tls_rustls::{RustlsAcceptor, RustlsConfig},
};
use reqwest::{Client, Identity};
use rustls::pki_types::{CertificateDer, PrivateKeyDer};
use rustls::{RootCertStore, ServerConfig};
use sha2::{Digest, Sha256};
use tokio::{
    fs,
    io::{AsyncRead, AsyncWrite},
};
use tokio_rustls::server::TlsStream;

use crate::certificate_trust::{self, Roots};
use crate::config::{Config, PeerTlsConfig, PublicTlsConfig};
use crate::metrics::Metrics;
use crate::peer_dial::{PeerDialMode, PeerDialPolicy};

struct PeerIdentity {
    identity_pem: Vec<u8>,
    ca_pem: Vec<u8>,
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum PeerClientTimeouts {
    Download,
}

/// Builds outbound peer HTTP clients with the current peer mTLS identity. The
/// identity is held behind an atomic swap so a renewal task can rotate the
/// certificate in place: clients built afterwards (and `state.client` once it is
/// rebuilt) pick up the new identity without a restart.
#[derive(Clone)]
pub struct PeerClientFactory {
    identity: Arc<ArcSwapOption<PeerIdentity>>,
    topology_routing: bool,
    dial_guard: Option<PeerDialGuard>,
}

impl PeerClientFactory {
    pub fn plain() -> Self {
        Self {
            identity: Arc::new(ArcSwapOption::const_empty()),
            topology_routing: false,
            dial_guard: None,
        }
    }

    /// Applies the managed dial policy (TUIST-X8-06) to every client this
    /// factory builds. A no-op without a policy.
    pub fn with_dial_policy(mut self, policy: Option<PeerDialPolicy>, metrics: Metrics) -> Self {
        self.dial_guard = policy.map(|policy| PeerDialGuard {
            policy: Arc::new(policy),
            metrics,
            last_logged: Arc::new(Mutex::new(HashMap::new())),
        });
        self
    }

    /// Checks a URL whose host is an IP literal, which reqwest connects to
    /// without asking the resolver. Names are checked when they resolve.
    pub fn check_url(&self, url: &str) -> Result<(), String> {
        let Some(guard) = &self.dial_guard else {
            return Ok(());
        };
        let parsed =
            reqwest::Url::parse(url).map_err(|error| format!("invalid peer URL: {error}"))?;
        let Some(host) = parsed.host_str() else {
            return Ok(());
        };
        match host.trim_matches(['[', ']']).parse::<IpAddr>() {
            Ok(ip) => guard.check(host, ip),
            Err(_) => Ok(()),
        }
    }

    pub async fn from_config(config: &Config) -> Result<Self, String> {
        let factory = Self {
            topology_routing: config.peer_topology.is_some(),
            ..Self::plain()
        };
        if config.peer_tls.is_some() {
            factory.reload_from_config(config).await?;
        }
        Ok(factory)
    }

    /// Re-reads the peer identity from the configured `KURA_INTERNAL_TLS_*` paths
    /// and atomically swaps it. A no-op when peer TLS is disabled.
    pub async fn reload_from_config(&self, config: &Config) -> Result<(), String> {
        let Some(peer_tls) = &config.peer_tls else {
            return Ok(());
        };

        let ca_pem = fs::read(&peer_tls.ca_cert_path).await.map_err(|error| {
            format!(
                "failed to read peer CA certificate {}: {error}",
                peer_tls.ca_cert_path.display()
            )
        })?;
        let cert_pem = fs::read(&peer_tls.cert_path).await.map_err(|error| {
            format!(
                "failed to read peer certificate {}: {error}",
                peer_tls.cert_path.display()
            )
        })?;
        let key_pem = fs::read(&peer_tls.key_path).await.map_err(|error| {
            format!(
                "failed to read peer private key {}: {error}",
                peer_tls.key_path.display()
            )
        })?;

        let mut identity_pem = cert_pem;
        if !identity_pem.ends_with(b"\n") {
            identity_pem.push(b'\n');
        }
        identity_pem.extend_from_slice(&key_pem);

        self.identity.store(Some(Arc::new(PeerIdentity {
            identity_pem,
            ca_pem,
        })));
        Ok(())
    }

    pub fn build(&self) -> Result<Client, String> {
        self.builder(PeerClientTimeouts::Download)?
            .build()
            .map_err(|error| format!("failed to build peer HTTP client: {error}"))
    }

    pub fn build_resolving(&self, host: &str, address: SocketAddr) -> Result<Client, String> {
        if let Some(guard) = &self.dial_guard {
            guard.check(host, address.ip())?;
        }
        self.builder(PeerClientTimeouts::Download)?
            .resolve_to_addrs(host, &[address])
            .build()
            .map_err(|error| format!("failed to build peer HTTP client for {host}: {error}"))
    }

    fn builder(&self, timeouts: PeerClientTimeouts) -> Result<reqwest::ClientBuilder, String> {
        // No peer route answers with a redirect, and the peer URLs a node dials
        // come partly from self-hosted nodes that chose them at enrollment. A
        // redirect would let such a peer, which passes mTLS with the leaf the
        // account CA issued it, point this node at an address inside its own
        // network (TUIST-X8-06), so a redirect is returned as the answer.
        let mut builder = Client::builder()
            .connect_timeout(Duration::from_secs(5))
            .redirect(reqwest::redirect::Policy::none());
        if self.topology_routing {
            builder = builder.no_proxy();
        }
        if let Some(guard) = &self.dial_guard {
            // Every managed peer URL is https, and the client trusts only the
            // account CA, so a peer-advertised URL that points elsewhere fails
            // the handshake before any request bytes leave. Plain http would
            // send an attacker-chosen path to whatever answers, in any policy
            // mode (TUIST-X8-06).
            builder = builder
                .https_only(true)
                .dns_resolver(Arc::new(guard.clone()));
        }
        if timeouts == PeerClientTimeouts::Download {
            // Idle/read timeout, NOT a total request timeout. A backfill
            // artifact streams its whole body over this client; under
            // cold-start load (bandwidth-limited + congested) a large
            // artifact's transfer can exceed any fixed total cap, which
            // aborts it mid-body and surfaces to the peer as an undecodable
            // (incomplete) response — silently wedging backfill. read_timeout
            // resets on each chunk, so a slow-but-progressing transfer
            // completes while a genuinely stalled connection still fails fast.
            builder = builder.read_timeout(Duration::from_secs(30));
        }

        let tls = if let Some(identity) = self.identity.load_full() {
            // Preserve reqwest's identity-before-CA parsing and take one immutable
            // rotation snapshot; no public client ever receives this identity.
            Identity::from_pem(&identity.identity_pem)
                .map_err(|_| "failed to parse peer identity PEM".to_string())?;
            certificate_trust::config(
                Roots::Explicit(certificate_trust::certificates(&identity.ca_pem)?),
                Some(&identity.identity_pem),
                Vec::new(),
            )
        } else {
            certificate_trust::config(Roots::Native(Vec::new()), None, Vec::new())
        }
        .map_err(|_| "failed to configure peer TLS trust".to_string())?;
        builder = builder.tls_backend_preconfigured(tls);
        Ok(builder)
    }
}

/// Enforces (or audits) a [`PeerDialPolicy`] on the addresses a peer client
/// connects to, counting every refusal and logging each host at most every
/// ten minutes.
#[derive(Clone)]
struct PeerDialGuard {
    policy: Arc<PeerDialPolicy>,
    metrics: Metrics,
    last_logged: Arc<Mutex<HashMap<String, Instant>>>,
}

impl PeerDialGuard {
    fn check(&self, host: &str, ip: IpAddr) -> Result<(), String> {
        if self.policy.permits(host, ip) {
            return Ok(());
        }
        let mode = self.policy.mode;
        self.metrics
            .record_peer_dial_refusal(mode.label(), "non_public_address");
        let log = {
            let mut last_logged = self.last_logged.lock().expect("dial log lock");
            let now = Instant::now();
            last_logged.retain(|_, at| now.duration_since(*at) < Duration::from_secs(600));
            let first = !last_logged.contains_key(host);
            if first && last_logged.len() < 256 {
                last_logged.insert(host.to_owned(), now);
            }
            first
        };
        if log {
            tracing::warn!(
                event.name = "kura.peer.dial_refused",
                mode = mode.label(),
                peer.host = host,
                peer.address = %ip,
                "peer dial to a non-public address outside this deployment"
            );
        }
        match mode {
            PeerDialMode::Audit => Ok(()),
            PeerDialMode::Enforce => Err(format!(
                "peer {host} resolves to non-public address {ip}, which managed nodes may not dial"
            )),
        }
    }
}

impl reqwest::dns::Resolve for PeerDialGuard {
    fn resolve(&self, name: reqwest::dns::Name) -> reqwest::dns::Resolving {
        let guard = self.clone();
        Box::pin(async move {
            let host = name.as_str().to_owned();
            let addresses = tokio::net::lookup_host((host.as_str(), 0))
                .await?
                .take(32)
                .collect::<Vec<_>>();
            if addresses.is_empty() {
                return Err(std::io::Error::other("peer DNS returned no addresses").into());
            }
            // Reject the whole answer if any address is refused, so a mixed
            // public/private answer cannot reach the private one on retry.
            for address in &addresses {
                guard
                    .check(&host, address.ip())
                    .map_err(std::io::Error::other)?;
            }
            Ok(Box::new(addresses.into_iter()) as reqwest::dns::Addrs)
        })
    }
}

/// The verified client-certificate identity of an internal-plane request,
/// inserted as a request auth by [`InternalPeerIdentityAcceptor`]. Absent
/// on the plain-HTTP internal listener (peer TLS disabled), which is only
/// reachable inside the trusted cluster network.
///
/// The identity is a truncated SHA-256 fingerprint of the leaf certificate
/// DER, not a parsed subject name: per-identity policy (the bodies-endpoint
/// concurrency cap, per-peer request metrics) only needs a value that is
/// stable per certificate and distinct across peers, and fingerprinting
/// avoids taking an X.509-parsing dependency. Rotating a peer's certificate
/// rotates its identity, which is harmless for both uses.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct InternalPeerIdentity(pub Arc<str>);

pub fn peer_identity_from_der(certificate_der: &[u8]) -> InternalPeerIdentity {
    let digest = Sha256::digest(certificate_der);
    InternalPeerIdentity(hex::encode(&digest[..8]).into())
}

/// [`RustlsAcceptor`] wrapper for the internal mTLS listener that reads the
/// handshake-verified client certificate off the TLS stream and stamps its
/// [`InternalPeerIdentity`] into every request the connection carries.
#[derive(Clone)]
pub struct InternalPeerIdentityAcceptor {
    inner: RustlsAcceptor,
}

impl InternalPeerIdentityAcceptor {
    pub fn new(config: RustlsConfig) -> Self {
        Self {
            inner: RustlsAcceptor::new(config),
        }
    }
}

impl<I, S> Accept<I, S> for InternalPeerIdentityAcceptor
where
    I: AsyncRead + AsyncWrite + Unpin + Send + 'static,
    S: Send + 'static,
{
    type Stream = TlsStream<I>;
    type Service = AddInternalPeerIdentity<S>;
    type Future =
        Pin<Box<dyn Future<Output = std::io::Result<(Self::Stream, Self::Service)>> + Send>>;

    fn accept(&self, stream: I, service: S) -> Self::Future {
        let inner = self.inner.clone();
        Box::pin(async move {
            let (stream, service) = inner.accept(stream, service).await?;
            let identity = stream
                .get_ref()
                .1
                .peer_certificates()
                .and_then(|certificates| certificates.first())
                .map(|leaf| peer_identity_from_der(leaf.as_ref()));
            Ok((stream, AddInternalPeerIdentity { service, identity }))
        })
    }
}

/// Per-connection service wrapper that inserts the connection's
/// [`InternalPeerIdentity`] into each request's extensions.
#[derive(Clone)]
pub struct AddInternalPeerIdentity<S> {
    service: S,
    identity: Option<InternalPeerIdentity>,
}

impl<S, B> tower::Service<axum::http::Request<B>> for AddInternalPeerIdentity<S>
where
    S: tower::Service<axum::http::Request<B>>,
{
    type Response = S::Response;
    type Error = S::Error;
    type Future = S::Future;

    fn poll_ready(&mut self, cx: &mut Context<'_>) -> Poll<Result<(), Self::Error>> {
        self.service.poll_ready(cx)
    }

    fn call(&mut self, mut request: axum::http::Request<B>) -> Self::Future {
        if let Some(identity) = &self.identity {
            request.extensions_mut().insert(identity.clone());
        }
        self.service.call(request)
    }
}

/// Builds the rustls `ServerConfig` for the internal mTLS plane, preserving the
/// `WebPkiClientVerifier` (the per-account CA peer-auth check). Exposed so cert
/// rotation can rebuild it and hot-swap via `RustlsConfig::reload_from_config`,
/// which `reload_from_pem*` cannot do (they drop the client verifier).
pub async fn build_internal_server_config(
    peer_tls: &PeerTlsConfig,
) -> Result<Arc<ServerConfig>, String> {
    install_default_crypto_provider();
    let certificates = load_certificates(&peer_tls.cert_path).await?;
    let private_key = load_private_key(&peer_tls.key_path).await?;
    let roots = load_root_store(&peer_tls.ca_cert_path).await?;
    let verifier = certificate_trust::client_auth_verifier(roots, Vec::new())
        .map_err(|_| "failed to build peer client verifier".to_string())?;

    let mut server_config = ServerConfig::builder()
        .with_client_cert_verifier(verifier)
        .with_single_cert(certificates, private_key)
        .map_err(|error| format!("failed to build peer TLS server config: {error}"))?;
    server_config.alpn_protocols = vec![b"h2".to_vec(), b"http/1.1".to_vec()];

    Ok(Arc::new(server_config))
}

pub async fn build_internal_rustls_config(
    peer_tls: &PeerTlsConfig,
) -> Result<RustlsConfig, String> {
    Ok(RustlsConfig::from_config(
        build_internal_server_config(peer_tls).await?,
    ))
}

pub async fn build_public_rustls_config(
    public_tls: &PublicTlsConfig,
) -> Result<RustlsConfig, String> {
    install_default_crypto_provider();
    let certificates = load_certificates(&public_tls.cert_path).await?;
    let private_key = load_private_key(&public_tls.key_path).await?;

    let mut server_config = ServerConfig::builder()
        .with_no_client_auth()
        .with_single_cert(certificates, private_key)
        .map_err(|error| format!("failed to build public TLS server config: {error}"))?;
    server_config.alpn_protocols = vec![b"h2".to_vec(), b"http/1.1".to_vec()];

    Ok(RustlsConfig::from_config(Arc::new(server_config)))
}

pub fn install_default_crypto_provider() {
    let _ = rustls::crypto::aws_lc_rs::default_provider().install_default();
}

async fn load_certificates(path: &std::path::Path) -> Result<Vec<CertificateDer<'static>>, String> {
    let pem = fs::read(path)
        .await
        .map_err(|error| format!("failed to read certificate PEM {}: {error}", path.display()))?;
    let mut reader = BufReader::new(pem.as_slice());
    let certificates = rustls_pemfile::certs(&mut reader)
        .collect::<Result<Vec<_>, _>>()
        .map_err(|error| {
            format!(
                "failed to parse certificate PEM {}: {error}",
                path.display()
            )
        })?;
    if certificates.is_empty() {
        return Err(format!(
            "certificate PEM {} does not contain any certificates",
            path.display()
        ));
    }
    Ok(certificates)
}

async fn load_private_key(path: &std::path::Path) -> Result<PrivateKeyDer<'static>, String> {
    let pem = fs::read(path)
        .await
        .map_err(|error| format!("failed to read private key PEM {}: {error}", path.display()))?;
    let mut reader = BufReader::new(pem.as_slice());
    rustls_pemfile::private_key(&mut reader)
        .map_err(|error| {
            format!(
                "failed to parse private key PEM {}: {error}",
                path.display()
            )
        })?
        .ok_or_else(|| format!("private key PEM {} does not contain a key", path.display()))
}

async fn load_root_store(path: &std::path::Path) -> Result<RootCertStore, String> {
    let certificates = load_certificates(path).await?;
    let mut roots = RootCertStore::empty();
    let (added, ignored) = roots.add_parsable_certificates(certificates);
    if added == 0 {
        return Err(format!(
            "peer CA certificate PEM {} does not contain any usable CA certificates",
            path.display()
        ));
    }
    if ignored > 0 {
        tracing::warn!(
            "ignored {ignored} unparsable peer CA certificates while loading {}",
            path.display()
        );
    }
    Ok(roots)
}

#[cfg(test)]
mod tests {
    use std::net::{Ipv4Addr, SocketAddr};

    use axum::{Router, routing::get};

    use super::*;

    fn write_pem(dir: &std::path::Path, name: &str, pem: &str) -> std::path::PathBuf {
        let path = dir.join(name);
        std::fs::write(&path, pem).expect("write PEM");
        path
    }

    // TUIST-X8-06: a peer's redirect must not send this node to another address.
    #[tokio::test]
    async fn peer_clients_do_not_follow_redirects() {
        let target_hits = Arc::new(std::sync::atomic::AtomicUsize::new(0));
        let target = tokio::net::TcpListener::bind((Ipv4Addr::LOCALHOST, 0))
            .await
            .unwrap();
        let destination = format!("http://{}/latest/meta-data/", target.local_addr().unwrap());
        let hits = target_hits.clone();
        let target_app = Router::new().fallback(move || {
            hits.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
            async { "secret" }
        });
        tokio::spawn(async move { axum::serve(target, target_app).await.unwrap() });

        let peer = tokio::net::TcpListener::bind((Ipv4Addr::LOCALHOST, 0))
            .await
            .unwrap();
        let peer_url = format!("http://{}", peer.local_addr().unwrap());
        let peer_app = Router::new().fallback(move || {
            let destination = destination.clone();
            async move { axum::response::Redirect::temporary(&destination) }
        });
        tokio::spawn(async move { axum::serve(peer, peer_app).await.unwrap() });

        let response = PeerClientFactory::plain()
            .build()
            .unwrap()
            .get(format!("{peer_url}/_internal/status"))
            .send()
            .await
            .unwrap();

        assert_eq!(response.status(), reqwest::StatusCode::TEMPORARY_REDIRECT);
        assert_eq!(target_hits.load(std::sync::atomic::Ordering::SeqCst), 0);
    }

    // TUIST-X8-06: in enforce mode a managed node never connects to a non-public
    // address unless its own deployment configured the name it dialled; audit
    // mode connects anyway and counts the dial.
    #[tokio::test]
    async fn managed_dial_policy_refuses_private_peers_outside_the_deployment() {
        let hits = Arc::new(std::sync::atomic::AtomicUsize::new(0));
        let listener = tokio::net::TcpListener::bind((Ipv4Addr::LOCALHOST, 0))
            .await
            .unwrap();
        let address = listener.local_addr().unwrap();
        let port = address.port();
        // Counts dials, not requests: managed clients speak only https, so a
        // permitted dial opens a connection whose handshake then fails here.
        let counter = hits.clone();
        tokio::spawn(async move {
            while let Ok((connection, _)) = listener.accept().await {
                counter.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
                drop(connection);
            }
        });
        let sibling = "kura-acme-1.kura-acme-headless.kura.svc.cluster.local";
        let metrics = Metrics::new("eu-west".into(), "tenant".into());
        let enforce = PeerClientFactory::plain().with_dial_policy(
            Some(PeerDialPolicy::new(
                PeerDialMode::Enforce,
                ["https://kura-acme-0.kura-acme-headless.kura.svc.cluster.local:7443"],
            )),
            metrics.clone(),
        );

        // A peer-advertised name that resolves to loopback.
        let refused = enforce
            .build()
            .unwrap()
            .get(format!("https://localhost:{port}/_internal/status"))
            .send()
            .await;
        assert!(refused.is_err());
        // An IP literal, which skips the resolver, and a pinned discovery address.
        assert!(
            enforce
                .check_url(&format!("https://127.0.0.1:{port}/"))
                .is_err()
        );
        assert!(enforce.build_resolving("evil.example", address).is_err());
        assert_eq!(hits.load(std::sync::atomic::Ordering::SeqCst), 0);

        // A sibling in the pod's own namespace still connects to its pod address.
        let _ = enforce
            .build_resolving(sibling, address)
            .unwrap()
            .get(format!("https://{sibling}:{port}/_internal/status"))
            .send()
            .await;
        assert_eq!(hits.load(std::sync::atomic::Ordering::SeqCst), 1);

        let audit = PeerClientFactory::plain().with_dial_policy(
            Some(PeerDialPolicy::new(PeerDialMode::Audit, [])),
            metrics.clone(),
        );
        let _ = audit
            .build()
            .unwrap()
            .get(format!("https://localhost:{port}/_internal/status"))
            .send()
            .await;
        assert_eq!(hits.load(std::sync::atomic::Ordering::SeqCst), 2);
        let rendered = metrics.render();
        // Audit counts every refused address `localhost` resolves to.
        assert!(rendered.contains(
            r#"kura_peer_dial_refusals_total_total{mode="audit",reason="non_public_address"} "#
        ));
        assert!(rendered.contains(
            r#"kura_peer_dial_refusals_total_total{mode="enforce",reason="non_public_address"} 3"#
        ));
    }

    // End-to-end proof that the internal mTLS listener surfaces the verified
    // client certificate: a request over the acceptor carries the leaf cert's
    // fingerprint identity as a request auth, and two different client
    // certificates yield two different identities.
    #[tokio::test]
    async fn internal_peer_identity_acceptor_stamps_client_cert_fingerprints() {
        install_default_crypto_provider();

        let ca_key = rcgen::KeyPair::generate().expect("generate CA key");
        let mut ca_params = rcgen::CertificateParams::new(Vec::<String>::new()).expect("CA params");
        ca_params.is_ca = rcgen::IsCa::Ca(rcgen::BasicConstraints::Unconstrained);
        ca_params.key_usages = vec![
            rcgen::KeyUsagePurpose::KeyCertSign,
            rcgen::KeyUsagePurpose::CrlSign,
        ];
        let ca = rcgen::CertifiedIssuer::self_signed(ca_params, ca_key).expect("self-sign CA");

        let server_key = rcgen::KeyPair::generate().expect("generate server key");
        let server_cert = rcgen::CertificateParams::new(vec!["localhost".to_string()])
            .expect("server params")
            .signed_by(&server_key, &ca)
            .expect("sign server cert");

        let client_certificate = |name: &str| {
            let key = rcgen::KeyPair::generate().expect("generate client key");
            let mut params =
                rcgen::CertificateParams::new(vec![name.to_string()]).expect("client params");
            params.extended_key_usages = vec![rcgen::ExtendedKeyUsagePurpose::ClientAuth];
            let certificate = params.signed_by(&key, &ca).expect("sign client cert");
            (certificate, key)
        };
        let (client_a_cert, client_a_key) = client_certificate("peer-a");
        let (client_b_cert, client_b_key) = client_certificate("peer-b");

        let dir = tempfile::tempdir().expect("temp dir");
        let peer_tls = PeerTlsConfig {
            ca_cert_path: write_pem(dir.path(), "ca.crt", &ca.pem()),
            cert_path: write_pem(dir.path(), "tls.crt", &server_cert.pem()),
            key_path: write_pem(dir.path(), "tls.key", &server_key.serialize_pem()),
        };
        let tls_config = build_internal_rustls_config(&peer_tls)
            .await
            .expect("build internal rustls config");

        let app = Router::new().route(
            "/identity",
            get(|request: axum::extract::Request| async move {
                request
                    .extensions()
                    .get::<InternalPeerIdentity>()
                    .map(|identity| identity.0.to_string())
                    .unwrap_or_else(|| "none".to_owned())
            }),
        );
        let handle = axum_server::Handle::new();
        let server = tokio::spawn(
            axum_server::bind(SocketAddr::from((Ipv4Addr::LOCALHOST, 0)))
                .acceptor(InternalPeerIdentityAcceptor::new(tls_config))
                .handle(handle.clone())
                .serve(app.into_make_service()),
        );
        let addr = handle.listening().await.expect("server should bind");

        let ca_pem = ca.pem();
        let request_identity = |certificate_pem: String, key_pem: String, ca_pem: String| async move {
            let identity_pem = format!("{certificate_pem}\n{key_pem}");
            reqwest::Client::builder()
                .identity(Identity::from_pem(identity_pem.as_bytes()).expect("client identity"))
                .add_root_certificate(
                    reqwest::Certificate::from_pem(ca_pem.as_bytes()).expect("trust CA"),
                )
                .resolve("localhost", addr)
                .build()
                .expect("build mTLS client")
                .get(format!("https://localhost:{}/identity", addr.port()))
                .send()
                .await
                .expect("mTLS request should succeed")
                .text()
                .await
                .expect("read identity body")
        };

        let identity_a = request_identity(
            client_a_cert.pem(),
            client_a_key.serialize_pem(),
            ca_pem.clone(),
        )
        .await;
        let identity_b = request_identity(
            client_b_cert.pem(),
            client_b_key.serialize_pem(),
            ca_pem.clone(),
        )
        .await;

        assert_eq!(
            identity_a,
            peer_identity_from_der(client_a_cert.der()).0.as_ref()
        );
        assert_eq!(
            identity_b,
            peer_identity_from_der(client_b_cert.der()).0.as_ref()
        );
        assert_ne!(identity_a, identity_b);

        let private_url = format!("https://localhost:{}", addr.port());
        let topology = crate::peer_topology::PeerTopology {
            canonical_networks: Vec::new(),
            provider: "ovh".into(),
            private_network: Some("verified-vrack".into()),
            private_url: Some(private_url.clone()),
        };
        let ctx = crate::test_support::test_context(|config| {
            config.peer_topology = Some(topology.clone());
            config.peer_tls = Some(PeerTlsConfig {
                ca_cert_path: peer_tls.ca_cert_path.clone(),
                cert_path: write_pem(dir.path(), "client.crt", &client_a_cert.pem()),
                key_path: write_pem(dir.path(), "client.key", &client_a_key.serialize_pem()),
            });
        })
        .await;
        let factory = PeerClientFactory::from_config(&ctx.state.config)
            .await
            .unwrap();
        // The server only owns 127.0.0.1:<port>; an unpinned `localhost` can
        // reach an unrelated listener on [::1]:<port>, such as a Bazel server.
        ctx.state.client.store(Arc::new(
            factory.build_resolving("localhost", addr).unwrap(),
        ));
        for (provider, canonical) in [
            ("ovh", "https://public.invalid:7443".to_owned()),
            ("vultr", private_url),
        ] {
            let mut remote = topology.clone();
            remote.provider = provider.into();
            ctx.state
                .apply_peer_views(vec![crate::sync::roles::PeerView {
                    private_healthy: true,
                    url: canonical.clone(),
                    region: "remote".into(),
                    topology: Some(remote),
                    serving: true,
                    draining: false,
                }]);
            let response = ctx
                .state
                .peer_request(
                    reqwest::Method::GET,
                    &canonical,
                    &format!("{canonical}/identity"),
                )
                .unwrap()
                .send()
                .await
                .unwrap();
            assert_eq!(
                response.text().await.unwrap(),
                identity_a,
                "{provider} routing preserves authenticated mTLS"
            );
        }

        let old_client = factory.build_resolving("localhost", addr).unwrap();
        let paths = ctx.state.config.peer_tls.as_ref().unwrap();
        std::fs::write(&paths.cert_path, client_b_cert.pem()).unwrap();
        std::fs::write(&paths.key_path, client_b_key.serialize_pem()).unwrap();
        let mut overlap = rcgen::CertificateParams::new(vec!["unrelated.test".into()]).unwrap();
        overlap.is_ca = rcgen::IsCa::Ca(rcgen::BasicConstraints::Unconstrained);
        let overlap = overlap
            .self_signed(&rcgen::KeyPair::generate().unwrap())
            .unwrap();
        std::fs::write(
            &paths.ca_cert_path,
            format!("{}{}", ca.pem(), overlap.pem()),
        )
        .unwrap();
        factory.reload_from_config(&ctx.state.config).await.unwrap();
        let new_client = factory.build_resolving("localhost", addr).unwrap();
        for (client, expected) in [(old_client, &identity_a), (new_client, &identity_b)] {
            let actual = client
                .get(format!("https://localhost:{}/identity", addr.port()))
                .send()
                .await
                .unwrap()
                .text()
                .await
                .unwrap();
            assert_eq!(
                &actual, expected,
                "new builds rotate identity; existing clients retain their snapshot"
            );
        }

        handle.shutdown();
        let _ = server.await;
    }
}
