import FileSystem
import FileSystemTesting
import Testing
import TuistTesting

import TestCoverageAttribution
@testable import TuistSupport

@Suite(.coverageAttribution)
struct SwiftBackDeploymentLibrariesProviderTests {
    @Test func runpathSearchPaths_alwaysEmitsSwift62Fallback_whenToolchainDiscoveryFails() async throws {
        // The canonical `swift-6.2` segment must be emitted even when the toolchain can't be
        // discovered (e.g. `xcrun` unavailable), mirroring how `swift-build` hardcodes the segment.
        let commandRunner = MockCommandRunner()
        commandRunner.errorCommand(["/usr/bin/xcrun", "--find", "swiftc"])

        let subject = SwiftBackDeploymentLibrariesProvider(commandRunner: commandRunner)

        let paths = try await subject.runpathSearchPaths()

        #expect(paths == ["$(TOOLCHAIN_DIR)/usr/lib/swift-6.2/$(PLATFORM_NAME)"])
    }

    @Test func runpathSearchPaths_findsTheToolchainOnce_whenCalledConcurrently() async throws {
        let commandRunner = MockCommandRunner()
        commandRunner.succeedCommand(["/usr/bin/xcrun", "--find", "swiftc"], output: "/toolchain/usr/bin/swiftc")
        let subject = SwiftBackDeploymentLibrariesProvider(commandRunner: commandRunner)

        let results = try await withThrowingTaskGroup(of: [String].self) { group in
            for _ in 0 ..< 50 {
                group.addTask { try await subject.runpathSearchPaths() }
            }
            return try await group.reduce(into: [[String]]()) { $0.append($1) }
        }

        #expect(results.count == 50)
        #expect(Set(results) == [["$(TOOLCHAIN_DIR)/usr/lib/swift-6.2/$(PLATFORM_NAME)"]])
        #expect(commandRunner.calls.filter { $0.contains("--find swiftc") }.count == 1)
    }

    @Test(.inTemporaryDirectory) func runpathSearchPaths_dedupesDiscoveredSegmentWithFallback() async throws {
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let fileSystem = FileSystem()
        // Lay out a fake toolchain whose `swift-6.2` directory ships the compatibility dylib, so
        // discovery finds the same segment the fallback seeds.
        let segmentDirectory = temporaryDirectory.appending(components: "usr", "lib", "swift-6.2", "macosx")
        try await fileSystem.makeDirectory(at: segmentDirectory, options: [.createTargetParentDirectories])
        try await fileSystem.touch(segmentDirectory.appending(component: "libswiftCompatibilitySpan.dylib"))

        let commandRunner = MockCommandRunner()
        commandRunner.succeedCommand(
            ["/usr/bin/xcrun", "--find", "swiftc"],
            output: temporaryDirectory.appending(components: "usr", "bin", "swiftc").pathString
        )

        let subject = SwiftBackDeploymentLibrariesProvider(commandRunner: commandRunner, fileSystem: fileSystem)

        let paths = try await subject.runpathSearchPaths()

        #expect(paths == ["$(TOOLCHAIN_DIR)/usr/lib/swift-6.2/$(PLATFORM_NAME)"])
    }

    @Test(.inTemporaryDirectory) func runpathSearchPaths_discoversSegmentsBeyondTheFallback() async throws {
        // The hardcoded `swift-6.2` fallback is always present, while discovery still surfaces any
        // additional `swift-*` segment a future toolchain may ship.
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let fileSystem = FileSystem()
        let libraryDirectory = temporaryDirectory.appending(components: "usr", "lib")
        for segment in ["swift-6.2", "swift-9.9"] {
            let segmentDirectory = libraryDirectory.appending(components: segment, "macosx")
            try await fileSystem.makeDirectory(at: segmentDirectory, options: [.createTargetParentDirectories])
            try await fileSystem.touch(segmentDirectory.appending(component: "libswiftCompatibilitySpan.dylib"))
        }

        let commandRunner = MockCommandRunner()
        commandRunner.succeedCommand(
            ["/usr/bin/xcrun", "--find", "swiftc"],
            output: temporaryDirectory.appending(components: "usr", "bin", "swiftc").pathString
        )

        let subject = SwiftBackDeploymentLibrariesProvider(commandRunner: commandRunner, fileSystem: fileSystem)

        let paths = try await subject.runpathSearchPaths()

        #expect(paths == [
            "$(TOOLCHAIN_DIR)/usr/lib/swift-6.2/$(PLATFORM_NAME)",
            "$(TOOLCHAIN_DIR)/usr/lib/swift-9.9/$(PLATFORM_NAME)",
        ])
    }
}
