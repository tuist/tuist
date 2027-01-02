import Foundation
import Mockable
import Testing
import TuistEnvironment
import TuistTesting

import TestCoverageAttribution
@testable import TuistServer

@Suite(.coverageAttribution)
struct RefreshOAuthTokenServiceTests {
    private let serverURL = URL(string: "https://tuist.dev")!
    private let serverEnvironmentService = MockServerEnvironmentServicing()

    init() {
        given(serverEnvironmentService).oauthClientId().willReturn("client-id")
    }

    @Test(.withMockedEnvironment()) func refreshTokens_uses_the_oauth_refresh_token_grant() async throws {
        // Given
        let requests = RequestRecorder()
        let subject = RefreshOAuthTokenService(serverEnvironmentService: serverEnvironmentService) { request in
            requests.record(request)
            return Self.response(
                statusCode: 200,
                json: ["access_token": "new-access-token", "refresh_token": "new-refresh-token"]
            )
        }

        // When
        let got = try await subject.refreshTokens(serverURL: serverURL, refreshToken: "refresh-token")

        // Then
        #expect(got.accessToken == "new-access-token")
        #expect(got.refreshToken == "new-refresh-token")
        let request = try #require(requests.requests.first)
        #expect(request.url?.absoluteString == "https://tuist.dev/oauth2/token")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/x-www-form-urlencoded")
        #expect(request.value(forHTTPHeaderField: "X-Tuist-Identity") == "user-v1")
        let body = try #require(request.httpBody.flatMap { String(data: $0, encoding: .utf8) })
        #expect(
            Set(body.components(separatedBy: "&")) ==
                ["grant_type=refresh_token", "refresh_token=refresh-token", "client_id=client-id"]
        )
    }

    @Test(.withMockedEnvironment(), arguments: [true, false])
    func refreshTokens_uses_the_client_of_matching_credentials(matchingToken: Bool) async throws {
        let store = MockServerCredentialsStoring()
        given(store).read(serverURL: .value(serverURL)).willReturn(
            .test(refreshToken: matchingToken ? "refresh-token" : "another-token", oauthClientID: "self-hosted-client")
        )
        let requests = RequestRecorder()
        let subject = RefreshOAuthTokenService(serverEnvironmentService: serverEnvironmentService) { request in
            requests.record(request)
            return Self.response(
                statusCode: 200,
                json: ["access_token": "new-access-token", "refresh_token": "new-refresh-token"]
            )
        }

        _ = try await ServerCredentialsStore.$current.withValue(store) {
            try await subject.refreshTokens(serverURL: serverURL, refreshToken: "refresh-token")
        }

        let request = try #require(requests.requests.first)
        let body = try #require(request.httpBody.flatMap { String(data: $0, encoding: .utf8) })
        #expect(body.contains("client_id=\(matchingToken ? "self-hosted-client" : "client-id")"))
    }

    @Test(.withMockedEnvironment()) func refreshTokens_maps_invalid_grant_to_unauthorized() async throws {
        let subject = RefreshOAuthTokenService(serverEnvironmentService: serverEnvironmentService) { _ in
            Self.response(
                statusCode: 400,
                json: ["error": "invalid_grant", "error_description": "Given refresh token is invalid, revoked, or expired."]
            )
        }

        await #expect(throws: RefreshAuthTokenServiceError.unauthorized("Given refresh token is invalid, revoked, or expired.")) {
            try await subject.refreshTokens(serverURL: serverURL, refreshToken: "refresh-token")
        }
    }

    @Test(.withMockedEnvironment()) func refreshTokens_maps_a_response_without_tokens_to_unauthorized() async throws {
        let subject = RefreshOAuthTokenService(serverEnvironmentService: serverEnvironmentService) { _ in
            Self.response(statusCode: 200, json: ["expires_in": "86399", "token_type": "bearer"])
        }

        await #expect(throws: RefreshAuthTokenServiceError.unauthorized("The refresh token is expired or invalid")) {
            try await subject.refreshTokens(serverURL: serverURL, refreshToken: "refresh-token")
        }
    }

    @Test(.withMockedEnvironment()) func refreshTokens_reports_a_non_json_success_as_unknown() async throws {
        let subject = RefreshOAuthTokenService(serverEnvironmentService: serverEnvironmentService) { _ in
            (
                Data("<html></html>".utf8),
                HTTPURLResponse(
                    url: URL(string: "https://tuist.dev/oauth2/token")!,
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: nil
                )!
            )
        }

        await #expect(throws: RefreshAuthTokenServiceError.unknownError(200)) {
            try await subject.refreshTokens(serverURL: serverURL, refreshToken: "refresh-token")
        }
    }

    @Test(.withMockedEnvironment()) func refreshTokens_maps_unauthorized_client_to_unauthorized() async throws {
        let subject = RefreshOAuthTokenService(serverEnvironmentService: serverEnvironmentService) { _ in
            Self.response(statusCode: 401, json: ["error": "invalid_client", "error_description": "Invalid client."])
        }

        await #expect(throws: RefreshAuthTokenServiceError.unauthorized("Invalid client.")) {
            try await subject.refreshTokens(serverURL: serverURL, refreshToken: "refresh-token")
        }
    }

    @Test(.withMockedEnvironment()) func refreshTokens_maps_other_bad_requests_to_bad_request() async throws {
        let subject = RefreshOAuthTokenService(serverEnvironmentService: serverEnvironmentService) { _ in
            Self.response(statusCode: 400, json: ["error": "invalid_request"])
        }

        await #expect(throws: RefreshAuthTokenServiceError.badRequest) {
            try await subject.refreshTokens(serverURL: serverURL, refreshToken: "refresh-token")
        }
    }

    @Test(.withMockedEnvironment()) func refreshTokens_reports_server_errors_as_transient_once_retries_run_out() async throws {
        try withoutRetryDelay()
        let requests = RequestRecorder()
        let subject = RefreshOAuthTokenService(serverEnvironmentService: serverEnvironmentService) { request in
            requests.record(request)
            return Self.response(statusCode: 503, json: [:])
        }

        do {
            _ = try await subject.refreshTokens(serverURL: serverURL, refreshToken: "refresh-token")
            Issue.record("Expected the refresh to fail")
        } catch {
            #expect(error as? RefreshAuthTokenServiceError == .unknownError(503))
            #expect(ServerErrorClassifier.isTransient(error))
        }
        #expect(requests.requests.count == 5)
    }

    @Test(.withMockedEnvironment()) func refreshTokens_sends_the_refresh_again_after_a_transient_failure() async throws {
        try withoutRetryDelay()
        let requests = RequestRecorder()
        let subject = RefreshOAuthTokenService(serverEnvironmentService: serverEnvironmentService) { request in
            requests.record(request)
            switch requests.requests.count {
            case 1: return Self.response(statusCode: 502, json: [:])
            case 2: throw URLError(.networkConnectionLost)
            default:
                return Self.response(
                    statusCode: 200,
                    json: ["access_token": "new-access-token", "refresh_token": "new-refresh-token"]
                )
            }
        }

        let got = try await subject.refreshTokens(serverURL: serverURL, refreshToken: "refresh-token")

        #expect(got.refreshToken == "new-refresh-token")
        #expect(requests.requests.count == 3)
        #expect(Set(requests.requests.map(\.httpBody)).count == 1)
    }

    @Test(.withMockedEnvironment(), arguments: [
        (400, ["error": "invalid_grant", "error_description": "Revoked."], RefreshAuthTokenServiceError.unauthorized("Revoked.")),
        (401, ["error": "invalid_client", "error_description": "Invalid client."], .unauthorized("Invalid client.")),
        (400, ["error": "invalid_request"], .badRequest),
        (200, ["token_type": "bearer"], .unauthorized("The refresh token is expired or invalid")),
    ])
    func refreshTokens_does_not_send_a_rejected_refresh_again(
        statusCode: Int,
        json: [String: String],
        expected: RefreshAuthTokenServiceError
    ) async throws {
        try withoutRetryDelay()
        let requests = RequestRecorder()
        let subject = RefreshOAuthTokenService(serverEnvironmentService: serverEnvironmentService) { request in
            requests.record(request)
            return Self.response(statusCode: statusCode, json: json)
        }

        await #expect(throws: expected) {
            try await subject.refreshTokens(serverURL: serverURL, refreshToken: "refresh-token")
        }
        #expect(requests.requests.count == 1)
    }

    private func withoutRetryDelay() throws {
        let environment = try #require(Environment.mocked)
        environment.variables["TUIST_HTTP_RETRY_BASE_DELAY_IN_MILLISECONDS"] = "0"
    }

    private static func response(statusCode: Int, json: [String: String]) -> (Data, URLResponse) {
        let data = try! JSONSerialization.data(withJSONObject: json) // swiftlint:disable:this force_try
        let response = HTTPURLResponse(
            url: URL(string: "https://tuist.dev/oauth2/token")!,
            statusCode: statusCode,
            httpVersion: nil,
            headerFields: ["Content-Type": "application/json"]
        )!
        return (data, response)
    }
}

private final class RequestRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var _requests: [URLRequest] = []

    var requests: [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return _requests
    }

    func record(_ request: URLRequest) {
        lock.lock()
        defer { lock.unlock() }
        _requests.append(request)
    }
}
