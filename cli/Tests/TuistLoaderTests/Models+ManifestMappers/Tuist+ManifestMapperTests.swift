import Path
import ProjectDescription
import Testing
import TuistConfig

import TestCoverageAttribution
@testable import TuistLoader

@Suite(.coverageAttribution)
struct TuistManifestMapperTests {
    @Test func from_mapsTheXcodeCacheStoreSizeLimitToBytes() async throws {
        // Given
        let path = try AbsolutePath(validating: "/project")
        let manifest = ProjectDescription.Config(
            xcodeCache: .xcodeCache(upload: false, storeSizeLimit: .gigabytes(20)),
            project: .tuist(generationOptions: .options())
        )

        // When
        let got = try await TuistConfig.Tuist.from(manifest: manifest, rootDirectory: path, at: path)

        // Then
        #expect(got.xcodeCache == TuistConfig.Tuist.XcodeCache(upload: false, storeSizeLimit: 21_474_836_480))
    }

    @Test func from_leavesTheXcodeCacheStoreSizeLimitUnsetByDefault() async throws {
        // Given
        let path = try AbsolutePath(validating: "/project")
        let manifest = ProjectDescription.Config(project: .tuist(generationOptions: .options()))

        // When
        let got = try await TuistConfig.Tuist.from(manifest: manifest, rootDirectory: path, at: path)

        // Then
        #expect(got.xcodeCache.storeSizeLimit == nil)
    }

    @Test func from_mapsTheCoverageSelectiveTestingStrategy() async throws {
        // Given
        let path = try AbsolutePath(validating: "/project")
        let manifest = ProjectDescription.Config(
            testInsights: .testInsights(
                coverage: .coverage(upload: true),
                selectiveTesting: .selectiveTesting(strategy: .coverage(trackedFiles: ["Fixtures/**", "!/Docs/*.md"]))
            ),
            project: .tuist(generationOptions: .options())
        )

        // When
        let got = try await TuistConfig.Tuist.from(manifest: manifest, rootDirectory: path, at: path)

        // Then: the patterns are made absolute from the project's root, a `!` kept in front.
        #expect(got.testInsights.selectiveTesting == TuistConfig.Tuist.TestInsights.SelectiveTesting(
            strategy: .coverage,
            trackedFiles: ["/project/Fixtures/**", "!/project/Docs/*.md"]
        ))
    }

    @Test func from_resolvesTheCoveragePathsFromTheRoot() async throws {
        // Given
        let path = try AbsolutePath(validating: "/repo/app")
        let manifest = ProjectDescription.Config(
            testInsights: .testInsights(coverage: .coverage(
                upload: true,
                paths: ["**", "../shared/./Sources/**", "!/Legacy/**", " "]
            )),
            project: .tuist(generationOptions: .options())
        )

        // When
        let got = try await TuistConfig.Tuist.from(manifest: manifest, rootDirectory: path, at: path)

        // Then: absolute from the root, `..` and `.` resolved, a `!` kept in front, blanks dropped.
        #expect(got.testInsights.coverage.paths == ["/repo/app/**", "/repo/shared/Sources/**", "!/repo/app/Legacy/**"])
    }

    @Test func from_leavesTheSelectiveTestingStrategyUnsetByDefault() async throws {
        // Given
        let path = try AbsolutePath(validating: "/project")
        let manifest = ProjectDescription.Config(
            testInsights: .testInsights(selectiveTesting: .selectiveTesting()),
            project: .tuist(generationOptions: .options())
        )

        // When
        let got = try await TuistConfig.Tuist.from(manifest: manifest, rootDirectory: path, at: path)

        // Then
        #expect(got.testInsights.selectiveTesting == TuistConfig.Tuist.TestInsights.SelectiveTesting(strategy: nil))
    }

    @Test func from_mapsTheCoverageScopeAndAllowsTheStrategyWithoutUploadingCoverage() async throws {
        // Given
        let path = try AbsolutePath(validating: "/project")
        let manifest = ProjectDescription.Config(
            testInsights: .testInsights(
                coverage: .coverage(upload: false, scope: .test),
                selectiveTesting: .selectiveTesting(strategy: .coverage())
            ),
            project: .tuist(generationOptions: .options())
        )

        // When
        let got = try await TuistConfig.Tuist.from(manifest: manifest, rootDirectory: path, at: path)

        // Then
        #expect(
            got.testInsights.coverage == TuistConfig.Tuist.TestInsights.Coverage(
                upload: false,
                scope: .test,
                scopeIsExplicit: true
            )
        )
        #expect(got.testInsights.selectiveTesting == TuistConfig.Tuist.TestInsights.SelectiveTesting(strategy: .coverage))
    }

    @Test func from_scopesCoverageToTestsByDefaultOnlyWithTheCoverageStrategy() async throws {
        // Given
        let path = try AbsolutePath(validating: "/project")
        let withStrategy = ProjectDescription.Config(
            testInsights: .testInsights(
                coverage: .coverage(upload: true),
                selectiveTesting: .selectiveTesting(strategy: .coverage())
            ),
            project: .tuist(generationOptions: .options())
        )
        let withStrategyScopedToRun = ProjectDescription.Config(
            testInsights: .testInsights(
                coverage: .coverage(upload: true, scope: .run),
                selectiveTesting: .selectiveTesting(strategy: .coverage())
            ),
            project: .tuist(generationOptions: .options())
        )
        let withoutStrategy = ProjectDescription.Config(
            testInsights: .testInsights(coverage: .coverage(upload: true)),
            project: .tuist(generationOptions: .options())
        )

        // When / Then
        let defaulted = try await TuistConfig.Tuist.from(manifest: withStrategy, rootDirectory: path, at: path)
        #expect(defaulted.testInsights.coverage.scope == .test)
        // A defaulted scope follows the one the project's branch rules choose.
        #expect(!defaulted.testInsights.coverage.scopeIsExplicit)
        #expect(try await TuistConfig.Tuist.from(manifest: withStrategyScopedToRun, rootDirectory: path, at: path)
            .testInsights.coverage.scope == .run)
        #expect(try await TuistConfig.Tuist.from(manifest: withoutStrategy, rootDirectory: path, at: path)
            .testInsights.coverage.scope == .run)
    }
}
