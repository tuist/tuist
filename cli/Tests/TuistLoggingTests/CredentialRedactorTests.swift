import FileSystem
import FileSystemTesting
import Foundation
import TestCoverageAttribution
import Testing

@testable import TuistLogging

@Suite(.coverageAttribution)
struct CredentialRedactorTests {
    @Test(arguments: [
        // `tuist runner secret set`
        (#"{"value":"S3CRET"}"#, #"{"value":"[REDACTED]"}"#),
        // `tuist sandbox exec` and `tuist exec`
        (
            #"{"command":"curl -H S3CRET","env":{"DATABASE_URL":"S3CRET"},"id":"1"}"#,
            #"{"command":"curl [REDACTED]","env":{"DATABASE_URL":"[REDACTED]"},"id":"1"}"#
        ),
        (#"{"command":"TOKEN=S3CRET\nmake"}"#, #"{"command":"[REDACTED]"}"#),
        (
            #"{"stdout":"S3CRET","stderr":"S3CRET","exit_code":0}"#,
            #"{"stdout":"[REDACTED]","stderr":"[REDACTED]","exit_code":0}"#
        ),
        // `tuist simulator type`
        (#"{"text":"S3CRET"}"#, #"{"text":"[REDACTED]"}"#),
        (
            #"{"AXLabel":"Name","AXValue":"S3CRET","text":["S3CRET"]}"#,
            #"{"AXLabel":"Name","AXValue":"[REDACTED]","text":["[REDACTED]"]}"#
        ),
        (#"{"dockerfile":"ENV A=S3CRET","log":"S3CRET"}"#, #"{"dockerfile":"[REDACTED]","log":"[REDACTED]"}"#),
        (#"{"close":false,"data":"S3CRET"}"#, #"{"close":false,"data":"[REDACTED]"}"#),
        (
            #"{"request_headers":[{"name":"Authorization","value":"S3CRET"}]}"#,
            #"{"request_headers":[{"name":"Authorization","value":"[REDACTED]"}]}"#
        ),
        (
            #"{"data":{"upload_url":"https://s3.dev/a?X-Amz-Expires=3600&X-Amz-Signature=S3CRET"}}"#,
            #"{"data":{"upload_url":"https://s3.dev/a?X-Amz-Expires=3600&X-Amz-Signature=REDACTED"}}"#
        ),
        // What is not a secret stays, byte for byte.
        (
            #"{"command": "build", "value": 12.5, "data": [1], "env": {}}"#,
            #"{"command": "build", "value": 12.5, "data": [1], "env": {}}"#
        ),
        (#"{"url":"https://tuist.dev/runs?page=2&cache_key=a"}"#, #"{"url":"https://tuist.dev/runs?page=2&cache_key=a"}"#),
    ])
    func redacts_bodies(body: String, expected: String) throws {
        let redacted = CredentialRedactor.redact(Data(body.utf8), contentType: "application/json")

        if body == expected {
            #expect(String(decoding: redacted, as: UTF8.self) == expected)
        } else {
            let object = try JSONSerialization.jsonObject(with: redacted) as? NSDictionary
            #expect(try object == JSONSerialization.jsonObject(with: Data(expected.utf8)) as? NSDictionary)
        }
    }

    @Test(arguments: [
        (
            "PUT https://s3.dev/a%20b?partNumber=1&X-Amz-Credential=S3CRET%2F2026&X-Amz-Security-Token=S3CRET%3D&X-Amz-Signature=S3CRET failed",
            "PUT https://s3.dev/a%20b?partNumber=1&X-Amz-Credential=REDACTED&X-Amz-Security-Token=REDACTED&X-Amz-Signature=REDACTED failed"
        ),
        (
            "'https://a.blob.core.windows.net/c/k?sp=r&se=2026-12-23T00%3A00%3A00Z&sig=S3CRET%2B%3D'",
            "'https://a.blob.core.windows.net/c/k?sp=r&se=2026-12-23T00%3A00%3A00Z&sig=REDACTED'"
        ),
        ("https://p.tuist.app/?tuist_port_token=S3CRET#top", "https://p.tuist.app/?tuist_port_token=REDACTED#top"),
        (
            #""https://s3.dev/a?b=1\u0026X-Amz-Signature=S3CRET\u0026c=2""#,
            #""https://s3.dev/a?b=1\u0026X-Amz-Signature=REDACTED\u0026c=2""#
        ),
        (
            "Client error - operationID: exchangeOIDCToken, operationInput: Input(token: \"S3CRET\",\n request: S3CRET), request: POST /api, baseURL: https://tuist.dev",
            "Client error - operationID: exchangeOIDCToken, operationInput: [REDACTED], request: POST /api, baseURL: https://tuist.dev"
        ),
        ("operationInput: Input(token: S3CRET", "operationInput: [REDACTED]"),
        (
            "Cloning plugin from https://bob:S3CRET@github.com/a/b.git @ 1.0, https://a.dev/@b",
            "Cloning plugin from https://[REDACTED]@github.com/a/b.git @ 1.0, https://a.dev/@b"
        ),
        ("postgres://bob:S3CRET@db/a ssh://git@github.com/a/b", "postgres://[REDACTED]@db/a ssh://git@github.com/a/b"),
        ("https://a.dev/?accessToken=S3CRET&api-key=S3CRET", "https://a.dev/?accessToken=REDACTED&api-key=REDACTED"),
        ("https://tuist.dev/tuist/app?design=1&signing=2", "https://tuist.dev/tuist/app?design=1&signing=2"),
    ])
    func redacts_messages(message: String, expected: String) {
        #expect(CredentialRedactor.redact(message: message) == expected)
    }

    @Test
    func redacts_long_secrets() {
        let secret = String(repeating: "S3CRET", count: 200_000)
        #expect(CredentialRedactor.redact(message: "https://a:\(secret)@b.dev/?sig=\(secret)") ==
            "https://[REDACTED]@b.dev/?sig=REDACTED")
        #expect(CredentialRedactor.redact(message: "operationInput: \(secret), request: a") ==
            "operationInput: [REDACTED], request: a")
    }

    @Test(.inTemporaryDirectory, arguments: [false, true])
    func session_log_records_messages_redacted(isNoora: Bool) async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let logFilePath = directory.appending(component: "logs.txt")
        let handler = isNoora
            ? try Logger.loggerHandlerForNoora(logFilePath: logFilePath)
            : try Logger.defaultLoggerHandler(
                config: LoggingConfig(loggerType: .console, verbose: false),
                logFilePath: logFilePath
            )

        Logger(label: "test", factory: handler).debug("GET https://s3.dev/a?X-Amz-Signature=S3CRET")

        var contents = ""
        for _ in 0 ..< 100 where contents.isEmpty {
            try await Task.sleep(for: .milliseconds(20))
            contents = try String(contentsOfFile: logFilePath.pathString, encoding: .utf8)
        }
        #expect(contents.contains("GET https://s3.dev/a?X-Amz-Signature=REDACTED"))
    }
}
