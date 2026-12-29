import Foundation

/// Why coverage-based test selection fell back to default selective testing. The server sends these
/// as plain strings so it can add reasons without breaking older clients, which keep the raw value.
public struct TestImpactFallbackReason: RawRepresentable, Hashable, Sendable, CustomStringConvertible {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public var description: String { rawValue }

    /// More changed files than the server analyzes.
    public static let diffTooLarge = TestImpactFallbackReason(rawValue: "diff_too_large")
    /// No full run in reach on the platform.
    public static let noBaseline = TestImpactFallbackReason(rawValue: "no_baseline")
    /// The nearest full run is past the evidence window.
    public static let baselineTooOld = TestImpactFallbackReason(rawValue: "baseline_too_old")
    /// The baseline uploaded no test-scoped evidence.
    public static let noBaselineEvidence = TestImpactFallbackReason(rawValue: "no_baseline_evidence")
    /// The server's history has neither the checked-out commit nor its parents, so the walk to a
    /// baseline can't start.
    public static let historyUnknown = TestImpactFallbackReason(rawValue: "history_unknown")
    /// Deepening the checkout didn't reach the baseline within its budget.
    public static let historyUnavailable = TestImpactFallbackReason(rawValue: "history_unavailable")
    /// A file whose change can affect any test without showing up in coverage changed.
    public static let trackedFileChanged = TestImpactFallbackReason(rawValue: "tracked_file_changed")
    /// Test impact analysis isn't enabled for the project.
    public static let notEnabled = TestImpactFallbackReason(rawValue: "not_enabled")
    /// The checked-out commit's files were uploaded but the server is still writing them, so a server
    /// that resolves the baseline can't diff them yet.
    public static let commitFilesPending = TestImpactFallbackReason(rawValue: "commit_files_pending")
    /// The checked-out commit's files couldn't be uploaded: the upload failed or the remote URL is
    /// unknown.
    public static let commitFilesUnavailable = TestImpactFallbackReason(rawValue: "commit_files_unavailable")
    /// What an older server answered for a dirty checkout.
    public static let dirtyCheckout = TestImpactFallbackReason(rawValue: "dirty_checkout")
    /// The project's branch rules run every test on this branch, so the run skips nothing, module-hash hits
    /// included, and can serve as a baseline.
    public static let runPolicyAllTests = TestImpactFallbackReason(rawValue: "run_policy_all_tests")

    /// The reasons the baseline request returns that still create an impact run, so the server
    /// records the fallback.
    static let recordedBaselineReasons: Set<TestImpactFallbackReason> = [
        .noBaseline, .baselineTooOld, .noBaselineEvidence, .historyUnknown,
    ]
}

/// What the baseline request decided.
public enum TestImpactBaselineResolution: Equatable, Sendable {
    /// The commit to diff the checkout against, and whether the server already stores that diff,
    /// in which case the client neither deepens nor diffs.
    case baseline(sha: String, diffCached: Bool)
    /// There's no baseline. The client still creates the impact run, with this reason, so the server
    /// records the fallback.
    case unavailable(TestImpactFallbackReason)
    /// Selection is off for the project, or the server sent a reason this client doesn't know: the
    /// client runs default selective testing and makes no further selection call.
    case notEnabled
    /// The request failed or timed out: default selective testing, with a warning and no impact run.
    case failed(String)
}

/// A changed file as the runs request sends it.
public struct TestImpactChangedFile: Equatable, Sendable {
    /// The repository-relative path.
    public let path: String
    /// The change, as `git diff --raw` reports it (`A`, `M`, `D`, `T`).
    public let status: String
    /// The file's blob in the checkout; nil only for deleted files.
    public let blob: String?
    /// The test modules whose test code the file is; empty when it's none's. A module that gained a
    /// file is never skipped whole, so a test the file adds runs.
    public let affectedModules: [String]?
    /// Whether the working tree has the file differing from HEAD, rather than only the commits since
    /// the baseline changing it.
    public let dirty: Bool

    public init(path: String, status: String, blob: String?, affectedModules: [String]?, dirty: Bool = false) {
        self.path = path
        self.status = status
        self.blob = blob
        self.affectedModules = affectedModules
        self.dirty = dirty
    }
}

/// A tracked file the working tree changed against the checked-out commit, as the runs request
/// sends it: with both blobs, the server compares it by content and can use the run as a baseline.
public struct TestImpactUncommittedFile: Equatable, Sendable {
    public let path: String
    public let status: String
    /// The working tree's blob, nil when the file is deleted.
    public let blob: String?
    /// The checked-out commit's blob, nil when the file is added.
    public let headBlob: String?

    public init(path: String, status: String, blob: String?, headBlob: String?) {
        self.path = path
        self.status = status
        self.blob = blob
        self.headBlob = headBlob
    }
}

/// What one `tuist test` invocation sends to decide its tests.
public struct TestImpactRunRequest: Equatable, Sendable {
    public enum Basis: Equatable, Sendable {
        /// The baseline the baseline request returned, with the diff when the server doesn't have it
        /// yet, and whether the checkout had dirty or untracked files.
        case baseline(sha: String, changedFiles: [TestImpactChangedFile]?, dirty: Bool)
        /// Why there's no baseline to select against: the baseline request's reason, or
        /// `history_unavailable`.
        case fallback(TestImpactFallbackReason)
        /// The server resolves the baseline and diffs the commits' files it stores
        /// (`resolve_baseline`). `fallbackReason` says why the checked-out commit's files aren't
        /// stored, which the server records when it then can't diff.
        case serverResolved(fallbackReason: TestImpactFallbackReason?, dirty: Bool)
    }

    public let buildSystem: String
    /// The commit the run reports (`gitInfo`): the checked-out commit.
    public let headSHA: String
    /// The commit the diff ran against, such as GitHub's synthetic merge commit, when it isn't the head.
    public let commitSHA: String?
    /// The checked-out commit's parents and, after `history_unknown`, its ancestors, as sent to the
    /// baseline request, so the server resolves the same baseline.
    public let parentSHAs: [String]
    public let ancestorSHAs: [String]
    public let basis: Basis
    /// The test modules in scope that hashing left to decide. Empty when hashing left nothing to
    /// decide: the server then records a selection of nothing.
    public let modules: [String]
    /// The test modules in scope that hashing skipped, which the server counts without deciding them.
    public let skippedModules: [String]
    public let platform: String?
    public let gitBranch: String?
    public let scheme: String?
    public let testPlan: String?
    public let destination: String?
    /// The generic scope a build system without a block of its own sends: the `scheme` its test reports carry.
    public let scope: String?
    /// The project's tracked-file patterns, repository-relative, a `!` in front of an exclusion: a
    /// change to a file one matches runs every test in scope.
    public let trackedFiles: [String]
    /// The project's coverage paths, repository-relative, a `!` in front of an exclusion: changed files outside them neither
    /// select a test nor match a tracked-file pattern. Empty is the whole repository.
    public let paths: [String]
    /// A dirty checkout's every uncommitted change to a tracked file, whatever the basis.
    public let uncommittedFiles: [TestImpactUncommittedFile]

    public init(
        buildSystem: String = "xcode",
        headSHA: String,
        commitSHA: String?,
        parentSHAs: [String] = [],
        ancestorSHAs: [String] = [],
        basis: Basis,
        modules: [String],
        skippedModules: [String] = [],
        platform: String?,
        gitBranch: String?,
        scheme: String?,
        testPlan: String?,
        destination: String?,
        scope: String? = nil,
        trackedFiles: [String] = [],
        paths: [String] = [],
        uncommittedFiles: [TestImpactUncommittedFile] = []
    ) {
        self.buildSystem = buildSystem
        self.headSHA = headSHA
        self.commitSHA = commitSHA
        self.parentSHAs = parentSHAs
        self.ancestorSHAs = ancestorSHAs
        self.basis = basis
        self.modules = modules
        self.skippedModules = skippedModules
        self.platform = platform
        self.gitBranch = gitBranch
        self.scheme = scheme
        self.testPlan = testPlan
        self.destination = destination
        self.scope = scope
        self.trackedFiles = trackedFiles
        self.paths = paths
        self.uncommittedFiles = uncommittedFiles
    }
}

/// A test not to run. Only `module` is set when none of the module's tests is selected.
public struct SkippedTest: Equatable, Hashable, Sendable {
    public let module: String
    public let suite: String?
    public let name: String?

    public init(module: String, suite: String?, name: String?) {
        self.module = module
        self.suite = suite
        self.name = name
    }
}

/// The tests coverage selected for an invocation.
public struct TestImpactSelection: Equatable, Sendable {
    public let runID: String
    public let requested: Int?
    public let selected: Int?
    public let skipped: Int?
    /// The tests not to run, empty for sharded runs, which read theirs from the shard.
    public let skippedTests: [SkippedTest]
    /// The coverage scope the project's branch rules chose (`coverageScope` on `TestImpactRunOutcome`).
    public let coverageScope: String?

    public init(
        runID: String,
        requested: Int?,
        selected: Int?,
        skipped: Int?,
        skippedTests: [SkippedTest],
        coverageScope: String? = nil
    ) {
        self.runID = runID
        self.requested = requested
        self.selected = selected
        self.skipped = skipped
        self.skippedTests = skippedTests
        self.coverageScope = coverageScope
    }
}

/// What the runs request decided.
public enum TestImpactRunOutcome: Equatable, Sendable {
    case selected(TestImpactSelection)
    /// The server recorded a fallback: default selective testing, uploading with `runID`.
    case fallback(runID: String, reason: TestImpactFallbackReason?, matchedPath: String?, coverageScope: String? = nil)
    /// Selection isn't enabled for the project (404), which a request with `resolve_baseline` learns
    /// here rather than from the baseline request: default selective testing, without a warning.
    case notEnabled
    /// The request failed or timed out: default selective testing, with a warning and no impact run.
    case failed(String)

    /// The coverage scope the project's branch rules chose for the run, as the server answered it: `test` or
    /// `run`, an open set a client ignores values of it doesn't know. Nil from a server without branch rules.
    public var coverageScope: String? {
        switch self {
        case let .selected(selection): selection.coverageScope
        case let .fallback(_, _, _, coverageScope): coverageScope
        case .notEnabled, .failed: nil
        }
    }
}

/// Selection blocks the build, so a request that outlasts `timeout` is abandoned and the run falls
/// back. Returns nil on timeout.
public func withTestImpactTimeout<T: Sendable>(
    _ timeout: Duration,
    _ operation: @escaping @Sendable () async throws -> T
) async throws -> T? {
    try await withThrowingTaskGroup(of: T?.self) { group in
        group.addTask { try await operation() }
        group.addTask {
            try await Task.sleep(for: timeout)
            return nil
        }
        defer { group.cancelAll() }
        return try await group.next() ?? nil
    }
}
