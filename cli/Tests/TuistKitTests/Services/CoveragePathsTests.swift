import Path
import TestCoverageAttribution
import Testing
import XcodeGraph
@testable import TuistKit

@Suite(.coverageAttribution)
struct CoveragePathsTests {
    private let repository = try! AbsolutePath(validating: "/repo")

    @Test func addsTheLocalPackagesOnlyWhenAnIncludeIsSet() throws {
        let packages = [try AbsolutePath(validating: "/repo/Packages/Money")]

        #expect(CoveragePaths(
            configured: ["/repo/App/**", "!/repo/App/Legacy/**"],
            packageDirectories: packages,
            repository: repository
        ).patterns == ["App/**", "!App/Legacy/**", "Packages/Money/**"])
        // With excludes alone everything else is in scope already.
        #expect(CoveragePaths(
            configured: ["!/repo/Other/**"],
            packageDirectories: packages,
            repository: repository
        ).patterns == ["!Other/**"])
        // Without paths, nothing is scoped.
        #expect(CoveragePaths(configured: [], packageDirectories: packages, repository: repository).isEmpty)
    }

    @Test func matchesGlobsAsTheServerDoes() {
        let paths = CoveragePaths(patterns: ["App/*.swift", "Shared/**/Sources/**", "!Shared/Legacy/**", "Lib/[AB]?.swift"])

        #expect(paths.contains("App/Main.swift"))
        // `*` stays within a directory.
        #expect(!paths.contains("App/Sub/Main.swift"))
        // `**/` matches no directory as well as several.
        #expect(paths.contains("Shared/Sources/A.swift"))
        #expect(paths.contains("Shared/Money/Core/Sources/A.swift"))
        // Excludes win.
        #expect(!paths.contains("Shared/Legacy/Sources/A.swift"))
        #expect(paths.contains("Lib/A1.swift"))
        #expect(!paths.contains("Lib/C1.swift"))
        #expect(!paths.contains("Other/App/Main.swift"))
        // Only excludes: everything else.
        #expect(CoveragePaths(patterns: ["!Docs/**"]).contains("App/Main.swift"))
        #expect(!CoveragePaths(patterns: ["!Docs/**"]).contains("Docs/Guide.swift"))
    }

    @Test func findsTheLocalPackagesTheGraphBuilds() throws {
        let app = Project.test(
            path: try AbsolutePath(validating: "/repo/App"),
            packages: [.local(path: try AbsolutePath(validating: "/repo/Packages/Analytics"))],
            type: .local
        )
        let localPackage = Project.test(path: try AbsolutePath(validating: "/repo/Packages/Money"), type: .external(hash: nil))
        let remotePackage = Project.test(
            path: try AbsolutePath(validating: "/repo/Tuist/.build/checkouts/swift-log"),
            type: .external(hash: nil)
        )
        let graph = Graph.test(projects: [app.path: app, localPackage.path: localPackage, remotePackage.path: remotePackage])

        #expect(CoveragePaths.localPackageDirectories(graph: graph) == [
            try AbsolutePath(validating: "/repo/Packages/Analytics"),
            try AbsolutePath(validating: "/repo/Packages/Money"),
        ])
    }
}
