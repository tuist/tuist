import Foundation
import Path
import TuistAlert
import TuistGit
import TuistLogging
import TuistServer
import XcodeGraph

/// What coverage-based test selection decided for one `tuist test` invocation, for the run to
/// apply, print and upload.
enum TestImpactOutcome: Equatable {
    /// Coverage selected tests. `skippedModules` are the modules none of whose tests was selected,
    /// pruned from the generated project so they aren't built.
    case selected(TestImpactSelection, skippedModules: [String])
    /// The server recorded a fallback, so the run uploads with `runID`. `dirtyPaths` are the tracked
    /// files the checkout changed, which the server doesn't echo back, so a `dirty_checkout` fallback
    /// can name what made the checkout dirty. `coverageScope` is the server's (`TestImpactRunOutcome.coverageScope`).
    case fallback(
        runID: String,
        reason: TestImpactFallbackReason?,
        matchedPath: String?,
        dirtyPaths: [String] = [],
        coverageScope: String? = nil
    )

    var runID: String {
        switch self {
        case let .selected(selection, _): selection.runID
        case let .fallback(runID, _, _, _, _): runID
        }
    }

    /// The coverage scope the project's branch rules chose, as the server answered it.
    var coverageScope: String? {
        switch self {
        case let .selected(selection, _): selection.coverageScope
        case let .fallback(_, _, _, _, coverageScope): coverageScope
        }
    }

    /// Whether the project's branch rules run every test (`run_policy_all_tests`): the run then skips nothing,
    /// module-hash hits included, as with `--no-selective-testing`, so it can serve as a baseline.
    var runsEveryTest: Bool {
        guard case let .fallback(_, reason, _, _, _) = self else { return false }
        return reason == .runPolicyAllTests
    }

    var skippedModules: [String] {
        guard case let .selected(_, skippedModules) = self else { return [] }
        return skippedModules
    }

    /// The tests to skip, nil on a fallback.
    var skipList: TestImpactSkipList? {
        guard case let .selected(selection, _) = self else { return nil }
        return TestImpactSkipList(selection.skippedTests)
    }
}

/// Decides which tests of the targets left after hash pruning run, through the server's
/// coverage-based test selection, and keeps the outcome for the run. It's consulted by
/// `TestImpactGraphMapper` while the project is generated, so that modules with no selected test are
/// pruned before anything is built.
///
/// Before it asks anything it uploads the run's Git history and, with coverage, the checked-out
/// commit's files (`GitHistoryService.sync`), so the server's graph has the checkout's commit. A server
/// that stores the commit's files then resolves the baseline and diffs them itself
/// (`resolve_baseline`); when this run's files couldn't be stored, the request says why
/// (`commit_files_pending`, `commit_files_unavailable`), which a server that can't diff records as a
/// fallback. Only a server without commit files (404) gets the baseline request and the client's own
/// diff.
///
/// It never fails the run: a request that fails or times out leaves default selective testing, with a
/// warning.
actor TestImpactSelector {
    /// The selector for the invocation being generated, nil when selection is off.
    @TaskLocal static var current: TestImpactSelector?

    struct Invocation: Equatable {
        let fullHandle: String
        let serverURL: URL
        /// Where the project is, inside the repository whose history is diffed.
        let path: AbsolutePath
        let scheme: String?
        let testPlan: String?
        /// The `-destination` passed to xcodebuild, if any.
        let destination: String?
        /// The platform the run asked for, through `--platform` or `-destination`.
        let platform: XcodeGraph.Platform?
        /// Whether the run uploads coverage (`UploadResultBundleService.uploadsCoverage`), as the run's
        /// report tells `GitHistoryService`.
        let coverage: Bool
        /// `Tuist.swift`'s tracked-file patterns, absolute, a `!` in front of an exclusion.
        var trackedFiles: [String] = []
        /// `Tuist.swift`'s coverage paths, absolute, a `!` in front of an exclusion.
        var coveragePaths: [String] = []
    }

    /// How many of the checkout's ancestors the server accepts.
    static let ancestorLimit = 200

    let invocation: Invocation
    private(set) var outcome: TestImpactOutcome?

    private let gitController: GitControlling
    private let resolveBaselineService: ResolveTestImpactBaselineServicing
    private let createRunService: CreateTestImpactRunServicing
    private let gitHistoryService: GitHistoryServicing
    /// Whether the run reports without credentials, which uploads no history.
    private let reportsWithoutCredentials: @Sendable (URL) async -> Bool

    init(
        invocation: Invocation,
        gitController: GitControlling = GitController(),
        resolveBaselineService: ResolveTestImpactBaselineServicing = ResolveTestImpactBaselineService(),
        createRunService: CreateTestImpactRunServicing = CreateTestImpactRunService(),
        gitHistoryService: GitHistoryServicing = GitHistoryService(),
        reportsWithoutCredentials: @escaping @Sendable (URL) async -> Bool = {
            // Rejected credentials fail the report too, so nothing is uploaded ahead of it.
            (try? await ServerReportPublishingMode.usesNetworkTrust(serverURL: $0)) ?? true
        }
    ) {
        self.invocation = invocation
        self.gitController = gitController
        self.resolveBaselineService = resolveBaselineService
        self.createRunService = createRunService
        self.gitHistoryService = gitHistoryService
        self.reportsWithoutCredentials = reportsWithoutCredentials
    }

    // swiftlint:disable function_body_length

    /// Selects the tests of `modules`, the test targets hashing left, and returns the modules to prune
    /// because none of their tests was selected. Whatever the server answers, what runs is what hashing
    /// left minus what the run skips: a fallback prunes nothing. When hashing left no module, the run
    /// is still recorded, so the server counts what hashing skipped.
    /// - Parameters:
    ///   - modules: The test modules left to decide; empty when every target's hash matched.
    ///   - skippedModules: The test modules hashing skipped.
    ///   - platform: The platform the tests run on, which the baseline must match.
    ///   - packageDirectories: The local Swift packages the graph builds, which the coverage paths add
    ///     when they have an include (`CoveragePaths`).
    ///   - affectedModules: The test modules whose test code a changed file, by absolute path, is:
    ///     empty when it's none's.
    func decide(
        modules: [String],
        skippedModules: [String],
        platform: String?,
        packageDirectories: [AbsolutePath] = [],
        affectedModules: @Sendable (AbsolutePath) -> [String]?
    ) async -> Set<String> {
        guard outcome == nil, !modules.isEmpty || !skippedModules.isEmpty,
              await gitController.isInGitRepository(workingDirectory: invocation.path)
        else {
            return []
        }
        let repository: AbsolutePath
        let gitInfo: GitInfo
        let checkout: GitCheckedOutCommit
        do {
            repository = try await gitController.topLevelGitDirectory(workingDirectory: invocation.path)
            gitInfo = try await gitController.gitInfo(workingDirectory: repository)
            checkout = try await gitController.checkedOutCommit(workingDirectory: repository)
        } catch {
            warn("the checkout couldn't be read: \(error.localizedDescription)")
            return []
        }

        let withCredentials = await !reportsWithoutCredentials(invocation.serverURL)
        if withCredentials { await syncGitHistory(gitInfo: gitInfo, repository: repository) }
        let uncommittedFiles = await uncommittedFiles(repository: repository)

        // The history upload stored the commit's files when it could; otherwise they go up now, once per
        // commit, so the server can diff them. A run that reports without credentials uploads nothing,
        // so it diffs from the baseline itself, as against a server without commit files.
        let filesStatus: CommitFilesStatus = withCredentials
            ? await gitHistoryService.storeCommitFiles(
                sha: checkout.sha,
                parentSHAs: checkout.parentSHAs,
                repositoryURL: gitInfo.remoteURLOrigin,
                workingDirectory: repository,
                fullHandle: invocation.fullHandle,
                serverURL: invocation.serverURL
            )
            : .unsupported

        var ancestorSHAs: [String] = []
        let basis: TestImpactRunRequest.Basis
        switch filesStatus {
        case .stored:
            basis = .serverResolved(fallbackReason: nil, dirty: !uncommittedFiles.isEmpty)
        case .pending:
            basis = .serverResolved(fallbackReason: .commitFilesPending, dirty: !uncommittedFiles.isEmpty)
        case let .failed(problem):
            Logger.current.debug("Coverage-based test selection could not store the commit's files: \(problem)")
            basis = .serverResolved(fallbackReason: .commitFilesUnavailable, dirty: !uncommittedFiles.isEmpty)
        case .unsupported:
            guard let clientDiffed = await clientDiffedBasis(
                modules: modules,
                repository: repository,
                gitInfo: gitInfo,
                checkout: checkout,
                platform: platform,
                affectedModules: affectedModules
            ) else { return [] }
            (basis, ancestorSHAs) = clientDiffed
        }

        let request = TestImpactRunRequest(
            headSHA: gitInfo.sha ?? checkout.sha,
            commitSHA: checkout.sha == gitInfo.sha ? nil : checkout.sha,
            parentSHAs: checkout.parentSHAs,
            ancestorSHAs: ancestorSHAs,
            basis: basis,
            modules: modules,
            skippedModules: skippedModules,
            platform: platform,
            gitBranch: gitInfo.branch,
            scheme: invocation.scheme,
            testPlan: invocation.testPlan,
            destination: invocation.destination,
            trackedFiles: Self.repositoryRelative(invocation.trackedFiles, repository: repository),
            paths: CoveragePaths(
                configured: invocation.coveragePaths,
                packageDirectories: packageDirectories,
                repository: repository
            ).patterns,
            uncommittedFiles: uncommittedFiles
        )
        let result = await createRunService.createTestImpactRun(
            fullHandle: invocation.fullHandle,
            serverURL: invocation.serverURL,
            request: request
        )
        switch result {
        case let .selected(selection):
            let unselectedModules = Set(TestImpactSkipList(selection.skippedTests).modules).intersection(modules)
            outcome = .selected(selection, skippedModules: unselectedModules.sorted())
            return unselectedModules
        case let .fallback(runID, reason, matchedPath, coverageScope):
            var dirtyPaths = uncommittedFiles.map(\.path)
            if case let .baseline(_, changedFiles, _) = basis {
                dirtyPaths += (changedFiles ?? []).filter(\.dirty).map(\.path)
            }
            outcome = .fallback(
                runID: runID,
                reason: reason,
                matchedPath: matchedPath,
                dirtyPaths: Array(Set(dirtyPaths)).sorted(),
                coverageScope: coverageScope
            )
            return []
        case .notEnabled:
            return []
        case let .failed(message):
            warn(message)
            return []
        }
    }

    // swiftlint:enable function_body_length

    /// Uploads the commits and branch heads the server's graph lacks, with the checked-out commit's files
    /// on a server that stores them, so the server finds the checkout's commit, the merge commit on a
    /// pull request's merge checkout, in the graph with its parents: the history `GitHistoryService`
    /// collects is the commit `gitInfo` reports. The collection and the upload are kept per process
    /// under the repository's top level, the directory the report reads the history from too, so the
    /// report sends nothing again. A failed upload only warns, as the report's does, and is retried
    /// when the run is reported.
    private func syncGitHistory(gitInfo: GitInfo, repository: AbsolutePath) async {
        _ = await gitHistoryService.sync(
            gitInfo: gitInfo,
            workingDirectory: repository,
            fullHandle: invocation.fullHandle,
            serverURL: invocation.serverURL,
            coverage: invocation.coverage
        )
    }

    /// A dirty checkout's every uncommitted change to a tracked file, with its working-tree and HEAD
    /// blobs, sent whatever the basis, fallbacks included, so the run can serve as a baseline. Untracked
    /// files don't make the checkout dirty, as they don't make a coverage run dirty
    /// (`GitHistoryService.isDirtyCheckout`).
    private func uncommittedFiles(repository: AbsolutePath) async -> [TestImpactUncommittedFile] {
        guard let dirty = try? await gitController.uncommittedTrackedFiles(workingDirectory: repository), !dirty.isEmpty,
              let files = try? await gitController.uncommittedFiles(workingDirectory: repository)
        else { return [] }
        return files.map { TestImpactUncommittedFile(path: $0.path, status: $0.status, blob: $0.blobId, headBlob: $0.headBlobId) }
    }

    /// Against a server without commit files: the baseline request, then the client's own diff from
    /// it. Nil when selection is off for the project or the request failed.
    private func clientDiffedBasis(
        modules: [String],
        repository: AbsolutePath,
        gitInfo: GitInfo,
        checkout: GitCheckedOutCommit,
        platform: String?,
        affectedModules: @Sendable (AbsolutePath) -> [String]?
    ) async -> (TestImpactRunRequest.Basis, [String])? {
        let refs = Self.deepeningRefs(gitInfo: gitInfo)
        var ancestorSHAs: [String] = []
        var baseline = await resolveBaseline(checkout: checkout, ancestorSHAs: ancestorSHAs, platform: platform)
        // The checkout may still lead to the server's history only through commits it hasn't seen,
        // when the history couldn't be published or the publish is off: the server then walks from
        // the checkout's ancestors. A clone is deepened at most once per invocation, so the diff below
        // doesn't deepen again.
        var deepeningRefs = refs
        if baseline == .unavailable(.historyUnknown) {
            _ = await gitController.deepenShallowClone(workingDirectory: repository, refs: refs, limits: Self.historyLimits)
            deepeningRefs = []
            ancestorSHAs = await gitController.ancestorSHAs(workingDirectory: repository, limit: Self.ancestorLimit)
            baseline = await resolveBaseline(checkout: checkout, ancestorSHAs: ancestorSHAs, platform: platform)
        }

        switch baseline {
        case .notEnabled:
            return nil
        case let .failed(message):
            warn(message)
            return nil
        case let .unavailable(reason):
            return (.fallback(reason), ancestorSHAs)
        case let .baseline(sha, _) where modules.isEmpty:
            // Nothing is left to decide, so there's nothing to diff.
            return (.baseline(sha: sha, changedFiles: nil, dirty: false), ancestorSHAs)
        case let .baseline(sha, diffCached):
            return (
                await diffBasis(
                    baselineSHA: sha,
                    diffCached: diffCached,
                    repository: repository,
                    deepening: deepeningRefs,
                    affectedModules: affectedModules
                ),
                ancestorSHAs
            )
        }
    }

    private func resolveBaseline(
        checkout: GitCheckedOutCommit,
        ancestorSHAs: [String],
        platform: String?
    ) async -> TestImpactBaselineResolution {
        await resolveBaselineService.resolveTestImpactBaseline(
            fullHandle: invocation.fullHandle,
            serverURL: invocation.serverURL,
            commitSHA: checkout.sha,
            parentSHAs: checkout.parentSHAs,
            ancestorSHAs: ancestorSHAs,
            platform: platform,
            scheme: invocation.scheme,
            testPlan: invocation.testPlan,
            destination: invocation.destination
        )
    }

    /// What deepening may read from the remote: the history coverage needs, unless
    /// `TUIST_GIT_UNSHALLOW_ENABLED=false` keeps runs to what the checkout has.
    private static var historyLimits: GitHistoryLimits {
        GitHistoryLimits(remoteAccess: GitHistoryService.remoteAccess(coverage: true))
    }

    /// The remote refs whose history leads from the checkout to a baseline.
    private static func deepeningRefs(gitInfo: GitInfo) -> [String] {
        [gitInfo.ref?.hasPrefix("refs/pull/") == true ? gitInfo.ref : nil, gitInfo.baseBranch ?? gitInfo.branch]
            .compactMap { $0 }
    }

    private func diffBasis(
        baselineSHA: String,
        diffCached: Bool,
        repository: AbsolutePath,
        deepening refs: [String],
        affectedModules: (AbsolutePath) -> [String]?
    ) async -> TestImpactRunRequest.Basis {
        // A dirty checkout's diff is its own, so the server never has it. Untracked files don't make
        // it dirty, as they don't make a coverage run dirty (`GitHistoryService.isDirtyCheckout`).
        let dirty = (try? await gitController.uncommittedTrackedFiles(workingDirectory: repository)).map { !$0.isEmpty } ?? true
        if diffCached, !dirty {
            return .baseline(sha: baselineSHA, changedFiles: nil, dirty: false)
        }
        do {
            switch try await gitController.changedFiles(
                workingDirectory: repository,
                since: baselineSHA,
                deepening: refs,
                limits: Self.historyLimits
            ) {
            case let .historyUnavailable(reason):
                Logger.current.debug("Coverage-based test selection has no history to diff: \(reason)")
                return .fallback(.historyUnavailable)
            case let .changed(changes):
                return .baseline(
                    sha: baselineSHA,
                    changedFiles: changes.files.map {
                        TestImpactChangedFile(
                            path: $0.path,
                            status: $0.status,
                            blob: $0.blobId,
                            affectedModules: (try? RelativePath(validating: $0.path)).flatMap {
                                affectedModules(repository.appending($0))
                            },
                            dirty: $0.dirty
                        )
                    },
                    dirty: changes.dirty
                )
            }
        } catch {
            Logger.current.debug("Coverage-based test selection couldn't diff the checkout: \(error.localizedDescription)")
            return .fallback(.historyUnavailable)
        }
    }

    /// The tracked-file or coverage patterns relative to the repository, as the server matches them. A
    /// pattern outside the repository can't match a changed file, so it's dropped.
    static func repositoryRelative(_ patterns: [String], repository: AbsolutePath) -> [String] {
        let root = withoutPrivate(repository.pathString) + "/"
        return patterns.compactMap { pattern in
            let excluded = pattern.hasPrefix("!")
            let path = withoutPrivate(excluded ? String(pattern.dropFirst()) : pattern)
            guard path.hasPrefix(root) else { return nil }
            return (excluded ? "!" : "") + path.dropFirst(root.count)
        }
    }

    /// The path without macOS's `/private` prefix, which Git reports and the manifest loader may not.
    private static func withoutPrivate(_ path: String) -> String {
        path.hasPrefix("/private/") ? String(path.dropFirst("/private".count)) : path
    }

    private func warn(_ message: String) {
        AlertController.current.warning(.alert(
            "Coverage-based test selection is unavailable, running default selective testing: \(message)"
        ))
    }
}
