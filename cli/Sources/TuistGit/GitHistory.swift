import Foundation

/// A commit as the server's commit graph stores it: its parents, first parent first, and the
/// committer date.
public struct GitHistoryCommit: Equatable, Sendable {
    public let sha: String
    public let parents: [String]
    public let committedAt: Date

    public init(sha: String, parents: [String], committedAt: Date) {
        self.sha = sha
        self.parents = parents
        self.committedAt = committedAt
    }
}

/// A file of a commit's tree with the blob it has there, as `git ls-files --stage` lists it: what
/// the server measures coverage against, reads the project's tracked files from, and compares for
/// evidence reuse.
public struct GitCommitFile: Equatable, Sendable {
    public let path: String
    public let blobId: String
    /// The Git file mode as an integer (33188 for `100644`).
    public let mode: Int

    public init(path: String, blobId: String, mode: Int) {
        self.path = path
        self.blobId = blobId
        self.mode = mode
    }
}

/// A commit's file listing, and whether it stopped at the limit.
public struct GitCommitFiles: Equatable, Sendable {
    public let files: [GitCommitFile]
    public let truncated: Bool

    public init(files: [GitCommitFile], truncated: Bool) {
        self.files = files
        self.truncated = truncated
    }
}

/// What uploads a commit's files to the server: Git's raw diff (`git diff --raw -z --no-renames
/// --no-abbrev <base> <sha>`) from `base`, or, without one, the whole tree (`git ls-tree -r -z
/// --full-tree <sha>`), as Git wrote it.
public struct GitCommitFilesUpload: Equatable, Sendable {
    /// The commit the diff is from, nil for the whole tree.
    public let base: String?
    public let output: Data

    public init(base: String?, output: Data) {
        self.base = base
        self.output = output
    }
}

/// A tracked file the working tree (or the index) changed against HEAD.
public struct GitUncommittedFile: Equatable, Sendable {
    /// Relative to the repository's top level.
    public let path: String
    /// `A`, `M`, `D` or `T`, as `git diff --raw HEAD` reports it.
    public let status: String
    /// The working tree's blob, nil when the file is deleted.
    public let blobId: String?
    /// HEAD's blob, nil when the file is added.
    public let headBlobId: String?

    public init(path: String, status: String, blobId: String?, headBlobId: String?) {
        self.path = path
        self.status = status
        self.blobId = blobId
        self.headBlobId = headBlobId
    }
}

/// How much history the client collects for a run. The server tells the client its values
/// (`GET .../tests/git-history/settings`); these are the defaults when it cannot.
public struct GitHistoryLimits: Equatable, Sendable {
    /// How many days back the commit slice reaches.
    public var windowDays: Int
    /// How many commits back the commit slice reaches.
    public var windowCommits: Int
    /// How long deepening a shallow clone may take before giving up on the merge base.
    public var deepenBudgetSeconds: Int
    /// What may be read from the remote beyond the checkout.
    public var remoteAccess: GitHistoryRemoteAccess

    public init(
        windowDays: Int = 365,
        windowCommits: Int = 5000,
        deepenBudgetSeconds: Int = 60,
        remoteAccess: GitHistoryRemoteAccess = .history
    ) {
        self.windowDays = windowDays
        self.windowCommits = windowCommits
        self.deepenBudgetSeconds = deepenBudgetSeconds
        self.remoteAccess = remoteAccess
    }
}

/// What collecting a run's history may read from the remote. Every remote call is a round trip of
/// most of a second whatever it transfers, so only finding the merge base fetches history.
public enum GitHistoryRemoteAccess: Equatable, Sendable {
    /// Only what the checkout has.
    case none
    /// The base branch's latest commit (`git ls-remote`) when the checkout lacks the base branch.
    case baseHead
    /// The base branch, and a shallow clone deepened until the merge base is found.
    case history
}

/// What a checkout can tell about a run's place in the repository's history. Anything the
/// checkout could not resolve is nil, with `fallbackReason` saying why, and the server may
/// complete it from the VCS provider.
public struct GitHistory: Equatable, Sendable {
    /// `sha1` or `sha256`.
    public let objectFormat: String
    public let headSHA: String
    public let baseBranch: String?
    public let mergeBaseSHA: String?
    /// The base branch's commit as the checkout or the remote had it, nil when neither could say.
    public let baseHeadSHA: String?
    /// The commits reachable from the head, and from the base branch's commit when the checkout has
    /// it, within the limits, newest first.
    public let commits: [GitHistoryCommit]
    public let fallbackReason: String?

    public init(
        objectFormat: String,
        headSHA: String,
        baseBranch: String?,
        mergeBaseSHA: String?,
        baseHeadSHA: String? = nil,
        commits: [GitHistoryCommit],
        fallbackReason: String?
    ) {
        self.objectFormat = objectFormat
        self.headSHA = headSHA
        self.baseBranch = baseBranch
        self.mergeBaseSHA = mergeBaseSHA
        self.baseHeadSHA = baseHeadSHA
        self.commits = commits
        self.fallbackReason = fallbackReason
    }
}
