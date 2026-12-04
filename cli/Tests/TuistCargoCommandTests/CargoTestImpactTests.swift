import Testing
import TuistServer
@testable import TuistCargoCommand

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
}
