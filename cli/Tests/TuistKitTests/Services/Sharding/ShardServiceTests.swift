import FileSystem
import FileSystemTesting
import Foundation
import Mockable
import Path
import Testing
import TuistAppleArchiver
import TuistCI
import TuistHTTP
import TuistLoggerTesting
import TuistLogging
import TuistServer
import TuistSupport
import TuistTesting

import TestCoverageAttribution
@testable import TuistKit

@Suite(.coverageAttribution)
struct ShardServiceTests {
    // MARK: - testIdentifiers derivation

    @Test(.inTemporaryDirectory, .withMockedDependencies())
    func shard_moduleGranularity_emitsBareModuleOnlyTestingIdentifiers() async throws {
        // Given: a plan with no suites (module granularity)
        let (subject, testProductsPath) = try await makeSubjectWithLocalProducts(
            modules: ["CoreTests", "AppTests"],
            suites: [:]
        )

        // When
        let shard = try await subject.shard(
            shardIndex: 0,
            fullHandle: "org/project",
            serverURL: URL(string: "https://tuist.dev")!,
            reference: nil,
            testProductsPath: testProductsPath,
            testProductsArchivePath: nil
        )

        // Then: identifiers are bare, sorted module names
        #expect(shard.testIdentifiers == ["AppTests", "CoreTests"])
    }

    @Test(.inTemporaryDirectory, .withMockedDependencies(), .withMockedLogger())
    func shard_suiteGranularity_emitsModuleSlashSuiteOnlyTestingIdentifiers() async throws {
        // Given: a plan with suites grouped by module (suite granularity)
        let (subject, testProductsPath) = try await makeSubjectWithLocalProducts(
            modules: ["AppTests", "CoreTests"],
            suites: [
                "AppTests": ["SignupTests", "LoginTests"],
                "CoreTests": ["NetworkTests"],
            ]
        )

        // When
        let shard = try await subject.shard(
            shardIndex: 0,
            fullHandle: "org/project",
            serverURL: URL(string: "https://tuist.dev")!,
            reference: nil,
            testProductsPath: testProductsPath,
            testProductsArchivePath: nil
        )

        // Then: identifiers are `Module/Suite`, sorted and stable
        #expect(shard.testIdentifiers == [
            "AppTests/LoginTests",
            "AppTests/SignupTests",
            "CoreTests/NetworkTests",
        ])
        #expect(Logger.testingLogHandler
            .collected[.notice, ==] == "Shard 0: AppTests/LoginTests, AppTests/SignupTests, CoreTests/NetworkTests")
    }

    // MARK: - shard plan ID normalization

    @Test(.inTemporaryDirectory, .withMockedDependencies())
    func shard_emptyPlanId_isTreatedAsAbsent() async throws {
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let fileSystem = FileSystem()
        let testProductsPath = temporaryDirectory.appending(component: "MyApp.xctestproducts")
        try await fileSystem.makeDirectory(at: testProductsPath)

        let ciController = MockCIControlling()
        given(ciController).ciInfo().willReturn(.test(provider: .circleci, runId: "ci-derived-ref"))

        let getShardService = MockGetShardServicing()
        given(getShardService).getShard(
            fullHandle: .any,
            serverURL: .any,
            reference: .value("circleci-ci-derived-ref"),
            shardPlanId: .value(nil),
            shardIndex: .value(0)
        ).willReturn(
            Components.Schemas.Shard(
                download_url: "https://example.com/unused",
                download_urls: [],
                modules: ["AppTests"],
                shard_plan_id: "plan-123",
                skip: [],
                suites: .init()
            )
        )

        let subject = ShardService(
            getShardService: getShardService,
            ciController: ciController,
            fileSystem: fileSystem
        )

        let shard = try await subject.shard(
            shardIndex: 0,
            fullHandle: "org/project",
            serverURL: URL(string: "https://tuist.dev")!,
            reference: nil,
            shardPlanId: "",
            testProductsPath: testProductsPath,
            testProductsArchivePath: nil
        )

        #expect(shard.reference == "circleci-ci-derived-ref")
    }

    // MARK: - shard() with local test products path

    @Test(.inTemporaryDirectory, .withMockedDependencies())
    func shard_withLocalTestProductsPath_skipsDownloadAndDoesNotMutateXCTestRun() async throws {
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let fileSystem = FileSystem()

        let testProductsPath = temporaryDirectory.appending(component: "MyApp.xctestproducts")
        try await fileSystem.makeDirectory(at: testProductsPath)

        let xctestrunPath = testProductsPath.appending(component: "MyApp.xctestrun")
        try await fileSystem.writeAsPlist(
            XCTestRunFixture(
                testConfigurations: [
                    .init(
                        testTargets: [
                            .init(blueprintName: "AppTests", testHostPath: "/path/to/host"),
                            .init(blueprintName: "CoreTests", testHostPath: "/path/to/core"),
                        ]
                    ),
                ]
            ),
            at: xctestrunPath,
            encoder: plistEncoder()
        )

        let ciController = MockCIControlling()
        given(ciController).ciInfo().willReturn(.test(provider: .github))

        let getShardService = MockGetShardServicing()
        given(getShardService).getShard(
            fullHandle: .any,
            serverURL: .any,
            reference: .any,
            shardPlanId: .any,
            shardIndex: .any
        ).willReturn(
            Components.Schemas.Shard(
                download_url: "https://example.com/should-not-be-used",
                download_urls: [],
                modules: ["AppTests"],
                shard_plan_id: "plan-123",
                skip: [],
                suites: .init()
            )
        )

        let subject = ShardService(
            getShardService: getShardService,
            ciController: ciController,
            fileSystem: fileSystem
        )

        let shard = try await subject.shard(
            shardIndex: 0,
            fullHandle: "org/project",
            serverURL: URL(string: "https://tuist.dev")!,
            reference: nil,
            testProductsPath: testProductsPath,
            testProductsArchivePath: nil
        )

        #expect(shard.testProductsPath == testProductsPath)
        #expect(shard.modules == ["AppTests"])
        #expect(shard.shardPlanId == "plan-123")

        // The bundle's xctestrun is left untouched; selection is delegated to `-only-testing`.
        let originalXCTestRunData = try await fileSystem.readFile(at: xctestrunPath)
        let originalPlist = try parsePlist(originalXCTestRunData)
        #expect(blueprintNames(from: originalPlist) == ["AppTests", "CoreTests"])
    }

    @Test(.inTemporaryDirectory, .withMockedDependencies(), .withMockedLogger())
    func shard_catchAllShard_carriesSkipTestIdentifiersAndNoOnlyTesting() async throws {
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let fileSystem = FileSystem()

        let testProductsPath = temporaryDirectory.appending(component: "MyApp.xctestproducts")
        try await fileSystem.makeDirectory(at: testProductsPath)

        let ciController = MockCIControlling()
        given(ciController).ciInfo().willReturn(.test(provider: .github))

        // The catch-all shard carries no modules/suites (no -only-testing) and a skip list of every suite
        // assigned to other shards, so it runs the remainder via -skip-testing.
        let getShardService = MockGetShardServicing()
        given(getShardService).getShard(
            fullHandle: .any,
            serverURL: .any,
            reference: .any,
            shardPlanId: .any,
            shardIndex: .any
        ).willReturn(
            Components.Schemas.Shard(
                download_url: "https://example.com/should-not-be-used",
                download_urls: [],
                modules: [],
                shard_plan_id: "plan-123",
                skip: ["AppTests/LoginTests", "CoreTests/NetworkTests"],
                suites: .init()
            )
        )

        let subject = ShardService(
            getShardService: getShardService,
            ciController: ciController,
            fileSystem: fileSystem
        )

        let shard = try await subject.shard(
            shardIndex: 2,
            fullHandle: "org/project",
            serverURL: URL(string: "https://tuist.dev")!,
            reference: nil,
            testProductsPath: testProductsPath,
            testProductsArchivePath: nil
        )

        // No -only-testing; the remainder is selected by skipping everything already assigned.
        #expect(shard.testIdentifiers.isEmpty)
        #expect(shard.skipTestIdentifiers == ["AppTests/LoginTests", "CoreTests/NetworkTests"])
        #expect(Logger.testingLogHandler.collected[.notice, ==] == "Shard 2: AppTests/LoginTests, CoreTests/NetworkTests")
    }

    @Test(.inTemporaryDirectory, .withMockedDependencies())
    func shard_explicitReference_isForwardedToGetShard() async throws {
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let fileSystem = FileSystem()

        let testProductsPath = temporaryDirectory.appending(component: "MyApp.xctestproducts")
        try await fileSystem.makeDirectory(at: testProductsPath)
        try await fileSystem.writeAsPlist(
            XCTestRunFixture(
                testConfigurations: [
                    .init(testTargets: [.init(blueprintName: "AppTests", testHostPath: "/path/to/host")]),
                ]
            ),
            at: testProductsPath.appending(component: "MyApp.xctestrun"),
            encoder: plistEncoder()
        )

        let ciController = MockCIControlling()
        // Asserts that the explicit reference wins over the CI-derived one.
        given(ciController).ciInfo().willReturn(.test(provider: .circleci, runId: "ci-derived-ref"))

        let getShardService = MockGetShardServicing()
        given(getShardService).getShard(
            fullHandle: .any,
            serverURL: .any,
            reference: .value("explicit-ref"),
            shardPlanId: .any,
            shardIndex: .any
        ).willReturn(
            Components.Schemas.Shard(
                download_url: "https://example.com/unused",
                download_urls: [],
                modules: ["AppTests"],
                shard_plan_id: "plan-123",
                skip: [],
                suites: .init()
            )
        )

        let subject = ShardService(
            getShardService: getShardService,
            ciController: ciController,
            fileSystem: fileSystem
        )

        let shard = try await subject.shard(
            shardIndex: 0,
            fullHandle: "org/project",
            serverURL: URL(string: "https://tuist.dev")!,
            reference: "explicit-ref",
            testProductsPath: testProductsPath,
            testProductsArchivePath: nil
        )

        #expect(shard.reference == "explicit-ref")
    }

    @Test(.inTemporaryDirectory, .withMockedDependencies())
    func shard_exactPlanId_isForwardedToGetShard() async throws {
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let fileSystem = FileSystem()
        let testProductsPath = temporaryDirectory.appending(component: "MyApp.xctestproducts")
        try await fileSystem.makeDirectory(at: testProductsPath)

        let ciController = MockCIControlling()
        given(ciController).ciInfo().willReturn(nil)

        let getShardService = MockGetShardServicing()
        given(getShardService).getShard(
            fullHandle: .any,
            serverURL: .any,
            reference: .value("plan-123"),
            shardPlanId: .value("plan-123"),
            shardIndex: .value(0)
        ).willReturn(
            Components.Schemas.Shard(
                download_url: "https://example.com/unused",
                download_urls: [],
                modules: ["AppTests"],
                shard_plan_id: "plan-123",
                skip: [],
                suites: .init()
            )
        )

        let subject = ShardService(
            getShardService: getShardService,
            ciController: ciController,
            fileSystem: fileSystem
        )

        let shard = try await subject.shard(
            shardIndex: 0,
            fullHandle: "org/project",
            serverURL: URL(string: "https://tuist.dev")!,
            reference: nil,
            shardPlanId: "plan-123",
            testProductsPath: testProductsPath,
            testProductsArchivePath: nil
        )

        #expect(shard.shardPlanId == "plan-123")
    }

    @Test(.inTemporaryDirectory, .withMockedDependencies())
    func shard_withLocalTestProductsArchivePath_extractsArchiveWithoutMutatingXCTestRun() async throws {
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let fileSystem = FileSystem()

        let sourceProductsPath = temporaryDirectory.appending(component: "MyApp.xctestproducts")
        try await fileSystem.makeDirectory(at: sourceProductsPath)

        let originalXCTestRunPath = sourceProductsPath.appending(component: "MyApp.xctestrun")
        try await fileSystem.writeAsPlist(
            XCTestRunFixture(
                testConfigurations: [
                    .init(
                        testTargets: [
                            .init(blueprintName: "AppTests", testHostPath: "/path/to/host"),
                            .init(blueprintName: "CoreTests", testHostPath: "/path/to/core"),
                        ]
                    ),
                ]
            ),
            at: originalXCTestRunPath,
            encoder: plistEncoder()
        )
        try await fileSystem.writeText("fixture", at: sourceProductsPath.appending(component: "file.txt"))

        let archivePath = temporaryDirectory.appending(component: "bundle.aar")
        try await AppleArchiver().compress(
            directory: sourceProductsPath,
            to: archivePath,
            excludePatterns: []
        )

        let ciController = MockCIControlling()
        given(ciController).ciInfo().willReturn(.test(provider: .github))

        let getShardService = MockGetShardServicing()
        given(getShardService).getShard(
            fullHandle: .any,
            serverURL: .any,
            reference: .any,
            shardPlanId: .any,
            shardIndex: .any
        ).willReturn(
            Components.Schemas.Shard(
                download_url: "https://example.com/unused",
                download_urls: [],
                modules: ["AppTests"],
                shard_plan_id: "plan-123",
                skip: [],
                suites: .init()
            )
        )

        let subject = ShardService(
            getShardService: getShardService,
            ciController: ciController,
            fileSystem: fileSystem
        )

        let shard = try await subject.shard(
            shardIndex: 0,
            fullHandle: "org/project",
            serverURL: URL(string: "https://tuist.dev")!,
            reference: nil,
            testProductsPath: nil,
            testProductsArchivePath: archivePath
        )

        #expect(shard.modules == ["AppTests"])
        #expect(shard.testProductsPath.basename.hasSuffix(".xctestproducts"))

        // The extracted xctestrun is preserved as-is (not filtered).
        let extractedXCTestRunPath = try #require(
            try await fileSystem
                .glob(directory: shard.testProductsPath, include: ["**/*.xctestrun"])
                .collect()
                .first
        )
        let extractedXCTestRunData = try await fileSystem.readFile(at: extractedXCTestRunPath)
        #expect(blueprintNames(from: try parsePlist(extractedXCTestRunData)) == ["AppTests", "CoreTests"])

        let extractedFilePath = shard.testProductsPath.appending(component: "file.txt")
        let extractedContent = try await fileSystem.readTextFile(at: extractedFilePath)
        #expect(extractedContent == "fixture")
    }

    @Test(.inTemporaryDirectory, .withMockedDependencies(), .serialized, arguments: [true, false])
    func shard_withRemoteDownloadUrls_downloadsAndExtractsSplitArtifacts(servesRanges: Bool) async throws {
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let fileSystem = FileSystem()
        let appleArchiver = AppleArchiver()

        let sourceProductsPath = temporaryDirectory.appending(component: "MyApp.xctestproducts")
        try await fileSystem.makeDirectory(at: sourceProductsPath)
        try await fileSystem.writeAsPlist(
            XCTestRunFixture(
                testConfigurations: [
                    .init(
                        testTargets: [
                            .init(blueprintName: "AppTests", testHostPath: "/path/to/host"),
                        ]
                    ),
                ]
            ),
            at: sourceProductsPath.appending(component: "MyApp.xctestrun"),
            encoder: plistEncoder()
        )
        try await fileSystem.writeText("shared", at: sourceProductsPath.appending(component: "shared.txt"))
        let appTestsPath = sourceProductsPath.appending(component: "AppTests.xctest")
        try await fileSystem.makeDirectory(at: appTestsPath)
        try await fileSystem.writeText("module", at: appTestsPath.appending(component: "module.txt"))

        let archiveDirectory = temporaryDirectory.appending(component: "archives")
        try await fileSystem.makeDirectory(at: archiveDirectory)
        let sharedArchivePath = archiveDirectory.appending(component: "shared.aar")
        let moduleArchivePath = archiveDirectory.appending(component: "AppTests.aar")
        try await appleArchiver.compress(
            directory: sourceProductsPath,
            to: sharedArchivePath,
            excludePatterns: [".xctest/"]
        )
        try await appleArchiver.compress(
            subdirectory: appTestsPath,
            relativeTo: sourceProductsPath,
            to: moduleArchivePath
        )

        let host = servesRanges ? "ranges.artifacts.tuist.test" : "artifacts.tuist.test"
        let sharedURL = URL(string: "https://\(host)/shared.aar")!
        let moduleURL = URL(string: "https://\(host)/AppTests.aar")!
        ShardDownloadURLProtocol.serve([
            sharedURL: try await fileSystem.readFile(at: sharedArchivePath),
            moduleURL: try await fileSystem.readFile(at: moduleArchivePath),
        ])

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ShardDownloadURLProtocol.self]
        let fileClient = FileClient(session: URLSession(configuration: configuration), fileSystem: fileSystem)

        let ciController = MockCIControlling()
        given(ciController).ciInfo().willReturn(.test(provider: .github))

        let getShardService = MockGetShardServicing()
        given(getShardService).getShard(
            fullHandle: .any,
            serverURL: .any,
            reference: .any,
            shardPlanId: .any,
            shardIndex: .any
        ).willReturn(
            Components.Schemas.Shard(
                download_url: sharedURL.absoluteString,
                download_urls: [sharedURL.absoluteString, moduleURL.absoluteString],
                modules: ["AppTests"],
                shard_plan_id: "plan-123",
                skip: [],
                suites: .init(additionalProperties: ["AppTests": ["LoginTests"]])
            )
        )

        let subject = ShardService(
            getShardService: getShardService,
            ciController: ciController,
            fileClient: fileClient,
            fileSystem: fileSystem,
            appleArchiver: appleArchiver
        )

        let shard = try await subject.shard(
            shardIndex: 0,
            fullHandle: "org/project",
            serverURL: URL(string: "https://tuist.dev")!,
            reference: nil,
            testProductsPath: nil,
            testProductsArchivePath: nil
        )

        #expect(shard.testProductsPath.basename.hasSuffix(".xctestproducts"))
        #expect(shard.testIdentifiers == ["AppTests/LoginTests"])
        #expect(try await fileSystem.readTextFile(at: shard.testProductsPath.appending(component: "shared.txt")) == "shared")
        #expect(
            try await fileSystem.readTextFile(
                at: shard.testProductsPath.appending(components: "AppTests.xctest", "module.txt")
            ) == "module"
        )
    }

    @Test(.inTemporaryDirectory, .withMockedDependencies(), .serialized)
    func shard_withRemoteDownloadUrls_extractsArtifactsInPlanOrderWhenALaterOneDownloadsFirst() async throws {
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let fileSystem = FileSystem()
        let appleArchiver = AppleArchiver()

        // More artifacts than download ahead at once, each writing the same `order.txt`: the last one
        // in the plan must win even though the first one finishes downloading last.
        var responses = [URL: Data]()
        var urls: [URL] = []
        for index in 0 ..< 5 {
            let productsPath = temporaryDirectory.appending(component: "artifact-\(index).xctestproducts")
            try await fileSystem.makeDirectory(at: productsPath)
            if index == 0 {
                try await fileSystem.writeAsPlist(
                    XCTestRunFixture(
                        testConfigurations: [
                            .init(testTargets: [.init(blueprintName: "AppTests", testHostPath: "/path/to/host")]),
                        ]
                    ),
                    at: productsPath.appending(component: "MyApp.xctestrun"),
                    encoder: plistEncoder()
                )
            }
            try await fileSystem.writeText("\(index)", at: productsPath.appending(component: "order.txt"))
            try await fileSystem.writeText("\(index)", at: productsPath.appending(component: "file-\(index).txt"))
            let archivePath = temporaryDirectory.appending(component: "artifact-\(index).aar")
            try await appleArchiver.compress(directory: productsPath, to: archivePath, excludePatterns: [])
            let url = URL(string: "https://ranges.artifacts.tuist.test/plan-order/artifact-\(index).aar")!
            responses[url] = try await fileSystem.readFile(at: archivePath)
            urls.append(url)
        }
        ShardDownloadURLProtocol.serve(responses, delays: [urls[0]: 0.5])

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ShardDownloadURLProtocol.self]
        let fileClient = FileClient(session: URLSession(configuration: configuration), fileSystem: fileSystem)

        let ciController = MockCIControlling()
        given(ciController).ciInfo().willReturn(.test(provider: .github))

        let getShardService = MockGetShardServicing()
        given(getShardService).getShard(
            fullHandle: .any,
            serverURL: .any,
            reference: .any,
            shardPlanId: .any,
            shardIndex: .any
        ).willReturn(
            Components.Schemas.Shard(
                download_url: urls[0].absoluteString,
                download_urls: urls.map(\.absoluteString),
                modules: ["AppTests"],
                shard_plan_id: "plan-123",
                skip: [],
                suites: .init(additionalProperties: ["AppTests": ["LoginTests"]])
            )
        )

        let subject = ShardService(
            getShardService: getShardService,
            ciController: ciController,
            fileClient: fileClient,
            fileSystem: fileSystem,
            appleArchiver: appleArchiver
        )

        let shard = try await subject.shard(
            shardIndex: 0,
            fullHandle: "org/project",
            serverURL: URL(string: "https://tuist.dev")!,
            reference: nil,
            testProductsPath: nil,
            testProductsArchivePath: nil
        )

        #expect(try await fileSystem.readTextFile(at: shard.testProductsPath.appending(component: "order.txt")) == "4")
        for index in 0 ..< 5 {
            #expect(
                try await fileSystem.readTextFile(at: shard.testProductsPath.appending(component: "file-\(index).txt"))
                    == "\(index)"
            )
        }
    }

    // MARK: - Helpers

    private func makeSubjectWithLocalProducts(
        modules: [String],
        suites: [String: [String]]
    ) async throws -> (ShardService, AbsolutePath) {
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let fileSystem = FileSystem()

        let testProductsPath = temporaryDirectory.appending(component: "MyApp.xctestproducts")
        try await fileSystem.makeDirectory(at: testProductsPath)
        try await fileSystem.writeAsPlist(
            XCTestRunFixture(
                testConfigurations: [
                    .init(testTargets: modules.map { .init(blueprintName: $0, testHostPath: "/path/to/\($0)") }),
                ]
            ),
            at: testProductsPath.appending(component: "MyApp.xctestrun"),
            encoder: plistEncoder()
        )

        let ciController = MockCIControlling()
        given(ciController).ciInfo().willReturn(.test(provider: .github))

        let getShardService = MockGetShardServicing()
        given(getShardService).getShard(
            fullHandle: .any,
            serverURL: .any,
            reference: .any,
            shardPlanId: .any,
            shardIndex: .any
        ).willReturn(
            Components.Schemas.Shard(
                download_url: "https://example.com/unused",
                download_urls: [],
                modules: modules,
                shard_plan_id: "plan-123",
                skip: [],
                suites: .init(additionalProperties: suites)
            )
        )

        let subject = ShardService(
            getShardService: getShardService,
            ciController: ciController,
            fileSystem: fileSystem
        )
        return (subject, testProductsPath)
    }

    private func parsePlist(_ data: Data) throws -> [String: Any] {
        try PropertyListSerialization.propertyList(from: data, format: nil) as! [String: Any]
    }

    private func blueprintNames(from plist: [String: Any]) -> [String] {
        let configurations = plist["TestConfigurations"] as? [[String: Any]] ?? []
        return configurations.flatMap { config in
            (config["TestTargets"] as? [[String: Any]] ?? []).compactMap { $0["BlueprintName"] as? String }
        }
    }
}

private struct XCTestRunFixture: Encodable {
    let testConfigurations: [TestConfigurationFixture]

    enum CodingKeys: String, CodingKey {
        case testConfigurations = "TestConfigurations"
    }
}

private struct TestConfigurationFixture: Encodable {
    let testTargets: [TestTargetFixture]

    enum CodingKeys: String, CodingKey {
        case testTargets = "TestTargets"
    }
}

private struct TestTargetFixture: Encodable {
    let blueprintName: String
    let testHostPath: String?

    enum CodingKeys: String, CodingKey {
        case blueprintName = "BlueprintName"
        case testHostPath = "TestHostPath"
    }
}

private func plistEncoder() -> PropertyListEncoder {
    let encoder = PropertyListEncoder()
    encoder.outputFormat = .xml
    return encoder
}

private final class ShardDownloadURLProtocol: URLProtocol {
    // Tests in the suite run concurrently, so each serves its own URLs rather than replacing the others'.
    private static let lock = NSLock()
    private nonisolated(unsafe) static var responses = [URL: Data]()
    private nonisolated(unsafe) static var delays = [URL: TimeInterval]()

    static func serve(_ responses: [URL: Data], delays: [URL: TimeInterval] = [:]) {
        lock.withLock {
            self.responses.merge(responses) { $1 }
            self.delays.merge(delays) { $1 }
        }
    }

    override class func canInit(with _: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        // A delayed response must not block the thread other loads share, or every download waits on it.
        if let delay = request.url.flatMap({ url in Self.lock.withLock { Self.delays[url] } }) {
            nonisolated(unsafe) let this = self
            DispatchQueue.global().asyncAfter(deadline: .now() + delay) { this.respond() }
        } else {
            respond()
        }
    }

    private func respond() {
        let object = request.url.flatMap { url in Self.lock.withLock { Self.responses[url] } }
        var data = object ?? Data()
        var statusCode = object == nil ? 404 : 200
        var headers = ["ETag": "\"v1\""]
        // Hosts named `ranges.` serve byte ranges as object stores do; the others answer every request whole.
        if let object, request.url?.host?.hasPrefix("ranges.") == true, let range = request.value(forHTTPHeaderField: "Range") {
            let bounds = range.dropFirst("bytes=".count).split(separator: "-").compactMap { Int($0) }
            if let start = bounds.first, start < object.count {
                let end = min(bounds.count > 1 ? bounds[1] : object.count - 1, object.count - 1)
                data = object.subdata(in: start ..< end + 1)
                statusCode = 206
                headers["Content-Range"] = "bytes \(start)-\(end)/\(object.count)"
            }
        }
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: statusCode,
            httpVersion: nil,
            headerFields: headers
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
