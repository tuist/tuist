import TestCoverageAttribution
import Testing
import TuistServer
@testable import TuistCargoCommand

@Suite(.coverageAttribution)
struct CargoTestImpactTests {
    @Test func skipListBecomesAFiltersetOverTheRunsBinaries() {
        let skipped = [
            SkippedTest(module: "calc", suite: "ops::tests", name: "adds"),
            SkippedTest(module: "calc", suite: "", name: "top_level"),
            SkippedTest(module: "calc::api", suite: nil, name: nil),
            // A whole-binary entry wins over its single tests.
            SkippedTest(module: "calc::api", suite: "", name: "api_works"),
            SkippedTest(module: "calc::doc", suite: "", name: nil),
            // Another shard's binary.
            SkippedTest(module: "other", suite: nil, name: nil),
        ]

        #expect(
            CargoTestImpact.skipFilterset(skipped, modules: ["calc", "calc::api"]) ==
                "(binary_id(=calc) and (test(=ops::tests::adds) or test(=top_level))) or binary_id(=calc::api)"
        )
        #expect(CargoTestImpact.skipFilterset(skipped, modules: ["unrelated"]) == nil)
        #expect(CargoTestImpact.unselectedModules(skipped) == ["calc::api", "calc::doc", "other"])
    }

    @Test func aSuiteEntryMatchesOnlyThePathsItPrefixes() {
        #expect(
            CargoTestImpact.skipFilterset([SkippedTest(module: "calc", suite: "ops::tests", name: nil)], modules: ["calc"]) ==
                "(binary_id(=calc) and (test(/^ops::tests::/)))"
        )
    }

    @Test func selectionIntersectsTheRunsOwnFiltersets() {
        let skipped = [SkippedTest(module: "calc", suite: "ops", name: "adds")]
        #expect(
            CargoTestImpact.excluding(
                skipped,
                modules: ["calc"],
                arguments: ["nextest", "run", "-E", "kind(lib)", "--", "--ignored"]
            )
                == [
                    "nextest",
                    "run",
                    "-E",
                    "(not ((binary_id(=calc) and (test(=ops::adds))))) and ((kind(lib)))",
                    "--no-tests",
                    "pass",
                    "--",
                    "--ignored",
                ]
        )
        #expect(CargoTestImpact.excluding(skipped, modules: ["other"], arguments: ["nextest", "run"]) == ["nextest", "run"])
    }

    @Test func aChangedFileAffectsTheBinariesOfTheDeepestPackageHoldingIt() {
        let packages = [
            (name: "root", directory: ""),
            (name: "calc", directory: "crates/calc"),
            (name: "calc-extra", directory: "crates/calc-extra"),
        ]
        let modules = ["root", "calc", "calc::api", "calc-extra", "calculator::bin/run"]

        #expect(CargoTestImpact.affectedModules(path: "crates/calc/tests/api.rs", packages: packages, modules: modules)
            == ["calc", "calc::api"])
        #expect(CargoTestImpact.affectedModules(path: "crates/calc-extra/src/lib.rs", packages: packages, modules: modules)
            == ["calc-extra"])
        #expect(CargoTestImpact.affectedModules(path: "docs/README.md", packages: packages, modules: modules) == ["root"])
        #expect(CargoTestImpact.affectedModules(path: "docs/README.md", packages: Array(packages.dropFirst()), modules: modules)
            .isEmpty)
    }

    @Test func trackedFilesAreResolvedFromTheWorkspaceRootToTheRepository() {
        #expect(
            CargoTestImpact.repositoryRelative(
                ["tests/fixtures/**", "!tests/fixtures/README.md", "../../outside/**", "/repo/shared/*.json"],
                workspace: "/repo/rust", repository: "/repo"
            ) == ["rust/tests/fixtures/**", "!rust/tests/fixtures/README.md", "shared/*.json"]
        )
    }

    @Test func coveragePathsAddInRepositoryPathDependenciesOnlyWithAnInclude() {
        let metadata: [String: Any] = ["packages": [
            ["manifest_path": "/repo/rust/app/Cargo.toml", "dependencies": [
                ["name": "core", "path": "/repo/rust/core"],
                ["name": "shared", "path": "/repo/shared"],
                ["name": "outside", "path": "/elsewhere/outside"],
                ["name": "serde"],
            ]],
            ["manifest_path": "/repo/rust/core/Cargo.toml", "dependencies": [["name": "shared", "path": "/repo/shared"]]],
        ]]

        #expect(
            CargoCoveragePaths.resolve(
                ["**", " !app/src/generated.rs ", "../docs/../vendor/**", ""], metadata: metadata,
                workspace: "/repo/rust", repository: "/repo"
            ) == ["rust/**", "!rust/app/src/generated.rs", "vendor/**", "shared/src/**"]
        )
        #expect(
            CargoCoveragePaths.resolve(
                ["!app/src/generated.rs"],
                metadata: metadata,
                workspace: "/repo/rust",
                repository: "/repo"
            )
                == ["!rust/app/src/generated.rs"]
        )
        #expect(CargoCoveragePaths.resolve([], metadata: metadata, workspace: "/repo/rust", repository: "/repo").isEmpty)
    }

    @Test func coverageScopeFollowsTheServersGlobRules() throws {
        let scope = try #require(CargoCoveragePaths.Scope(["rust/**", "shared/src/*.rs", "!rust/app/src/generated.rs"]))

        #expect(scope.contains("rust/app/src/lib.rs"))
        #expect(scope.contains("shared/src/lib.rs"))
        #expect(!scope.contains("shared/src/nested/lib.rs"))
        #expect(!scope.contains("rust/app/src/generated.rs"))
        #expect(!scope.contains("rusty/lib.rs"))
        #expect(!scope.contains("vendor/helper.rs"))
        let excludesOnly = try #require(CargoCoveragePaths.Scope(["!**/generated.rs"]))
        #expect(excludesOnly.contains("vendor/helper.rs"))
        #expect(!excludesOnly.contains("rust/app/src/generated.rs"))
        #expect(CargoCoveragePaths.Scope([]) == nil)
    }
}
