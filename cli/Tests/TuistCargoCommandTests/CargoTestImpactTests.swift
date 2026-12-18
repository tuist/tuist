import Foundation
import TestCoverageAttribution
import Testing
import TuistServer
@testable import TuistCargoCommand

@Suite(.coverageAttribution)
struct CargoTestImpactTests {
    @Test func selectsOnCIAndLocallyOnlyWhenOptedIn() {
        let local = ["TUIST_TEST_SELECTIVE_TESTING_LOCAL": "1"]
        let notLocal = ["TUIST_TEST_SELECTIVE_TESTING_LOCAL": "0"]
        #expect(CargoTestImpact.selectsHere(locally: false, isCI: true, environment: notLocal))
        #expect(!CargoTestImpact.selectsHere(locally: false, isCI: false, environment: [:]))
        #expect(CargoTestImpact.selectsHere(locally: true, isCI: false, environment: [:]))
        #expect(CargoTestImpact.selectsHere(locally: false, isCI: false, environment: local))
        #expect(!CargoTestImpact.selectsHere(locally: true, isCI: false, environment: notLocal))
    }

    @Test func noSelectiveTestingIsTuistsOnlyBeforeTheSeparatorOfATestRun() {
        let optedOut = CargoTestImpact.optingOut(of: ["+nightly", "test", "--no-selective-testing", "--workspace"])
        #expect(optedOut.optedOut && optedOut.arguments == ["+nightly", "test", "--workspace"])
        let nextest = CargoTestImpact.optingOut(of: ["nextest", "run", "--no-selective-testing"])
        #expect(nextest.optedOut && nextest.arguments == ["nextest", "run"])
        let repeated = CargoTestImpact.optingOut(of: ["test", "--no-selective-testing", "--no-selective-testing"])
        #expect(repeated.optedOut && repeated.arguments == ["test"])
        let plan = CargoTestImpact.optingOut(of: ["test-build", "--shard-max", "2", "--no-selective-testing"])
        #expect(plan.optedOut && plan.arguments == ["test-build", "--shard-max", "2"])
        let binaryArgument = ["test", "--", "--no-selective-testing"]
        #expect(CargoTestImpact.optingOut(of: binaryArgument) == (binaryArgument, false))
        let build = ["build", "--no-selective-testing"]
        #expect(CargoTestImpact.optingOut(of: build) == (build, false))
    }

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

    @Test func aFallbackNamesUpToFiveDirtyFiles() {
        #expect(CargoTestImpact.dirtyDetail([]) == nil)
        #expect(CargoTestImpact.dirtyDetail(["b.rs", "a.rs"]) == "a.rs, b.rs")
        #expect(
            CargoTestImpact.dirtyDetail(["g.rs", "f.rs", "e.rs", "d.rs", "c.rs", "b.rs", "a.rs"])
                == "a.rs, b.rs, c.rs, d.rs, e.rs and 2 more"
        )
    }

    @Test func evidencePastTheThresholdOrTheBodyBudgetIsUploadedAndNamedByItsKey() async throws {
        let evidence: [String: Any] = [
            "paths": ["src/lib.rs", "src/ops.rs"],
            "scopes": [[
                "kind": "test",
                "module": "calc",
                "suite": "ops::tests",
                "name": "adds",
                "files": [1],
                "lines": [[3, 9]],
            ]],
            "status": "collected",
            "overlapped_tests": [["module": "calc", "suite": "", "name": "shared"]],
        ]
        var uploaded: [URL] = []
        func payload(threshold: Int, budget: Int, fails: Bool = false) async -> [String: Any] {
            await CargoReporting.evidencePayload(
                evidence, testRunID: "run", threshold: threshold, budget: budget,
                createUpload: { id in
                    #expect(id == "run")
                    return (storageKey: "evidence/run", uploadURL: URL(string: "https://storage.test/put")!)
                },
                upload: { file, _ in
                    if fails { throw CargoTestSelectionError(message: "refused") }
                    #expect(FileManager.default.fileExists(atPath: file.path))
                    uploaded.append(file)
                }
            )
        }

        let inline = await payload(threshold: 10000, budget: 10000)
        #expect(inline["scopes"] != nil && inline["storage_key"] == nil)
        #expect(uploaded.isEmpty)

        for (threshold, budget) in [(10, 10000), (10000, 10)] {
            let sent = await payload(threshold: threshold, budget: budget)
            #expect(sent["storage_key"] as? String == "evidence/run")
            #expect(sent["paths"] == nil && sent["scopes"] == nil)
            #expect(sent["status"] as? String == "collected")
            #expect((sent["overlapped_tests"] as? [[String: Any]])?.count == 1)
        }
        #expect(uploaded.count == 2)

        let failed = await payload(threshold: 10, budget: 10, fails: true)
        #expect(failed["scopes"] != nil && failed["storage_key"] == nil)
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
