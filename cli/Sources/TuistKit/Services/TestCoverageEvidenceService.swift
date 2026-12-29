import FileSystem
import Foundation
import Mockable
import Path
import TuistConfig
import TuistCore
import TuistCoverageMapping
import TuistEnvironment
import TuistLogging
import TuistProcess
import TuistXCResultService
import XcodeGraph
import XCResultParser

/// A run that collects per-test coverage evidence: where the test processes write, and the
/// environment that tells them to.
public struct TestCoverageEvidenceSession: Equatable, Sendable {
    public let directory: AbsolutePath
    public let environment: [String: String]

    public init(directory: AbsolutePath, environment: [String: String]) {
        self.directory = directory
        self.environment = environment
    }
}

/// The platform whose test processes a run launches, as far as collecting evidence goes.
public enum TestCoverageEvidencePlatform: Equatable, Sendable {
    case macOS
    case iOSSimulator
    case tvOSSimulator
    case watchOSSimulator
    case visionOSSimulator

    /// From an xcodebuild `-destination` value; nil for devices, whose test processes cannot
    /// write to a directory on the Mac.
    public init?(destination: String) {
        let value = destination.lowercased()
        if value.contains("platform=macos") || value.contains("platform=os x") {
            self = .macOS
        } else if value.contains("platform=ios simulator") {
            self = .iOSSimulator
        } else if value.contains("platform=tvos simulator") {
            self = .tvOSSimulator
        } else if value.contains("platform=watchos simulator") {
            self = .watchOSSimulator
        } else if value.contains("platform=visionos simulator") {
            self = .visionOSSimulator
        } else {
            return nil
        }
    }
}

extension XcodeGraph.Platform {
    /// The platform an xcodebuild `-destination` value runs tests on, a simulator's or a device's
    /// alike (`platform=iOS Simulator,…` and `generic/platform=iOS` are both iOS); nil when it
    /// names none Tuist knows.
    public init?(xcodebuildDestination destination: String) {
        let value = destination.split(separator: ",").lazy.compactMap { component -> String? in
            let pair = component.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard pair.count == 2, pair[0].lowercased().hasSuffix("platform") else { return nil }
            return pair[1].lowercased()
        }.first
        switch value?.replacingOccurrences(of: " simulator", with: "") {
        case "ios": self = .iOS
        case "macos", "os x": self = .macOS
        case "tvos": self = .tvOS
        case "watchos": self = .watchOS
        case "visionos", "xros": self = .visionOS
        default: return nil
        }
    }
}

/// Collects which files each test executed (`TestCoverageEvidence`).
///
/// Collected whenever the run uploads coverage (`UploadResultBundleService.uploadsCoverage`) scoped to tests
/// (`records(config:)`).
/// What an app a test or suite launched executed comes from the raw profiles Xcode writes per
/// process (`TestTargetProcessCoverage`). Per-test and per-suite evidence needs
/// the test targets to link the TestCoverageAttribution package
/// (https://github.com/tuist/TestCoverageAttribution), which records the coverage counters each
/// test moves; Swift Testing suites also need its `.coverageAttribution` trait. `prepare` hands
/// back the environment that tells the test processes where to write; after the run `record`
/// reduces what they wrote to source files, through the functions the counters belong to and
/// `llvm-cov`'s function-to-file table, and writes the result into the result bundle. Evidence
/// only enriches a run: nothing here throws, and a run without any is a normal run.
@Mockable
public protocol TestCoverageEvidenceServicing {
    func prepare(platform: TestCoverageEvidencePlatform?, config: Tuist) async -> TestCoverageEvidenceSession?

    func record(
        session: TestCoverageEvidenceSession,
        resultBundlePath: AbsolutePath?,
        derivedDataDirectory: AbsolutePath?
    ) async -> TestCoverageEvidence?
}

public struct TestCoverageEvidenceService: TestCoverageEvidenceServicing { // swiftlint:disable:this type_body_length
    /// Where TestCoverageAttribution writes; xcodebuild passes it to the test processes with the
    /// `TEST_RUNNER_` prefix.
    static let attributionDirectoryVariable = "TEST_COVERAGE_ATTRIBUTION_DIR"

    /// `run`/`test` over `Tuist.swift`'s `.coverage(scope:)`, as `TUIST_COVERAGE_UPLOAD` is over `upload`.
    static let scopeVariable = "TUIST_TEST_COVERAGE_SCOPE"

    /// Whether the run records evidence: it uploads coverage scoped to tests, by the environment or `Tuist.swift`.
    static func records(config: Tuist) -> Bool {
        guard UploadResultBundleService.uploadsCoverage(config: config) else { return false }
        switch Environment.current.variables[scopeVariable]?.lowercased() {
        case "test": return true
        case "run": return false
        default: return config.testInsights.coverage.scope == .test
        }
    }

    /// The coverage scope a run follows when the project's branch rules chose one (`answered`, as the server sent it)
    /// and the run didn't set one itself: `TUIST_TEST_COVERAGE_SCOPE` and an explicit `Tuist.swift` scope win. Nil
    /// for any other value, which this client doesn't know.
    static func answeredScope(_ answered: String?, config: Tuist) -> Tuist.TestInsights.Coverage.Scope? {
        guard let scope = answered.flatMap(Tuist.TestInsights.Coverage.Scope.init(rawValue:)),
              !config.testInsights.coverage.scopeIsExplicit,
              !["test", "run"].contains(Environment.current.variables[scopeVariable]?.lowercased())
        else { return nil }
        return scope
    }

    /// The configuration with the scope the project's branch rules chose (`answeredScope(_:config:)`) in place of its
    /// own unset one, for `records(config:)` and `prepare(platform:config:)`.
    static func config(_ config: Tuist, answeredScope answered: String?) -> Tuist {
        guard let scope = answeredScope(answered, config: config) else { return config }
        let coverage = config.testInsights.coverage
        return Tuist(
            project: config.project,
            fullHandle: config.fullHandle,
            inspectOptions: config.inspectOptions,
            xcodeCache: config.xcodeCache,
            testInsights: .init(
                coverage: .init(upload: coverage.upload, paths: coverage.paths, scope: scope),
                selectiveTesting: config.testInsights.selectiveTesting
            ),
            url: config.url,
            network: config.network
        )
    }

    private let fileSystem: FileSysteming
    private let commandRunner: CommandRunning
    private let xcResultService: XCResultServicing

    public init(
        fileSystem: FileSysteming = FileSystem(),
        commandRunner: CommandRunning = CommandRunner(),
        xcResultService: XCResultServicing = XCResultService()
    ) {
        self.fileSystem = fileSystem
        self.commandRunner = commandRunner
        self.xcResultService = xcResultService
    }

    public func prepare(platform: TestCoverageEvidencePlatform?, config: Tuist) async -> TestCoverageEvidenceSession? {
        guard Self.records(config: config) else { return nil }
        guard platform != nil else {
            Logger.current.debug("Coverage evidence is only collected on macOS and simulators, not on devices")
            return nil
        }
        do {
            let directory = try await fileSystem.makeTemporaryDirectory(prefix: "tuist-coverage-evidence")
            return TestCoverageEvidenceSession(
                directory: directory,
                environment: ["TEST_RUNNER_\(Self.attributionDirectoryVariable)": directory.pathString]
            )
        } catch {
            Logger.current.debug("Coverage evidence could not be set up: \(error.localizedDescription)")
            return nil
        }
    }

    public func record(
        session: TestCoverageEvidenceSession,
        resultBundlePath: AbsolutePath?,
        derivedDataDirectory: AbsolutePath?
    ) async -> TestCoverageEvidence? {
        defer { try? FileManager.default.removeItem(atPath: session.directory.pathString) }
        guard let resultBundlePath, (try? await fileSystem.exists(resultBundlePath)) == true else { return nil }
        let evidence = await collect(
            session: session,
            resultBundlePath: resultBundlePath,
            derivedDataDirectory: derivedDataDirectory
        )
        do {
            try evidence.write(toResultBundle: URL(fileURLWithPath: resultBundlePath.pathString))
        } catch {
            Logger.current.debug("The run's coverage evidence could not be written: \(error.localizedDescription)")
            return nil
        }
        return evidence
    }

    /// What the test processes recorded, reduced to files and lines; without scopes, its status
    /// says why there is none.
    private func collect(
        session: TestCoverageEvidenceSession,
        resultBundlePath: AbsolutePath,
        derivedDataDirectory: AbsolutePath?
    ) async -> TestCoverageEvidence {
        do {
            // TestCoverageAttribution makes a directory per test process as it loads, and removes
            // what it wrote there when recording fails.
            let processes = try FileManager.default
                .contentsOfDirectory(at: URL(fileURLWithPath: session.directory.pathString), includingPropertiesForKeys: nil)
            let productsDirectories = Self.productsDirectories(
                derivedDataDirectory: derivedDataDirectory,
                testProductsPath: await RunMetadataStorage.current.testProductsPath
            )
            let loaded = processes
                .filter { FileManager.default.fileExists(atPath: $0.appendingPathComponent("images.tsv").path) }
                .compactMap { directory in
                    (try? CoverageObserverOutput(directory: directory)).map { (Int32(directory.lastPathComponent), $0) }
                }
            // Each process writes under a directory named by its pid, the pid in its raw profile's name.
            let modulesByProcess = Dictionary(
                loaded.compactMap { processIdentifier, output in
                    processIdentifier.map { ($0, Set(output.records.map(\.module).filter { !$0.isEmpty })) }
                },
                uniquingKeysWith: { $0.union($1) }
            )
            let outputs = loaded
                .map(\.1)
                .map { output in
                    var output = output
                    for (index, image) in output.images {
                        output.images[index]?.path = Self.buildProduct(
                            ofInstalledImage: image.path,
                            productsDirectories: productsDirectories
                        ) ?? image.path
                    }
                    return output
                }
            let launches = processes.flatMap { CoverageObserverOutput.launches(directory: $0) }
            guard let profile = try await profilePath(derivedDataDirectory: derivedDataDirectory) else {
                Logger.current.debug("No Coverage.profdata under the derived data; no coverage evidence")
                return TestCoverageEvidence(paths: [], scopes: [], status: processes.isEmpty ? .notLinked : .failed)
            }
            // Xcode's prefix mapping records `/^src/…` in the images and in llvm-cov's report
            // alike; both are mapped back through the image's target before the files are tied
            // to the repository, so the evidence names the same paths the coverage does.
            let prefixMaps = await CompilationPrefixMaps.ofRun(derivedDataDirectory: derivedDataDirectory)
            // Independent of the package's records, so it runs while they are reduced.
            async let fromProcesses = processCoverage(
                session: session,
                profile: profile,
                resultBundlePath: resultBundlePath,
                derivedDataDirectory: derivedDataDirectory,
                prefixMaps: prefixMaps,
                launches: launches,
                modulesByProcess: modulesByProcess
            )

            guard !outputs.isEmpty else {
                let processCoverage = await fromProcesses
                guard !processCoverage.launched.isEmpty else {
                    Logger.current.debug(processes.isEmpty
                        ? "No test process recorded coverage evidence: no test target links TestCoverageAttribution"
                        : "TestCoverageAttribution is linked, but no test process recorded coverage evidence")
                    return TestCoverageEvidence(paths: [], scopes: [], status: processes.isEmpty ? .notLinked : .failed)
                }
                var evidence = Self.reduce(
                    outputs: [],
                    filesByFunction: [:],
                    launched: processCoverage.launched
                )
                evidence.status = .collected
                return evidence
            }

            var filesByFunction: [String: [String: Set<String>]] = [:]
            var unreadImages = 0
            var mappings: [String: VerifiedCoverageMapping] = [:]
            let profileCounts = await profileCounts(profile: profile)
            let images = Set(outputs.flatMap { $0.images.values.map(\.path) })
            let architecture = CoverageExportService.architecture(ofImages: images.sorted())
            // Each image is read on its own, so they're read on every core.
            let read = try await Array(images).concurrentMap(
                maxConcurrentTasks: max(1, ProcessInfo.processInfo.activeProcessorCount)
            ) { image in
                let target = CompilationPrefixMaps.targetName(ofProduct: image)
                let remap: (String) -> String = { prefixMaps.remap($0, target: target) }
                let table = await lcovTable(image: image, profile: profile, architecture: architecture, remap: remap)
                let mapping = (CoverageMapping(imagePath: image)?.remappingFiles(remap)).map {
                    VerifiedCoverageMapping(mapping: $0, report: table, profileCounts: profileCounts)
                }
                return (image: image, filesByFunction: table.filesByFunction, failed: table.failed, mapping: mapping)
            }
            for image in read {
                filesByFunction[image.image] = image.filesByFunction
                if image.failed { unreadImages += 1 }
                mappings[image.image] = image.mapping
            }
            let processCoverage = await fromProcesses
            // A test that moved no repository file's counters ran only code outside the
            // repository, unless the code it ran wasn't measured: an image llvm-cov couldn't read,
            // or a repository target built without instrumentation.
            let buildSources = await RunMetadataStorage.current.coverageBuildSources
            let listed = try? await CoverageExportService.coverageTargets(
                resultBundlePath: resultBundlePath,
                derivedDataDirectory: derivedDataDirectory,
                xcResultService: xcResultService
            )
            // Only the graph's targets say what the run built: the bundle's report lists only what
            // the action compiled, never a binary taken from a cache.
            let builtTargets = listed.flatMap { listed in
                listed.fromReport ? nil : Dictionary(
                    listed.targets.compactMap { target in target.buildProductPath.map { (target.name, $0) } },
                    uniquingKeysWith: { first, _ in first }
                )
            }
            let marksExternal = unreadImages == 0 && Self.instrumentsEveryRepositoryTarget(
                export: resultBundlePath.appending(component: CoverageExport.fileName),
                buildSources: buildSources,
                builtTargets: builtTargets ?? [:]
            )
            var evidence = Self.reduce(
                outputs: outputs,
                filesByFunction: filesByFunction,
                mappings: mappings,
                launched: processCoverage.launched,
                marksExternal: marksExternal
            )
            evidence.status = evidence.scopes.isEmpty ? .failed : .collected
            return evidence
        } catch {
            Logger.current.debug("The run's coverage evidence could not be recorded: \(error.localizedDescription)")
            return TestCoverageEvidence(paths: [], scopes: [], status: .failed)
        }
    }

    // MARK: - Reduction

    /// A test's files are those of every attributable record it has (a parameterized test has
    /// one per argument); a suite's are what ran in the gaps around its tests. What ran outside
    /// every test and suite, or while tests overlapped, belongs to no scope.
    ///
    /// `launched` holds what the processes a scope launched executed, the app a UI test drives: it
    /// joins the test's scope (the suite's, for a launch outside a test).
    ///
    /// With `marksExternal`, every test scope is marked ``TestCoverageEvidence/Scope/Evidence/external``
    /// and a test that ran without overlapping another and executed no file keeps its scope with no
    /// files: tying the evidence to the repository keeps the mark only on the scopes it leaves with
    /// no file (`inRepository(manifest:)`), since only it knows which paths are the repository's.
    /// Without it, a test that executed no file has no scope, as one nothing was recorded for.
    static func reduce(
        outputs: [CoverageObserverOutput],
        filesByFunction: [String: [String: Set<String>]],
        mappings: [String: VerifiedCoverageMapping] = [:],
        launched: [CoverageObserverOutput.Launch.Scope: [String: IndexSet]] = [:],
        marksExternal: Bool = false
    ) -> TestCoverageEvidence {
        struct Key: Hashable {
            let kind: TestCoverageEvidence.Kind
            let module: String
            let suite: String
            let name: String
        }
        var files: [Key: Set<String>] = [:]
        var lines: [Key: [String: IndexSet]] = [:]
        var overlapped: Set<Key> = []

        func add(_ recordFiles: Set<String>, _ recordLines: [String: IndexSet], to key: Key) {
            files[key, default: []].formUnion(recordFiles)
            for (path, covered) in recordLines {
                lines[key, default: [:]][path, default: IndexSet()].formUnion(covered)
            }
        }

        let readers = mappings.mapValues(CoverageLineReader.init)
        for output in outputs {
            // Every record is read on its own, so they're read on every core and joined in order.
            var read = Array(repeating: (files: Set<String>(), lines: [String: IndexSet]()), count: output.records.count)
            let lock = NSLock()
            DispatchQueue.concurrentPerform(iterations: output.records.count) { index in
                let record = output.records[index]
                let recordLines = output.lines(of: record, readers: readers)
                var recordFiles: Set<String> = []
                for (image, functions) in output.functions(of: record) {
                    guard let table = filesByFunction[image] else { continue }
                    for function in functions {
                        recordFiles.formUnion(table[function] ?? [])
                    }
                }
                lock.withLock { read[index] = (recordFiles, recordLines) }
            }
            for (record, (recordFiles, recordLines)) in zip(output.records, read) {
                switch record.kind {
                case .gap:
                    guard !record.suite.isEmpty else { continue }
                    add(recordFiles, recordLines, to: Key(kind: .suite, module: record.module, suite: record.suite, name: ""))
                case .xctest, .swiftTesting:
                    let name = record.kind == .xctest ? testName(xctestSelector: record.name) : record.name
                    let key = Key(kind: .test, module: record.module, suite: record.suite, name: name)
                    if record.overlapped {
                        overlapped.insert(key)
                    } else {
                        add(recordFiles, recordLines, to: key)
                    }
                }
            }
        }

        for (scope, scopeLines) in launched {
            let scopeFiles = Set(scopeLines.keys)
            if scope.name.isEmpty {
                guard !scope.suite.isEmpty else { continue }
                add(scopeFiles, scopeLines, to: Key(kind: .suite, module: scope.module, suite: scope.suite, name: ""))
            } else {
                let key = Key(kind: .test, module: scope.module, suite: scope.suite, name: testName(xctestSelector: scope.name))
                add(scopeFiles, scopeLines, to: key)
            }
        }

        let unattributed = overlapped
            .filter { files[$0] == nil }
            .map { TestCoverageEvidence.OverlappedTest(module: $0.module, suite: $0.suite, name: $0.name) }
            .sorted { ($0.module, $0.suite, $0.name) < ($1.module, $1.suite, $1.name) }
        let paths = Set(files.values.flatMap { $0 }).sorted()
        let indexByPath = Dictionary(uniqueKeysWithValues: paths.enumerated().map { ($1, $0) })
        let scopes = files
            .filter { !$0.value.isEmpty || (marksExternal && $0.key.kind == .test) }
            .map { key, value in
                let scopeFiles = value.sorted()
                let scopeLines = lines[key] ?? [:]
                return TestCoverageEvidence.Scope(
                    kind: key.kind, module: key.module, suite: key.suite, name: key.name,
                    files: scopeFiles.compactMap { indexByPath[$0] },
                    lines: scopeLines.isEmpty ? nil : scopeFiles.map {
                        TestCoverageEvidence.Scope.ranges(of: scopeLines[$0] ?? IndexSet())
                    },
                    evidence: marksExternal && key.kind == .test ? .external : nil
                )
            }
            .sorted { ($0.module, $0.suite, $0.name, $0.kind.rawValue) < ($1.module, $1.suite, $1.name, $1.kind.rawValue) }
        return TestCoverageEvidence(paths: paths, scopes: scopes, overlappedTests: unattributed)
    }

    /// The name the result bundle gives an XCTest test, from its selector: `testAdd` and the
    /// bridged forms of a throwing or asynchronous Swift test (`testAddAndReturnError:`,
    /// `testAddWithCompletionHandler:`) are all `testAdd()`.
    static func testName(xctestSelector selector: String) -> String {
        var name = selector
        for suffix in ["AndReturnError:", "WithCompletionHandler:"] where name.hasSuffix(suffix) {
            name = String(name.dropLast(suffix.count))
        }
        return name.hasSuffix("()") ? name : name + "()"
    }

    /// Reads LCOV a line at a time: `SF:<file>` opens a file's section, `FN:<line>,<function>`
    /// lists a function of it, under the name the profile data refers to it by, and
    /// `DA:<line>,<count>` an executable line. The rest is dropped as it goes by.
    struct LCOVFunctionTable {
        private(set) var filesByFunction: [String: Set<String>] = [:]
        /// Per file, the executable lines and those that ran, as `llvm-cov` reports them.
        private(set) var executableLines: [String: IndexSet] = [:]
        private(set) var coveredLines: [String: IndexSet] = [:]
        private var file: String?
        /// Whether `llvm-cov` failed on the image, so a function missing from the table may be
        /// one it never reported rather than one outside the repository.
        var failed = false
        /// Applied to each file's path as its section opens.
        var remap: (String) -> String = { $0 }

        /// Whether a line is one of the two kinds kept, told from its bytes so the rest (one line
        /// per executable line of the image) is never decoded.
        static func reads(_ line: [UInt8]) -> Bool {
            line.count > 3 && line[2] == 0x3A
                && ((line[0] == 0x53 && line[1] == 0x46) || (line[0] == 0x46 && line[1] == 0x4E)
                    || (line[0] == 0x44 && line[1] == 0x41))
        }

        mutating func read(_ line: Substring) {
            if line.hasPrefix("SF:") {
                file = remap(String(line.dropFirst(3)))
            } else if line.hasPrefix("FN:"), let file, let comma = line.firstIndex(of: ",") {
                filesByFunction[String(line[line.index(after: comma)...]), default: []].insert(file)
            } else if line.hasPrefix("DA:"), let file {
                let fields = line.dropFirst(3).split(separator: ",", maxSplits: 2)
                guard fields.count >= 2, let number = Int(fields[0]) else { return }
                executableLines[file, default: IndexSet()].insert(number)
                if fields[1] != "0" { coveredLines[file, default: IndexSet()].insert(number) }
            }
        }
    }

    /// Whether the run measured every repository target it built: each target of the tested
    /// schemes, test targets included, that compiles a file in the repository and whose product
    /// the run used
    /// (`builtTargets`, by name, found the way the coverage export finds them) has code in the
    /// run's coverage export (`export`, written before the evidence is recorded), or a product
    /// compiled with instrumentation (`isInstrumented(product:)`): a static library none of whose
    /// code was linked into what ran, or one with no code that has coverage regions. Only then
    /// does a test that moved no repository counter say it executed no repository code: a target
    /// built without instrumentation (excluded from the scheme's coverage, a binary from a cache
    /// built without it) runs without moving any, and a test whose own code in such a test target
    /// changed would never run again. A target the run didn't build, such as one for
    /// another platform, ran no code. False without the graph's targets (`tuist xcodebuild test`)
    /// or an export.
    static func instrumentsEveryRepositoryTarget(
        export: AbsolutePath,
        buildSources: CoverageBuildSources?,
        builtTargets: [String: String]
    ) -> Bool {
        struct File: Decodable {
            let targets: [String]
            let executableLines: Int

            enum CodingKeys: String, CodingKey {
                case targets
                case executableLines = "executable_lines"
            }
        }
        guard let buildSources else { return false }
        let repositoryTargets = Set(buildSources.targets.filter { target in
            builtTargets[target.name] != nil && target.files
                .contains { !$0.hasPrefix("/") && !XcodeCoverageParser.isDependencyPath($0) }
        }.map(\.name))
        guard !repositoryTargets.isEmpty, FileManager.default.fileExists(atPath: export.pathString) else { return false }
        var instrumented: Set<String> = []
        let decoder = JSONDecoder()
        do {
            try CoverageExport.forEachLine(of: export) { line in
                guard !line.isEmpty else { return }
                let file = try decoder.decode(File.self, from: Data(line.utf8))
                if file.executableLines > 0 { instrumented.formUnion(file.targets) }
            }
        } catch {
            Logger.current.debug("The run's coverage export could not be read: \(error.localizedDescription)")
            return false
        }
        let missing = repositoryTargets.subtracting(instrumented)
            .filter { !isInstrumented(product: builtTargets[$0]!) }
        if !missing.isEmpty {
            Logger.current.debug(
                "No test is marked as executing only external code: no coverage for \(missing.sorted().joined(separator: ", "))"
            )
        }
        return missing.isEmpty
    }

    /// Whether a product's code was compiled with instrumentation: an image or a static archive
    /// holds coverage records (`__llvm_covfun`) for code with coverage regions, and a Swift or
    /// Clang object compiled with `-profile-generate` references the profile runtime
    /// (`__llvm_profile_runtime_user`) even when it has none. Read as bytes, so an archive's
    /// objects count without extracting them.
    static func isInstrumented(product: String) -> Bool {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: product), options: .alwaysMapped) else { return false }
        return data.range(of: Data("__llvm_covfun".utf8)) != nil || data
            .range(of: Data("__llvm_profile_runtime_user".utf8)) != nil
    }

    // MARK: - Tools and files

    private func lcovTable(
        image: String,
        profile: AbsolutePath,
        architecture: String,
        remap: @escaping (String) -> String
    ) async -> LCOVFunctionTable {
        var table = LCOVFunctionTable()
        table.remap = remap
        do {
            // Split on bytes: a chunk may end inside a multibyte character of a path. Dependency
            // checkouts are left out at the source: Git cannot vouch for them, so they never
            // become evidence, and they are most of a statically linked test bundle.
            var pending: [UInt8] = []
            let command = [
                "/usr/bin/xcrun", "llvm-cov", "export", "-format=lcov",
                "-ignore-filename-regex=/(\\.build|DerivedData|SourcePackages|Pods|Carthage)/",
                "-instr-profile", profile.pathString, "-arch", architecture, image,
            ]
            for try await event in commandRunner.run(arguments: command, environment: Environment.current.variables) {
                guard case let .standardOutput(bytes) = event else { continue }
                var lineStart = bytes.startIndex
                while let newline = bytes[lineStart...].firstIndex(of: 0x0A) {
                    pending += bytes[lineStart ..< newline]
                    if LCOVFunctionTable.reads(pending) {
                        table.read(Substring(String(decoding: pending, as: UTF8.self)))
                    }
                    pending.removeAll(keepingCapacity: true)
                    lineStart = bytes.index(after: newline)
                }
                pending += bytes[lineStart...]
            }
            table.read(Substring(String(decoding: pending, as: UTF8.self)))
        } catch {
            Logger.current.debug("llvm-cov could not read \(image): \(error.localizedDescription)")
            table.failed = true
        }
        return table
    }

    /// The run's counter values per function, from the merged profile as text: what the decoded
    /// coverage mapping is checked with against `llvm-cov`'s report of the same profile.
    private func profileCounts(profile: AbsolutePath) async -> [CoverageMapping.FunctionKey: [UInt64]] {
        do {
            let text = try await commandRunner
                .run(arguments: ["/usr/bin/xcrun", "llvm-profdata", "merge", "--text", profile.pathString, "-o", "-"])
                .concatenatedString()
            return ProfileData.counts(text: text)
        } catch {
            Logger.current.debug("llvm-profdata could not read \(profile.pathString): \(error.localizedDescription)")
            return [:]
        }
    }

    /// Xcode merges a run's profiles into `Build/ProfileData/<device>/Coverage.profdata`; the
    /// newest one is this run's.
    private func profilePath(derivedDataDirectory: AbsolutePath?) async throws -> AbsolutePath? {
        guard let derivedDataDirectory else { return nil }
        let profileData = derivedDataDirectory.appending(components: "Build", "ProfileData")
        guard try await fileSystem.exists(profileData) else { return nil }
        let profiles = try await fileSystem.glob(directory: profileData, include: ["*/Coverage.profdata"]).collect()
        return profiles.max { modificationDate($0) < modificationDate($1) }
    }

    private func modificationDate(_ path: AbsolutePath) -> Date {
        (try? FileManager.default.attributesOfItem(atPath: path.pathString)[.modificationDate] as? Date) ?? .distantPast
    }
}

extension TestCoverageEvidenceService {
    /// Each test target's files and lines from its processes' raw profiles, which sit beside the
    /// merged profile Xcode wrote for the run, and those of the processes the tests launched;
    /// empty when there are none, as on a device.
    private func processCoverage(
        session: TestCoverageEvidenceSession,
        profile: AbsolutePath,
        resultBundlePath: AbsolutePath,
        derivedDataDirectory: AbsolutePath?,
        prefixMaps: CompilationPrefixMaps,
        launches: [CoverageObserverOutput.Launch],
        modulesByProcess: [Int32: Set<String>]
    ) async -> TestTargetProcessCoverage.Result {
        guard let coverageTargets = try? await CoverageExportService.coverageTargets(
            resultBundlePath: resultBundlePath,
            derivedDataDirectory: derivedDataDirectory,
            xcResultService: xcResultService
        )?.targets else { return TestTargetProcessCoverage.Result() }
        let images = CoverageExportService.products(of: coverageTargets).filter { $0.kind == .image }.map(\.path)
        let bundles = coverageTargets.filter(\.isTest).compactMap { target -> TestTargetProcessCoverage.Bundle? in
            guard let image = target.buildProductPath, let module = Self.testModule(ofImage: image) else { return nil }
            return TestTargetProcessCoverage.Bundle(module: module, image: image)
        }
        // The session's directory is made right before the test action starts.
        let createdAt = (try? FileManager.default.attributesOfItem(atPath: session.directory.pathString)[.creationDate] as? Date)
            ?? .distantPast
        let result = await TestTargetProcessCoverage(fileSystem: fileSystem, commandRunner: commandRunner).collect(
            profileDirectory: profile.parentDirectory,
            createdAfter: createdAt,
            bundles: bundles,
            images: images,
            launches: launches,
            modulesByProcess: modulesByProcess,
            remap: { prefixMaps.remap($0, target: CompilationPrefixMaps.targetName(ofProduct: $1)) }
        )
        Logger.current.debug("""
        Launched-process coverage from \(result.processes) process profiles: \(result
            .launchedProcesses) processes launched by \(result.launched.count) scopes, \(result
            .unmatchedProcesses) processes without a test bundle or a recorded launch, \(result
            .ambiguousProcesses) with several test bundles, \(result.exports) llvm-cov exports
        """)
        return result
    }

    /// The build product an image was installed from, for an image in a simulator clone or one that
    /// no longer exists: a parallel test run installs the bundles into clones (`XCTestDevices`) that
    /// Xcode deletes after it, in the background, so a clone's image can vanish between a check and
    /// the read. The product is found by the image's path from its outermost bundle on.
    static func buildProduct(ofInstalledImage path: String, productsDirectories: [String]) -> String? {
        guard path.contains("/XCTestDevices/") || !FileManager.default.fileExists(atPath: path) else { return nil }
        let components = path.split(separator: "/")
        guard let bundle = components.firstIndex(where: { $0.hasSuffix(".app") || $0.hasSuffix(".xctest") })
        else { return nil }
        let relativePath = components[bundle...].joined(separator: "/")
        return productsDirectories
            .map { ($0 as NSString).appendingPathComponent(relativePath) }
            .first { FileManager.default.fileExists(atPath: $0) }
    }

    /// Each configuration's products directory: the derived data's, and, for a run without
    /// building, the `.xctestproducts` bundle's, since the derived data then holds no products.
    static func productsDirectories(derivedDataDirectory: AbsolutePath?, testProductsPath: AbsolutePath?) -> [String] {
        CoverageExportService.productRoots(derivedDataDirectory: derivedDataDirectory, testProductsPath: testProductsPath)
            .flatMap { root in
                let names = (try? FileManager.default.contentsOfDirectory(atPath: root.pathString)) ?? []
                return names.sorted().map { root.appending(component: $0).pathString }
            }
    }

    /// The test module a bundle's executable belongs to: the bundle's name, as XCTest names it
    /// (`CoreTests.xctest/Contents/MacOS/CoreTests` on macOS, `CoreTests.xctest/CoreTests` elsewhere).
    static func testModule(ofImage path: String) -> String? {
        let components = path.split(separator: "/")
        guard let bundle = components.last(where: { $0.hasSuffix(".xctest") }) else { return nil }
        return String(bundle.dropLast(".xctest".count))
    }
}
