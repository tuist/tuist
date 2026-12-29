import Foundation

/// The CONNECT proxy the environment names for a host, for clients that open their own connections (SwiftNIO)
/// instead of going through `URLSession`: `HTTPS_PROXY`/`https_proxy` then `HTTP_PROXY`/`http_proxy` for TLS
/// targets, only the latter for plain ones, and none for a host `NO_PROXY`/`no_proxy` names: `*`, the host, its
/// `host:port` authority, or a `.domain` suffix, which also covers the domain itself.
public enum EnvironmentProxy {
    public struct Unsupported: LocalizedError, Equatable {
        public init() {}

        public var errorDescription: String? {
            "The proxy in HTTPS_PROXY or HTTP_PROXY must be a URL with the http or https scheme."
        }
    }

    /// The proxy for `host`, or nil when proxies are off (`enabled`), none is set or `NO_PROXY` bypasses the host.
    /// Throws `Unsupported` for a proxy that is not an http or https URL, such as `socks5://`.
    public static func url(
        host: String,
        authority: String,
        secure: Bool,
        variables: [String: String],
        enabled: Bool
    ) throws -> URL? {
        guard enabled else { return nil }
        let host = host.lowercased()
        for entry in (variables["NO_PROXY"] ?? variables["no_proxy"] ?? "").split(separator: ",") {
            let bypass = entry.trimmingCharacters(in: .whitespaces).lowercased()
            if bypass == "*" || bypass == host || bypass == authority.lowercased()
                || (bypass.hasPrefix(".") && (host.hasSuffix(bypass) || host == String(bypass.dropFirst())))
            {
                return nil
            }
        }
        let keys = secure ? ["HTTPS_PROXY", "https_proxy", "HTTP_PROXY", "http_proxy"] : ["HTTP_PROXY", "http_proxy"]
        guard let value = keys.compactMap({ variables[$0] }).first(where: { !$0.isEmpty }) else { return nil }
        guard let proxy = URL(string: value), ["http", "https"].contains(proxy.scheme ?? ""), proxy.host != nil else {
            throw Unsupported()
        }
        return proxy
    }
}
