import FileSystem
import Foundation
import Path
import TestCoverageAttribution
import Testing
import TuistTestSupport
@testable import TuistDumpCommand

@Suite(.coverageAttribution) struct ProjectDescriptionSourcesTests {
    @Test func embedsEveryProjectDescriptionSource() async throws {
        let directory = TestPaths.repositoryRoot.appending(components: "cli", "Sources", "ProjectDescription")
        let sourcePaths = try await FileSystem().glob(directory: directory, include: ["**/*.swift"]).collect()
            .filter { !$0.pathString.contains(".docc") }
        let expected = try Dictionary(uniqueKeysWithValues: sourcePaths.map {
            ($0.basename, try [UInt8](Data(contentsOf: URL(fileURLWithPath: $0.pathString))))
        })
        let embedded = Dictionary(
            ProjectDescriptionSources.files.map { ($0.name, $0.contents) },
            uniquingKeysWith: { first, _ in first }
        )

        #expect(ProjectDescriptionSources.files.count == embedded.count)
        #expect(embedded.keys.sorted() == expected.keys.sorted())
        #expect(embedded == expected)
    }
}
