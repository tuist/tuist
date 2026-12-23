//! Where a managed Kura pod may open peer connections (TUIST-X8-06).
//!
//! A managed pod dials URLs that customers influence: the self-hosted nodes an
//! account enrolls, and the `node_url` and private topology every peer
//! advertises in its status response. A peer that passes the account's mTLS can
//! therefore point a managed pod at an address inside Tuist's network. The
//! policy lets a managed pod reach a non-public address only through a name its
//! own deployment configured (its node URL, discovery names, peer gateway and
//! private URL) or a per-pod name (`<pod>.<instance>-headless.<ns>.svc.
//! cluster.local`) in the Kubernetes namespace those names live in.
//! kura-controller names each instance's headless Service that way, and those
//! pods must then pass the account's mTLS; other workloads in the namespace,
//! such as replicated shard storage, can publish them under other Services.
//! `KURA_PEERS` is not trusted: on a managed pod it holds the enrolled
//! self-hosted nodes' URLs. Service names, such as the activation Service, are
//! not trusted unless configured. Every other name must resolve to public
//! addresses only, which also defeats DNS rebinding: the connection uses the
//! addresses that were checked.
//!
//! Self-hosted nodes run without a policy: their operators choose their peers.

use std::net::IpAddr;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum PeerDialMode {
    /// Count and log what the policy would refuse, but connect anyway.
    Audit,
    /// Refuse the connection.
    Enforce,
}

impl PeerDialMode {
    pub fn parse(value: &str) -> Result<Self, String> {
        match value {
            "audit" => Ok(Self::Audit),
            "enforce" => Ok(Self::Enforce),
            other => Err(format!(
                "KURA_PEER_DIAL_POLICY must be audit or enforce, got {other:?}"
            )),
        }
    }

    pub fn label(self) -> &'static str {
        match self {
            Self::Audit => "audit",
            Self::Enforce => "enforce",
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct PeerDialPolicy {
    pub mode: PeerDialMode,
    trusted_hosts: Vec<String>,
    trusted_suffixes: Vec<String>,
}

impl PeerDialPolicy {
    /// `trusted` holds the URLs (or bare host names) the deployment itself
    /// configured. Each one's host is trusted, and when it is a Kubernetes
    /// service or pod name, so is every Kura per-pod name in its namespace.
    pub fn new<'a>(mode: PeerDialMode, trusted: impl IntoIterator<Item = &'a str>) -> Self {
        let mut trusted_hosts = Vec::new();
        let mut trusted_suffixes = Vec::new();
        for value in trusted {
            let Some(host) = host_of(value) else { continue };
            if let Some(suffix) = namespace_suffix(&host)
                && !trusted_suffixes.contains(&suffix)
            {
                trusted_suffixes.push(suffix);
            }
            if !trusted_hosts.contains(&host) {
                trusted_hosts.push(host);
            }
        }
        Self {
            mode,
            trusted_hosts,
            trusted_suffixes,
        }
    }

    /// Whether a connection to `ip`, reached through the name `host`, is allowed.
    pub fn permits(&self, host: &str, ip: IpAddr) -> bool {
        is_public_ip(ip) || self.trusts_host(host)
    }

    fn trusts_host(&self, host: &str) -> bool {
        let host = normalize(host);
        self.trusted_hosts.contains(&host)
            || self.trusted_suffixes.iter().any(|suffix| {
                // `<pod>.<instance>-headless` before the namespace suffix:
                // exactly two nonempty labels.
                host.strip_suffix(suffix.as_str())
                    .and_then(|name| name.strip_suffix("-headless"))
                    .and_then(|name| name.split_once('.'))
                    .is_some_and(|(pod, instance)| {
                        !pod.is_empty() && !instance.is_empty() && !instance.contains('.')
                    })
            })
    }
}

fn host_of(value: &str) -> Option<String> {
    let value = value.trim();
    if value.is_empty() {
        return None;
    }
    let host = match reqwest::Url::parse(value) {
        Ok(url) => url.host_str()?.to_owned(),
        Err(_) => value.to_owned(),
    };
    Some(normalize(&host))
}

fn normalize(host: &str) -> String {
    host.trim_matches(['[', ']'])
        .trim_end_matches('.')
        .to_ascii_lowercase()
}

/// `.<namespace>.svc.cluster.local` for a name inside a namespace.
fn namespace_suffix(host: &str) -> Option<String> {
    let labels: Vec<&str> = host.split('.').collect();
    let n = labels.len();
    if n >= 5 && labels[n - 3..] == ["svc", "cluster", "local"] && !labels[n - 4].is_empty() {
        Some(format!(".{}", labels[n - 4..].join(".")))
    } else {
        None
    }
}

/// Whether `ip` is a globally routable unicast address: not loopback, private,
/// shared (CGNAT), link-local (cloud metadata), multicast, reserved or a
/// documentation range, in IPv4 or IPv6 (including IPv4-mapped IPv6).
pub fn is_public_ip(ip: IpAddr) -> bool {
    match ip {
        IpAddr::V4(ip) => {
            let [a, b, c, _] = ip.octets();
            !(matches!(a, 0 | 10 | 127 | 224..=255)
                || (a == 100 && (64..=127).contains(&b))
                || (a == 169 && b == 254)
                || (a == 172 && (16..=31).contains(&b))
                || (a == 192
                    && (b == 168 || (b == 0 && matches!(c, 0 | 2)) || (b == 88 && c == 99)))
                || (a == 198 && (matches!(b, 18 | 19) || (b == 51 && c == 100)))
                || (a == 203 && b == 0 && c == 113))
        }
        IpAddr::V6(ip) => {
            if let Some(ip) = ip.to_ipv4_mapped() {
                return is_public_ip(IpAddr::V4(ip));
            }
            let [a, b, ..] = ip.segments();
            (a & 0xe000) == 0x2000
                && !(a == 0x2001 && (b < 0x0200 || b == 0x0db8))
                && a != 0x2002
                && a != 0x3fff
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn managed() -> PeerDialPolicy {
        PeerDialPolicy::new(
            PeerDialMode::Enforce,
            [
                "https://kura-acme-eu-0.kura-acme-eu-headless.kura.svc.cluster.local:7443",
                "kura-acme-peers.kura.svc.cluster.local",
                "https://peers.acme.kura.tuist.dev:7443",
            ],
        )
    }

    fn ip(value: &str) -> IpAddr {
        value.parse().unwrap()
    }

    #[test]
    fn a_name_outside_the_deployment_must_resolve_to_public_addresses() {
        let policy = managed();
        for address in [
            "10.0.0.7",
            "169.254.169.254",
            "127.0.0.1",
            "192.168.4.2",
            "::1",
        ] {
            assert!(
                !policy.permits("evil.example.com", ip(address)),
                "{address}"
            );
        }
        assert!(policy.permits("evil.example.com", ip("203.0.114.9")));
    }

    #[test]
    fn per_pod_names_in_the_pods_own_namespace_may_reach_pod_addresses() {
        let policy = managed();
        // A sibling or another region's private URL, both in the kura namespace.
        assert!(policy.permits(
            "kura-acme-us-1.kura-acme-us-headless.kura.svc.cluster.local",
            ip("192.168.122.38")
        ));
        assert!(policy.permits("KURA-ACME-PEERS.kura.svc.cluster.local.", ip("10.0.0.4")));
    }

    // Service names share the namespace with Kura's pods but front other
    // workloads (activation, storage, other accounts' instances).
    #[test]
    fn unconfigured_service_names_in_the_namespace_are_not_trusted() {
        let policy = managed();
        for host in [
            "tuist-kura-activation.kura.svc.cluster.local",
            "shard-storage.kura.svc.cluster.local",
            "shard-storage-0.shard-storage-peers.kura.svc.cluster.local",
            "kura-other-peers.kura.svc.cluster.local",
            "a.b.kura-acme-eu-headless.kura.svc.cluster.local",
            ".kura-acme-eu-headless.kura.svc.cluster.local",
        ] {
            assert!(!policy.permits(host, ip("10.96.0.10")), "{host}");
        }
    }

    #[test]
    fn other_namespaces_and_lookalike_names_are_not_trusted() {
        let policy = managed();
        for host in [
            "tuist-tuist-server.tuist.svc.cluster.local",
            "kubernetes.default.svc.cluster.local",
            "x.kura.svc.cluster.local.evil.example",
            "evilkura.svc.cluster.local",
        ] {
            assert!(!policy.permits(host, ip("10.96.0.1")), "{host}");
        }
    }

    #[test]
    fn configured_hosts_are_trusted_exactly() {
        let policy = managed();
        assert!(policy.permits("peers.acme.kura.tuist.dev", ip("10.1.2.3")));
        assert!(!policy.permits("peers.other.kura.tuist.dev", ip("10.1.2.3")));
    }

    #[test]
    fn blocks_non_public_destinations_including_ipv4_mapped_ipv6() {
        for ip in [
            "0.0.0.0",
            "10.1.2.3",
            "100.100.100.200",
            "127.0.0.1",
            "169.254.169.254",
            "172.16.0.1",
            "192.168.0.1",
            "192.0.0.1",
            "198.19.0.1",
            "224.0.0.1",
            "255.255.255.255",
            "::",
            "::1",
            "fc00::1",
            "fe80::1",
            "ff02::1",
            "::ffff:127.0.0.1",
            "64:ff9b::a00:1",
            "2002:7f00:1::",
            "2001:db8::1",
        ] {
            assert!(!is_public_ip(ip.parse().unwrap()), "{ip}");
        }
        for ip in [
            "1.1.1.1",
            "8.8.8.8",
            "185.199.108.133",
            "2606:4700:4700::1111",
        ] {
            assert!(is_public_ip(ip.parse().unwrap()), "{ip}");
        }
    }

    #[test]
    fn parses_modes() {
        assert_eq!(PeerDialMode::parse("audit"), Ok(PeerDialMode::Audit));
        assert_eq!(PeerDialMode::parse("enforce"), Ok(PeerDialMode::Enforce));
        assert!(PeerDialMode::parse("on").is_err());
    }
}
