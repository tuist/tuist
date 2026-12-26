import FileSystem
import Foundation
import Path
import TuistAlert
import TuistConfigLoader
import TuistProcess
import TuistREAPI
import TuistServer

struct CargoExecutionContext {
    let executable: String
    let directory: AbsolutePath
    let arguments: [String]
    let environment: [String: String]
    let reporting: CargoReporting
    var shardOptions: [String: Int] = [:]
    var coverage: CargoCoverage?
}

public struct CargoCommandService { // swiftlint:disable:this type_body_length
    private let runner: CommandRunning
    /// How long after the session starts anything may wait for the remote connection. It covers the cache token's
    /// round trip and capability negotiation on a slow link, not a cache waking from cold.
    static let connectionWait: Duration = .seconds(5)
    public init(runner: CommandRunning = CommandRunner()) { self.runner = runner }

    public func run(
        arguments: [String],
        environment: [String: String] = ProcessInfo.processInfo.environment,
        directory: AbsolutePath? = nil
    ) async throws {
        var environment = environment
        let directory = try directory ?? AbsolutePath(validating: FileManager.default.currentDirectoryPath)
        // The flag sets the variable `CargoTestImpact.applies` reads from the run's environment.
        let optOut = CargoTestImpact.optingOut(of: arguments)
        let arguments = optOut.arguments
        if optOut.optedOut { environment["TUIST_TEST_SELECTIVE_TESTING"] = "0" }
        let parsed = ["test", "t"].contains(CargoInvocation(arguments).command ?? "")
            ? try CargoTestSelection.planning(arguments) : (arguments: arguments, options: [:])
        let invocation = CargoInvocation(parsed.arguments)
        if let toolchain = invocation.toolchain { environment["RUSTUP_TOOLCHAIN"] = toolchain }
        if arguments.first == "__report" {
            await CargoReporting.send(Array(arguments.dropFirst()))
            return
        }
        if arguments.first == "__script", arguments.count >= 2 {
            try await CargoBuildScript.run(
                real: arguments[1], arguments: Array(arguments.dropFirst(2)), environment: environment,
                directory: directory, runner: runner
            )
            return
        }
        if arguments.first == "__compiler" || arguments.first == "__native" {
            try await CargoCompilerObserver(runner: runner).run(
                Array(arguments.dropFirst()),
                environment: environment,
                directory: directory,
                native: arguments.first == "__native"
            )
            return
        }
        let process = CargoProcess(runner: runner)
        let resolved = try await process.executable(invocation: invocation, environment: environment, directory: directory)
        let executable = resolved.path
        // A rustup proxy pins its selection before Cargo changes directories to compile workspace members.
        if let toolchain = resolved.toolchain { environment["RUSTUP_TOOLCHAIN"] = toolchain }
        try Task.checkCancellation()
        let isSharding = invocation.command == "test-build" || environment["TUIST_SHARD_INDEX"] != nil || !parsed.options.isEmpty
        try validateShardingDirectory(invocation: invocation, isSharding: isSharding)
        if environment["TUIST_CARGO_ACTIVE"] == nil, invocation.observesBuild {
            do {
                if var context = try await context(
                    executable: executable,
                    invocation: invocation,
                    directory: directory,
                    environment: environment,
                    isSharding: isSharding
                ) {
                    context.shardOptions = parsed.options
                    try await decorate(context)
                    return
                }
            } catch let error as CommandError {
                throw error
            } catch {
                if isSharding || Task
                    .isCancelled || error is CancellationError || error is CargoTestSelectionError { throw error }
                if environment["TUIST_DEBUG"] ==
                    "1"
                {
                    FileHandle.standardError
                        .write(Data("Tuist Cargo observation unavailable: \(error.localizedDescription)\n".utf8))
                }
            }
        }
        try await process.execute(
            executable,
            arguments: invocation.cargoArguments,
            environment: environment,
            directory: directory
        )
    }

    private func validateShardingDirectory(invocation: CargoInvocation, isSharding: Bool) throws {
        if invocation.changesDirectory, isSharding,
           !invocation.arguments.contains("--help"), !invocation.arguments.contains("-h")
        {
            throw CargoReportError(
                message: "Rust sharding does not support Cargo's -C option. Change into the workspace before invoking Tuist."
            )
        }
    }

    private func context(
        executable: String,
        invocation: CargoInvocation,
        directory: AbsolutePath,
        environment: [String: String],
        isSharding: Bool
    ) async throws -> CargoExecutionContext? {
        let config = try? await ConfigLoader().loadCargoConfig(path: directory)
        guard let handle = environment["TUIST_PROJECT"] ?? config?.fullHandle else {
            if isSharding {
                throw CargoReportError(
                    message: "Configure a project in tuist.toml, Cargo.toml's [workspace.metadata.tuist] or TUIST_PROJECT before planning or executing shards."
                )
            }
            return nil
        }
        let server = environment["TUIST_URL"] ?? config?.url.absoluteString ?? "https://tuist.dev"
        guard let serverURL = URL(string: server), ["https", "http"].contains(serverURL.scheme ?? ""),
              serverURL.host != nil
        else {
            throw CargoReportError(message: "Invalid Tuist server URL.")
        }
        let reporting = CargoReporting(
            process: CargoProcess(runner: runner),
            directory: directory,
            environment: environment,
            handle: handle,
            serverURL: serverURL,
            uploadsCoverage: CargoCoverage.requested(
                upload: config?.testInsights.coverage.upload ?? false, environment: environment
            ),
            // The coverage strategy is the only one.
            selectionTrackedFiles: config?.testInsights.selectiveTesting.flatMap { $0.strategy == nil ? nil : $0.trackedFiles },
            selectsLocally: config?.testInsights.selectiveTesting?.local ?? false,
            recordsEvidence: CargoCoverage.recordsEvidence(
                scopedToTests: config?.testInsights.coverage.scope == .test, environment: environment
            ),
            coverageScopeIsExplicit: CargoCoverage.scopeIsExplicit(
                configured: config?.testInsights.coverage.scopeIsExplicit == true, environment: environment
            ),
            coveragePaths: config?.testInsights.coverage.paths ?? [],
            // A report that waits for its upload asks while Cargo runs; a detached sender asks itself.
            metadataLimit: CargoReporting.detachesBuilds(environment: environment)
                ? nil : Task { await BuildMetadata.discoverLimit(serverURL: serverURL) }
        )
        return CargoExecutionContext(
            executable: executable,
            directory: directory,
            arguments: invocation.cargoArguments,
            environment: environment,
            reporting: reporting
        )
    }

    private func decorate(_ context: CargoExecutionContext) async throws {
        // Only reports read the metadata, so its probes run alongside the build.
        let metadata = Task { await context.reporting.metadata() }
        let innerWrapper = try CargoConfiguration.compilerWrapper(
            directory: URL(fileURLWithPath: context.directory.pathString),
            arguments: context.arguments,
            environment: context.environment
        )
        try await FileSystem().runInTemporaryDirectory(prefix: "tuist-cargo") { temporary in
            let root = URL(fileURLWithPath: temporary.pathString)
            var environment = context.environment
            environment["TUIST_CARGO_ACTIVE"] = "1"
            environment["TUIST_CARGO_SESSION"] = root.path
            environment["TUIST_CARGO_INNER_WRAPPER"] = innerWrapper
            try CargoCacheSetup.protect(root)
            let configured = CargoExecutionContext(
                executable: context.executable, directory: context.directory, arguments: context.arguments,
                environment: environment, reporting: context.reporting
            )
            let cache = await CargoCacheSetup().prepare(configured, root: root)
            // The token tasks write into this directory, which is removed once this closure returns: they end first,
            // whether the build succeeded or not.
            do {
                if let cache {
                    environment = (try? await CargoClangInvocation.configure(
                        environment: cache.environment, directory: context.directory, process: CargoProcess(runner: runner)
                    )) ?? cache.environment
                }
                // The connection is negotiated, after the cache token arrives, while Cargo runs: nothing waits for it until
                // something misses locally.
                let remoteEnvironment = environment
                let token = cache?.token
                let connecting: Task<(any REAPICacheStoring)?, Never>? = cache != nil
                    && remoteEnvironment["TUIST_CARGO_CACHE_REMOTE_URL"] != nil
                    ? Task {
                        do { guard try await token?.valueUnlessCancelled() != false else { return nil } } catch { return nil }
                        return try? await CargoCompilerObserver.remote(remoteEnvironment, connectionCount: 4)
                    } : nil
                defer { connecting?.cancel() }
                // Whatever needs the remote waits for the connection (a compilation that misses locally, the unit manifest's
                // lookup, uploads after Cargo), but not for a token server or cache that never answers: past the deadline,
                // the session goes on without the remote. One deadline for the session, so a cold build's misses don't each
                // wait it out.
                let connectionDeadline = ContinuousClock.now + Self.connectionWait
                let connection = connecting.map { connecting in
                    Task { await connecting.value(before: connectionDeadline) ?? nil }
                }
                defer { connection?.cancel() }
                #if os(Windows)
                    /// Windows runs the invocation-local compiler hook and the session's file broker.
                    let served = false
                #else
                    /// Hooks served by this process start a small native client instead of the whole Swift binary.
                    var hookServer: CargoHookServer?
                    defer { hookServer?.stop() }
                    if innerWrapper == nil, let directory = environment["TUIST_CARGO_CACHE_DIR"],
                       // At its stable path in the cache: Cargo keys `.rustc_info.json` on the wrapper's path and modification
                       // time, so a per-session copy would make Cargo probe rustc again on every build.
                       let client = CargoHookServer.client(cacheDirectory: URL(fileURLWithPath: directory)),
                       let fallback = try? CargoProcess.ownExecutable(),
                       let server = CargoHookServer(runner: runner, remote: connection)
                    {
                        server.start()
                        hookServer = server
                        // Before units restore, so the digests restoration records stay in memory too.
                        CargoInputHasher.serve(session: root, seed: nil)
                        environment[CargoHookServer.socketVariable] = server.socketPath
                        environment[CargoHookServer.fallbackVariable] = fallback
                        environment[CargoHookServer.nativeVariable] = client.path
                        environment["RUSTC_WRAPPER"] = client.path
                        environment["CARGO_BUILD_RUSTC_WRAPPER"] = nil
                    }
                    let served = hookServer != nil
                #endif
                if !served, innerWrapper == nil {
                    let wrapper = try CargoProcess.installLink(at: root.appendingPathComponent("tuist-cargo-rustc"))
                    environment["RUSTC_WRAPPER"] = wrapper.path
                    environment["CARGO_BUILD_RUSTC_WRAPPER"] = nil
                }
                // Hooks in other processes (the wrapper link) share this process's connection through a file broker;
                // served hooks use it directly.
                let broker = root.appendingPathComponent("cache-broker")
                var brokerReady = false
                if !served, environment["TUIST_CARGO_CACHE_REMOTE_URL"] != nil {
                    do {
                        #if os(Windows)
                            try FileManager.default.createDirectory(at: broker, withIntermediateDirectories: false)
                            try CargoCacheSetup.protect(broker)
                        #else
                            try FileManager.default.createDirectory(
                                at: broker, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
                            )
                        #endif
                        environment["TUIST_CARGO_CACHE_BROKER"] = broker.path
                        brokerReady = true
                    } catch { environment["TUIST_CARGO_CACHE_REMOTE_URL"] = nil }
                }
                // Before the unit cache's key, which holds the flags coverage adds.
                var coverage: CargoCoverage?
                if context.reporting.uploadsCoverage, CargoCoverage.instruments(CargoInvocation(context.arguments)) {
                    (coverage, environment) = await CargoCoverage.prepare(
                        invocation: CargoInvocation(context.arguments), evidence: context.reporting.recordsEvidence,
                        environment: environment, directory: context.directory,
                        root: root, cacheDirectory: environment["TUIST_CARGO_CACHE_DIR"].map { URL(fileURLWithPath: $0) },
                        hooked: innerWrapper == nil, process: CargoProcess(runner: runner)
                    )
                }
                let started = Date()
                environment["TUIST_CARGO_STARTED"] = String(started.timeIntervalSince1970)
                // Like blaze's answers, the session resolves the toolchain and linker once, before Cargo starts its first
                // wave of compilations: hooks that all missed the memo at once would each spawn rustc and xcrun probes.
                let toolchain = cache == nil ? nil : Task { [environment, runner] in
                    try? await CargoToolchainIdentity.resolve(
                        environment["RUSTC"] ?? "rustc", environment: environment, directory: context.directory,
                        process: CargoProcess(runner: runner)
                    )
                }
                defer { if served { CargoInputHasher.stopServing(session: root) } }
                let identities = cache == nil ? nil : Task { [environment, runner] in
                    let process = CargoProcess(runner: runner)
                    let directory = context.directory
                    if let identity = await toolchain?.value, let session = environment["TUIST_CARGO_SESSION"] {
                        identity.prewarm(
                            session: URL(fileURLWithPath: session),
                            cache: environment["TUIST_CARGO_CACHE_DIR"].map { URL(fileURLWithPath: $0) },
                            served: served
                        )
                    }
                    #if os(macOS)
                        _ = try? await CargoToolchainIdentity.linker(
                            environment: environment,
                            directory: directory,
                            process: process
                        )
                    #endif
                }
                var unitCache = cache == nil ? nil : await CargoUnitCache.prepare(
                    executable: context.executable, arguments: context.arguments, environment: environment,
                    directory: context.directory, toolchain: await toolchain?.value, process: CargoProcess(runner: runner)
                )
                // Units and entries already in the local store restore without the remote, so Cargo does not wait for it.
                if unitCache != nil {
                    unitCache?.remote = connection.map { CargoLazyRemote(connection: $0) }
                } else if !served { connecting?.cancel() }
                if let unitCache {
                    if unitCache.remote != nil { environment[CargoCacheJournal.writeBehindVariable] = "1" }
                    environment["TUIST_CARGO_TARGET_DIR"] = unitCache.targetDirectory.path
                    environment["TUIST_CARGO_WORKSPACE_ROOT"] = unitCache.workspaceRoot.path
                    // Recorded compilations and build-script runs need relocatable roots, so they share its scope.
                    if let library = CargoReadRecorder.prepare(cacheDirectory: unitCache.root) {
                        environment["TUIST_CARGO_RECORDER"] = library.path
                        // Served sessions start build-script runs with the hook client as well.
                        environment["TUIST_CARGO_SCRIPT"] = !served ? try? CargoProcess.ownExecutable()
                            : environment["RUSTC_WRAPPER"]
                    }
                }
                let manifest = await unitCache?.manifest()
                let units = unitCache
                // Per-crate entries download while units are restored and Cargo works through dependencies.
                let prefetch = Task { await units?.prefetch(manifest) }
                let restored = await unitCache?.restore(manifest) ?? CargoUnitCache.Restored()
                await identities?.value
                // The repository's crates Cargo sees as fresh may be the other coverage variant, which only Tuist knows.
                if innerWrapper == nil {
                    var profile: URL?
                    if environment[CargoCoverage.rootVariable] != nil {
                        profile = await CargoCoverage.profile(
                            executable: context.executable, arguments: context.arguments, environment: environment,
                            directory: context.directory, targetDirectory: unitCache?.targetDirectory,
                            process: CargoProcess(runner: runner)
                        )
                    }
                    CargoCoverage.reconcile(
                        arguments: context.arguments, environment: environment, profile: profile,
                        cacheDirectory: environment["TUIST_CARGO_CACHE_DIR"].map { URL(fileURLWithPath: $0) },
                        directory: context.directory
                    )
                }
                let child = CargoExecutionContext(
                    executable: context.executable,
                    directory: context.directory,
                    arguments: context.arguments,
                    environment: environment,
                    reporting: context.reporting,
                    shardOptions: context.shardOptions,
                    coverage: coverage
                )
                try await withThrowingTaskGroup(of: Void.self) { group in
                    if brokerReady {
                        group.addTask {
                            try? await CargoRemoteCache.serve(directory: broker, prepare: {
                                // The build may end before the token arrives; the group's cancellation then ends this wait.
                                guard (try await token?.valueUnlessCancelled()) != false else { return nil }
                                return try await CargoCompilerObserver.remote(remoteEnvironment, connectionCount: 4)
                            })
                        }
                    }
                    defer { group.cancelAll() }
                    try Task.checkCancellation()
                    defer { prefetch.cancel() }
                    try await executeSession(child, root: root, started: started, drain: {
                        #if !os(Windows)
                            await hookServer?.drain()
                        #endif
                    }, settle: { succeeded in
                        prefetch.cancel()
                        await prefetch.value
                        await Self.publishDeferred(root: root, units: units)
                        if succeeded { await units?.store(reusing: restored, used: CargoCacheJournal.used(session: root)) }
                    }, metadata: {
                        var result = await metadata.value
                        if let version = await toolchain?.value?.version.split(separator: "\n").first {
                            result["rust_version"] = String(version)
                        } else {
                            result["rust_version"] = await context.reporting.rustVersion()
                        }
                        return result
                    })
                }
            } catch {
                await cache?.close()
                throw error
            }
            await cache?.close()
        }
    }

    /// Uploads what compiler hooks left for after the build (write-behind), even when the build failed.
    private static func publishDeferred(root: URL, units: CargoUnitCache?) async {
        guard let remote = units?.remote else { return }
        await CargoCacheJournal.flush(session: root, remote: remote) { message in
            if ProcessInfo.processInfo.environment["TUIST_DEBUG"] == "1" {
                FileHandle.standardError.write(Data("Tuist Cargo cache: \(message)\n".utf8))
            }
        }
    }

    private func executeSession(
        _ context: CargoExecutionContext,
        root: URL,
        started: Date,
        drain: () async -> Void,
        settle: @escaping @Sendable (_ succeeded: Bool) async -> Void,
        metadata: () async -> [String: Any]
    ) async throws {
        let invocation = CargoInvocation(context.arguments)
        var executionError: Error?
        var nextest: CargoNextestRun?
        var cargoTests: CargoTestResult?
        var selectsCargoTests = false
        do {
            if !context.shardOptions.isEmpty {
                guard context.environment["TUIST_SHARD_INDEX"] == nil else {
                    throw CargoTestSelectionError(message: "Cannot plan and execute a Cargo shard in the same command.")
                }
                try await CargoTestSelection(runner: runner).plan(context, options: context.shardOptions)
            } else if invocation.command == "test-build" {
                try await CargoShardService(runner: runner).plan(
                    arguments: context.arguments,
                    executable: context.executable,
                    directory: context.directory,
                    environment: context.environment,
                    fullHandle: context.reporting.handle,
                    serverURL: context.reporting.serverURL,
                    select: CargoTestImpact.applies(context)
                        ? { await CargoTestImpact(context: context).decide(modules: $0) } : nil
                )
            } else {
                if invocation.isNextestRun {
                    nextest = try await CargoNextestService(runner: runner).prepare(context, root: root)
                } else if context.environment["TUIST_SHARD_INDEX"] != nil, !invocation.executesTests {
                    throw CargoTestSelectionError(message: "Execute plain Cargo shards with 'tuist cargo test'.")
                }
                if invocation.executesTests {
                    let quarantine = await CargoTestQuarantine.fetch(context)
                    let planned = CargoTestRunner.applies(context)
                    if context.environment["TUIST_SHARD_INDEX"] != nil || !quarantine.muted.isEmpty || !quarantine.skipped
                        .isEmpty
                    {
                        selectsCargoTests = true
                        try await CargoTestSelection(runner: runner).execute(
                            context, quarantine: quarantine, root: planned ? root : nil
                        ) { cargoTests = $0 }
                    } else if planned {
                        let selection = await CargoTestSelection(runner: runner).select(context)
                        let tested = try await CargoTestSelection(runner: runner).planned(
                            context, root: root, quarantine: [], skipped: selection.skippedTests
                        )
                        try await CargoTestService(runner: runner).execute(tested) {
                            cargoTests = $0
                            cargoTests?.selection = selection
                        }
                    } else if CargoTestService.observes(invocation, environment: context.environment) {
                        try await CargoTestService(runner: runner).execute(context) { cargoTests = $0 }
                    } else {
                        try await context.reporting.process.execute(
                            context.executable, arguments: context.arguments,
                            environment: context.environment, directory: context.directory
                        )
                    }
                } else {
                    try await context.reporting.process.execute(
                        context.executable,
                        arguments: nextest?.arguments ?? context.arguments,
                        environment: context.environment,
                        directory: context.directory
                    )
                }
            }
        } catch { executionError = error }
        let finished = Date()
        // Hooks publish after reporting their compiler's exit; their measurements and stored entries are complete
        // once they are done.
        await drain()
        // The cache's own work after the build (uploading what hooks left behind, collecting units) reads the blob store
        // and the target directory, not the records reporting reads, so it runs alongside reporting.
        let settling = Task { [succeeded = executionError == nil] in await settle(succeeded) }
        let metadata = await metadata()
        if context.shardOptions.isEmpty, invocation.reportsBuild, !invocation.executesTests || cargoTests != nil {
            await context.reporting.build(
                root: root,
                started: started,
                finished: finished,
                command: invocation.command ?? "",
                arguments: invocation.arguments,
                metadata: metadata,
                failed: executionError != nil,
                testResult: cargoTests
            )
        }
        if let nextest {
            let modules = (try? NextestReport.read(nextest.junitURL))?.modules ?? []
            let coverage = await coverageReport(
                context, binaries: nextest.inventory?.binaries ?? [:], executables: nextest.inventory?.executables,
                modules: modules, failed: executionError != nil, remaps: nextest.inventory?.sourceRemaps ?? [],
                // What a selection left out isn't the caller's, but the run's coverage doesn't hold it.
                selectionSkipped: !nextest.selection.skippedTests.isEmpty, answeredScope: nextest.selection.coverageScope
            )
            await context.reporting.tests(run: nextest, metadata: metadata, failed: executionError != nil, coverage: coverage)
        }
        if let report = cargoTests?.report {
            let selection = cargoTests?.selection ?? .none
            let coverage = await coverageReport(
                context, binaries: report.binaries, modules: report.modules, failed: executionError != nil,
                selectionSkipped: !selection.skippedTests.isEmpty, answeredScope: selection.coverageScope
            )
            await context.reporting.tests(
                report: report, metadata: metadata, failed: executionError != nil,
                shardID: cargoTests?.shardID, shardIndex: cargoTests?.shardIndex, testImpactRunID: selection.runID,
                coverage: coverage
            )
        }
        await settling.value
        if let executionError {
            if selectsCargoTests, !(executionError is CommandError), !(executionError is CancellationError) {
                throw CargoTestSelectionError(message: executionError.localizedDescription)
            }
            throw executionError
        }
    }

    /// What the test run says about coverage: off unless it was set up to collect it, and otherwise what it measured
    /// over the test binaries it reported (`binaries`, by path, to their module) and what its caller left out.
    private func coverageReport(
        _ context: CargoExecutionContext, binaries: [String: String], executables: [String]? = nil,
        modules: [[String: Any]], failed: Bool,
        remaps: [(from: String, to: String)] = [], selectionSkipped: Bool = false, answeredScope: String? = nil
    ) async -> CargoCoverage.Report {
        guard let coverage = context.coverage else { return CargoCoverage.Report(enabled: false) }
        var tests: [(module: String, suite: String, name: String)] = [] // swiftlint:disable:this large_tuple
        var ran: [String] = []
        for module in modules {
            guard let moduleName = module["name"] as? String else { continue }
            for test in module["test_cases"] as? [[String: Any]] ?? [] {
                guard let name = test["name"] as? String else { continue }
                let suite = test["test_suite_name"] as? String ?? ""
                tests.append((moduleName, suite, name))
                if test["status"] as? String != "skipped" {
                    ran.append(CargoCoverage.identifier(module: moduleName, suite: suite, name: name))
                }
            }
        }
        let metadata = await context.reporting.process.packageMetadata(
            executable: context.executable, arguments: context.arguments, directory: context.directory,
            environment: context.environment
        )
        let repositoryRoot = (try? await context.reporting.process.capture(
            "git", arguments: ["rev-parse", "--show-toplevel"], environment: context.environment, directory: context.directory
        ))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let instrumentedRan = CargoCoverage.instrumentedRuns(modules: modules)
        let narrowed = CargoCoverage.narrowed(context.arguments)
        var report = CargoCoverage.Report(
            enabled: true,
            onlyTestIdentifiers: narrowed ? ran : nil,
            toolVersion: coverage.toolVersion, platform: coverage.platform, repositoryRoot: repositoryRoot
        )
        guard !repositoryRoot.isEmpty else {
            AlertController.current
                .warning(.alert("The run's code coverage was not collected: the project is not in a Git repository."))
            return report
        }
        let workspaceRoot = metadata?["workspace_root"] as? String ?? context.directory.pathString
        let paths = CargoCoveragePaths.resolve(
            context.reporting.coveragePaths, metadata: metadata, workspace: workspaceRoot, repository: repositoryRoot
        )
        report.result = await coverage.collect(
            binaries: binaries,
            executables: executables,
            tests: tests,
            packages: Self.coveragePackages(metadata),
            workspaceRoot: workspaceRoot,
            repositoryRoot: repositoryRoot,
            paths: paths,
            workingDirectory: context.directory.pathString,
            remaps: remaps,
            partial: CargoCoverage.partial(context.arguments, failed: failed) || selectionSkipped,
            executed: tests.isEmpty || instrumentedRan > 0
        ) ?? CargoCoverage.unexecuted(
            selectionSkipped: selectionSkipped, tests: tests.count, ran: instrumentedRan, paths: paths
        )
        if CargoCoverage.dropsEvidence(answeredScope: answeredScope, explicit: context.reporting.coverageScopeIsExplicit) {
            report.result?.evidence = nil
        }
        return report
    }

    /// The packages of `cargo metadata`, with the sources of their test, bench and example targets and the names of
    /// their executables.
    private static func coveragePackages(_ metadata: [String: Any]?) -> [CargoCoverage.Package] {
        (metadata?["packages"] as? [[String: Any]] ?? []).compactMap { package -> CargoCoverage.Package? in
            guard let name = package["name"] as? String, let manifest = package["manifest_path"] as? String else { return nil }
            let targets = package["targets"] as? [[String: Any]] ?? []
            let sources = targets.compactMap { target -> String? in
                let kinds = target["kind"] as? [String] ?? []
                return kinds.contains(where: { ["test", "bench", "example"].contains($0) }) ? target["src_path"] as? String : nil
            }
            return CargoCoverage.Package(
                name: name, directory: (manifest as NSString).deletingLastPathComponent, testSources: Set(sources),
                executables: targets.filter { ($0["kind"] as? [String])?.contains("bin") == true }
                    .compactMap { $0["name"] as? String }
            )
        }
    }

    static func milliseconds(_ seconds: Double) -> Int { Int(min(max((seconds * 1000).rounded(), 0), Double(UInt32.max))) }
    static func listArguments(_ arguments: [String]) -> [String] { CargoNextestService.listArguments(arguments) }
}
