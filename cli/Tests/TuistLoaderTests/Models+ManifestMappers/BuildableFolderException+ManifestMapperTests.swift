import FileSystem
import FileSystemTesting
import Foundation
import Path
import ProjectDescription
import TestCoverageAttribution
import Testing
import TuistCore
import TuistSupport
import XcodeGraph
@testable import TuistLoader
@testable import TuistTesting

@Suite(.coverageAttribution)
struct BuildableFolderExceptionManifestMapperTests {
    private let fileSystem = FileSystem()

    @Test(.inTemporaryDirectory) func from_withLiteralPaths() async throws {
        let buildableFolder = try #require(FileSystem.temporaryTestDirectory)

        try await fileSystem.touch(buildableFolder.appending(component: "Excluded.swift"))
        try await fileSystem.touch(buildableFolder.appending(component: "WithFlags.swift"))
        try await fileSystem.touch(buildableFolder.appending(component: "Public.h"))
        try await fileSystem.touch(buildableFolder.appending(component: "Private.h"))
        try await fileSystem.makeDirectory(at: buildableFolder.appending(component: "Resources"))
        try await fileSystem.touch(buildableFolder.appending(components: "Resources", "ios_only.mp4"))

        let got = try await XcodeGraph.BuildableFolderException.from(
            manifest: ProjectDescription.BuildableFolderException
                .exception(
                    excluded: ["Excluded.swift"],
                    compilerFlags: ["WithFlags.swift": "-flag"],
                    publicHeaders: ["Public.h"],
                    privateHeaders: ["Private.h"],
                    platformFilters: ["Resources/ios_only.mp4": [.ios]]
                ),
            buildableFolder: buildableFolder,
            fileSystem: fileSystem
        )

        #expect(got.excluded == [buildableFolder.appending(components: ["Excluded.swift"])])
        #expect(got.compilerFlags == [buildableFolder.appending(components: ["WithFlags.swift"]): "-flag"])
        #expect(got.publicHeaders == [buildableFolder.appending(components: ["Public.h"])])
        #expect(got.privateHeaders == [buildableFolder.appending(components: ["Private.h"])])
        #expect(
            got.platformFilters == [
                buildableFolder.appending(components: ["Resources", "ios_only.mp4"]):
                    XcodeGraph.PlatformCondition.when([.ios])!,
            ]
        )
    }

    @Test(.inTemporaryDirectory) func from_withForeignTargetInclusion() async throws {
        let buildableFolder = try #require(FileSystem.temporaryTestDirectory)

        try await fileSystem.touch(buildableFolder.appending(component: "SharedStub.swift"))

        let got = try await XcodeGraph.BuildableFolderException.from(
            manifest: ProjectDescription.BuildableFolderException
                .exception(target: "AppTests", included: ["SharedStub.swift"]),
            buildableFolder: buildableFolder,
            fileSystem: fileSystem
        )

        #expect(got.target == "AppTests")
        #expect(got.included == [buildableFolder.appending(component: "SharedStub.swift")])
        #expect(got.excluded.isEmpty)
    }

    @Test(.inTemporaryDirectory) func from_withGlobPattern() async throws {
        let buildableFolder = try #require(FileSystem.temporaryTestDirectory)

        try await fileSystem.makeDirectory(at: buildableFolder.appending(component: "Sources"))
        try await fileSystem.touch(buildableFolder.appending(components: "Sources", "File.swift"))
        try await fileSystem.touch(buildableFolder.appending(components: "Sources", "data.json"))
        try await fileSystem.touch(buildableFolder.appending(components: "Sources", "config.json"))

        let got = try await XcodeGraph.BuildableFolderException.from(
            manifest: ProjectDescription.BuildableFolderException
                .exception(excluded: ["**/*.json"]),
            buildableFolder: buildableFolder,
            fileSystem: fileSystem
        )

        // Sorted, so generated projects don't depend on the glob's order.
        #expect(got.excluded == [
            buildableFolder.appending(components: "Sources", "config.json"),
            buildableFolder.appending(components: "Sources", "data.json"),
        ])
    }

    @Test(.inTemporaryDirectory) func from_withOverlappingGlobPatterns() async throws {
        let buildableFolder = try #require(FileSystem.temporaryTestDirectory)

        try await fileSystem.makeDirectory(at: buildableFolder.appending(components: "Sources", "Nested"))
        try await fileSystem.touch(buildableFolder.appending(components: "Sources", "README.md"))
        try await fileSystem.touch(buildableFolder.appending(components: "Sources", "Nested", "Notes.md"))
        try await fileSystem.touch(buildableFolder.appending(components: "Sources", "File.swift"))

        let got = try await XcodeGraph.BuildableFolderException.from(
            manifest: ProjectDescription.BuildableFolderException
                .exception(excluded: ["**/*.md", "Sources/*.md"]),
            buildableFolder: buildableFolder,
            fileSystem: fileSystem
        )

        // A path matched by several patterns appears once, in one sorted list.
        #expect(got.excluded == [
            buildableFolder.appending(components: "Sources", "Nested", "Notes.md"),
            buildableFolder.appending(components: "Sources", "README.md"),
        ])
    }

    @Test(.inTemporaryDirectory) func from_withFolderPaths_matchesLikeTheGlob() async throws {
        let buildableFolder = try #require(FileSystem.temporaryTestDirectory)
        for path in [
            "Sources/A.swift", "Sources/Feature A/B.swift", "Sources/Feature A/README.md", "Sources/Feature A/Generated/G.swift",
            "Sources/notes.txt", "Sources/.DS_Store", "Header.h", "Sources/Impl.hpp",
        ] {
            let file = buildableFolder.appending(try RelativePath(validating: path))
            try await fileSystem.makeDirectory(at: file.parentDirectory)
            try await fileSystem.touch(file)
        }
        let manifest = ProjectDescription.BuildableFolderException.exception(
            excluded: ["**/*.{md,txt}", "**/Generated/**", "*.h", "Sources/*.hpp", "Sources/A.swift", "Sources/Missing.swift"]
        )
        let folderPaths = try await fileSystem.glob(directory: buildableFolder, include: ["**/*"]).collect()

        let matched = try await XcodeGraph.BuildableFolderException.from(
            manifest: manifest, buildableFolder: buildableFolder, folderPaths: folderPaths, fileSystem: fileSystem
        )
        let globbed = try await XcodeGraph.BuildableFolderException.from(
            manifest: manifest, buildableFolder: buildableFolder, fileSystem: fileSystem
        )

        let expected = try [
            "Header.h", "Sources/A.swift", "Sources/Feature A/Generated/G.swift", "Sources/Feature A/README.md",
            "Sources/Impl.hpp", "Sources/notes.txt",
        ].map { buildableFolder.appending(try RelativePath(validating: $0)) }.sorted()
        #expect(globbed.excluded == expected)
        #expect(matched.excluded == expected)
    }
}
