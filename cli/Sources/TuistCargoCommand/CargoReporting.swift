import Foundation
#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif
import Path
import TOMLDecoder
import TuistAlert
import TuistCI
import TuistEnvironment
import TuistGit
import TuistServer

struct CargoBuildOutcome {
    let finished: Date
    let failed: Bool

    static func test(_ result: CargoTestResult, compilations: [CargoCompilation]) -> Self? {
        // Tests can invoke Cargo themselves and append failed compiler rows after the outer build succeeded.
        if let finished = result.buildFinished { return Self(finished: finished, failed: false) }
        guard result.canReportBuildFailure, result.report == nil, compilations.contains(where: { $0.status == "failure" }) else {
            return nil
        }
        return Self(finished: result.finished, failed: true)
    }

    func compilations(_ rows: [CargoCompilation], started: Date) -> [CargoCompilation] {
        let duration = CargoCommandService.milliseconds(finished.timeIntervalSince(started))
        // Compiler start offsets and durations are rounded independently to milliseconds.
        return rows.filter {
            (0 ... duration).contains($0.startOffsetMs)
                && (0 ... duration - $0.startOffsetMs + 1).contains($0.durationMs)
        }
    }
}

struct CargoReporting { // swiftlint:disable:this type_body_length
    let process: CargoProcess
    let directory: AbsolutePath
    let environment: [String: String]
    let handle: String
    let serverURL: URL
    /// Whether test runs collect code coverage (the configuration's `[test_insights.coverage] upload`, or
    /// `TUIST_COVERAGE_UPLOAD`).
    var uploadsCoverage = false
    /// The tracked-file patterns, relative to the workspace root, when the project opts into coverage-based test
    /// selection (`[selective_testing] strategy = "coverage"`); nil when it doesn't.
    var selectionTrackedFiles: [String]?
    /// Whether selection runs outside CI too (`[selective_testing] local = true`).
    var selectsLocally = false
    /// Whether a run with coverage records per-test evidence: coverage scoped to tests (`[test_insights.coverage] scope`,
    /// `TUIST_TEST_COVERAGE_SCOPE`).
    var recordsEvidence = false
    /// Whether the run set its coverage scope itself (`CargoCoverage.scopeIsExplicit`), which then wins over the one
    /// the project's branch rules choose.
    var coverageScopeIsExplicit = false
    /// The coverage paths (`[test_insights.coverage] paths`), relative to the workspace root (`CargoCoveragePaths`).
    var coveragePaths: [String] = []
    /// The server's custom-metadata limit, discovered while Cargo runs so the report does not wait on another request.
    var metadataLimit: Task<Int, Never>?

    func metadata() async -> [String: Any] {
        let ci = CIController().ciInfo()
        // As `tuist test` reports it: `CI` marks a run on a CI system Tuist doesn't detect, whose provider stays unset.
        var result: [String: Any] = ["is_ci": ci != nil || Environment.current.isCI]
        // Concurrently: the build waits for none of them, but each costs a process start.
        func capture(_ executable: String, _ arguments: [String]) async -> String? {
            try? await process.capture(executable, arguments: arguments, environment: environment, directory: directory)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        // One `rev-parse` answers both: the commit, then the branch.
        async let revisions = capture("git", ["rev-parse", "HEAD", "--abbrev-ref", "HEAD"])
        async let origin = capture("git", ["remote", "get-url", "origin"])
        async let ciBranch = GitController.ciBranch(environment: environment)
        let lines = await revisions?.split(separator: "\n").map(String.init) ?? []
        // Like `gitInfo`: the environment's branch first, and a detached checkout, which git names `HEAD`, has none.
        result["git_branch"] = await ciBranch ?? (lines.count == 2 && lines[1] != "HEAD" ? lines[1] : nil)
        result["git_commit_sha"] = lines.count == 2 ? lines[0] : nil
        result["git_remote_url_origin"] = await origin.map(GitController.remoteWithoutCredentials)
        result["ci_provider"] = ci.map { String(describing: $0.provider) }
        result["ci_run_id"] = ci?.runId
        result["ci_project_handle"] = ci?.projectHandle
        result["ci_host"] = ci?.host
        result["git_ref"] = environment["GITHUB_REF"] ?? environment["CI_COMMIT_REF_NAME"]
        return result
    }

    /// `rustc --version`, for sessions that did not resolve the toolchain's identity, whose `-vV` starts with it.
    func rustVersion() async -> String? {
        try? await process.capture("rustc", arguments: ["--version"], environment: environment, directory: directory)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func build(
        root: URL,
        started: Date,
        finished: Date,
        command: String,
        arguments: [String],
        metadata: [String: Any],
        failed: Bool,
        testResult: CargoTestResult? = nil
    ) async {
        let events = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        var remainingBytes = 40_000_000
        let compilations = events.filter { $0.pathExtension == "json" }.prefix(20000).compactMap { url -> CargoCompilation? in
            guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 2_000_000, size <= remainingBytes,
                  let data = try? Data(contentsOf: url) else { return nil }
            remainingBytes -= data.count
            return try? JSONDecoder().decode(CargoCompilation.self, from: data)
        }
        let outcome: CargoBuildOutcome
        if let testResult {
            guard let measured = CargoBuildOutcome.test(testResult, compilations: compilations) else {
                if environment["TUIST_DEBUG"] == "1" {
                    FileHandle.standardError
                        .write(Data("Tuist Cargo reporting: build phase was not measured; skipping build report.\n".utf8))
                }
                return
            }
            outcome = measured
        } else {
            outcome = CargoBuildOutcome(finished: finished, failed: failed)
        }
        let reportedCompilations = testResult?.buildFinished == nil
            ? compilations : outcome.compilations(compilations, started: started)
        guard let compilationData = try? JSONEncoder().encode(reportedCompilations),
              let rows = try? JSONSerialization.jsonObject(with: compilationData) else { return }
        var payload = metadata
        payload.merge(
            [
                "id": UUID().uuidString,
                "duration_ms": CargoCommandService.milliseconds(outcome.finished.timeIntervalSince(started)),
                "started_at": ISO8601DateFormatter().string(from: started),
                "status": outcome.failed ? "failure" : "success",
                "command": command,
                "contract_version": "1",
                "compilations": rows,
            ],
            uniquingKeysWith: { _, new in new }
        )
        // How much custom metadata the server takes is a round trip a no-op build finishes before, so whoever sends the
        // report asks and applies it (`resolveMetadata`).
        payload[Self.pendingMetadataKey] = pendingMetadata()
        // An inline upload warns from the server's own limit (`submit`). A detached one has no terminal by then, so this
        // warns before Cargo exits about what no server limit accepts; what exceeds only a lower limit is dropped quietly.
        if Self.detachesBuilds(environment: environment), buildMetadata(limit: BuildMetadata.maximumLimit) == nil {
            AlertController.current.warning(.alert("Cargo build metadata is invalid and was omitted from the report."))
        }
        if let cache = CargoCacheReport.read(root: root) {
            payload["cache"] = cache
            if environment["TUIST_DEBUG"] == "1",
               let tasks = (cache["details"] as? [String: Any])?["tasks"] as? [[String: Any]]
            {
                let lines = tasks.map { "Tuist Cargo cache: \($0["status"] ?? "") \($0["kind"] ?? "") \($0["name"] ?? "")\n" }
                FileHandle.standardError.write(Data(lines.sorted().joined().utf8))
                // Hits served after their sources agreed are not compilations, so they are not counted here.
                let verified = tasks.filter { $0["status"] as? String == "verification" }.count
                if verified > 0 {
                    FileHandle.standardError.write(Data(
                        "Tuist Cargo cache: verified \(verified) hits by running them, \((cache["divergences"] as? UInt64) ?? 0) divergent\n"
                            .utf8
                    ))
                }
            }
        }
        let options = Array(arguments.prefix { $0 != "--" })
        if CargoUnitCache.value("--lockfile-path", in: options) == nil {
            let base = URL(fileURLWithPath: directory.pathString, isDirectory: true)
            let manifest = CargoUnitCache.value("--manifest-path", in: options)
            payload[Self.pendingDirectoryKey] = manifest.map {
                URL(fileURLWithPath: $0, relativeTo: base).standardizedFileURL.deletingLastPathComponent().path
            } ?? directory.pathString
        }
        await submit(payload, kind: "builds")
    }

    func buildMetadata(limit: Int) -> [String: Any]? {
        Self.customMetadata(pendingMetadata(), limit: limit)
    }

    /// The parts of a build's custom metadata, before the server's limit applies.
    func pendingMetadata() -> [String: Any] {
        [
            "tags": (environment["TUIST_BUILD_TAGS"] ?? "").split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty },
            "explicit": BuildMetadata.explicitValues(environment: environment),
            "observations": BuildMetadata.observations(environment: environment),
        ]
    }

    /// Where a build report holds the parts of its custom metadata until it is sent.
    static let pendingMetadataKey = "tuist_cargo_pending_custom_metadata"

    /// Replaces a build report's pending metadata with the custom metadata the server's limit allows. Cargo did not
    /// previously accept custom_metadata, so this waits for cluster-wide support even for small maps. `true` when the
    /// server takes custom metadata but this report's is invalid for its limit and was left out.
    @discardableResult static func resolveMetadata(_ payload: inout [String: Any], limit: () async -> Int) async -> Bool {
        guard let pending = payload.removeValue(forKey: pendingMetadataKey) as? [String: Any] else { return false }
        let limit = await limit()
        payload["custom_metadata"] = customMetadata(pending, limit: limit)
        return limit > 20 && payload["custom_metadata"] == nil
    }

    private static func customMetadata(_ pending: [String: Any], limit: Int) -> [String: Any]? {
        guard limit > 20 else { return nil }
        let tags = pending["tags"] as? [String] ?? []
        let explicit = pending["explicit"] as? [String: String] ?? [:]
        let observations = pending["observations"] as? [String: String] ?? [:]
        guard tags.count <= 50, explicit.count <= limit,
              tags.allSatisfy({ $0.count <= 50 && $0.range(of: "^[a-zA-Z0-9_-]+$", options: .regularExpression) != nil }),
              explicit.allSatisfy({ $0.key.count <= 50 && $0.value.count <= 500 })
        else { return nil }
        return [
            "tags": tags,
            "values": BuildMetadata.merge(
                explicit: explicit,
                observations: observations,
                limit: limit
            ),
        ]
    }

    func tests(run: CargoNextestRun, metadata: [String: Any], failed: Bool, coverage: CargoCoverage.Report? = nil) async {
        guard let current = CargoNextestRun.fingerprint(run.junitURL), current != run.previousReport,
              let report = try? NextestReport.read(run.junitURL) else { return }
        var payload = metadata
        payload.merge(
            [
                "id": UUID().uuidString,
                "build_system": "cargo",
                "duration": report.duration,
                "status": failed ? "failure" : "success",
                "test_modules": report.modules,
                "scheme": CargoNextestRun.scheme(label: environment["TUIST_SCHEME"]),
                "execution_mode": "parallel",
            ],
            uniquingKeysWith: { _, new in new }
        )
        if let inventory = run.inventory { payload["enumerated_tests"] = inventory.enumeration }
        if let shardID = run.shardID { payload["shard_plan_id"] = shardID; payload["shard_index"] = run.shardIndex }
        if let runID = run.selection.runID { payload["test_impact_run_id"] = runID }
        await submitTests(payload, coverage: coverage)
    }

    func tests(
        report: CargoTestReport, metadata: [String: Any], failed: Bool, shardID: String? = nil, shardIndex: Int? = nil,
        testImpactRunID: String? = nil, coverage: CargoCoverage.Report? = nil
    ) async {
        var payload = metadata
        payload.merge(
            [
                "id": UUID().uuidString,
                "build_system": "cargo",
                "duration": report.duration,
                "status": failed ? "failure" : "success",
                "test_modules": report.modules,
                "scheme": CargoTestReport.scheme(label: environment["TUIST_SCHEME"]),
            ],
            uniquingKeysWith: { _, new in new }
        )
        if let shardID { payload["shard_plan_id"] = shardID; payload["shard_index"] = shardIndex }
        if let testImpactRunID { payload["test_impact_run_id"] = testImpactRunID }
        await submitTests(payload, coverage: coverage)
    }

    /// Submits a test run with what it says about coverage: whether it was set up to collect it, and, when it was,
    /// the commit's Git history (uploaded before the run, its file listing after), the tests a narrowed run ran,
    /// the coverage, inline or uploaded first when large, and the evidence.
    private func submitTests(_ payload: [String: Any], coverage: CargoCoverage.Report?) async {
        var payload = payload
        payload["coverage_enabled"] = coverage?.enabled ?? false
        guard let coverage, coverage.enabled else { return await submit(payload, kind: "tests") }
        let git = GitController()
        // The checkout's top level, as selection keys what it sent, so a workspace in a subdirectory doesn't send it again.
        let repository = (try? await git.topLevelGitDirectory(workingDirectory: directory)) ?? directory
        let history: CollectedGitHistory?
        if let gitInfo = try? await git.gitInfo(workingDirectory: repository) {
            // The commits, the branch heads and the commit's files together, unless selection already sent them.
            history = await GitHistoryService().sync(
                gitInfo: gitInfo, workingDirectory: repository, fullHandle: handle, serverURL: serverURL, coverage: true
            )
        } else {
            history = nil
        }
        if let history {
            let fields: [String: Any?] = [
                "base_branch": history.payload.baseBranch,
                "merge_base_sha": history.payload.mergeBaseSHA,
                "is_pull_request": history.payload.isPullRequest,
                "pull_request_number": history.payload.pullRequestNumber,
                "git_object_format": history.payload.objectFormat,
                "history_source": history.payload.source,
                "history_fallback_reason": history.payload.fallbackReason,
                "git_dirty": history.payload.dirty,
                // The commit the history and the listing describe (`gitInfo`: the checkout's HEAD).
                "git_commit_sha": history.history.headSHA.isEmpty ? nil : history.history.headSHA,
                "git_branch": history.branch,
            ]
            for case let (key, value?) in fields {
                payload[key] = value
            }
        }
        if let identifiers = coverage.onlyTestIdentifiers { payload["only_test_identifiers"] = identifiers }
        if let result = coverage.result {
            let testRunID = payload["id"] as? String ?? ""
            let threshold = (try? await GetCoverageSettingsService().inlineThresholdBytes(
                fullHandle: handle,
                serverURL: serverURL
            ))
                ?? 5_000_000
            if let block = await coverageBlock(result, coverage: coverage, testRunID: testRunID, threshold: threshold) {
                payload["coverage"] = block
            }
            if let evidence = result.evidence {
                let inlineCoverage = ((payload["coverage"] as? [String: Any])?["files"]).flatMap {
                    try? JSONSerialization.data(withJSONObject: $0).count
                } ?? 0
                payload["coverage_evidence"] = await evidencePayload(
                    evidence, testRunID: testRunID, threshold: threshold, budget: Self.reportBodyLimitBytes - inlineCoverage
                )
            }
        }
        await submit(payload, kind: "tests")
        await GitHistoryService().uploadFiles(
            history, workingDirectory: repository, fullHandle: handle, serverURL: serverURL, coverage: true
        )
    }

    /// The server's limit on a test run's body, which it holds a deflated body's inflated size to.
    static let reportBodyLimitBytes = 50_000_000

    /// The run's evidence inline, or, when its uncompressed size is past the server's inline threshold or past what the
    /// report's body limit leaves once the coverage is in, uploaded first as DEFLATE-compressed NDJSON (one scope per
    /// line, files by path) and named by its storage key, with what stays beside the scopes. A server without
    /// evidence uploads, or a failed upload, keeps it inline.
    static func evidencePayload(
        _ evidence: [String: Any], testRunID: String, threshold: Int, budget: Int,
        createUpload: (String) async throws -> (storageKey: String, uploadURL: URL)?,
        upload: (URL, URL) async throws -> Void
    ) async -> [String: Any] {
        let paths = evidence["paths"] as? [String] ?? []
        let scopes = evidence["scopes"] as? [[String: Any]] ?? []
        guard !scopes.isEmpty else { return evidence }
        let lines = scopes.compactMap { scope -> Data? in
            var line = scope
            line["files"] = (scope["files"] as? [Int] ?? []).compactMap { $0 < paths.count ? paths[$0] : nil }
            return try? JSONSerialization.data(withJSONObject: line, options: [.sortedKeys, .withoutEscapingSlashes])
        }
        let ndjson = lines.reduce(into: Data()) { $0.append($1); $0.append(UInt8(ascii: "\n")) }
        guard ndjson.count > min(threshold, budget) else { return evidence }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("tuist-evidence-\(UUID().uuidString).deflate")
        defer { try? FileManager.default.removeItem(at: file) }
        do {
            guard let target = try await createUpload(testRunID) else { return evidence }
            try CargoCoverage.deflate(ndjson).write(to: file)
            try await upload(file, target.uploadURL)
            var payload = evidence
            payload["paths"] = nil
            payload["scopes"] = nil
            payload["storage_key"] = target.storageKey
            return payload
        } catch {
            AlertController.current
                .warning(
                    .alert(
                        "The run's coverage evidence could not be uploaded, so it was sent inline: \(error.localizedDescription)"
                    )
                )
            return evidence
        }
    }

    private func evidencePayload(_ evidence: [String: Any], testRunID: String, threshold: Int, budget: Int) async
        -> [String: Any]
    {
        await Self.evidencePayload(
            evidence, testRunID: testRunID, threshold: threshold, budget: budget,
            createUpload: { [handle, serverURL] in
                try await CreateCoverageUploadService().createEvidenceUpload(
                    fullHandle: handle, serverURL: serverURL, testRunId: $0
                )
            },
            upload: { try await CoverageFileUploader().upload(file: AbsolutePath(validating: $0.path), to: $1) }
        )
    }

    private func coverageBlock(
        _ result: CargoCoverage.Result, coverage: CargoCoverage.Report, testRunID: String, threshold: Int
    ) async -> [String: Any]? {
        var block: [String: Any] = [
            "tool": "llvm-cov", "tool_version": coverage.toolVersion, "platform": coverage.platform, "partial": result.partial,
        ]
        if !result.paths.isEmpty { block["paths"] = result.paths }
        var files = result.files
        let paths = files.compactMap { $0["path"] as? String }
        let blobs = await CargoCoverage.blobIDs(
            paths: paths, root: coverage.repositoryRoot, process: process, environment: environment
        )
        for index in files.indices {
            if let path = files[index]["path"] as? String, let blob = blobs[path] { files[index]["git_blob_id"] = blob }
        }
        let lines = files.compactMap { try? JSONSerialization.data(withJSONObject: $0) }
        let ndjson = Data(lines.joined(separator: Data("\n".utf8)))
        // The server holds an inline run to its body limit after inflating it, and coverage compresses tenfold or
        // more, so the inline decision reads the uncompressed size.
        guard ndjson.count > threshold else {
            block["files"] = files
            return block
        }
        let compressed = CargoCoverage.deflate(ndjson)
        do {
            let upload = try await CreateCoverageUploadService().createCoverageUpload(
                fullHandle: handle, serverURL: serverURL, testRunId: testRunID
            )
            let file = FileManager.default.temporaryDirectory
                .appendingPathComponent("tuist-coverage-\(UUID().uuidString).deflate")
            defer { try? FileManager.default.removeItem(at: file) }
            try compressed.write(to: file)
            try await CoverageFileUploader().upload(file: AbsolutePath(validating: file.path), to: upload.uploadURL)
            block["storage_key"] = upload.storageKey
            return block
        } catch {
            AlertController.current
                .warning(.alert("The run's code coverage could not be uploaded: \(error.localizedDescription)"))
            return nil
        }
    }

    /// Whether a detached process sends build reports. A build report doesn't change what the build did, so on a
    /// developer's machine the command exits with Cargo. CI waits for the upload: its machine may be gone before a
    /// detached one ends. Debugging waits too, to print the server's answer. So does a container's first process
    /// (`docker run --rm image tuist cargo build`): the container, and the detached sender with it, stops when it exits.
    static func detachesBuilds(environment: [String: String]) -> Bool {
        environment["TUIST_DEBUG"] != "1" && CIController().ciInfo() == nil && !Environment.current.isCI && ProcessInfo
            .processInfo.processIdentifier != 1
    }

    private func submit(_ payload: [String: Any], kind: String) async {
        do {
            if kind == "builds", Self.detachesBuilds(environment: environment),
               Self.detach(try JSONSerialization.data(withJSONObject: payload), kind: kind, handle: handle, serverURL: serverURL)
            { return }
            var payload = payload
            if await Self.resolveMetadata(&payload, limit: {
                if let metadataLimit { return await metadataLimit.value }
                return await BuildMetadata.discoverLimit(serverURL: serverURL)
            }), !(Self.detachesBuilds(environment: environment) && buildMetadata(limit: BuildMetadata.maximumLimit) == nil) {
                // Unless it already warned while it meant to detach.
                AlertController.current.warning(.alert("Cargo build metadata is invalid and was omitted from the report."))
            }
            try await Self.publish(payload, handle: handle, serverURL: serverURL, kind: kind)
        } catch {
            if environment["TUIST_DEBUG"] ==
                "1" { FileHandle.standardError.write(Data("Tuist Cargo reporting: \(error.localizedDescription)\n".utf8)) }
        }
    }
}

struct CargoNextestRun {
    static func scheme(label: String?) -> String {
        let label = label ?? "nextest"
        return label == "cargo test" || label.hasPrefix("cargo test · ") ? "cargo nextest run · \(label)" : label
    }

    let arguments: [String]
    let junitURL: URL
    let inventory: NextestInventory?
    let shardID: String?
    let shardIndex: Int?
    /// The invocation's coverage-based selection, whose impact run every upload reports.
    var selection = CargoTestImpact.Decision.none
    let previousReport: Data?

    static func fingerprint(_ url: URL) -> Data? {
        guard let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        // Nextest's report UUID is in its header. Comparing a bounded prefix avoids deleting user reports.
        return try? file.read(upToCount: 1024)
    }
}

extension CargoReporting {
    /// Sends a report from `tuist cargo __report <kind> <handle> <server> <file>`, in a session of its own so the
    /// terminal's signals don't reach it, with no standard streams the caller could wait on. `false` when it could not
    /// start; the caller then sends the report itself.
    static func detach(_ data: Data, kind: String, handle: String, serverURL: URL) -> Bool {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("tuist-cargo-report-\(UUID().uuidString).json")
        #if os(Windows)
            guard let executable = try? CargoProcess.ownExecutable(),
                  (try? Data().write(to: file, options: .withoutOverwriting)) != nil else { return false }
            guard (try? Environment.restrictAccess(to: file.path)) != nil,
                  (try? data.write(to: file)) != nil,
                  CargoWindows.detach([executable, "cargo", "__report", kind, handle, serverURL.absoluteString, file.path])
            else {
                try? FileManager.default.removeItem(at: file)
                return false
            }
        #else
            guard FileManager.default.createFile(atPath: file.path, contents: data, attributes: [.posixPermissions: 0o600]),
                  let executable = try? CargoProcess.ownExecutable()
            else { return false }
            #if canImport(Darwin)
                var attributes: posix_spawnattr_t?
                var actions: posix_spawn_file_actions_t?
                /// Only the descriptors the actions set up.
                let flags = POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT
            #else
                var attributes = posix_spawnattr_t()
                var actions = posix_spawn_file_actions_t()
                /// `POSIX_SPAWN_SETSID` in glibc (2.26 or later, only under `_GNU_SOURCE`) and musl.
                let flags: Int32 = 0x80
            #endif
            posix_spawnattr_init(&attributes)
            defer { posix_spawnattr_destroy(&attributes) }
            posix_spawnattr_setflags(&attributes, Int16(flags))
            posix_spawn_file_actions_init(&actions)
            defer { posix_spawn_file_actions_destroy(&actions) }
            for descriptor: Int32 in [0, 1, 2] {
                posix_spawn_file_actions_addopen(&actions, descriptor, "/dev/null", descriptor == 0 ? O_RDONLY : O_WRONLY, 0)
            }
            #if !canImport(Darwin)
                // Linux has no `POSIX_SPAWN_CLOEXEC_DEFAULT`: close every other descriptor, such as a jobserver pipe this
                // process inherited, or the caller that waits for its end waits for the upload. glibc and musl ignore a
                // close action whose descriptor is no longer open (the listing's own).
                for name in (try? FileManager.default.contentsOfDirectory(atPath: "/proc/self/fd")) ?? [] {
                    if let descriptor = Int32(name, radix: 10), descriptor > 2 {
                        posix_spawn_file_actions_addclose(&actions, descriptor)
                    }
                }
            #endif
            // Typed, so Xcode 26's Foundation does not take `file.path` for `path(percentEncoded:)`.
            let command: [String] = [executable, "cargo", "__report", kind, handle, serverURL.absoluteString, file.path]
            let arguments = command.map { strdup($0) }
            let variables = ProcessInfo.processInfo.environment.map { strdup("\($0.key)=\($0.value)") }
            defer { (arguments + variables).forEach { free($0) } }
            var identifier: pid_t = 0
            guard posix_spawn(&identifier, executable, &actions, &attributes, arguments + [nil], variables + [nil]) == 0 else {
                try? FileManager.default.removeItem(at: file)
                return false
            }
        #endif
        return true
    }

    /// The detached side of `detach`: sends the report in the file and removes it.
    static func send(_ arguments: [String]) async {
        guard arguments.count == 4, let serverURL = URL(string: arguments[2]) else { return }
        let file = URL(fileURLWithPath: arguments[3])
        defer { try? FileManager.default.removeItem(at: file) }
        guard let data = try? Data(contentsOf: file),
              var payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        await resolveMetadata(&payload) { await BuildMetadata.discoverLimit(serverURL: serverURL) }
        try? await publish(payload, handle: arguments[1], serverURL: serverURL, kind: arguments[0])
    }

    /// Local handoff only. Keep lockfile parsing off the foreground command when the sender detaches.
    private static let pendingDirectoryKey = "tuist_cargo_pending_directory"

    private static func publish(_ payload: [String: Any], handle: String, serverURL: URL, kind: String) async throws {
        var report = payload
        let directory = report.removeValue(forKey: pendingDirectoryKey) as? String
        let data = try JSONSerialization.data(withJSONObject: report)
        let id = try await CargoReportService().submit(data, fullHandle: handle, serverURL: serverURL, kind: kind)
        guard let id, let directory else { return }
        await dependencies(from: URL(fileURLWithPath: directory, isDirectory: true))?.upload(
            fullHandle: handle, serverURL: serverURL, buildID: id
        )
    }

    static func dependencies(from directory: URL) -> BuildDependencyInventory? {
        struct Lock: Decodable {
            struct Package: Decodable {
                let name: String
                let version: String
                let source: String?
            }

            let package: [Package]
        }
        var root = directory.standardizedFileURL
        while root.path != root.deletingLastPathComponent().path {
            let lock = root.appendingPathComponent("Cargo.lock")
            if FileManager.default.fileExists(atPath: lock.path) {
                guard FileManager.default.fileExists(atPath: root.appendingPathComponent("Cargo.toml").path),
                      let data = BuildDependencyInventory.readLockfile(lock), let text = String(data: data, encoding: .utf8),
                      let decoded = try? TOMLDecoder().decode(Lock.self, from: text) else { return nil }
                var inventory = BuildDependencyInventory(.cargo)
                for package in decoded.package {
                    // Source-less entries include the workspace's own packages.
                    guard let source = package.source else { continue }
                    var revision: String?
                    if source.hasPrefix("git+"), let hash = source.lastIndex(of: "#") {
                        let commit = source[source.index(after: hash)...]
                        if [40, 64].contains(commit.count), commit.allSatisfy(\.isHexDigit) { revision = String(commit) }
                    }
                    let cratesIO = source == "registry+https://github.com/rust-lang/crates.io-index" ||
                        source == "sparse+https://index.crates.io/"
                    inventory.add(name: package.name, version: package.version, revision: revision, publicRegistry: cratesIO)
                }
                return inventory
            }
            if FileManager.default.fileExists(atPath: root.appendingPathComponent(".git").path) { break }
            root.deleteLastPathComponent()
        }
        return nil
    }
}
