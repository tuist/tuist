import FileSystem
import FileSystemTesting
import Foundation
import Mockable
import Path
import TestCoverageAttribution
import Testing
import TuistCache
import TuistConfig
import TuistCore
import TuistGenerator
import TuistHasher
import TuistSupport
import TuistTesting
import XcodeGraph
@testable import TuistKit

/// The Xcode cache settings select where a compilation caches, not what it produces, so
/// routing builds through the CAS plugin must keep every module cache hash.
@Suite(.coverageAttribution)
struct BinaryCacheXcodeCacheHashTests {
    private let repositoryPath = try! AbsolutePath(validating: "/repo")

    /// One project per shape of project-level `OTHER_SWIFT_FLAGS`, and an external
    /// package, which has none unless `PackageSettings.baseSettings` sets them.
    private var graph: Graph {
        let projectFlags: [String: SettingValue?] = [
            "NoFlags": nil,
            "InheritedArray": .array(["$(inherited)"]),
            "InheritedString": .string("$(inherited)"),
            "Flags": .array(["$(inherited)", "-DFOO"]),
        ]
        var projects: [AbsolutePath: Project] = [:]
        for (name, flags) in projectFlags {
            let path = repositoryPath.appending(component: name)
            var base: SettingsDictionary = ["SWIFT_VERSION": "5"]
            base["OTHER_SWIFT_FLAGS"] = flags
            projects[path] = project(name: name, path: path, base: base, type: .local)
        }
        let packagePath = repositoryPath.appending(components: "Tuist", ".build", "checkouts", "Package")
        projects[packagePath] = project(
            name: "Package",
            path: packagePath,
            base: ["SWIFT_VERSION": "5"],
            type: .external(hash: "revision")
        )
        return Graph.test(path: repositoryPath, projects: projects)
    }

    private func project(name: String, path: AbsolutePath, base: SettingsDictionary, type: ProjectType) -> Project {
        Project.test(
            path: path,
            name: name,
            settings: Settings(base: base, configurations: [.debug("Debug"): nil, .release("Release"): nil]),
            targets: [.test(
                name: name,
                destinations: [.iPhone],
                product: .staticFramework,
                bundleId: "dev.tuist.\(name)",
                settings: nil
            )],
            type: type
        )
    }

    private func hashes(enableCaching: Bool, casPlugin: Bool) async throws -> [String: String] {
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let casPluginPath = temporaryDirectory.appending(component: "libtuist_cas_plugin.dylib")
        try await FileSystem().touch(casPluginPath)
        let mapper = XcodeCacheSettingsProjectMapper(
            tuist: Tuist.test(
                project: .generated(.test(generationOptions: .test(enableCaching: enableCaching))),
                fullHandle: casPlugin ? "organization/project" : nil
            ),
            casPluginCandidates: [casPluginPath]
        )
        var graph = graph
        for (path, project) in graph.projects {
            graph.projects[path] = try await mapper.map(project: project).0
        }
        let hashes = try await CacheGraphContentHasher(contentHasher: ContentHasher()).contentHashes(
            for: graph,
            configuration: "Debug",
            defaultConfiguration: nil,
            excludedTargets: [],
            destination: nil,
            coverage: .off
        )
        return Dictionary(uniqueKeysWithValues: hashes.map { ($0.key.target.name, $0.value.hash) })
    }

    private func stub(xcodeVersion: Int) throws {
        given(try #require(SwiftVersionProvider.mocked)).swiftlangVersion().willReturn("6.2.0.1.1")
        given(try #require(XcodeController.mocked)).selectedBuildVersion().willReturn("17A324")
        given(try #require(XcodeController.mocked)).selectedVersion().willReturn(.init(xcodeVersion, 0, 0))
    }

    @Test(
        .inTemporaryDirectory,
        .withMockedEnvironment(),
        .withMockedSwiftVersionProvider,
        .withMockedXcodeController
    )
    func enablingCaching_keepsHashesOnXcode26() async throws {
        try stub(xcodeVersion: 26)

        let off = try await hashes(enableCaching: false, casPlugin: false)
        let on = try await hashes(enableCaching: true, casPlugin: true)

        #expect(on == off)
    }

    /// Xcode 27 adds prefix mapping with caching, which changes hashes on its own, but
    /// the CAS plugin's options still must not.
    @Test(
        .inTemporaryDirectory,
        .withMockedEnvironment(),
        .withMockedSwiftVersionProvider,
        .withMockedXcodeController
    )
    func casPluginOptions_keepHashesOnXcode27() async throws {
        try stub(xcodeVersion: 27)

        let localCaching = try await hashes(enableCaching: true, casPlugin: false)
        let pluginCaching = try await hashes(enableCaching: true, casPlugin: true)

        #expect(pluginCaching == localCaching)
    }
}
