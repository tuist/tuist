#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif
import Foundation
import HTTPTypes
import Mockable
import OpenAPIRuntime
import TuistHTTP

/// A commit whose files the server doesn't know: the commits it may take them as a diff from
/// (nearest first) and where to PUT them.
public struct MissingCommitFiles: Equatable, Sendable {
    public let sha: String
    public let bases: [String]
    public let storageKey: String
    public let uploadURL: URL

    public init(sha: String, bases: [String], storageKey: String, uploadURL: URL) {
        self.sha = sha
        self.bases = bases
        self.storageKey = storageKey
        self.uploadURL = uploadURL
    }
}

/// What `findMissingGitHistory` answers: the commits the graph lacks, and whether it lacks the files
/// of the commit the client named, or has them still being written (`pendingFiles`).
public struct MissingGitHistory: Equatable, Sendable {
    public let missingCommits: [String]
    public let missingFiles: [MissingCommitFiles]
    public let pendingFiles: [String]

    public init(missingCommits: [String], missingFiles: [MissingCommitFiles], pendingFiles: [String]) {
        self.missingCommits = missingCommits
        self.missingFiles = missingFiles
        self.pendingFiles = pendingFiles
    }
}

/// What `findMissingCommitFiles` answers.
public struct MissingCommitFilesResult: Equatable, Sendable {
    public let missing: [MissingCommitFiles]
    /// Uploaded already, but the server is still writing them.
    public let pending: [String]

    public init(missing: [MissingCommitFiles], pending: [String]) {
        self.missing = missing
        self.pending = pending
    }
}

/// The upload a commit's files went to, as the request that stores them names it.
public struct GitCommitFilesReference: Equatable, Sendable {
    public let sha: String
    public let storageKey: String
    /// The commit the upload is a diff from, nil for the whole tree.
    public let baseSHA: String?

    public init(sha: String, storageKey: String, baseSHA: String?) {
        self.sha = sha
        self.storageKey = storageKey
        self.baseSHA = baseSHA
    }
}

enum CommitFilesServiceError: LocalizedError, Equatable {
    /// The server predates the endpoint.
    case notFound
    case invalidUploadURL(String)
    case uploadFailed(Int)
    case failed(Int, String?)

    var errorDescription: String? {
        switch self {
        case .notFound:
            return "The server doesn't take commit files this way."
        case let .invalidUploadURL(url):
            return "The server returned an invalid upload URL: \(url)."
        case let .uploadFailed(statusCode):
            return "The commit's files upload failed with status \(statusCode)."
        case let .failed(statusCode, message):
            return message ?? "The Git history request failed with an unknown Tuist response of \(statusCode)."
        }
    }
}

extension Error {
    /// Whether the server answered 404, which a server without the endpoint does with whatever body
    /// its router renders, so the status is read whether or not the body decoded.
    public var isCommitFilesEndpointMissing: Bool {
        if let error = self as? CommitFilesServiceError { return error == .notFound }
        if let error = self as? ClientError { return error.response?.status.code == 404 }
        return false
    }
}

private func missingCommitFiles(sha: String, bases: [String], storageKey: String, uploadURL: String) throws
    -> MissingCommitFiles
{
    guard let url = URL(string: uploadURL) else { throw CommitFilesServiceError.invalidUploadURL(uploadURL) }
    return MissingCommitFiles(sha: sha, bases: bases, storageKey: storageKey, uploadURL: url)
}

@Mockable
public protocol FindMissingGitHistoryServicing {
    /// Which of `shas` the commit graph lacks and, for `filesSHA` (with its parents, for a commit the
    /// graph may not have yet), whether the server lacks its files. Throws an error whose
    /// `isCommitFilesEndpointMissing` is true against a server without the endpoint.
    func findMissingGitHistory(
        fullHandle: String,
        serverURL: URL,
        repositoryURL: String,
        shas: [String],
        filesSHA: String,
        parentSHAs: [String]
    ) async throws -> MissingGitHistory
}

public struct FindMissingGitHistoryService: FindMissingGitHistoryServicing {
    private let fullHandleService: FullHandleServicing

    public init(fullHandleService: FullHandleServicing = FullHandleService()) {
        self.fullHandleService = fullHandleService
    }

    public func findMissingGitHistory(
        fullHandle: String,
        serverURL: URL,
        repositoryURL: String,
        shas: [String],
        filesSHA: String,
        parentSHAs: [String]
    ) async throws -> MissingGitHistory {
        let client = Client.authenticated(serverURL: serverURL)
        let handles = try fullHandleService.parse(fullHandle)
        let response = try await client.findMissingGitHistory(
            .init(
                path: .init(account_handle: handles.accountHandle, project_handle: handles.projectHandle),
                body: .json(.init(
                    files_sha: filesSHA,
                    parent_shas: parentSHAs.isEmpty ? nil : parentSHAs,
                    repository_url: repositoryURL,
                    shas: shas
                ))
            )
        )
        switch response {
        case let .ok(ok):
            switch ok.body {
            case let .json(payload):
                return MissingGitHistory(
                    missingCommits: payload.missing_commits,
                    missingFiles: try payload.missing_files.map {
                        try missingCommitFiles(sha: $0.sha, bases: $0.bases, storageKey: $0.storage_key, uploadURL: $0.upload_url)
                    },
                    pendingFiles: payload.pending_files ?? []
                )
            }
        case .notFound:
            throw CommitFilesServiceError.notFound
        case let .undocumented(statusCode, _):
            throw statusCode == 404 ? CommitFilesServiceError.notFound : CommitFilesServiceError.failed(statusCode, nil)
        default:
            throw CommitFilesServiceError.failed(0, "The server refused the Git history request.")
        }
    }
}

@Mockable
public protocol UploadGitHistoryServicing {
    /// Stores the commits and branch heads, then the files `files` names. Returns `files_status`
    /// (`written`, `queued`, `rejected`, `invalid`), nil without `files` or for a project that
    /// doesn't measure coverage.
    func uploadGitHistory(
        fullHandle: String,
        serverURL: URL,
        repositoryURL: String,
        objectFormat: String,
        commits: [GitHistoryCommitPayload],
        branchHeads: [GitHistoryBranchHead],
        files: GitCommitFilesReference?
    ) async throws -> String?
}

public struct UploadGitHistoryService: UploadGitHistoryServicing {
    private let fullHandleService: FullHandleServicing

    public init(fullHandleService: FullHandleServicing = FullHandleService()) {
        self.fullHandleService = fullHandleService
    }

    public func uploadGitHistory(
        fullHandle: String,
        serverURL: URL,
        repositoryURL: String,
        objectFormat: String,
        commits: [GitHistoryCommitPayload],
        branchHeads: [GitHistoryBranchHead],
        files: GitCommitFilesReference?
    ) async throws -> String? {
        let client = Client.authenticated(serverURL: serverURL)
        let handles = try fullHandleService.parse(fullHandle)
        let response = try await client.uploadGitHistory(
            .init(
                path: .init(account_handle: handles.accountHandle, project_handle: handles.projectHandle),
                body: .json(.init(
                    branch_heads: branchHeads.map { .init(branch: $0.branch, observed_at: $0.observedAt, sha: $0.sha) },
                    commits: commits.map { .init(committed_at: $0.committedAt, parents: $0.parents, sha: $0.sha) },
                    files: files.map { .init(base_sha: $0.baseSHA, sha: $0.sha, storage_key: $0.storageKey) },
                    object_format: objectFormat == "sha256" ? .sha256 : .sha1,
                    repository_url: repositoryURL
                ))
            )
        )
        switch response {
        case let .ok(ok):
            switch ok.body {
            case let .json(payload): return payload.files_status
            }
        case .notFound:
            throw CommitFilesServiceError.notFound
        case let .undocumented(statusCode, _):
            throw statusCode == 404 ? CommitFilesServiceError.notFound : CommitFilesServiceError.failed(statusCode, nil)
        default:
            throw CommitFilesServiceError.failed(0, "The server refused the Git history upload.")
        }
    }
}

@Mockable
public protocol FindMissingCommitFilesServicing {
    /// Of `shas`, the commits whose files the server doesn't know, and those still being written.
    /// Throws an error whose `isCommitFilesEndpointMissing` is true against a server without the
    /// endpoint.
    func findMissingCommitFiles(
        fullHandle: String,
        serverURL: URL,
        repositoryURL: String,
        shas: [String],
        parentSHAs: [String]
    ) async throws -> MissingCommitFilesResult
}

public struct FindMissingCommitFilesService: FindMissingCommitFilesServicing {
    private let fullHandleService: FullHandleServicing

    public init(fullHandleService: FullHandleServicing = FullHandleService()) {
        self.fullHandleService = fullHandleService
    }

    public func findMissingCommitFiles(
        fullHandle: String,
        serverURL: URL,
        repositoryURL: String,
        shas: [String],
        parentSHAs: [String]
    ) async throws -> MissingCommitFilesResult {
        let client = Client.authenticated(serverURL: serverURL)
        let handles = try fullHandleService.parse(fullHandle)
        let response = try await client.findMissingCommitFiles(
            .init(
                path: .init(account_handle: handles.accountHandle, project_handle: handles.projectHandle),
                body: .json(.init(
                    parent_shas: parentSHAs.isEmpty ? nil : parentSHAs,
                    repository_url: repositoryURL,
                    shas: shas
                ))
            )
        )
        switch response {
        case let .ok(ok):
            switch ok.body {
            case let .json(payload):
                return MissingCommitFilesResult(
                    missing: try payload.missing.map {
                        try missingCommitFiles(sha: $0.sha, bases: $0.bases, storageKey: $0.storage_key, uploadURL: $0.upload_url)
                    },
                    pending: payload.pending ?? []
                )
            }
        case .notFound:
            throw CommitFilesServiceError.notFound
        case let .undocumented(statusCode, _):
            throw statusCode == 404 ? CommitFilesServiceError.notFound : CommitFilesServiceError.failed(statusCode, nil)
        default:
            throw CommitFilesServiceError.failed(0, "The server refused the commit files request.")
        }
    }
}

@Mockable
public protocol UploadCommitFilesServicing {
    /// Stores the files uploaded under `storageKey`. Returns `written`, `queued` or `rejected`.
    func uploadCommitFiles(
        fullHandle: String,
        serverURL: URL,
        repositoryURL: String,
        sha: String,
        storageKey: String,
        baseSHA: String?
    ) async throws -> String
}

public struct UploadCommitFilesService: UploadCommitFilesServicing {
    private let fullHandleService: FullHandleServicing

    public init(fullHandleService: FullHandleServicing = FullHandleService()) {
        self.fullHandleService = fullHandleService
    }

    public func uploadCommitFiles(
        fullHandle: String,
        serverURL: URL,
        repositoryURL: String,
        sha: String,
        storageKey: String,
        baseSHA: String?
    ) async throws -> String {
        let client = Client.authenticated(serverURL: serverURL)
        let handles = try fullHandleService.parse(fullHandle)
        let response = try await client.uploadCommitFiles(
            .init(
                path: .init(account_handle: handles.accountHandle, project_handle: handles.projectHandle),
                body: .json(.init(base_sha: baseSHA, repository_url: repositoryURL, sha: sha, storage_key: storageKey))
            )
        )
        switch response {
        case let .ok(ok):
            switch ok.body {
            case let .json(payload): return payload.status
            }
        case .notFound:
            throw CommitFilesServiceError.notFound
        case let .undocumented(statusCode, _):
            throw statusCode == 404 ? CommitFilesServiceError.notFound : CommitFilesServiceError.failed(statusCode, nil)
        default:
            throw CommitFilesServiceError.failed(0, "The server refused the commit files.")
        }
    }
}

@Mockable
public protocol CommitFilesStoring {
    /// PUTs a commit's files, as Git wrote them, raw-DEFLATE compressed, to the signed URL.
    func store(_ output: Data, at url: URL) async throws
}

public struct CommitFilesStorage: CommitFilesStoring {
    private let transfer: RetryingURLTransfer

    public init(urlSession: URLSession = .tuistLargeTransfer, retryProvider: RetryProviding = RetryProvider()) {
        transfer = RetryingURLTransfer(urlSession: urlSession, retryProvider: retryProvider)
    }

    public func store(_ output: Data, at url: URL) async throws {
        var request = URLRequest(url: url)
        request.httpMethod = "PUT"
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        request.httpBody = RawDeflate.deflate(output)
        let (_, response) = try await transfer.data(for: request)
        guard let http = response as? HTTPURLResponse, (200 ..< 300).contains(http.statusCode) else {
            throw CommitFilesServiceError.uploadFailed((response as? HTTPURLResponse)?.statusCode ?? -1)
        }
    }
}
