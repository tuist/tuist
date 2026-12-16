#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif
import Foundation
import Mockable
import OpenAPIRuntime
import Path
import TuistHTTP
#if canImport(XCResultParser)
    import XCResultParser

    /// A run's coverage as the client sends it: measured by `tool` (`llvm-cov` over the test
    /// products, or `xccov`'s report as the fallback), inline as `files` when small, or already in
    /// object storage under `storageKey`, the key the server handed out for the run's id.
    public struct TestRunCoverage: Equatable, Sendable {
        public let tool: String
        /// Whether the run left tests out on purpose.
        public let partial: Bool
        public let files: [XcodeCoverageFile]?
        public let storageKey: String?
        /// The platform the tests ran on (`ios`, `macos`, …).
        public let platform: String?
        /// The project's coverage paths, repository-relative, a `!` in front of an exclusion: the
        /// files the coverage was scoped to, which the server stores the run under. Empty is the
        /// whole repository.
        public let paths: [String]
        /// The key the run's per-test evidence was uploaded under (`createCoverageUpload`'s
        /// `evidence_storage_key`), sent in place of the evidence's paths and scopes; nil when the
        /// evidence goes inline.
        public var evidenceStorageKey: String?

        public init(
            tool: String,
            partial: Bool,
            files: [XcodeCoverageFile]? = nil,
            storageKey: String? = nil,
            platform: String? = nil,
            paths: [String] = [],
            evidenceStorageKey: String? = nil
        ) {
            self.tool = tool
            self.partial = partial
            self.files = files
            self.storageKey = storageKey
            self.platform = platform
            self.paths = paths
            self.evidenceStorageKey = evidenceStorageKey
        }
    }
#endif

enum CoverageUploadServiceError: LocalizedError {
    case unknownError(Int)
    case notFound(String)
    case forbidden(String)
    case unauthorized(String)
    case invalidUploadURL(String)
    case uploadFailed(Int)

    var errorDescription: String? {
        switch self {
        case let .unknownError(statusCode):
            return "The coverage upload request failed with an unknown Tuist response of \(statusCode)."
        case let .forbidden(message), let .notFound(message), let .unauthorized(message):
            return message
        case let .invalidUploadURL(url):
            return "The coverage upload URL is invalid: \(url)"
        case let .uploadFailed(statusCode):
            return "The coverage upload was rejected with status \(statusCode)."
        }
    }
}

@Mockable
public protocol GetCoverageSettingsServicing {
    /// The size, in bytes of the compressed coverage, above which it goes through an upload.
    func inlineThresholdBytes(fullHandle: String, serverURL: URL) async throws -> Int
}

public struct GetCoverageSettingsService: GetCoverageSettingsServicing {
    private let fullHandleService: FullHandleServicing

    public init(fullHandleService: FullHandleServicing = FullHandleService()) {
        self.fullHandleService = fullHandleService
    }

    public func inlineThresholdBytes(fullHandle: String, serverURL: URL) async throws -> Int {
        let client = Client.authenticated(serverURL: serverURL)
        let handles = try fullHandleService.parse(fullHandle)
        let response = try await client.getCoverageSettings(
            .init(path: .init(account_handle: handles.accountHandle, project_handle: handles.projectHandle))
        )
        switch response {
        case let .ok(okResponse):
            switch okResponse.body {
            case let .json(settings): return settings.inline_threshold_bytes
            }
        case let .notFound(notFound):
            switch notFound.body {
            case let .json(error): throw CoverageUploadServiceError.notFound(error.message)
            }
        case let .forbidden(forbidden):
            switch forbidden.body {
            case let .json(error): throw CoverageUploadServiceError.forbidden(error.message)
            }
        case let .unauthorized(unauthorized):
            switch unauthorized.body {
            case let .json(error): throw CoverageUploadServiceError.unauthorized(error.message)
            }
        case let .undocumented(statusCode: statusCode, _):
            throw CoverageUploadServiceError.unknownError(statusCode)
        }
    }
}

@Mockable
public protocol CreateCoverageUploadServicing {
    /// Where to PUT the compressed coverage of the run the client is about to create with `testRunId`.
    func createCoverageUpload(
        fullHandle: String,
        serverURL: URL,
        testRunId: String
    ) async throws -> (storageKey: String, uploadURL: URL)

    /// Where to PUT the per-test coverage evidence of the run the client is about to create with
    /// `testRunId`, as DEFLATE-compressed NDJSON; nil from a server that predates evidence uploads.
    func createEvidenceUpload(
        fullHandle: String,
        serverURL: URL,
        testRunId: String
    ) async throws -> (storageKey: String, uploadURL: URL)?
}

public struct CreateCoverageUploadService: CreateCoverageUploadServicing {
    private let fullHandleService: FullHandleServicing

    public init(fullHandleService: FullHandleServicing = FullHandleService()) {
        self.fullHandleService = fullHandleService
    }

    public func createCoverageUpload(
        fullHandle: String,
        serverURL: URL,
        testRunId: String
    ) async throws -> (storageKey: String, uploadURL: URL) {
        let upload = try await coverageUpload(fullHandle: fullHandle, serverURL: serverURL, testRunId: testRunId)
        guard let url = URL(string: upload.upload_url) else {
            throw CoverageUploadServiceError.invalidUploadURL(upload.upload_url)
        }
        return (storageKey: upload.storage_key, uploadURL: url)
    }

    public func createEvidenceUpload(
        fullHandle: String,
        serverURL: URL,
        testRunId: String
    ) async throws -> (storageKey: String, uploadURL: URL)? {
        let upload = try await coverageUpload(fullHandle: fullHandle, serverURL: serverURL, testRunId: testRunId)
        guard let key = upload.evidence_storage_key, let uploadURL = upload.evidence_upload_url else { return nil }
        guard let url = URL(string: uploadURL) else { throw CoverageUploadServiceError.invalidUploadURL(uploadURL) }
        return (storageKey: key, uploadURL: url)
    }

    private func coverageUpload(
        fullHandle: String,
        serverURL: URL,
        testRunId: String
    ) async throws -> Operations.createCoverageUpload.Output.Ok.Body.jsonPayload {
        let client = Client.authenticated(serverURL: serverURL)
        let handles = try fullHandleService.parse(fullHandle)
        let response = try await client.createCoverageUpload(
            .init(
                path: .init(account_handle: handles.accountHandle, project_handle: handles.projectHandle),
                body: .json(.init(test_run_id: testRunId))
            )
        )
        switch response {
        case let .ok(okResponse):
            switch okResponse.body {
            case let .json(upload):
                return upload
            }
        case let .notFound(notFound):
            switch notFound.body {
            case let .json(error): throw CoverageUploadServiceError.notFound(error.message)
            }
        case let .forbidden(forbidden):
            switch forbidden.body {
            case let .json(error): throw CoverageUploadServiceError.forbidden(error.message)
            }
        case let .unauthorized(unauthorized):
            switch unauthorized.body {
            case let .json(error): throw CoverageUploadServiceError.unauthorized(error.message)
            }
        case let .undocumented(statusCode: statusCode, _):
            throw CoverageUploadServiceError.unknownError(statusCode)
        }
    }
}

@Mockable
public protocol CoverageFileUploading {
    /// PUTs the file to the signed URL, streaming it from disk.
    func upload(file: AbsolutePath, to url: URL) async throws
}

public struct CoverageFileUploader: CoverageFileUploading {
    private let transfer: RetryingURLTransfer

    public init(urlSession: URLSession = .tuistLargeTransfer, retryProvider: RetryProviding = RetryProvider()) {
        transfer = RetryingURLTransfer(urlSession: urlSession, retryProvider: retryProvider)
    }

    public func upload(file: AbsolutePath, to url: URL) async throws {
        var request = URLRequest(url: url)
        request.httpMethod = "PUT"
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        let (_, response) = try await transfer.upload(request, fromFile: URL(fileURLWithPath: file.pathString))
        guard let http = response as? HTTPURLResponse, (200 ..< 300).contains(http.statusCode) else {
            throw CoverageUploadServiceError.uploadFailed((response as? HTTPURLResponse)?.statusCode ?? -1)
        }
    }
}
