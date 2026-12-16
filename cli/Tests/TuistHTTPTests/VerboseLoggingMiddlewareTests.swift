import Foundation
import HTTPTypes
import OpenAPIRuntime
import Testing

import TestCoverageAttribution
@testable import TuistHTTP

@Suite(.coverageAttribution)
struct VerboseLoggingMiddlewareTests {
    @Test func redacts_authorization_header() {
        let headers: HTTPFields = [
            .authorization: "Bearer secret-token-123",
            .contentType: "application/json",
        ]

        let result = VerboseLoggingMiddleware.redactSensitiveHeaders(headers)

        #expect(result.contains("Authorization: [REDACTED]"))
        #expect(!result.contains("secret-token-123"))
        #expect(result.contains("Content-Type: application/json"))
    }

    @Test func redacts_cookie_headers() {
        let headers: HTTPFields = [
            .cookie: "session=abc123",
            .setCookie: "session=xyz789",
        ]

        let result = VerboseLoggingMiddleware.redactSensitiveHeaders(headers)

        #expect(result.contains("Cookie: [REDACTED]"))
        #expect(result.contains("Set-Cookie: [REDACTED]"))
        #expect(!result.contains("abc123"))
        #expect(!result.contains("xyz789"))
    }

    @Test func redacts_custom_sensitive_headers() {
        var headers = HTTPFields()
        headers.append(HTTPField(name: HTTPField.Name("X-API-Key")!, value: "my-api-key"))
        headers.append(HTTPField(name: HTTPField.Name("X-Auth-Token")!, value: "my-auth-token"))
        headers.append(HTTPField(name: HTTPField.Name("X-Access-Token")!, value: "my-access-token"))

        let result = VerboseLoggingMiddleware.redactSensitiveHeaders(headers)

        #expect(result.contains("[REDACTED]"))
        #expect(!result.contains("my-api-key"))
        #expect(!result.contains("my-auth-token"))
        #expect(!result.contains("my-access-token"))
    }

    @Test func preserves_non_sensitive_headers() {
        let headers: HTTPFields = [
            .contentType: "application/json",
            .accept: "text/html",
        ]

        let result = VerboseLoggingMiddleware.redactSensitiveHeaders(headers)

        #expect(result.contains("Content-Type: application/json"))
        #expect(result.contains("Accept: text/html"))
        #expect(!result.contains("[REDACTED]"))
    }

    @Test func handles_empty_headers() {
        let headers = HTTPFields()

        let result = VerboseLoggingMiddleware.redactSensitiveHeaders(headers)

        #expect(result == "[]")
    }

    @Test func redacts_aws_credential_headers() {
        var headers = HTTPFields()
        headers.append(HTTPField(name: HTTPField.Name("X-Amz-Security-Token")!, value: "aws-token"))
        headers.append(HTTPField(name: HTTPField.Name("X-Amz-Credential")!, value: "aws-cred"))

        let result = VerboseLoggingMiddleware.redactSensitiveHeaders(headers)

        #expect(!result.contains("aws-token"))
        #expect(!result.contains("aws-cred"))
        #expect(result.contains("[REDACTED]"))
    }

    @Test func intercept_passes_through_request_and_response() async throws {
        let subject = VerboseLoggingMiddleware()
        let url = URL(string: "https://test.tuist.dev")!
        var request = HTTPRequest(method: .get, scheme: nil, authority: nil, path: "/test")
        request.headerFields[.authorization] = "Bearer secret"
        let response = HTTPResponse(status: 200)

        let (gotResponse, _) = try await subject.intercept(
            request,
            body: nil,
            baseURL: url,
            operationID: "test-op"
        ) { req, body, _ in
            #expect(req.headerFields[.authorization] == "Bearer secret")
            return (response, body)
        }

        #expect(gotResponse.status == response.status)
    }

    @Test func redacts_credentials_in_logged_bodies() {
        let refresh = Data(#"{"access_token":"access-secret","refresh_token":"refresh-secret","expires_in":3600}"#.utf8)

        let logged = VerboseLoggingMiddleware.redacted(.complete(refresh), contentType: "application/json; charset=utf-8")
            .description

        #expect(!logged.contains("access-secret"))
        #expect(!logged.contains("refresh-secret"))
        #expect(logged.contains("3600"))
        let plain = Data("access_token=not-json".utf8)
        #expect(VerboseLoggingMiddleware.redacted(.complete(plain), contentType: "text/plain") == .complete(plain))
    }

    @Test func process_logs_complete_body_when_within_size_limit() async throws {
        let subject = VerboseLoggingMiddleware(maxBodyBytesToLog: 5)
        let body = HTTPBody(Data("hello".utf8))

        let result = try await subject.process(body)

        #expect(result.bodyToLog == .complete(Data("hello".utf8)))
        let bodyForNext = try #require(result.bodyForNext)
        let dataForNext = try await Data(collecting: bodyForNext, upTo: 5)
        #expect(dataForNext == Data("hello".utf8))
    }

    @Test func process_does_not_collect_body_when_it_exceeds_size_limit() async throws {
        let subject = VerboseLoggingMiddleware(maxBodyBytesToLog: 4)
        let body = HTTPBody(Data("hello".utf8))

        let result = try await subject.process(body)

        #expect(result.bodyToLog == .tooManyBytesToLog(5))
        let bodyForNext = try #require(result.bodyForNext)
        #expect(bodyForNext == body)
        let dataForNext = try await Data(collecting: bodyForNext, upTo: 5)
        #expect(dataForNext == Data("hello".utf8))
    }

    @Test func process_does_not_iterate_body_when_it_exceeds_size_limit() async throws {
        let subject = VerboseLoggingMiddleware(maxBodyBytesToLog: 4)
        let body = HTTPBody(
            FailingOnIterationBodySequence(),
            length: .known(5),
            iterationBehavior: .single
        )

        let result = try await subject.process(body)

        #expect(result.bodyToLog == .tooManyBytesToLog(5))
        #expect(result.bodyForNext == body)
    }
}

private struct FailingOnIterationBodySequence: AsyncSequence, Sendable {
    typealias Element = HTTPBody.ByteChunk

    func makeAsyncIterator() -> Iterator {
        Iterator()
    }

    struct Iterator: AsyncIteratorProtocol {
        mutating func next() async throws -> HTTPBody.ByteChunk? {
            throw BodyWasIteratedError()
        }
    }
}

private struct BodyWasIteratedError: Error {}
