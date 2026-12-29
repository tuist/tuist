import Foundation
import Path
import TuistAlert
import TuistCI
import TuistEnvironment
import TuistGit
import TuistServer

/// Coverage-based test selection for `tuist cargo test` and `tuist cargo nextest run`: asks the server which tests a
/// change can't affect, from the per-test evidence earlier runs recorded, and leaves them out of the run. A port of
/// the Xcode client's `TestImpactSelector`, against the same endpoints, as Mix's is.
///
/// The project opts in with `[selective_testing] strategy = "coverage"` (in `tuist.toml`, or under
/// `[workspace.metadata.tuist]` in `Cargo.toml`); every run selects, with or without coverage, never with
/// `TUIST_TEST_SELECTIVE_TESTING=0`. Only a run with coverage scoped to tests (`[test_insights.coverage] scope = "test"`,
/// `TUIST_TEST_COVERAGE_SCOPE`) records evidence, so others select from what such runs recorded. Both run each
/// test in a process of its own,
/// nextest itself and plain `cargo test` through Tuist's runner (`CargoTestRunner`), which reads the skip list from
/// its plan file. Each records evidence and selects within its own scope, the scheme its runs report.
///
/// Cargo has no module hashing, so every test binary is in scope, none skipped, and the server decides every test.
/// The module is the nextest binary ID (`<package>`, `<package>::<target>`), as runs report it, and a test's suite
/// and name split its Rust path at its last `::`. Nothing here ever fails a run: anything that goes wrong runs every
/// test, with a warning.
struct CargoTestImpact {
    enum Decision: Equatable {
        /// The server's skip list, and the impact run every test upload of the invocation reports. `coverageScope` is
        /// the scope the project's branch rules chose, as the server answered it.
        case selected(runID: String, skippedTests: [SkippedTest], coverageScope: String? = nil)
        /// The server recorded a reason not to select: every test runs, reporting the impact run.
        case fallback(runID: String, coverageScope: String? = nil)
        /// No impact run: every test runs, as without selection.
        case none

        var runID: String? {
            switch self {
            case let .selected(runID, _, _), let .fallback(runID, _): runID
            case .none: nil
            }
        }

        var skippedTests: [SkippedTest] {
            if case let .selected(_, skippedTests, _) = self { return skippedTests }
            return []
        }

        var coverageScope: String? {
            switch self {
            case let .selected(_, _, coverageScope), let .fallback(_, coverageScope): coverageScope
            case .none: nil
            }
        }
    }

    static let ancestorLimit = 200

    let context: CargoExecutionContext
    var gitController = GitController()
    var resolveBaselineService = ResolveTestImpactBaselineService()
    var createRunService: CreateTestImpactRunServicing = CreateTestImpactRunService()
    var gitHistoryService: GitHistoryServicing = GitHistoryService()

    /// Whether the invocation selects: the project opts in, the switch that turns selective testing off for
    /// `tuist test` (`TUIST_TEST_SELECTIVE_TESTING`) isn't false, and the run is one that selects (`selectsHere`).
    /// Coverage needn't be on.
    static func applies(_ context: CargoExecutionContext) -> Bool {
        context.reporting.selectionTrackedFiles != nil
            && !["0", "false", "no"].contains(context.environment["TUIST_TEST_SELECTIVE_TESTING"]?.lowercased() ?? "")
            && selectsHere(
                locally: context.reporting.selectsLocally,
                isCI: CIController().ciInfo() != nil || Environment.current.isCI,
                environment: context.environment
            )
    }

    /// `--no-selective-testing`, as `tuist test` takes it, turns selection off like `TUIST_TEST_SELECTIVE_TESTING=0`:
    /// the arguments of a run that selects (`test`, `t`, `nextest`, or a shard plan's `test-build`) without it, and
    /// whether it was there. Only the arguments before `--` count; after it, they belong to the test binaries.
    static func optingOut(of arguments: [String]) -> (arguments: [String], optedOut: Bool) {
        let flag = "--no-selective-testing"
        guard ["test", "t", "nextest", "test-build"].contains(CargoInvocation(arguments).command ?? "") else {
            return (arguments, false)
        }
        let separator = arguments.firstIndex(of: "--") ?? arguments.endIndex
        let own = arguments[..<separator].filter { $0 != flag }
        guard own.count < separator else { return (arguments, false) }
        return (own + arguments[separator...], true)
    }

    /// Whether selection runs where the invocation runs, as for `tuist test`: always on CI, and locally only with
    /// `[selective_testing] local = true` or `TUIST_TEST_SELECTIVE_TESTING_LOCAL=1`; `0` turns local selection off.
    static func selectsHere(locally: Bool, isCI: Bool, environment: [String: String]) -> Bool {
        if isCI { return true }
        switch environment["TUIST_TEST_SELECTIVE_TESTING_LOCAL"]?.trimmingCharacters(in: .whitespaces).lowercased() {
        case "1", "true", "yes": return true
        case "0", "false", "no": return false
        default: return locally
        }
    }

    /// Whether the invocation's tests record evidence: each test process recorded under coverage. A shard plan's build
    /// (`test-build`, or `test --no-run` with shard counts) collects no coverage itself; its shards do when the
    /// project uploads coverage scoped to tests.
    private var recordsEvidence: Bool {
        let plansShards = CargoInvocation(context.arguments).command == "test-build" || !context.shardOptions.isEmpty
        if plansShards { return context.reporting.uploadsCoverage && context.reporting.recordsEvidence }
        return context.coverage?.attributes == true
    }

    /// The scope a run's baselines must have: the scheme its test reports carry.
    var scope: String {
        ["test", "t"].contains(CargoInvocation(context.arguments).command ?? "")
            ? CargoTestReport.scheme(label: context.environment["TUIST_SCHEME"])
            : CargoNextestRun.scheme(label: context.environment["TUIST_SCHEME"])
    }

    // swiftlint:disable:next function_body_length
    func decide(modules: [String]) async -> Decision {
        guard !modules.isEmpty, let platform = await platform() else { return .none }
        let gitController = gitController
        let directory = context.directory
        guard await gitController.isInGitRepository(workingDirectory: directory) else {
            warn("the project is not in a Git repository")
            return .none
        }
        let repository: AbsolutePath
        let gitInfo: GitInfo
        let checkout: GitCheckedOutCommit
        do {
            repository = try await gitController.topLevelGitDirectory(workingDirectory: directory)
            gitInfo = try await gitController.gitInfo(workingDirectory: repository)
            checkout = try await gitController.checkedOutCommit(workingDirectory: repository)
        } catch {
            warn("the checkout couldn't be read: \(error.localizedDescription)")
            return .none
        }
        // The checkout's commit has to be in the server's graph, and its files stored, for the server to resolve the
        // baseline and diff. The process remembers what it sent, so the report sends nothing again.
        _ = await gitHistoryService.sync(
            gitInfo: gitInfo, workingDirectory: repository, fullHandle: context.reporting.handle,
            serverURL: context.reporting.serverURL, coverage: true
        )
        let uncommittedFiles = await uncommittedFiles(repository: repository)
        let filesStatus = await gitHistoryService.storeCommitFiles(
            sha: checkout.sha, parentSHAs: checkout.parentSHAs, repositoryURL: gitInfo.remoteURLOrigin,
            workingDirectory: repository, fullHandle: context.reporting.handle, serverURL: context.reporting.serverURL
        )
        var ancestors: [String] = []
        let basis: TestImpactRunRequest.Basis
        switch filesStatus {
        case .stored:
            basis = .serverResolved(fallbackReason: nil, dirty: !uncommittedFiles.isEmpty)
        case .pending:
            basis = .serverResolved(fallbackReason: .commitFilesPending, dirty: !uncommittedFiles.isEmpty)
        case .failed:
            basis = .serverResolved(fallbackReason: .commitFilesUnavailable, dirty: !uncommittedFiles.isEmpty)
        case .unsupported:
            guard let clientDiffed = await clientDiffedBasis(
                gitInfo: gitInfo, checkout: checkout, repository: repository, platform: platform, modules: modules
            ) else { return .none }
            (basis, ancestors) = clientDiffed
        }
        let patterns = await scopePatterns(repository: repository)
        let request = TestImpactRunRequest(
            buildSystem: "cargo",
            headSHA: gitInfo.sha ?? checkout.sha,
            commitSHA: checkout.sha == gitInfo.sha ? nil : checkout.sha,
            parentSHAs: checkout.parentSHAs,
            ancestorSHAs: ancestors,
            basis: basis,
            modules: modules,
            platform: platform,
            gitBranch: gitInfo.branch,
            scheme: nil,
            testPlan: nil,
            destination: nil,
            scope: scope,
            trackedFiles: patterns.trackedFiles,
            paths: patterns.paths,
            uncommittedFiles: uncommittedFiles
        )
        let outcome = await createRunService.createTestImpactRun(
            fullHandle: context.reporting.handle, serverURL: context.reporting.serverURL, request: request
        )
        if context.reporting.uploadsCoverage, !context.reporting.coverageScopeIsExplicit,
           let scope = outcome.coverageScope, ["test", "run"].contains(scope)
        {
            let level = scope == "test" ? "records what each test executed" : "reports run-level coverage"
            Self.print("Tuist: the run \(level), as the project's branch rules decide")
        }
        switch outcome {
        case let .selected(selection):
            let unselected = Self.unselectedModules(selection.skippedTests)
            Self.print(
                "Tuist: coverage-based test selection: \(selection.selected ?? 0) of \(selection.requested ?? 0) tests selected, "
                    + "\(selection.skipped ?? 0) skipped"
                    + (unselected.isEmpty ? "" : "\n  Nothing selected in \(unselected.count) test "
                        + (unselected.count == 1 ? "binary: " : "binaries: ")
                        + unselected.sorted().joined(separator: ", "))
                    + (recordsEvidence ? "" : "\n  This run records no evidence (it needs coverage on and scoped to tests), "
                        + "so the tests it passes are selected again until a run that records evidence passes them.")
            )
            return .selected(runID: selection.runID, skippedTests: selection.skippedTests, coverageScope: selection.coverageScope)
        case let .fallback(runID, reason, _, coverageScope) where reason == .runPolicyAllTests:
            Self.print("Tuist: every test runs, as the project's branch rules decide for this branch")
            return .fallback(runID: runID, coverageScope: coverageScope)
        case let .fallback(runID, reason, matchedPath, coverageScope):
            var dirtyPaths = uncommittedFiles.map(\.path)
            if case let .baseline(_, changedFiles, _) = basis {
                dirtyPaths += (changedFiles ?? []).filter(\.dirty).map(\.path)
            }
            dirtyPaths = Array(Set(dirtyPaths))
            let dirty = dirtyPaths == [matchedPath].compactMap { $0 } ? nil : Self.dirtyDetail(dirtyPaths)
            // A completion warning, as `tuist test` reports it: a dirty checkout that turns selection off is easy to
            // miss above the test output.
            let path = matchedPath.map { " (\($0))" } ?? ""
            let uncommitted = dirty.map { " Uncommitted changes in the checkout: \($0)." } ?? ""
            let message = "Coverage-based test selection not applied: \(reason?.rawValue ?? "unknown reason")\(path)."
            AlertController.current.warning(.alert("\(message) Every test ran.\(uncommitted)"))
            return .fallback(runID: runID, coverageScope: coverageScope)
        case .notEnabled:
            return .none
        case let .failed(message):
            warn(message)
            return .none
        }
    }

    /// The target triple the run's coverage records: its coverage's, or for a shard archive's build, whose shards
    /// record it, the `--target` it builds for, else rustc's host.
    private func platform() async -> String? {
        if let platform = context.coverage?.platform ?? CargoCoverage.target(context.arguments) { return platform }
        let version = try? await context.reporting.process.capture(
            context.environment["RUSTC"] ?? "rustc", arguments: ["-vV"], environment: context.environment,
            directory: context.directory
        )
        return version?.split(separator: "\n").first { $0.hasPrefix("host: ") }.map { String($0.dropFirst(6)) }
    }

    /// A dirty checkout's every uncommitted change to a tracked file, with its working-tree and HEAD blobs, sent
    /// whatever the basis, fallbacks included, so the run can serve as a baseline.
    private func uncommittedFiles(repository: AbsolutePath) async -> [TestImpactUncommittedFile] {
        guard let dirty = try? await gitController.uncommittedTrackedFiles(workingDirectory: repository), !dirty.isEmpty,
              let files = try? await gitController.uncommittedFiles(workingDirectory: repository)
        else { return [] }
        return files.map { TestImpactUncommittedFile(path: $0.path, status: $0.status, blob: $0.blobId, headBlob: $0.headBlobId) }
    }

    /// Against a server without commit files: the baseline request, then the client's own diff from it. Nil when
    /// selection is off for the project or the request failed.
    private func clientDiffedBasis(
        gitInfo: GitInfo, checkout: GitCheckedOutCommit, repository: AbsolutePath, platform: String, modules: [String]
    ) async -> (TestImpactRunRequest.Basis, [String])? {
        let limits = GitHistoryLimits(remoteAccess: GitHistoryService.remoteAccess(coverage: true))
        var refs = [gitInfo.ref?.hasPrefix("refs/pull/") == true ? gitInfo.ref : nil, gitInfo.baseBranch ?? gitInfo.branch]
            .compactMap { $0 }
        var ancestors: [String] = []
        var baseline = await resolveBaseline(checkout: checkout, ancestors: ancestors, platform: platform)
        if baseline == .unavailable(.historyUnknown) {
            _ = await gitController.deepenShallowClone(workingDirectory: repository, refs: refs, limits: limits)
            refs = []
            ancestors = await gitController.ancestorSHAs(workingDirectory: repository, limit: Self.ancestorLimit)
            baseline = await resolveBaseline(checkout: checkout, ancestors: ancestors, platform: platform)
        }
        switch baseline {
        case .notEnabled:
            return nil
        case let .failed(message):
            warn(message)
            return nil
        case let .unavailable(reason):
            return (.fallback(reason), ancestors)
        case let .baseline(sha, diffCached):
            return (
                await diffBasis(
                    baselineSHA: sha, diffCached: diffCached, repository: repository, refs: refs, limits: limits,
                    modules: modules
                ),
                ancestors
            )
        }
    }

    /// Up to five of the files that made the checkout dirty, so a CI log shows the cause.
    static func dirtyDetail(_ paths: [String]) -> String? {
        guard !paths.isEmpty else { return nil }
        let shown = paths.sorted().prefix(5)
        let rest = paths.count - shown.count
        return shown.joined(separator: ", ") + (rest > 0 ? " and \(rest) more" : "")
    }

    private func resolveBaseline(
        checkout: GitCheckedOutCommit, ancestors: [String], platform: String
    ) async -> TestImpactBaselineResolution {
        await resolveBaselineService.resolveTestImpactBaseline(
            fullHandle: context.reporting.handle, serverURL: context.reporting.serverURL, buildSystem: "cargo",
            scope: scope, commitSHA: checkout.sha, parentSHAs: checkout.parentSHAs, ancestorSHAs: ancestors,
            platform: platform
        )
    }

    // swiftlint:disable:next function_parameter_count
    private func diffBasis(
        baselineSHA: String, diffCached: Bool, repository: AbsolutePath, refs: [String], limits: GitHistoryLimits,
        modules: [String]
    ) async -> TestImpactRunRequest.Basis {
        let dirty = (try? await gitController.uncommittedTrackedFiles(workingDirectory: repository)).map { !$0.isEmpty } ?? true
        if diffCached, !dirty { return .baseline(sha: baselineSHA, changedFiles: nil, dirty: false) }
        guard case let .changed(changes)? = try? await gitController.changedFiles(
            workingDirectory: repository, since: baselineSHA, deepening: refs, limits: limits
        ) else { return .fallback(.historyUnavailable) }
        let packages = await packageDirectories(repository: repository)
        return .baseline(
            sha: baselineSHA,
            changedFiles: changes.files.map {
                TestImpactChangedFile(
                    path: $0.path, status: $0.status, blob: $0.blobId,
                    affectedModules: Self.affectedModules(path: $0.path, packages: packages, modules: modules),
                    dirty: $0.dirty
                )
            },
            dirty: changes.dirty
        )
    }

    /// The test binaries a changed file can add tests to: every binary of the package whose directory holds it, as
    /// any file of a package can be a module of its library, binaries or integration tests. The server reads it only
    /// for added files, so a binary that gained one is never skipped whole and a test the file adds runs.
    static func affectedModules(path: String, packages: [(name: String, directory: String)], modules: [String]) -> [String] {
        guard let package = packages.filter({ $0.directory.isEmpty || path.hasPrefix($0.directory + "/") })
            .max(by: { $0.directory.count < $1.directory.count })
        else { return [] }
        return modules.filter { $0 == package.name || $0.hasPrefix(package.name + "::") }
    }

    /// Each workspace package's name and directory, relative to the repository.
    private func packageDirectories(repository: AbsolutePath) async -> [(name: String, directory: String)] {
        let metadata = await context.reporting.process.packageMetadata(
            executable: context.executable, arguments: context.arguments, directory: context.directory,
            environment: context.environment
        )
        let root = repository.pathString
        return (metadata?["packages"] as? [[String: Any]] ?? []).compactMap { package in
            guard let name = package["name"] as? String, let manifest = package["manifest_path"] as? String else { return nil }
            let directory = (manifest as NSString).deletingLastPathComponent
            guard directory == root || directory.hasPrefix(root + "/") else { return nil }
            return (name, String(directory.dropFirst(min(root.count + 1, directory.count))))
        }
    }

    /// The project's tracked-file patterns and coverage paths, relative to the repository as the server matches them.
    /// Both are written relative to the Cargo workspace root; a pattern outside the repository can't match a changed
    /// file.
    private func scopePatterns(repository: AbsolutePath) async -> (trackedFiles: [String], paths: [String]) {
        let trackedFiles = context.reporting.selectionTrackedFiles ?? []
        let paths = context.reporting.coveragePaths
        guard !trackedFiles.isEmpty || !paths.isEmpty else { return ([], []) }
        let metadata = await context.reporting.process.packageMetadata(
            executable: context.executable, arguments: context.arguments, directory: context.directory,
            environment: context.environment
        )
        let workspace = metadata?["workspace_root"] as? String ?? context.directory.pathString
        return (
            Self.repositoryRelative(trackedFiles, workspace: workspace, repository: repository.pathString),
            CargoCoveragePaths.resolve(paths, metadata: metadata, workspace: workspace, repository: repository.pathString)
        )
    }

    static func repositoryRelative(_ patterns: [String], workspace: String, repository: String) -> [String] {
        patterns.compactMap { pattern in
            let excluded = pattern.hasPrefix("!")
            let path = excluded ? String(pattern.dropFirst()) : pattern
            let absolute = CargoProcess
                .path(URL(fileURLWithPath: (path as NSString).isAbsolutePath ? path : (workspace as NSString)
                        .appendingPathComponent(path))
                    .standardized.path)
            guard absolute.hasPrefix(CargoProcess.path(repository) + "/") else { return nil }
            return (excluded ? "!" : "") + absolute.dropFirst(repository.count + 1)
        }
    }

    /// The binaries none of whose tests run.
    static func unselectedModules(_ skippedTests: [SkippedTest]) -> Set<String> {
        Set(skippedTests.filter { $0.name == nil && ($0.suite ?? "").isEmpty }.map(\.module))
    }

    /// A nextest filterset matching the tests the skip list names in `modules`, or nil when it names none: a binary
    /// by its ID, a test by its full Rust path, and a suite by the paths it prefixes.
    static func skipFilterset(_ skippedTests: [SkippedTest], modules: Set<String>) -> String? {
        var clauses: [String] = []
        let byModule = Dictionary(grouping: skippedTests.filter { modules.contains($0.module) }, by: \.module)
        for module in byModule.keys.sorted() {
            let binary = "binary_id(=\(CargoInvocation.filterLiteral(module)))"
            let entries = byModule[module] ?? []
            if entries.contains(where: { $0.name == nil && ($0.suite ?? "").isEmpty }) {
                clauses.append(binary)
                continue
            }
            let tests = entries.map { entry -> String in
                let suite = entry.suite ?? ""
                guard let name = entry.name else {
                    let prefix = NSRegularExpression.escapedPattern(for: suite + "::").replacingOccurrences(of: "/", with: "\\/")
                    return "test(/^\(prefix)/)"
                }
                return "test(=\(CargoInvocation.filterLiteral(suite.isEmpty ? name : "\(suite)::\(name)")))"
            }
            clauses.append("(\(binary) and (\(tests.joined(separator: " or "))))")
        }
        return clauses.isEmpty ? nil : clauses.joined(separator: " or ")
    }

    /// The nextest arguments leaving out what the skip list names in `modules`, intersected with the run's own
    /// filtersets, which nextest unites when repeated. A selection can leave nothing to run, which is a success.
    static func excluding(_ skippedTests: [SkippedTest], modules: Set<String>, arguments: [String]) -> [String] {
        guard let skipped = skipFilterset(skippedTests, modules: modules) else { return arguments }
        let excluded = CargoInvocation.intersecting("not (\(skipped))", arguments: arguments)
        guard !excluded.contains(where: { $0 == "--no-tests" || $0.hasPrefix("--no-tests=") }) else { return excluded }
        return CargoInvocation.inserting(["--no-tests", "pass"], into: excluded)
    }

    private static func print(_ message: String) {
        // Cargo's output owns stdout.
        FileHandle.standardError.write(Data((message + "\n").utf8))
    }

    private func warn(_ message: String) {
        let text = "Coverage-based test selection is unavailable, so every test runs: \(message)"
        AlertController.current.warning(.alert("\(text)"))
        FileHandle.standardError.write(Data("warning: \(text)\n".utf8))
    }
}
