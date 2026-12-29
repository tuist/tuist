import Foundation
import HTTPTypes
import Mockable
import OpenAPIRuntime
import Testing
import TuistEnvironment
import TuistEnvironmentTesting
import TuistHTTP
import TuistServer

import TestCoverageAttribution
@testable import TuistCache

@Suite(.coverageAttribution)
struct CacheClientAuthenticationMiddlewareTests {
    private var subject: CacheClientAuthenticationMiddleware!
    private var mockServerAuthenticationController: MockServerAuthenticationControlling!
    private var mockCacheTokenStore: MockCacheTokenStoring!

    init() {
        mockServerAuthenticationController = .init()
        mockCacheTokenStore = .init()
        subject = CacheClientAuthenticationMiddleware(
            authenticationURL: URL(string: "https://auth.tuist.dev")!,
            serverAuthenticationController: mockServerAuthenticationController,
            cacheTokenStore: mockCacheTokenStore,
            fullHandle: nil
        )
    }

    private func subject(fullHandle: String?) -> CacheClientAuthenticationMiddleware {
        CacheClientAuthenticationMiddleware(
            authenticationURL: URL(string: "https://auth.tuist.dev")!,
            serverAuthenticationController: mockServerAuthenticationController,
            cacheTokenStore: mockCacheTokenStore,
            fullHandle: fullHandle
        )
    }

    @Test func intercept_throws_notAuthenticated_when_no_token() async throws {
        // Given
        given(mockServerAuthenticationController)
            .authenticationToken(serverURL: .any)
            .willReturn(nil)

        let request = HTTPRequest(method: .get, scheme: nil, authority: nil, path: "/")

        // When / Then
        await #expect(throws: ClientAuthenticationError.notAuthenticated) {
            try await subject.intercept(
                request,
                body: nil,
                baseURL: URL(string: "https://cache.tuist.dev")!,
                operationID: "test"
            ) { _, _, _ in
                (HTTPResponse(status: 200), nil)
            }
        }
    }

    @Test func intercept_adds_authorization_header_when_token_present() async throws {
        // Given
        let token = AuthenticationToken.project("test-auth-token")
        given(mockServerAuthenticationController)
            .authenticationToken(serverURL: .any)
            .willReturn(token)

        let request = HTTPRequest(method: .get, scheme: nil, authority: nil, path: "/")
        let expectedResponse = HTTPResponse(status: 200)
        var capturedRequest: HTTPRequest!

        // When
        let (response, _) = try await subject.intercept(
            request,
            body: nil,
            baseURL: URL(string: "https://cache.tuist.dev")!,
            operationID: "test"
        ) { request, body, _ in
            capturedRequest = request
            return (expectedResponse, body)
        }

        // Then
        #expect(response == expectedResponse)
        #expect(
            capturedRequest.headerFields ==
                [
                    .authorization: "Bearer test-auth-token",
                ]
        )
    }

    @Test func intercept_uses_authenticationURL_for_token_lookup() async throws {
        // Given
        let authenticationURL = URL(string: "https://auth.tuist.dev")!
        let baseURL = URL(string: "https://cache.tuist.dev")!
        let token = AuthenticationToken.project("auth-token")

        given(mockServerAuthenticationController)
            .authenticationToken(serverURL: .value(authenticationURL))
            .willReturn(token)

        let request = HTTPRequest(method: .get, scheme: nil, authority: nil, path: "/")

        // When
        _ = try await subject.intercept(
            request,
            body: nil,
            baseURL: baseURL,
            operationID: "test"
        ) { _, body, _ in
            (HTTPResponse(status: 200), body)
        }

        // Then
        verify(mockServerAuthenticationController)
            .authenticationToken(serverURL: .value(authenticationURL))
            .called(1)
    }

    /// Without a project handle there is nothing to scope a cache token to, so
    /// the credential the CLI already holds is sent unchanged.
    @Test func intercept_does_not_exchange_when_project_handle_is_absent() async throws {
        // Given
        given(mockServerAuthenticationController)
            .authenticationToken(serverURL: .any)
            .willReturn(.project("opaque-token"))

        let request = HTTPRequest(method: .get, scheme: nil, authority: nil, path: "/")
        var capturedRequest: HTTPRequest!

        // When
        _ = try await subject.intercept(
            request,
            body: nil,
            baseURL: URL(string: "https://cache.tuist.dev")!,
            operationID: "test"
        ) { request, body, _ in
            capturedRequest = request
            return (HTTPResponse(status: 200), body)
        }

        // Then
        #expect(capturedRequest.headerFields[.authorization] == "Bearer opaque-token")
        verify(mockCacheTokenStore)
            .cacheToken(authenticationURL: .any, fullHandle: .any)
            .called(0)
    }

    @Test func intercept_sends_the_cache_token_when_one_can_be_minted() async throws {
        // Given
        given(mockServerAuthenticationController)
            .authenticationToken(serverURL: .any)
            .willReturn(.project("opaque-token"))
        given(mockCacheTokenStore)
            .cacheToken(authenticationURL: .any, fullHandle: .value("acme/ios"))
            .willReturn("cache-token")

        let request = HTTPRequest(method: .get, scheme: nil, authority: nil, path: "/")
        var capturedRequest: HTTPRequest!

        // When
        _ = try await subject(fullHandle: "acme/ios").intercept(
            request,
            body: nil,
            baseURL: URL(string: "https://cache.tuist.dev")!,
            operationID: "test"
        ) { request, body, _ in
            capturedRequest = request
            return (HTTPResponse(status: 200), body)
        }

        // Then
        #expect(capturedRequest.headerFields[.authorization] == "Bearer cache-token")
    }

    /// A server that cannot mint one must not break cache access, since cache
    /// nodes still accept the original credential.
    @Test func intercept_falls_back_to_the_credential_when_the_exchange_fails() async throws {
        // Given
        given(mockServerAuthenticationController)
            .authenticationToken(serverURL: .any)
            .willReturn(.project("opaque-token"))
        given(mockCacheTokenStore)
            .cacheToken(authenticationURL: .any, fullHandle: .any)
            .willReturn(nil)

        let request = HTTPRequest(method: .get, scheme: nil, authority: nil, path: "/")
        var capturedRequest: HTTPRequest!

        // When
        _ = try await subject(fullHandle: "acme/ios").intercept(
            request,
            body: nil,
            baseURL: URL(string: "https://cache.tuist.dev")!,
            operationID: "test"
        ) { request, body, _ in
            capturedRequest = request
            return (HTTPResponse(status: 200), body)
        }

        // Then
        #expect(capturedRequest.headerFields[.authorization] == "Bearer opaque-token")
    }

    private func intercept(
        authenticationURL: String,
        cacheURL: String,
        fullHandle: String? = "acme/ios"
    ) async throws -> String? {
        given(mockServerAuthenticationController)
            .authenticationToken(serverURL: .any)
            .willReturn(.project("opaque-token"))
        given(mockCacheTokenStore)
            .cacheToken(authenticationURL: .any, fullHandle: .any)
            .willReturn(nil)
        let subject = CacheClientAuthenticationMiddleware(
            authenticationURL: URL(string: authenticationURL)!,
            serverAuthenticationController: mockServerAuthenticationController,
            cacheTokenStore: mockCacheTokenStore,
            fullHandle: fullHandle
        )
        var authorization: String?
        _ = try await subject.intercept(
            HTTPRequest(method: .get, scheme: nil, authority: nil, path: "/"),
            body: nil,
            baseURL: URL(string: cacheURL)!,
            operationID: "test"
        ) { request, body, _ in
            authorization = request.headerFields[.authorization]
            return (HTTPResponse(status: 200), body)
        }
        return authorization
    }

    /// A node a Tuist-hosted server lists for an account, such as the account's own Kura, is run
    /// by that account's admin, and the credential works for every organization of its owner.
    @Test(.withMockedEnvironment(), arguments: [
        ("acme/ios" as String?, "https://kura.acme.example"),
        (nil, "https://kura.acme.example"),
        ("acme/ios", "http://acme.cache.tuist.dev"),
        ("acme/ios", "https://acme.cache.tuist.dev.attacker.example"),
        ("acme/ios", "https://user@acme.cache.tuist.dev"),
        ("acme/ios", "https://evil.example%00.tuist.dev"),
    ])
    func intercept_never_sends_the_credential_to_a_cache_tuist_does_not_operate(
        fullHandle: String?,
        cacheURL: String
    ) async throws {
        // An empty override names no cache.
        Environment.mocked?.variables["TUIST_CACHE_ENDPOINT"] = ""
        var sent: String?
        do {
            sent = try await intercept(authenticationURL: "https://tuist.dev", cacheURL: cacheURL, fullHandle: fullHandle)
            Issue.record("The request went out with \(sent ?? "no authorization")")
        } catch let error as CredentialAcquisitionError {
            #expect(error.underlyingError as? CacheCredentialError == .untrustedCacheNode(URL(string: cacheURL)!))
        }
        #expect(sent == nil)
    }

    @Test(.withMockedEnvironment(), arguments: [
        ("https://tuist.dev", "https://acme.cache.tuist.dev"),
        ("https://canary.tuist.dev", "https://ACME-canary.cache.tuist.dev."),
        ("https://tuist.acme.example", "https://cache.acme.example"),
        ("http://localhost:8080", "http://localhost:8081"),
    ])
    func intercept_sends_the_credential_to_tuist_and_self_hosted_caches(
        authenticationURL: String,
        cacheURL: String
    ) async throws {
        let authorization = try await intercept(authenticationURL: authenticationURL, cacheURL: cacheURL)
        #expect(authorization == "Bearer opaque-token")
    }

    @Test(.withMockedEnvironment())
    func intercept_sends_the_credential_to_the_cache_the_build_names() async throws {
        Environment.mocked?.variables["TUIST_CACHE_ENDPOINT"] = "http://kura.svc.cluster.local:4000"

        let authorization = try await intercept(
            authenticationURL: "https://tuist.dev",
            cacheURL: "http://kura.svc.cluster.local:4000"
        )

        #expect(authorization == "Bearer opaque-token")
    }
}
