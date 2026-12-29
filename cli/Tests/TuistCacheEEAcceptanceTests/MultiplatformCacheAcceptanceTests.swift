import FileSystem
import FileSystemTesting
import Foundation
import Path
import SwiftProtobuf
import TestCoverageAttribution
import Testing
import TuistAcceptanceTesting
import TuistCache
import TuistCacheCommand
import TuistCore
import TuistEnvironment
import TuistEnvironmentTesting
import TuistGenerateCommand
import TuistLoggerTesting
import TuistLogging
import TuistNooraTesting
import TuistREAPI
import TuistTestCommand
import TuistTesting

@testable import TuistKit

@Suite(.coverageAttribution)
struct MultiplatformCacheAcceptanceTests {
    // swiftlint:disable function_body_length
    @Test(
        .inTemporaryDirectory,
        .withMockedEnvironment(inheritingVariables: ["PATH"]),
        .withMockedNoora,
        .withMockedLogger(forwardLogs: true),
        .withFixture("generated_workspace_with_multiplatform_cache"),
        arguments: [false, true], [false, true]
    ) func partialWarmCanBeCompletedWithoutRebuildingExistingSlices(narrowToIOS: Bool, simulator: Bool) async throws {
        let fixture = try #require(TuistTest.fixtureDirectory)
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let fileSystem = FileSystem()
        let cache = try CacheDirectoriesProvider().cacheDirectory(for: .binaries)
        var roots = ["PhoneConsumer", "MacConsumer"]
        let warm = [
            "--path",
            fixture.pathString,
            "--no-upload",
            "--cache-profile",
            "only-external",
        ]
        let generate = ["--path", fixture.pathString, "--no-open"]
        let selection = ["--destination", simulator ? "simulator" : "device"]
        let firstBuild = "Building scheme Binaries-Cache-iOS for \(simulator ? "the simulator" : "device")"
        let missingBuild = "Building scheme Binaries-Cache-iOS for \(simulator ? "device" : "the simulator")"
        try await TuistTest.run(InstallCommand.self, ["--path", fixture.pathString])
        try await TuistTest.run(CacheCommand.self, warm + roots + selection)
        let slices = try await fileSystem.glob(directory: cache, include: ["action-*/result.pb"]).collect()
        #expect(slices.count == 4)
        #expect(Logger.testingLogHandler.collected[.info, <=].contains(firstBuild))
        #expect(!Logger.testingLogHandler.collected[.info, <=].contains(missingBuild))

        try await TuistTest.run(GenerateCommand.self, generate + roots + selection)
        let project = fixture.appending(components: ["Phone", "Phone.xcodeproj"])
        try TuistTest.expectLinked("Shared.xcframework", by: "PhoneConsumer", inXcodeProj: project)
        for scheme in ["PhoneConsumer", "MacConsumer"] {
            try await TuistTest.run(XcodeBuildBuildCommand.self, [
                "-workspace", fixture.appending(component: "PlatformCache.xcworkspace").pathString,
                "-scheme", scheme,
                "-destination", scheme == "PhoneConsumer"
                    ? "generic/platform=iOS\(simulator ? " Simulator" : "")" : "generic/platform=macOS",
                "-derivedDataPath", temporaryDirectory.appending(component: "build").pathString,
                "CODE_SIGNING_ALLOWED=NO", "CODE_SIGNING_REQUIRED=NO", "CODE_SIGN_IDENTITY=",
            ])
        }
        try await TuistTest.run(GenerateCommand.self, generate + roots)
        let sources = try await fileSystem.readTextFile(at: project.appending(component: "project.pbxproj"))
        #expect(!sources.contains("Shared.xcframework"))
        try await TuistTest.run(XcodeBuildBuildCommand.self, [
            "-workspace", fixture.appending(component: "PlatformCache.xcworkspace").pathString,
            "-scheme", "PhoneConsumer", "-destination", "generic/platform=iOS\(simulator ? "" : " Simulator")",
            "-derivedDataPath", temporaryDirectory.appending(component: "device-build").pathString,
            "CODE_SIGNING_ALLOWED=NO", "CODE_SIGNING_REQUIRED=NO", "CODE_SIGN_IDENTITY=",
        ])

        Logger.testingLogHandler.flush()
        try await TuistTest.run(CacheCommand.self, warm + ["Leaf"])
        #expect(try await fileSystem.glob(directory: cache, include: ["action-*/result.pb"]).collect().count == 5)
        #expect(!Logger.testingLogHandler.collected[.info, <=].contains(firstBuild))

        if narrowToIOS {
            try await fileSystem.writeText(
                "import ProjectDescription\nlet workspace = Workspace(name: \"PlatformCache\", projects: [\"Phone\"])\n",
                at: fixture.appending(component: "Workspace.swift")
            )
            roots = ["PhoneConsumer"]
        }
        Logger.testingLogHandler.flush()
        try await TuistTest.run(CacheCommand.self, warm + roots)
        let completed = Logger.testingLogHandler.collected[.info, <=]
        #expect(completed.contains(missingBuild))
        #expect(!completed.contains(firstBuild))
        #expect(try await fileSystem.glob(directory: cache, include: ["action-*/result.pb"]).collect().count == 6)
        try await TuistTest.run(GenerateCommand.self, generate + roots)
        try TuistTest.expectLinked("Shared.xcframework", by: "PhoneConsumer", inXcodeProj: project)
        try TuistTest.expectLinked("Leaf.xcframework", by: "PhoneConsumer", inXcodeProj: project)
        for destination in ["generic/platform=iOS", "generic/platform=iOS Simulator"] {
            try await TuistTest.run(XcodeBuildBuildCommand.self, [
                "-workspace", fixture.appending(component: "PlatformCache.xcworkspace").pathString,
                "-scheme", "PhoneConsumer", "-destination", destination,
                "-derivedDataPath", temporaryDirectory.appending(component: "completed-build").pathString,
                "CODE_SIGNING_ALLOWED=NO", "CODE_SIGNING_REQUIRED=NO", "CODE_SIGN_IDENTITY=",
            ])
        }
        Logger.testingLogHandler.flush()
        try await TuistTest.run(CacheCommand.self, warm + roots)
        #expect(!Logger.testingLogHandler.collected[.info, <=].contains("Building cacheable targets"))
    }

    // swiftlint:enable function_body_length

    @Test(
        .inTemporaryDirectory,
        .withMockedEnvironment(inheritingVariables: ["PATH"]),
        .withMockedNoora,
        .withMockedLogger(forwardLogs: true),
        .withFixture("generated_workspace_with_multiplatform_cache")
    ) func simulatorTestRunUsesSimulatorOnlyWarm() async throws {
        let fixture = try #require(TuistTest.fixtureDirectory)
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let fileSystem = FileSystem()
        let cache = try CacheDirectoriesProvider().cacheDirectory(for: .binaries)
        let manifest = fixture.appending(components: ["Phone", "Project.swift"])
        try await fileSystem.writeText(
            try await fileSystem.readTextFile(at: manifest).replacingOccurrences(
                of: "    )]\n)",
                with: """
                    ), .target(
                        name: "PhoneConsumerTests",
                        destinations: [.iPhone, .iPad, .macWithiPadDesign],
                        product: .unitTests,
                        bundleId: "dev.tuist.fixture.phone.tests",
                        deploymentTargets: .iOS("16.0"),
                        infoPlist: .default,
                        sources: ["PhoneTests.swift"],
                        dependencies: [.target(name: "PhoneConsumer")]
                    )]
                )
                """
            ),
            at: manifest
        )
        try await fileSystem.writeText(
            "import PhoneConsumer\nimport XCTest\n\nfinal class PhoneConsumerTests: XCTestCase {\n    func testValue() { XCTAssertFalse(phoneValue().isEmpty) }\n}\n",
            at: fixture.appending(components: ["Phone", "PhoneTests.swift"])
        )
        try await TuistTest.run(InstallCommand.self, ["--path", fixture.pathString])
        try await TuistTest.run(CacheCommand.self, [
            "--path", fixture.pathString, "--no-upload", "--cache-profile", "only-external",
            "PhoneConsumer", "--destination", "simulator",
        ])
        #expect(try await fileSystem.glob(directory: cache, include: ["action-*/result.pb"]).collect().count == 4)

        let project = fixture.appending(components: ["Phone", "Phone.xcodeproj"])
        func test(_ destination: [String], derivedData: String) async throws {
            try await TuistTest.run(TestCommand.self, [
                "PhoneConsumer", "--build-only", "--no-upload", "--no-selective-testing", "--path", fixture.pathString,
            ] + destination + [
                "--", "-destination", "generic/platform=iOS Simulator",
                "-derivedDataPath", temporaryDirectory.appending(component: derivedData).pathString,
                "CODE_SIGN_IDENTITY=", "CODE_SIGNING_REQUIRED=NO", "CODE_SIGNING_ALLOWED=NO",
            ])
        }

        try await test(["--destination", "simulator"], derivedData: "simulator")
        try TuistTest.expectLinked("Shared.xcframework", by: "PhoneConsumer", inXcodeProj: project)
        let restricted = try await fileSystem.readTextFile(at: project.appending(component: "project.pbxproj"))
        #expect(restricted.contains("SUPPORTED_PLATFORMS = iphonesimulator;"))
        #expect(try await fileSystem.glob(directory: cache, include: ["action-*/result.pb"]).collect().count == 4)

        try await test([], derivedData: "all")
        let sources = try await fileSystem.readTextFile(at: project.appending(component: "project.pbxproj"))
        #expect(!sources.contains("Shared.xcframework"))
        #expect(!sources.contains("SUPPORTED_PLATFORMS = iphonesimulator;"))
    }

    @Test(
        .inTemporaryDirectory,
        .withMockedEnvironment(inheritingVariables: ["PATH"]),
        .withMockedNoora,
        .withMockedLogger(forwardLogs: true),
        .withFixture("generated_workspace_with_multiplatform_cache")
    ) func rewrittenWorkspaceReusesCombinedXCFrameworks() async throws {
        let fixture = try #require(TuistTest.fixtureDirectory)
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let fileSystem = FileSystem()
        let cache = try CacheDirectoriesProvider().cacheDirectory(for: .binaries)
        try await TuistTest.run(InstallCommand.self, ["--path", fixture.pathString])
        try await TuistTest.run(
            CacheCommand.self,
            ["--path", fixture.pathString, "--no-upload", "--cache-profile", "only-external", "PhoneConsumer", "MacConsumer"]
        )
        let warmed = Set(try await fileSystem.glob(directory: cache, include: ["*/*.xcframework"]).collect())
        #expect(warmed.count == 2)
        let warmedBlobs = try await fileSystem.glob(directory: cache, include: ["blob-*"]).collect()
        #expect(!warmedBlobs.isEmpty)
        #expect(try await fileSystem.glob(directory: cache, include: ["action-*/result.pb"]).collect().count == 6)
        let workspace = fixture.appending(component: "Workspace.swift")
        try await fileSystem.writeText(
            "import ProjectDescription\nlet workspace = Workspace(name: \"PlatformCache\", projects: [\"Phone\"])\n",
            at: workspace
        )
        try await TuistTest.run(GenerateCommand.self, ["--path", fixture.pathString, "--no-open", "PhoneConsumer"])
        let workspaceContents = try await fileSystem.readTextFile(
            at: fixture.appending(components: ["PlatformCache.xcworkspace", "contents.xcworkspacedata"])
        )
        #expect(!workspaceContents.contains("Mac.xcodeproj"))
        let project = fixture.appending(components: ["Phone", "Phone.xcodeproj"])
        try TuistTest.expectLinked("Shared.xcframework", by: "PhoneConsumer", inXcodeProj: project)
        try TuistTest.expectLinked("Leaf.xcframework", by: "PhoneConsumer", inXcodeProj: project)
        let after = try await fileSystem.glob(directory: cache, include: ["*/*.xcframework"]).collect()
        let narrowed = Set(after).subtracting(warmed)
        #expect(narrowed.count == 2)
        for artifact in narrowed {
            #expect(try await XCFrameworkCoverageService().coverage(at: artifact).keys.sorted() == [
                "ios-device",
                "ios-simulator",
            ])
        }
        #expect(Set(try await fileSystem.glob(directory: cache, include: ["blob-*"]).collect()) == Set(warmedBlobs))
        try await TuistTest.run(GenerateCommand.self, ["--path", fixture.pathString, "--no-open", "PhoneConsumer"])
        #expect(Set(try await fileSystem.glob(directory: cache, include: ["*/*.xcframework"]).collect()) == Set(after))
        for destination in ["generic/platform=iOS", "generic/platform=iOS Simulator"] {
            try await TuistTest.run(XcodeBuildBuildCommand.self, [
                "-workspace", fixture.appending(component: "PlatformCache.xcworkspace").pathString,
                "-scheme", "PhoneConsumer", "-destination", destination,
                "-derivedDataPath", temporaryDirectory.appending(component: "build").pathString,
                "CODE_SIGNING_ALLOWED=NO", "CODE_SIGNING_REQUIRED=NO", "CODE_SIGN_IDENTITY=",
            ])
        }
        try await TuistTest.run(CleanCommand.self, ["binaries", "--path", fixture.pathString])
        #expect(try await fileSystem.glob(directory: cache, include: ["action-*/result.pb"]).collect().isEmpty)
    }

    @Test(
        .inTemporaryDirectory,
        .withMockedEnvironment(inheritingVariables: ["PATH"]),
        .withMockedNoora,
        .withMockedLogger(forwardLogs: true),
        .withFixture("generated_workspace_with_multiplatform_cache")
    ) func packageResourceBundleUsesExactREAPIAction() async throws {
        let fixture = try #require(TuistTest.fixtureDirectory)
        let fileSystem = FileSystem()
        let consumer = fixture.appending(components: ["Mac", "Project.swift"])
        let consumerManifest = try await fileSystem.readTextFile(at: consumer)
            .replacingOccurrences(of: "product: .commandLineTool", with: "product: .app")
        try await fileSystem.writeText(consumerManifest, at: consumer)
        let resources = fixture.appending(components: ["LocalPackage", "Sources", "Shared", "Resources"])
        try await fileSystem.makeDirectory(at: resources)
        try await fileSystem.writeText("cached-resource", at: resources.appending(component: "value.txt"))
        let manifest = fixture.appending(components: ["LocalPackage", "Package.swift"])
        let contents = try await fileSystem.readTextFile(at: manifest)
            .replacingOccurrences(
                of: "dependencies: [\"Leaf\"]",
                with: "dependencies: [\"Leaf\"], resources: [.process(\"Resources\")]"
            )
        try await fileSystem.writeText(contents, at: manifest)
        try await TuistTest.run(InstallCommand.self, ["--path", fixture.pathString])
        try await TuistTest.run(CacheCommand.self, [
            "--path", fixture.pathString, "--no-upload", "--cache-profile", "only-external", "PhoneConsumer", "MacConsumer",
        ])
        let provider = CacheDirectoriesProvider()
        let actions = try provider.cacheDirectory(for: .binaries)
        let results = try await fileSystem.glob(directory: actions, include: ["action-*/result.pb"]).collect()
        var exact: [REAPI.ActionResult] = []
        for path in results {
            let result = try REAPI.ActionResult(serializedBytes: await fileSystem.readFile(at: path))
            if result.outputDirectories.first?.path == "outputs" { exact.append(result) }
        }
        // The bundle builds for iOS and macOS, and its compiled resources are platform-specific (#15876), so each
        // platform's build has its own exact action.
        #expect(exact.count == 2)
        let cache = try provider.cacheDirectory(for: .binaries)
        let bundles = try await fileSystem.glob(directory: cache, include: ["*/*.bundle"]).collect()
        var bundlesByPlatform: [String: AbsolutePath] = [:]
        for bundle in bundles {
            let infoPlists = try await fileSystem.glob(directory: bundle, include: ["Info.plist", "Contents/Info.plist"])
                .collect()
            let infoPlist = try #require(infoPlists.first)
            let plist = try PropertyListSerialization.propertyList(
                from: try await fileSystem.readFile(at: infoPlist), format: nil
            ) as? [String: Any]
            bundlesByPlatform[try #require(plist?["DTPlatformName"] as? String)] = bundle
        }
        #expect(Set(bundlesByPlatform.keys) == ["iphonesimulator", "macosx"])
        let original = try #require(bundlesByPlatform["macosx"])
        try await fileSystem.remove(original)
        try await TuistTest.run(GenerateCommand.self, ["--path", fixture.pathString, "--no-open", "MacConsumer"])
        let restoredFiles = try await fileSystem.glob(directory: original, include: ["**/value.txt"]).collect()
        let restoredResource = try #require(restoredFiles.first)
        #expect(try await fileSystem.readFile(at: restoredResource) == Data("cached-resource".utf8))
        let project = fixture.appending(components: ["Mac", "Mac.xcodeproj", "project.pbxproj"])
        #expect(try await fileSystem.readTextFile(at: project).contains(original.parentDirectory.basename))
    }
}
