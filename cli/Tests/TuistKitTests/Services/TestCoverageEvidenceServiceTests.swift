import FileSystem
import FileSystemTesting
import Foundation
import Mockable
import Path
import TestCoverageAttribution
import Testing
import TuistConfig
import TuistCore
import TuistEnvironment
import TuistProcess
import TuistTesting
import TuistXCResultService
import XcodeGraph
import XCResultParser
@testable import TuistCoverageMapping
@testable import TuistKit

/// Reports `/repo/<image>.swift` with `run<image>` for each `llvm-cov` export, holding the first one
/// until a second starts, or for ten seconds when none does.
private actor PairedCoverageCommandRunner: CommandRunning {
    private(set) var mostExportsAtOnce = 0
    private var exports = 0

    nonisolated func run(
        arguments: [String],
        environment _: [String: String],
        workingDirectory _: Path.AbsolutePath?
    ) -> AsyncThrowingStream<ProcessEvent, any Error> {
        AsyncThrowingStream { continuation in
            Task {
                if arguments.contains("llvm-cov"), let image = arguments.last.map({ ($0 as NSString).lastPathComponent }) {
                    await meetAnotherExport()
                    let report = "SF:/repo/\(image).swift\nFN:1,run\(image)\nDA:1,1\nend_of_record\n"
                    continuation.yield(.standardOutput(Array(report.utf8)))
                }
                continuation.finish()
            }
        }
    }

    private func meetAnotherExport() async {
        exports += 1
        mostExportsAtOnce = max(mostExportsAtOnce, exports)
        let deadline = ContinuousClock.now + .seconds(10)
        while mostExportsAtOnce < 2, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        exports -= 1
    }
}

@Suite(.coverageAttribution)
struct TestCoverageEvidenceServiceTests {
    private func output(_ records: [CoverageObserverOutput.Record]) -> CoverageObserverOutput {
        CoverageObserverOutput(
            images: [0: .init(path: "/products/App", functionByCounter: ["add", "add", "sign", "bootstrap", nil])],
            records: records
        )
    }

    @Test func reducesCountersToFilesPerTestAndSuite() {
        let evidence = TestCoverageEvidenceService.reduce(
            outputs: [output([
                .init(kind: .gap, overlapped: false, module: "AppTests", suite: "MathTests", name: "", counters: [0: [3]]),
                .init(
                    kind: .xctest,
                    overlapped: false,
                    module: "AppTests",
                    suite: "MathTests",
                    name: "testAddAndReturnError:",
                    counters: [0: [0, 1]]
                ),
                .init(
                    kind: .swiftTesting,
                    overlapped: false,
                    module: "AppTests",
                    suite: "SwiftTests",
                    name: "signs(value:)",
                    counters: [0: [2]]
                ),
                .init(
                    kind: .swiftTesting,
                    overlapped: false,
                    module: "AppTests",
                    suite: "SwiftTests",
                    name: "signs(value:)",
                    counters: [0: [0, 4]]
                ),
                .init(
                    kind: .swiftTesting,
                    overlapped: true,
                    module: "AppTests",
                    suite: "SwiftTests",
                    name: "overlaps()",
                    counters: [0: [2]]
                ),
                .init(kind: .gap, overlapped: false, module: "AppTests", suite: "", name: "", counters: [0: [4]]),
            ])],
            filesByFunction: ["/products/App": [
                "add": ["/src/Math.swift"],
                "sign": ["/src/Sign.swift"],
                "bootstrap": ["/src/Boot.swift"],
            ]]
        )

        #expect(evidence == TestCoverageEvidence(
            paths: ["/src/Boot.swift", "/src/Math.swift", "/src/Sign.swift"],
            scopes: [
                .init(kind: .suite, module: "AppTests", suite: "MathTests", name: "", files: [0]),
                .init(kind: .test, module: "AppTests", suite: "MathTests", name: "testAdd()", files: [1]),
                .init(kind: .test, module: "AppTests", suite: "SwiftTests", name: "signs(value:)", files: [1, 2]),
            ],
            overlappedTests: [.init(module: "AppTests", suite: "SwiftTests", name: "overlaps()")]
        ))
    }

    @Test func marksTheTestsOfARunThatMeasuredEveryRepositoryTargetAndKeepsThoseThatExecutedNoFile() {
        let records: [CoverageObserverOutput.Record] = [
            .init(kind: .xctest, overlapped: false, module: "AppTests", suite: "MathTests", name: "testAdd", counters: [0: [0]]),
            // Its only counter belongs to no function of the repository: a dependency's code.
            .init(
                kind: .xctest,
                overlapped: false,
                module: "AppTests",
                suite: "ImageTests",
                name: "testLoad",
                counters: [0: [4]]
            ),
            .init(
                kind: .swiftTesting,
                overlapped: true,
                module: "AppTests",
                suite: "SwiftTests",
                name: "overlaps()",
                counters: [0: [4]]
            ),
        ]
        let filesByFunction = ["/products/App": ["add": Set(["/src/Math.swift"])]]

        let marked = TestCoverageEvidenceService.reduce(
            outputs: [output(records)],
            filesByFunction: filesByFunction,
            marksExternal: true
        )
        let unmarked = TestCoverageEvidenceService.reduce(outputs: [output(records)], filesByFunction: filesByFunction)

        #expect(marked == TestCoverageEvidence(
            paths: ["/src/Math.swift"],
            scopes: [
                .init(kind: .test, module: "AppTests", suite: "ImageTests", name: "testLoad()", files: [], evidence: .external),
                .init(kind: .test, module: "AppTests", suite: "MathTests", name: "testAdd()", files: [0], evidence: .external),
            ],
            overlappedTests: [.init(module: "AppTests", suite: "SwiftTests", name: "overlaps()")]
        ))
        #expect(unmarked.scopes == [
            .init(kind: .test, module: "AppTests", suite: "MathTests", name: "testAdd()", files: [0]),
        ])
    }

    @Test(.inTemporaryDirectory) func marksOnlyARunWhoseExportHasCodeOfEveryRepositoryTargetItBuilt() throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let export = directory.appending(component: CoverageExport.fileName)
        func write(_ lines: [String]) throws {
            try (lines.joined(separator: "\n") + "\n").write(toFile: export.pathString, atomically: true, encoding: .utf8)
        }
        let sources = CoverageBuildSources(rootDirectories: ["/repo"], files: [:], targets: [
            CoverageBuildTarget(name: "App.app", isTest: false, files: ["App/App.swift"]),
            CoverageBuildTarget(name: "Core.framework", isTest: false, files: ["Core/Core.swift"]),
            CoverageBuildTarget(name: "AppTests.xctest", isTest: true, files: ["AppTests/AppTests.swift"]),
            // A dependency's checkout is not the repository's to measure.
            CoverageBuildTarget(name: "Nuke.framework", isTest: false, files: ["Tuist/.build/checkouts/Nuke/Nuke.swift"]),
            // Another platform's target, which the run didn't build.
            CoverageBuildTarget(name: "Mac.framework", isTest: false, files: ["Mac/Mac.swift"]),
        ])
        // A static library built with instrumentation whose code nothing linked, and one built without.
        let unlinked = directory.appending(component: "libUnlinked.a")
        try Data("!<arch>\n___llvm_profile_runtime_user".utf8).write(to: URL(fileURLWithPath: unlinked.pathString))
        let uninstrumented = directory.appending(component: "libPlain.a")
        try Data("!<arch>\n_$s5Plain3addyyF".utf8).write(to: URL(fileURLWithPath: uninstrumented.pathString))
        let built = [
            "App.app": "/products/App.app/App",
            "Core.framework": "/products/Core.framework/Core",
            "AppTests.xctest": "/products/AppTests.xctest/AppTests",
            "Nuke.framework": "/products/Nuke.framework/Nuke",
        ]
        let app = #"{"path":"/repo/App/App.swift","targets":["App.app"],"executable_lines":4}"#
        let core = #"{"path":"/repo/Core/Core.swift","targets":["Core.framework"],"executable_lines":2}"#
        let uninstrumentedCore = #"{"path":"/repo/Core/Core.swift","targets":["Core.framework"],"executable_lines":0}"#
        let tests = #"{"path":"/repo/AppTests/AppTests.swift","targets":["AppTests.xctest"],"executable_lines":3}"#
        func instruments(_ built: [String: String], buildSources: CoverageBuildSources?) -> Bool {
            TestCoverageEvidenceService.instrumentsEveryRepositoryTarget(
                export: export,
                buildSources: buildSources,
                builtTargets: built
            )
        }

        try write([app, core, tests])
        #expect(instruments(built, buildSources: sources))
        #expect(!instruments(built, buildSources: nil))
        try write([app, uninstrumentedCore, tests])
        #expect(!instruments(built, buildSources: sources))
        try write([app, tests])
        #expect(!instruments(built, buildSources: sources))
        #expect(instruments(built.merging(["Core.framework": unlinked.pathString]) { $1 }, buildSources: sources))
        #expect(!instruments(built.merging(["Core.framework": uninstrumented.pathString]) { $1 }, buildSources: sources))
        // A test target built without instrumentation: a change to a test's own code there
        // would never select it. One whose files hold no code, such as a test case a package
        // generates its tests for, counts when its product was compiled with instrumentation.
        try write([app, core])
        #expect(!instruments(built, buildSources: sources))
        #expect(instruments(built.merging(["AppTests.xctest": unlinked.pathString]) { $1 }, buildSources: sources))
        #expect(!instruments(built.merging(["AppTests.xctest": uninstrumented.pathString]) { $1 }, buildSources: sources))
    }

    /// Decoding the whole file for every test takes minutes at this size.
    @Test(.timeLimit(.minutes(1))) func readsTheLinesOfManyTestsOfALargeFile() throws {
        let image = "/products/App", file = "/src/Generated.swift"
        let testCount = 4000
        // Per test, twelve lines: a function on lines 1 to 4, one the test runs on lines 4 to 10, and
        // two closures in it, on lines 6 to 7 and 8 to 9, that the test doesn't run.
        let spans = [(1, 4), (4, 10), (6, 7), (8, 9)]
        let functions = (0 ..< testCount * spans.count).map { index in
            let (start, end) = spans[index % spans.count]
            let offset = index / spans.count * 12
            return CoverageMapping.Function(reference: UInt64(index), hash: 0, expressions: [], regions: [(0, .init(
                kind: .code, counter: .reference(0),
                lineStart: offset + start, columnStart: 20, lineEnd: offset + end, columnEnd: 10
            ))])
        }
        let names = functions.indices.map { "function\($0)" }
        let output = CoverageObserverOutput(
            images: [0: .init(
                path: image,
                functionByCounter: names,
                functions: functions.indices.map { .init(reference: UInt64($0), hash: 0, first: $0, count: 1) }
            )],
            records: (0 ..< testCount).map { test in
                .init(
                    kind: .swiftTesting, overlapped: false, module: "AppTests", suite: "GeneratedTests", name: "test\(test)()",
                    counters: [0: [UInt32(test * spans.count + 1)]], deltas: [0: [1]]
                )
            }
        )

        let evidence = TestCoverageEvidenceService.reduce(
            outputs: [output],
            filesByFunction: [image: Dictionary(uniqueKeysWithValues: names.map { ($0, [file]) })],
            mappings: [image: VerifiedCoverageMapping(
                mapping: CoverageMapping(files: [file], functions: functions), verifiedFiles: [0]
            )]
        )

        #expect(evidence.scopes.count == testCount)
        let lines = Dictionary(uniqueKeysWithValues: evidence.scopes.map { ($0.name, $0.lines) })
        let expected = Dictionary(uniqueKeysWithValues: (0 ..< testCount).map { test in
            ("test\(test)()", Optional([[4, 6, 8, 8, 10, 10].map { $0 + test * 12 }]))
        })
        #expect(lines == expected)
    }

    @Test func addsWhatTheLaunchedAppExecutedToTheTestOrSuiteThatLaunchedIt() {
        let evidence = TestCoverageEvidenceService.reduce(
            outputs: [output([
                .init(
                    kind: .xctest,
                    overlapped: false,
                    module: "AppUITests",
                    suite: "SearchUITests",
                    name: "testSearch",
                    counters: [0: [0]]
                ),
            ])],
            filesByFunction: ["/products/App": ["add": ["/src/SearchUITests.swift"]]],
            launched: [
                .init(module: "AppUITests", suite: "SearchUITests", name: "testSearch"): [
                    "/src/App/Search.swift": IndexSet(integersIn: 10 ... 12),
                    "/src/App/Shared.swift": IndexSet([1]),
                ],
                .init(module: "AppUITests", suite: "SearchUITests", name: ""): ["/src/App/Shared.swift": IndexSet([2])],
            ]
        )

        #expect(evidence == TestCoverageEvidence(
            paths: ["/src/App/Search.swift", "/src/App/Shared.swift", "/src/SearchUITests.swift"],
            scopes: [
                .init(kind: .suite, module: "AppUITests", suite: "SearchUITests", name: "", files: [1], lines: [[2, 2]]),
                .init(
                    kind: .test, module: "AppUITests", suite: "SearchUITests", name: "testSearch()", files: [0, 1, 2],
                    lines: [[10, 12], [1, 1], []]
                ),
            ]
        ))
    }

    @Test(.inTemporaryDirectory) func readsAnImageFromADeletedSimulatorCloneOffItsBuildProduct() throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let products = directory.appending(components: "Build", "Products", "Debug-iphonesimulator")
        let bundle = products.appending(components: "AppUITests-Runner.app", "PlugIns", "AppUITests.xctest")
        try FileManager.default.createDirectory(atPath: bundle.pathString, withIntermediateDirectories: true)
        let product = bundle.appending(component: "AppUITests").pathString
        FileManager.default.createFile(atPath: product, contents: Data())
        let installed = directory.pathString
            + "/XCTestDevices/CLONE/data/Containers/Bundle/Application/UUID/AppUITests-Runner.app/PlugIns/AppUITests.xctest/AppUITests"

        let productsDirectories = [directory.appending(components: "Build", "Products", "Debug").pathString, products.pathString]
        #expect(TestCoverageEvidenceService.buildProduct(ofInstalledImage: installed, productsDirectories: productsDirectories) ==
            product)
        #expect(TestCoverageEvidenceService
            .buildProduct(ofInstalledImage: product, productsDirectories: productsDirectories) == nil)
        // Xcode deletes a clone after the run, but not always before the evidence reads it.
        try FileManager.default.createDirectory(
            atPath: (installed as NSString).deletingLastPathComponent,
            withIntermediateDirectories: true
        )
        FileManager.default.createFile(atPath: installed, contents: Data())
        #expect(TestCoverageEvidenceService.buildProduct(ofInstalledImage: installed, productsDirectories: productsDirectories) ==
            product)
        #expect(TestCoverageEvidenceService.buildProduct(
            ofInstalledImage: "/gone/libFoo.dylib",
            productsDirectories: productsDirectories
        ) ==
            nil)
    }

    @Test(.inTemporaryDirectory) func readsAnImageFromADeletedSimulatorCloneOffTheTestProductsWhenRunWithoutBuilding() throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let testProducts = directory.appending(component: "TestProducts.xctestproducts")
        let bundle = testProducts.appending(
            components: "Binaries",
            "0",
            "Debug-iphonesimulator",
            "App.app",
            "PlugIns",
            "AppTests.xctest"
        )
        try FileManager.default.createDirectory(atPath: bundle.pathString, withIntermediateDirectories: true)
        let product = bundle.appending(component: "AppTests").pathString
        FileManager.default.createFile(atPath: product, contents: Data())
        let derivedData = directory.appending(component: "DerivedData")
        try FileManager.default.createDirectory(
            atPath: derivedData.appending(components: "Build", "ProfileData").pathString,
            withIntermediateDirectories: true
        )
        let installed = directory.pathString
            + "/XCTestDevices/CLONE/data/Containers/Bundle/Application/UUID/App.app/PlugIns/AppTests.xctest/AppTests"

        let productsDirectories = TestCoverageEvidenceService.productsDirectories(
            derivedDataDirectory: derivedData,
            testProductsPath: testProducts
        )

        #expect(TestCoverageEvidenceService.buildProduct(ofInstalledImage: installed, productsDirectories: productsDirectories) ==
            product)
    }

    @Test func readsThePlatformOffAnXcodebuildDestination() {
        #expect(Platform(xcodebuildDestination: "platform=iOS Simulator,id=ABC") == .iOS)
        #expect(Platform(xcodebuildDestination: "generic/platform=iOS") == .iOS)
        #expect(Platform(xcodebuildDestination: "platform=macOS,arch=arm64") == .macOS)
        #expect(Platform(xcodebuildDestination: "platform=OS X") == .macOS)
        #expect(Platform(xcodebuildDestination: "platform=tvOS Simulator,name=Apple TV") == .tvOS)
        #expect(Platform(xcodebuildDestination: "platform=watchOS Simulator") == .watchOS)
        #expect(Platform(xcodebuildDestination: "platform=visionOS Simulator") == .visionOS)
        #expect(Platform(xcodebuildDestination: "id=ABC") == nil)
        #expect(Platform(xcodebuildDestination: "platform=DriverKit") == nil)
    }

    @Test func namesATestModuleAfterItsBundle() {
        #expect(TestCoverageEvidenceService
            .testModule(ofImage: "/p/Debug/CoreTests.xctest/Contents/MacOS/CoreTests") == "CoreTests")
        #expect(TestCoverageEvidenceService.testModule(ofImage: "/p/App.app/PlugIns/AppTests.xctest/AppTests") == "AppTests")
        #expect(TestCoverageEvidenceService.testModule(ofImage: "/p/Debug/Core.framework/Core") == nil)
    }

    @Test func namesAnXCTestTestAsTheResultBundleDoes() {
        #expect(TestCoverageEvidenceService.testName(xctestSelector: "testAdd") == "testAdd()")
        #expect(TestCoverageEvidenceService.testName(xctestSelector: "testAddAndReturnError:") == "testAdd()")
        #expect(TestCoverageEvidenceService.testName(xctestSelector: "testAddWithCompletionHandler:") == "testAdd()")
    }

    @Test func mapsTheReportsAndTheMappingsFilesBackThroughThePrefixMap() throws {
        var table = TestCoverageEvidenceService.LCOVFunctionTable()
        table.remap = { $0.replacingOccurrences(of: "/^src", with: "/checkout") }
        for line in ["SF:/^src/Math.swift", "FN:2,add", "DA:2,1", "end_of_record"] {
            table.read(Substring(line))
        }
        #expect(table.filesByFunction == ["add": ["/checkout/Math.swift"]])
        #expect(table.executableLines == ["/checkout/Math.swift": IndexSet([2])])

        let mapping = CoverageMapping(files: ["/^src/Math.swift", "/elsewhere/B.swift"], functions: [])
            .remappingFiles { $0.replacingOccurrences(of: "/^src", with: "/checkout") }
        #expect(mapping.files == ["/checkout/Math.swift", "/elsewhere/B.swift"])
    }

    @Test func readsFunctionsAndTheirFilesOffLCOV() {
        var table = TestCoverageEvidenceService.LCOVFunctionTable()
        for line in [
            "SF:/src/Math.swift",
            "FN:2,add",
            "FNDA:1,add",
            "DA:2,1",
            "end_of_record",
            "SF:/src/Shared.h",
            "FN:9,add",
            "FN:1,a,b",
        ] {
            table.read(Substring(line))
        }

        #expect(table.filesByFunction == ["add": ["/src/Math.swift", "/src/Shared.h"], "a,b": ["/src/Shared.h"]])
        #expect(table.executableLines == ["/src/Math.swift": IndexSet([2])])
        #expect(table.coveredLines == ["/src/Math.swift": IndexSet([2])])
        for (line, kept) in [
            ("SF:/src/Math.swift", true),
            ("FN:2,add", true),
            ("FNDA:1,add", false),
            ("FNF:3", false),
            ("DA:2,1", true),
            ("LF:3", false),
            ("FN:", false),
        ] {
            #expect(TestCoverageEvidenceService.LCOVFunctionTable.reads(Array(line.utf8)) == kept)
        }
    }

    @Test func collectsOnlyWhereTheTestProcessesCanWriteToTheMac() {
        #expect(TestCoverageEvidencePlatform(destination: "platform=macOS,arch=arm64") == .macOS)
        #expect(TestCoverageEvidencePlatform(destination: "platform=iOS Simulator,name=iPhone 16") == .iOSSimulator)
        #expect(TestCoverageEvidencePlatform(destination: "platform=tvOS Simulator,name=Apple TV") == .tvOSSimulator)
        #expect(TestCoverageEvidencePlatform(destination: "platform=watchOS Simulator,id=42") == .watchOSSimulator)
        #expect(TestCoverageEvidencePlatform(destination: "platform=visionOS Simulator,id=42") == .visionOSSimulator)
        for device in ["iOS", "tvOS", "watchOS", "visionOS"] {
            #expect(TestCoverageEvidencePlatform(destination: "platform=\(device),id=42") == nil)
        }
        #expect(TestCoverageEvidencePlatform(destination: "id=00008110-000A") == nil)
    }

    @Test(.withMockedEnvironment()) func collectsOnlyWhenTheRunUploadsCoverage() async {
        #expect(await TestCoverageEvidenceService().prepare(platform: .macOS, config: .test()) == nil)
    }

    @Test(.inTemporaryDirectory) func saysWhenNoTestProcessRecordedEvidence() async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let bundle = directory.appending(component: "Run.xcresult")
        let output = directory.appending(component: "output")
        try FileManager.default.createDirectory(atPath: bundle.pathString, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: output.pathString, withIntermediateDirectories: true)

        let evidence = await TestCoverageEvidenceService().record(
            session: TestCoverageEvidenceSession(directory: output, environment: [:]),
            resultBundlePath: bundle,
            derivedDataDirectory: nil
        )

        // No target links TestCoverageAttribution: the bundle still says the run asked.
        #expect(evidence == TestCoverageEvidence(paths: [], scopes: [], status: .notLinked))
        #expect(TestCoverageEvidence.read(fromResultBundle: URL(fileURLWithPath: bundle.pathString)) == evidence)
    }

    @Test(.inTemporaryDirectory) func saysWhenTheLinkedPackageStoppedRecording() async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let bundle = directory.appending(component: "Run.xcresult")
        let output = directory.appending(component: "output")
        try FileManager.default.createDirectory(atPath: bundle.pathString, withIntermediateDirectories: true)
        // The process's directory, emptied of its records after a failure.
        try FileManager.default.createDirectory(
            atPath: output.appending(component: "4242").pathString,
            withIntermediateDirectories: true
        )

        let evidence = await TestCoverageEvidenceService().record(
            session: TestCoverageEvidenceSession(directory: output, environment: [:]),
            resultBundlePath: bundle,
            derivedDataDirectory: nil
        )

        #expect(evidence == TestCoverageEvidence(paths: [], scopes: [], status: .failed))
    }

    @Test(.inTemporaryDirectory) func readsTheImagesConcurrentlyAndKeepsEachOnesFiles() async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let bundle = directory.appending(component: "Run.xcresult")
        let process = directory.appending(components: "output", "4242")
        let derivedData = directory.appending(component: "DerivedData")
        let profile = derivedData.appending(components: "Build", "ProfileData", "device", "Coverage.profdata")
        for created in [bundle, process, profile.parentDirectory] {
            try FileManager.default.createDirectory(atPath: created.pathString, withIntermediateDirectories: true)
        }
        try Data().write(to: URL(fileURLWithPath: profile.pathString))
        func write(_ data: Data, named name: String) throws {
            try data.write(to: URL(fileURLWithPath: process.appending(component: name).pathString))
        }
        func bytes(_ value: some FixedWidthInteger) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
        func string(_ value: String) -> Data { bytes(UInt32(value.utf8.count)) + Data(value.utf8) }

        // Two images, each with one function of its own that one test ran.
        var records = Data()
        var table = ""
        for (index, name) in ["Cart", "Search"].enumerated() {
            let image = directory.appending(component: name).pathString
            try Data().write(to: URL(fileURLWithPath: image))
            table += "\(index)\t8\t\(0x1000)\t\(0x2000)\t\(image)\n"
            let function = Data("run\(name)".utf8)
            try write(
                bytes(ProfileData.nameReference("run\(name)")) + bytes(UInt64(0)) + bytes(UInt64(0x1000))
                    + Data(count: 24) + bytes(UInt32(1)) + Data(count: 12),
                named: "\(index).data"
            )
            try write(Data([UInt8(function.count), 0]) + function, named: "\(index).names")
            records += Data([2, 0, 1, 0]) + string("AppTests") + string("\(name)Tests") + string("runs()") + bytes(UInt32(1))
                + bytes(UInt32(index)) + bytes(UInt32(1)) + bytes(UInt32(0)) + bytes(UInt64(1))
        }
        try write(Data(table.utf8), named: "images.tsv")
        try write(records, named: "records.bin")
        let xcResultService = MockXCResultServicing()
        given(xcResultService).coverageTargets(path: .any).willReturn(nil)
        let commandRunner = PairedCoverageCommandRunner()

        let evidence = try #require(await TestCoverageEvidenceService(
            commandRunner: commandRunner,
            xcResultService: xcResultService
        ).record(
            session: TestCoverageEvidenceSession(directory: process.parentDirectory, environment: [:]),
            resultBundlePath: bundle,
            derivedDataDirectory: derivedData
        ))

        #expect(await commandRunner.mostExportsAtOnce == 2)
        #expect(evidence.status == .collected)
        #expect(evidence.scopes.map(\.suite) == ["CartTests", "SearchTests"])
        #expect(evidence.scopes.map { $0.files.map { evidence.paths[$0] } } == [["/repo/Cart.swift"], ["/repo/Search.swift"]])
    }

    @Test(.withMockedEnvironment()) func recordsOnlyWithCoverageScopedToTests() async throws {
        Environment.mocked?.variables["TUIST_COVERAGE_UPLOAD"] = "1"
        let scopedToTests = Tuist.test(testInsights: .init(coverage: .init(upload: true, scope: .test)))

        // Scoped to the run (the default), by the configuration or the environment: nothing is recorded.
        #expect(await TestCoverageEvidenceService().prepare(platform: .macOS, config: .test()) == nil)
        Environment.mocked?.variables["TUIST_TEST_COVERAGE_SCOPE"] = "run"
        #expect(await TestCoverageEvidenceService().prepare(platform: .macOS, config: scopedToTests) == nil)
    }

    @Test(.withMockedEnvironment()) func followsTheScopeTheBranchRulesChoseOnlyWhenTheRunSetNone() async throws {
        Environment.mocked?.variables["TUIST_COVERAGE_UPLOAD"] = "1"
        let unset = Tuist.test(testInsights: .init(coverage: .init(upload: true, scope: .test)))
        let explicit = Tuist.test(testInsights: .init(coverage: .init(upload: true, scope: .test, scopeIsExplicit: true)))

        #expect(!TestCoverageEvidenceService.records(config: TestCoverageEvidenceService.config(unset, answeredScope: "run")))
        #expect(TestCoverageEvidenceService.records(config: TestCoverageEvidenceService.config(.test(), answeredScope: "test")))
        // A scope this client doesn't know, or none, leaves the run's own.
        #expect(TestCoverageEvidenceService.records(config: TestCoverageEvidenceService.config(unset, answeredScope: "line")))
        #expect(TestCoverageEvidenceService.records(config: TestCoverageEvidenceService.config(unset, answeredScope: nil)))
        // An explicit scope wins, from `Tuist.swift` or the environment.
        #expect(TestCoverageEvidenceService.records(config: TestCoverageEvidenceService.config(explicit, answeredScope: "run")))
        Environment.mocked?.variables["TUIST_TEST_COVERAGE_SCOPE"] = "test"
        #expect(TestCoverageEvidenceService.records(config: TestCoverageEvidenceService.config(unset, answeredScope: "run")))
    }

    @Test(.withMockedEnvironment()) func readsTheSharedCoverageVariableUnderTheUploadOne() async throws {
        let scopedToTests = Tuist.test(testInsights: .init(coverage: .init(upload: false, scope: .test)))
        Environment.mocked?.variables["TUIST_TEST_COVERAGE"] = "1"
        let session = try #require(await TestCoverageEvidenceService().prepare(platform: .macOS, config: scopedToTests))
        try? FileManager.default.removeItem(atPath: session.directory.pathString)

        // TUIST_COVERAGE_UPLOAD wins.
        Environment.mocked?.variables["TUIST_COVERAGE_UPLOAD"] = "0"
        #expect(await TestCoverageEvidenceService().prepare(platform: .macOS, config: scopedToTests) == nil)
    }

    @Test(.withMockedEnvironment()) func tellsTheTestProcessesWhereToRecord() async throws {
        Environment.mocked?.variables["TUIST_COVERAGE_UPLOAD"] = "1"
        Environment.mocked?.variables["TUIST_TEST_COVERAGE_SCOPE"] = "test"

        let session = try #require(await TestCoverageEvidenceService().prepare(platform: .iOSSimulator, config: .test()))
        defer { try? FileManager.default.removeItem(atPath: session.directory.pathString) }

        // The test targets link TestCoverageAttribution: nothing is injected into the test hosts.
        #expect(session.environment == ["TEST_RUNNER_TEST_COVERAGE_ATTRIBUTION_DIR": session.directory.pathString])
        #expect(await TestCoverageEvidenceService().prepare(platform: nil, config: .test()) == nil)
    }
}
