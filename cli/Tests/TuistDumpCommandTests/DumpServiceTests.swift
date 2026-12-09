import FileSystem
import FileSystemTesting
import Foundation
import Path
import TestCoverageAttribution
import Testing
import TuistEnvironment
import TuistEnvironmentTesting
@testable import TuistDumpCommand

/// Evaluates real manifests with the Swift toolchain on `PATH`, as `tuist dump` does on Linux CI.
@Suite(.coverageAttribution) struct DumpServiceTests {
    private let fileSystem = FileSystem()

    @Test(.inTemporaryDirectory, .withMockedEnvironment(inheritingVariables: ["PATH"]))
    func dumpsManifestsUsingTuistSwiftPluginsAndHelpers() async throws {
        let root = try #require(FileSystem.temporaryTestDirectory)
        let environment = try #require(Environment.current as? MockEnvironment)
        environment.currentWorkingDirectoryStub = root
        environment.variables["ACME_BUNDLE_PREFIX"] = "io.acme"
        environment.variables["OTHER_PREFIX"] = "io.other"
        environment.variables["ACME_HANDLE"] = "acme/shop"

        try await writeProject(at: root)

        let json = try await DumpService().dump(.project, at: root.appending(component: "App"))

        let project = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
        let targets = try #require(project?["targets"] as? [[String: Any]])
        #expect(targets.map { $0["bundleId"] as? String } == ["io.acme.shop", "io.acme.shop.staging"])

        let configJSON = try await DumpService().dump(.config, at: root)
        let config = try JSONSerialization.jsonObject(with: Data(configJSON.utf8)) as? [String: Any]
        #expect(config?["fullHandle"] as? String == "acme/shop")
    }

    private func writeProject(at root: AbsolutePath) async throws {
        try await write("""
        import Foundation
        import ProjectDescription
        // As on macOS, a manifest-relative path starts at this file, so ".." is the root.
        let tuist = Tuist(fullHandle: ProcessInfo.processInfo.environment["ACME_HANDLE"], project: .tuist(
            plugins: [.local(path: "../Plugins/Naming")],
            generationOptions: .options(manifestEnvironment: ["ACME_*"])
        ))
        """, to: root.appending(component: "Tuist.swift"))
        try await write("""
        import ProjectDescription
        let plugin = Plugin(name: "Naming")
        """, to: root.appending(components: "Plugins", "Naming", "Plugin.swift"))
        try await write("""
        public enum Naming {
            public static func suffix(_ environment: String) -> String {
                environment == "prod" ? "" : ".\\(environment)"
            }
        }
        """, to: root.appending(components: "Plugins", "Naming", "ProjectDescriptionHelpers", "Naming.swift"))
        try await write("""
        import Foundation
        import Naming
        public enum BundleIDs {
            public static func app(_ environment: String) -> String {
                let variables = ProcessInfo.processInfo.environment
                let prefix = variables["ACME_BUNDLE_PREFIX"] ?? variables["OTHER_PREFIX"] ?? "com.example"
                return "\\(prefix).shop\\(Naming.suffix(environment))"
            }
        }
        """, to: root.appending(components: "Tuist", "ProjectDescriptionHelpers", "BundleIDs.swift"))
        try await write("""
        import ProjectDescription
        import ProjectDescriptionHelpers
        let project = Project(name: "Shop", targets: ["prod", "staging"].map {
            .target(name: "Shop-\\($0)", destinations: .iOS, product: .app, bundleId: BundleIDs.app($0))
        })
        """, to: root.appending(components: "App", "Project.swift"))
    }

    private func write(_ content: String, to path: AbsolutePath) async throws {
        try await fileSystem.makeDirectory(at: path.parentDirectory)
        try await fileSystem.writeText(content, at: path)
    }
}
