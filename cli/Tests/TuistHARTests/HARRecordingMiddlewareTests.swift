import FileSystem
import FileSystemTesting
import Foundation
import HTTPTypes
import OpenAPIRuntime
import Path
import Testing

import TestCoverageAttribution
@testable import TuistHAR

@Suite(.coverageAttribution)
struct HARRecordingMiddlewareTests {
    @Test(.inTemporaryDirectory)
    func intercept_recordsResponseInDetachedTask() async throws {
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let harFilePath = temporaryDirectory.appending(component: "network.har")
        let recorder = HARRecorder(filePath: harFilePath)
        let subject = HARRecordingMiddleware()
        var request = HTTPRequest(method: .post, scheme: nil, authority: nil, path: "/v1/projects?filter=owned")
        request.headerFields[.contentType] = "application/json"
        let responseBody = Data(#"{"ok":true}"#.utf8)

        try await HARRecorder.$current.withValue(recorder) {
            let (response, bodyForNext) = try await subject.intercept(
                request,
                body: HTTPBody(Data(#"{"name":"tuist"}"#.utf8)),
                baseURL: URL(string: "https://api.example.com")!,
                operationID: "createProject"
            ) { _, _, _ in
                var response = HTTPResponse(status: 201)
                response.headerFields[.contentType] = "application/json"
                return (response, HTTPBody(responseBody))
            }

            #expect(response.status.code == 201)
            let body = try #require(bodyForNext)
            let bodyData = try await Data(collecting: body, upTo: responseBody.count)
            #expect(bodyData == responseBody)

            let entries = try await waitForEntries(recorder, count: 1)
            #expect(entries.count == 1)
            #expect(entries[0].request.method == "POST")
            #expect(entries[0].request.url == "https://api.example.com/v1/projects?filter=owned")
            #expect(entries[0].response.status == 201)

            await recorder.finish()
        }

        let data = try Data(contentsOf: URL(fileURLWithPath: harFilePath.pathString))
        let log = try HAR.decode(from: data)
        #expect(log.entries.count == 1)
    }

    @Test
    func intercept_recordsErrorBeforeThrowing() async throws {
        struct TestError: Error {}

        let recorder = HARRecorder(filePath: nil)
        let subject = HARRecordingMiddleware()
        let request = HTTPRequest(method: .get, scheme: nil, authority: nil, path: "/v1/projects")

        await #expect(throws: TestError.self) {
            try await HARRecorder.$current.withValue(recorder) {
                try await subject.intercept(
                    request,
                    body: nil,
                    baseURL: URL(string: "https://api.example.com")!,
                    operationID: "listProjects"
                ) { _, _, _ in
                    throw TestError()
                }
            }
        }

        let entries = await recorder.getEntries()
        #expect(entries.count == 1)
        #expect(entries[0].request.method == "GET")
        #expect(entries[0].request.url == "https://api.example.com/v1/projects")
        #expect(entries[0].response.status == 0)
    }

    /// The session archive that carries `network.har` is readable by everyone who can read the run.
    @Test(.inTemporaryDirectory)
    func intercept_redactsCredentialsInBodies() async throws {
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let harFilePath = temporaryDirectory.appending(component: "network.har")
        let recorder = HARRecorder(filePath: harFilePath)
        let refresh = Self.credentialExchanges[0]
        let exchanges = Self.credentialExchanges

        try await HARRecorder.$current.withValue(recorder) {
            for exchange in exchanges {
                try await record(exchange)
            }
            _ = try await waitForEntries(recorder, count: exchanges.count)
            await recorder.finish()
        }

        let har = try String(contentsOf: URL(fileURLWithPath: harFilePath.pathString), encoding: .utf8)
        for secret in (1 ... 15).map({ "secret-\($0)" }) {
            #expect(!har.contains(secret), "network.har holds \(secret)")
        }
        let entries = try HAR.decode(from: Data(har.utf8)).entries
        let refreshEntry = try #require(entries.first { $0.request.url.hasSuffix(refresh.path) })
        let body = try JSONSerialization.jsonObject(with: Data(try #require(refreshEntry.response.content.text).utf8))
        let fields = try #require(body as? [String: Any])
        #expect(fields["access_token"] as? String == "[REDACTED]")
        #expect((fields["user"] as? [String: Any])?["handle"] as? String == "tuist")
        #expect(refreshEntry.response.content.size == refresh.response.utf8.count)
        let form = try #require(entries.first { $0.request.url.hasSuffix("/oauth2/token") })
        #expect(form.request.postData?.text == "grant_type=refresh_token&refresh_token=%5BREDACTED%5D&client_id=cli")
    }

    /// As `RefreshAuthTokenService` and `ExchangeOIDCTokenService` send them through `Client.unauthenticated`.
    private static let credentialExchanges = [
        Exchange(
            path: "/api/auth/refresh_token",
            request: #"{"refresh_token":"refresh-secret-1"}"#,
            response: #"{"access_token":"access-secret-2","refresh_token":"refresh-secret-3","user":{"handle":"tuist"}}"#
        ),
        Exchange(
            path: "/api/auth/oidc/token",
            request: #"{"token":"oidc-secret-4","account_handle":"tuist"}"#,
            response: #"{"access_token":"account-secret-5","expires_in":3600}"#
        ),
        Exchange(
            path: "/api/accounts/tuist/tokens",
            request: #"{"scopes":["ci"],"name":"ci"}"#,
            response: #"{"id":"0a1b","token":"tuist_secret-6","items":[{"orb_token":"orb-secret-7","empty_token":null}]}"#
        ),
        Exchange(
            path: "/oauth2/token",
            request: "grant_type=refresh_token&refresh_token=form-secret-8&client_id=cli",
            response: "{}",
            contentType: "application/x-www-form-urlencoded"
        ),
        Exchange(
            path: "/api/auth",
            request: #"{"email":"dev@example.test","password":"password-secret-9"}"#,
            response: #"{"access_token":"login-secret-10","refresh_token":"login-secret-11"}"#,
            responseContentType: nil
        ),
        Exchange(
            path: "/api/accounts/tuist/environments",
            request: #"{"name":"agents","anthropic_api_key":"sk-ant-secret-12"}"#,
            response: #"{"id":"env"}"#
        ),
        Exchange(
            path: "/api/runners/shell_sessions",
            request: "{}",
            response: #"{"url":"wss://runner.tuist.dev","websocket_protocol":"shell-secret-13"}"#
        ),
        Exchange(
            path: "/api/sandboxes/sandbox/ports",
            request: #"{"port":3000}"#,
            response: #"{"access_url":"https://port.tuist.run/?tuist_port_token=port-secret-14","access_token":"port-secret-15"}"#
        ),
    ]

    private struct Exchange {
        let path: String
        let request: String
        let response: String
        var contentType = "application/json"
        var responseContentType: String? = "application/json; charset=utf-8"
    }

    private func record(_ exchange: Exchange) async throws {
        var request = HTTPRequest(method: .post, scheme: nil, authority: nil, path: exchange.path)
        request.headerFields[.contentType] = exchange.contentType
        _ = try await HARRecordingMiddleware().intercept(
            request,
            body: HTTPBody(Data(exchange.request.utf8)),
            baseURL: URL(string: "https://tuist.dev")!,
            operationID: exchange.path
        ) { _, _, _ in
            var response = HTTPResponse(status: 200)
            if let contentType = exchange.responseContentType {
                response.headerFields[.contentType] = contentType
            }
            return (response, HTTPBody(Data(exchange.response.utf8)))
        }
    }

    private func waitForEntries(_ recorder: HARRecorder, count: Int) async throws -> [HAR.Entry] {
        for _ in 0 ..< 100 {
            let entries = await recorder.getEntries()
            if entries.count >= count {
                return entries
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        return await recorder.getEntries()
    }
}
