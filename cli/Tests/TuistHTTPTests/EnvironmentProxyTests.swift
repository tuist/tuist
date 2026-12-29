import Foundation
import TestCoverageAttribution
import Testing
import TuistHTTP

@Suite(.coverageAttribution)
struct EnvironmentProxyTests {
    private func proxy(
        _ variables: [String: String],
        host: String = "tuist.dev",
        authority: String? = nil,
        secure: Bool = true,
        enabled: Bool = true
    ) throws -> String? {
        try EnvironmentProxy.url(
            host: host,
            authority: authority ?? host,
            secure: secure,
            variables: variables,
            enabled: enabled
        )?.absoluteString
    }

    @Test func tls_targets_prefer_the_https_proxy_and_plain_ones_use_only_the_http_proxy() throws {
        let both = ["HTTPS_PROXY": "http://secure:3128", "HTTP_PROXY": "http://plain:3128"]
        #expect(try proxy(both) == "http://secure:3128")
        #expect(try proxy(both, secure: false) == "http://plain:3128")
        #expect(try proxy(["HTTPS_PROXY": "http://secure:3128"], secure: false) == nil)
        // An empty variable does not hide the next one.
        #expect(try proxy(["HTTPS_PROXY": "", "http_proxy": "http://u:p@plain:8080"]) == "http://u:p@plain:8080")
        #expect(try proxy(["HTTPS_PROXY": "http://secure:3128"], enabled: false) == nil)
    }

    @Test func no_proxy_matches_the_host_its_authority_a_domain_suffix_or_everything() throws {
        let set = ["HTTPS_PROXY": "http://proxy:3128"]
        #expect(try proxy(set.merging(["NO_PROXY": "other.dev, .tuist.dev"]) { $1 }, host: "api.tuist.dev") == nil)
        // A leading dot also covers the domain itself, but not a name that only ends the same way.
        #expect(try proxy(set.merging(["no_proxy": ".tuist.dev"]) { $1 }, host: "tuist.dev") == nil)
        #expect(try proxy(set.merging(["NO_PROXY": ".tuist.dev"]) { $1 }, host: "nottuist.dev") == "http://proxy:3128")
        #expect(try proxy(set.merging(["NO_PROXY": "tuist.dev"]) { $1 }, host: "TUIST.dev") == nil)
        #expect(try proxy(set.merging(["NO_PROXY": "tuist.dev:8443"]) { $1 }, authority: "tuist.dev:8443") == nil)
        #expect(try proxy(set.merging(["NO_PROXY": "*"]) { $1 }) == nil)
    }

    @Test func a_proxy_that_is_not_an_http_url_is_rejected() {
        #expect(throws: EnvironmentProxy.Unsupported()) { try proxy(["HTTPS_PROXY": "socks5://proxy:1080"]) }
        #expect(throws: EnvironmentProxy.Unsupported()) { try proxy(["HTTPS_PROXY": "proxy:3128"]) }
    }
}
