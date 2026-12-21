import Foundation
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif
import Mockable
import OpenAPIRuntime
import TuistHTTP

public typealias ServerRemoteBuildRequest = Operations.createRemoteBuild.Input.Body.jsonPayload
public typealias ServerRemoteBuild = Operations.getRemoteBuild.Output.Ok.Body.jsonPayload
public typealias ServerRunnerJob = Operations.getRunnerJob.Output.Ok.Body.jsonPayload
public typealias ServerRunnerJobLogLine = Operations.listRunnerJobLogs.Output.Ok.Body.jsonPayload.linesPayloadPayload
public typealias ServerRunnerSecret = Operations.listRunnerSecrets.Output.Ok.Body.jsonPayload.secretsPayloadPayload

public enum RemoteBuildsServiceError: LocalizedError, Equatable {
    case refused(String)
    case notFound(String)
    case unavailable(String)
    case limited
    case unknownError(Int)

    public var errorDescription: String? {
        switch self {
        case let .refused(message), let .notFound(message), let .unavailable(message): message
        case .limited: "Tuist is limiting requests from this account. Try again in a minute."
        case let .unknownError(statusCode): "Tuist answered the remote build request with an unexpected status \(statusCode)."
        }
    }
}

/// Remote Apple builds and tests (`/api/accounts/:account_handle/runners/remote-builds`) and the runner jobs they run as.
@Mockable
public protocol RemoteBuildsServicing: Sendable {
    /// Uploads the commit's bundle and the working-tree patch against it, and returns their source ID.
    func uploadSource(accountHandle: String, serverURL: URL, bundle: URL, patch: URL) async throws -> String
    func createRemoteBuild(accountHandle: String, serverURL: URL, request: ServerRemoteBuildRequest) async throws
        -> Int
    func getRemoteBuild(accountHandle: String, serverURL: URL, jobID: Int) async throws -> ServerRemoteBuild
    func getRunnerJob(accountHandle: String, serverURL: URL, jobID: Int) async throws -> ServerRunnerJob
    func cancelRunnerJob(accountHandle: String, serverURL: URL, jobID: Int) async throws
    func listRunnerJobLogs(accountHandle: String, serverURL: URL, jobID: Int, offset: Int) async throws
        -> [ServerRunnerJobLogLine]
    /// The account's build secrets, which jobs receive as environment variables. Their values never come back.
    func listRunnerSecrets(accountHandle: String, serverURL: URL) async throws -> [ServerRunnerSecret]
    func putRunnerSecret(accountHandle: String, serverURL: URL, name: String, value: String) async throws
    func deleteRunnerSecret(accountHandle: String, serverURL: URL, name: String) async throws
}

public struct RemoteBuildsService: RemoteBuildsServicing {
    public init() {}

    public func uploadSource(accountHandle: String, serverURL: URL, bundle: URL, patch: URL) async throws -> String {
        let response = try await send {
            try await Client.authenticated(serverURL: serverURL)
                .createRemoteBuildSource(.init(path: .init(account_handle: accountHandle)))
        }
        switch response {
        case let .created(value):
            let source = try value.body.json
            try await upload(bundle, to: source.bundle_upload_url, what: "the commit")
            try await upload(patch, to: source.upload_url, what: "the local changes")
            return source.source_id
        case let .forbidden(value): throw RemoteBuildsServiceError.refused(try value.body.json.message)
        case let .notFound(value): throw RemoteBuildsServiceError.notFound(try value.body.json.message)
        case .tooManyRequests: throw RemoteBuildsServiceError.limited
        case let .undocumented(statusCode, _): throw RemoteBuildsServiceError.unknownError(statusCode)
        }
    }

    public func createRemoteBuild(accountHandle: String, serverURL: URL, request: ServerRemoteBuildRequest) async throws
        -> Int
    {
        let response = try await send {
            try await Client.authenticated(serverURL: serverURL)
                .createRemoteBuild(.init(path: .init(account_handle: accountHandle), body: .json(request)))
        }
        switch response {
        case let .created(value): return try value.body.json.workflow_job_id
        case let .ok(value): return try value.body.json.workflow_job_id
        case let .badRequest(value): throw RemoteBuildsServiceError.refused(try value.body.json.message)
        case let .forbidden(value): throw RemoteBuildsServiceError.refused(try value.body.json.message)
        case let .notFound(value): throw RemoteBuildsServiceError.notFound(try value.body.json.message)
        case let .unprocessableContent(value): throw RemoteBuildsServiceError.refused(try value.body.json.message)
        case let .serviceUnavailable(value): throw RemoteBuildsServiceError.unavailable(try value.body.json.message)
        case let .code402(value): throw RemoteBuildsServiceError.refused(try value.body.json.message)
        case .tooManyRequests: throw RemoteBuildsServiceError.limited
        case let .undocumented(statusCode, _): throw RemoteBuildsServiceError.unknownError(statusCode)
        }
    }

    public func getRemoteBuild(accountHandle: String, serverURL: URL, jobID: Int) async throws -> ServerRemoteBuild {
        let response = try await send {
            try await Client.authenticated(serverURL: serverURL)
                .getRemoteBuild(.init(path: .init(account_handle: accountHandle, workflow_job_id: jobID)))
        }
        switch response {
        case let .ok(value): return try value.body.json
        case let .forbidden(value): throw RemoteBuildsServiceError.refused(try value.body.json.message)
        case let .notFound(value): throw RemoteBuildsServiceError.notFound(try value.body.json.message)
        case .tooManyRequests: throw RemoteBuildsServiceError.limited
        case let .undocumented(statusCode, _): throw RemoteBuildsServiceError.unknownError(statusCode)
        }
    }

    public func getRunnerJob(accountHandle: String, serverURL: URL, jobID: Int) async throws -> ServerRunnerJob {
        let response = try await send {
            try await Client.authenticated(serverURL: serverURL)
                .getRunnerJob(.init(path: .init(account_handle: accountHandle, workflow_job_id: jobID)))
        }
        switch response {
        case let .ok(value): return try value.body.json
        case let .forbidden(value): throw RemoteBuildsServiceError.refused(try value.body.json.message)
        case let .notFound(value): throw RemoteBuildsServiceError.notFound(try value.body.json.message)
        case .tooManyRequests: throw RemoteBuildsServiceError.limited
        case let .undocumented(statusCode, _): throw RemoteBuildsServiceError.unknownError(statusCode)
        }
    }

    public func cancelRunnerJob(accountHandle: String, serverURL: URL, jobID: Int) async throws {
        let response = try await send {
            try await Client.authenticated(serverURL: serverURL)
                .cancelRunnerJob(.init(path: .init(account_handle: accountHandle, workflow_job_id: jobID)))
        }
        switch response {
        case .ok: return
        case let .forbidden(value): throw RemoteBuildsServiceError.refused(try value.body.json.message)
        case let .notFound(value): throw RemoteBuildsServiceError.notFound(try value.body.json.message)
        case .tooManyRequests: throw RemoteBuildsServiceError.limited
        case let .undocumented(statusCode, _): throw RemoteBuildsServiceError.unknownError(statusCode)
        }
    }

    public func listRunnerJobLogs(accountHandle: String, serverURL: URL, jobID: Int, offset: Int) async throws
        -> [ServerRunnerJobLogLine]
    {
        let response = try await send {
            try await Client.authenticated(serverURL: serverURL).listRunnerJobLogs(.init(
                path: .init(account_handle: accountHandle, workflow_job_id: jobID),
                query: .init(offset: offset, limit: 500)
            ))
        }
        switch response {
        case let .ok(value): return try value.body.json.lines
        case let .forbidden(value): throw RemoteBuildsServiceError.refused(try value.body.json.message)
        case let .notFound(value): throw RemoteBuildsServiceError.notFound(try value.body.json.message)
        case .tooManyRequests: throw RemoteBuildsServiceError.limited
        case let .undocumented(statusCode, _): throw RemoteBuildsServiceError.unknownError(statusCode)
        }
    }

    public func listRunnerSecrets(accountHandle: String, serverURL: URL) async throws -> [ServerRunnerSecret] {
        let response = try await send {
            try await Client.authenticated(serverURL: serverURL)
                .listRunnerSecrets(.init(path: .init(account_handle: accountHandle)))
        }
        switch response {
        case let .ok(value): return try value.body.json.secrets
        case let .forbidden(value): throw RemoteBuildsServiceError.refused(try value.body.json.message)
        case let .notFound(value): throw RemoteBuildsServiceError.notFound(try value.body.json.message)
        case .tooManyRequests: throw RemoteBuildsServiceError.limited
        case let .undocumented(statusCode, _): throw RemoteBuildsServiceError.unknownError(statusCode)
        }
    }

    public func putRunnerSecret(accountHandle: String, serverURL: URL, name: String, value: String) async throws {
        let response = try await send {
            try await Client.authenticated(serverURL: serverURL).putRunnerSecret(.init(
                path: .init(account_handle: accountHandle, name: name),
                body: .json(.init(value: value))
            ))
        }
        switch response {
        case .ok: return
        case let .forbidden(value): throw RemoteBuildsServiceError.refused(try value.body.json.message)
        case let .notFound(value): throw RemoteBuildsServiceError.notFound(try value.body.json.message)
        case let .unprocessableContent(value): throw RemoteBuildsServiceError.refused(try value.body.json.message)
        case .tooManyRequests: throw RemoteBuildsServiceError.limited
        case let .undocumented(statusCode, _): throw RemoteBuildsServiceError.unknownError(statusCode)
        }
    }

    public func deleteRunnerSecret(accountHandle: String, serverURL: URL, name: String) async throws {
        let response = try await send {
            try await Client.authenticated(serverURL: serverURL)
                .deleteRunnerSecret(.init(path: .init(account_handle: accountHandle, name: name)))
        }
        switch response {
        case .noContent: return
        case let .forbidden(value): throw RemoteBuildsServiceError.refused(try value.body.json.message)
        case let .notFound(value): throw RemoteBuildsServiceError.notFound(try value.body.json.message)
        case .tooManyRequests: throw RemoteBuildsServiceError.limited
        case let .undocumented(statusCode, _): throw RemoteBuildsServiceError.unknownError(statusCode)
        }
    }

    private func upload(_ file: URL, to url: String, what: String) async throws {
        guard let uploadURL = URL(string: url) else {
            throw RemoteBuildsServiceError.refused("Tuist answered an upload URL that is not valid.")
        }
        var request = URLRequest(url: uploadURL)
        request.httpMethod = "PUT"
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        request.addAzureBlobTypeHeaderIfNeeded()
        let (_, put) = try await RetryingURLTransfer(urlSession: .tuistLargeTransfer).upload(request, fromFile: file)
        let statusCode = (put as? HTTPURLResponse)?.statusCode ?? -1
        guard (200 ..< 300).contains(statusCode) else {
            throw RemoteBuildsServiceError.refused("Uploading \(what) failed with status \(statusCode).")
        }
    }

    /// A proxy's error page in front of Tuist fails the generated client's decoding; report its status instead.
    private func send<Output>(_ operation: () async throws -> Output) async throws -> Output {
        do {
            return try await operation()
        } catch let error as ClientError {
            guard let statusCode = error.response?.status.code, statusCode >= 400 else { throw error }
            throw RemoteBuildsServiceError.unknownError(statusCode)
        }
    }
}
