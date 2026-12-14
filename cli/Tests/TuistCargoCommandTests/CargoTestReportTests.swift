import FileSystem
import FileSystemTesting
import Foundation
import TestCoverageAttribution
import Testing
import TuistProcess
import TuistTestSupport
@testable import TuistCargoCommand

@Suite(.coverageAttribution)
struct CargoTestReportTests {
    private let targets = [
        CargoTestTarget(
            module: "store",
            name: "store",
            source: "/workspace/src/lib.rs",
            isLibrary: true,
            packageDirectory: "/workspace"
        ),
        CargoTestTarget(
            module: "store::api",
            name: "api",
            source: "/workspace/tests/api.rs",
            isLibrary: false,
            packageDirectory: "/workspace"
        ),
    ]

    private func summary(_ rows: String, passed: Int, failed: Int = 0, ignored: Int = 0, filtered: Int = 0) -> String {
        """
        running \(passed + failed + ignored) tests
        \(rows)

        test result: \(failed == 0 ? "ok" :
            "FAILED"). \(passed) passed; \(failed) failed; \(ignored) ignored; 0 measured; \(
            filtered
        ) filtered out; finished in 0.25s

        """
    }

    private func read(_ output: String, _ errors: String) -> CargoTestReport? {
        CargoTestReport.read(stdout: Data(output.utf8), stderr: Data(errors.utf8), targets: targets, directory: "/workspace")
    }

    @Test func reportsCompletedTestsWithoutInventingFilteredTestsOrTimings() throws {
        let report = try #require(read(summary("""
        test tests::passes ... ok
        test tests::fails ... FAILED
        test tests::ignored ... ignored, requires a database
        """, passed: 1, failed: 1, ignored: 1, filtered: 4), """
             Running unittests src/lib.rs (target/debug/deps/store-0123456789abcdef)
        """))
        #expect(report.duration == 250)
        #expect(report.modules[0]["name"] as? String == "store")
        #expect(report.modules[0]["status"] as? String == "failure")
        #expect(report.modules[0]["execution_mode"] == nil)
        let cases = try #require(report.modules[0]["test_cases"] as? [[String: Any]])
        #expect(cases.count == 3)
        #expect(cases.map { $0["status"] as? String } == ["success", "failure", "skipped"])
        #expect(cases.map { $0["test_suite_name"] as? String } == ["tests", "tests", "tests"])
        #expect(cases.allSatisfy { $0["duration"] as? Int == 0 })
    }

    @Test func reportsTheTimesTheRunnerPrintsForTestsItRanOneProcessEach() throws {
        let report = try #require(read(summary("""
        test a::slow ... ok <1.250s>
        test a::fast ... FAILED <0.004s>
        test b::only ... ok <0.031s>
        test b::instant ... ok <0.000s>
        test b::untimed ... ok
        test b::ignored ... ignored, flaky
        """, passed: 4, failed: 1, ignored: 1), """
             Running unittests src/lib.rs (target/debug/deps/store-0123456789abcdef)
        """))
        #expect(report.modules[0]["duration"] as? Int == 250)
        let cases = try #require(report.modules[0]["test_cases"] as? [[String: Any]])
        #expect(cases.map { $0["name"] as? String } == ["slow", "fast", "only", "instant", "untimed", "ignored"])
        #expect(cases.map { $0["duration"] as? Int } == [1250, 4, 31, 1, 0, 0])
        let suites = try #require(report.modules[0]["test_suites"] as? [[String: Any]])
        #expect(suites.map { $0["name"] as? String } == ["a", "b"])
        #expect(suites.map { $0["duration"] as? Int } == [1254, 32])
    }

    @Test func runDurationIsTheWallTimeOfBinariesThatRanAtOnce() throws {
        let report = try #require(read(
            summary("test unit ... ok", passed: 1) + summary("test api ... ok", passed: 1),
            """
                 Running unittests src/lib.rs (target/debug/deps/store-0123456789abcdef)
                 Running tests/api.rs (target/debug/deps/api-0123456789abcdef)
            """
        ))
        #expect(report.duration == 500)
        let overlapping = report.ran(for: 0.3)
        #expect(overlapping.duration == 300)
        #expect(overlapping.modules.map { $0["duration"] as? Int } == [250, 250])
        #expect(report.ran(for: 2).duration == 2000)
    }

    @Test(arguments: [("ok", 1, 0, 0), ("FAILED", 0, 1, 0), ("ignored", 0, 0, 1)])
    func validatesSummariesWithOnlyOneOutcome(status: String, passed: Int, failed: Int, ignored: Int) throws {
        let report = try #require(read(
            summary("test only ... \(status)", passed: passed, failed: failed, ignored: ignored),
            "Running unittests src/lib.rs (target/debug/deps/store-0123456789abcdef)"
        ))
        let cases = try #require(report.modules[0]["test_cases"] as? [[String: Any]])
        #expect(cases.count == 1)
        #expect(cases[0]["status"] as? String == (passed == 1 ? "success" : failed == 1 ? "failure" : "skipped"))
    }

    @Test(arguments: ["passed", "failed", "ignored"])
    func rejectsUnrepresentableSummaryTotals(outcome: String) {
        let count = outcome == "passed" ? 1 : 0
        let output = summary("test only ... ok", passed: 1).replacingOccurrences(
            of: "\(count) \(outcome)", with: String(repeating: "9", count: 100) + " " + outcome
        )
        #expect(read(output, "Running unittests src/lib.rs (target/debug/deps/store-0123456789abcdef)") == nil)
    }

    @Test func attributesIntegrationTestsUsingMetadataNotArtifactHashes() throws {
        let output = summary("test authentication::passes ... ok", passed: 1)
        for hash in ["0123456789abcdef", "fedcba9876543210"] {
            let report = try #require(read(output, "Running tests/api.rs (target/debug/deps/api-\(hash))"))
            #expect(report.modules[0]["name"] as? String == "store::api")
        }
    }

    @Test func collectsMergedEdition2024DoctestsIncludingCompileFailAndShouldPanic() throws {
        let output = summary("test tests::unit ... ok", passed: 1)
            + summary("""
            test src/lib.rs - store (line 2) ... ok
            test src/lib.rs - store (line 6) - should panic ... ok
            test src/lib.rs - store (line 10) ... ignored
            """, passed: 2, ignored: 1)
            + summary("test src/lib.rs - store (line 14) - compile fail ... ok", passed: 1)
            + "all doctests ran in 1.00s; merged doctests compilation took 0.50s\n"
        let report = try #require(read(output, """
             Running unittests src/lib.rs (target/debug/deps/store-0123456789abcdef)
           Doc-tests store
        """))
        #expect(report.modules.map { $0["name"] as? String } == ["store", "store::doctest/store"])
        let cases = try #require(report.modules[1]["test_cases"] as? [[String: Any]])
        #expect(cases.count == 4)
        #expect(cases[1]["name"] as? String == "src/lib.rs - store (line 6)")
        #expect(cases[3]["name"] as? String == "src/lib.rs - store (line 14)")
        #expect(cases.allSatisfy { $0["test_suite_name"] as? String == "doctests" })
        #expect(report.modules[1]["duration"] as? Int == 500)
    }

    /// A selection that kept only an `#[ignore]` test still runs the crate's doctests, which write no profile, so the
    /// run executed nothing instrumented and its commit gets the empty partial coverage block.
    @Test func doctestsAndIgnoredTestsAreNotInstrumentedRuns() throws {
        let output = summary("test tests::slow ... ignored", passed: 0, ignored: 1)
            + summary("test src/lib.rs - store (line 2) ... ok", passed: 1)
        let report = try #require(read(output, """
             Running unittests src/lib.rs (target/debug/deps/store-0123456789abcdef)
           Doc-tests store
        """))
        #expect(CargoCoverage.instrumentedRuns(modules: report.modules) == 0)

        let ran = try #require(read(
            summary("test tests::unit ... ok", passed: 1),
            "Running unittests src/lib.rs (target/debug/deps/store-0123456789abcdef)"
        ))
        #expect(CargoCoverage.instrumentedRuns(modules: ran.modules) == 1)
    }

    @Test func normalizesCompileOnlyDoctestNames() throws {
        let report = try #require(read(
            summary("test src/lib.rs - store (line 2) - compile ... ok", passed: 1),
            "Doc-tests store"
        ))
        let cases = try #require(report.modules[0]["test_cases"] as? [[String: Any]])
        #expect(cases[0]["name"] as? String == "src/lib.rs - store (line 2)")
    }

    @Test func resolvesPackageRelativeHeadingsWithoutPreferringTheWorkingDirectory() throws {
        let packages: [[String: Any]] = ["root", "member"].map { name in
            let root = name == "root" ? "/private/tmp/workspace" : "/private/tmp/workspace/crates/member"
            return ["name": name, "manifest_path": root + "/Cargo.toml", "targets": [
                ["name": "api", "src_path": root + "/tests/api.rs", "kind": ["test"]],
            ]]
        }
        let metadata: [String: Any] = ["packages": packages]
        let output = Data(summary("test member_test ... ok", passed: 1).utf8)
        let errors = Data("Running tests/api.rs (target/debug/deps/api-0123456789abcdef)".utf8)
        let targets = CargoTestTarget.read(metadata, arguments: ["test", "-p", "member"])
        #expect(targets.map(\.module) == ["member::api"])
        let report = try #require(CargoTestReport.read(
            stdout: output,
            stderr: errors,
            targets: targets,
            directory: "/tmp/workspace"
        ))
        #expect(report.modules[0]["name"] as? String == "member::api")
        #expect(CargoTestReport.read(
            stdout: output,
            stderr: errors,
            targets: CargoTestTarget.read(metadata),
            directory: "/tmp/workspace"
        ) == nil)
    }

    @Test(arguments: ["shared", "helper", "app@0.1.0", "app:0.1.0", "*"])
    func omitsUnresolvedPackageSelectionsRatherThanAttributingDependencyTests(spec: String) {
        let metadata: [String: Any] = ["packages": [[
            "name": "app", "manifest_path": "/workspace/Cargo.toml", "targets": [
                ["name": "shared", "src_path": "/workspace/src/lib.rs", "kind": ["lib"]],
                ["name": "integration", "src_path": "/workspace/tests/integration.rs", "kind": ["test"]],
            ],
        ]]]
        let targets = CargoTestTarget.read(metadata, arguments: ["test", "-p", spec])
        #expect(targets.isEmpty)
        #expect(CargoTestTarget.read(metadata, arguments: ["test", "-p", "app", "-p", spec]).isEmpty)
        for heading in [
            "Running unittests src/lib.rs (target/debug/deps/shared-0123456789abcdef)",
            "Running tests/integration.rs (target/debug/deps/integration-0123456789abcdef)",
        ] {
            #expect(CargoTestReport.read(
                stdout: Data(summary("test dependency_only ... ok", passed: 1).utf8),
                stderr: Data(heading.utf8), targets: targets, directory: "/workspace"
            ) == nil)
        }
    }

    @Test func workspaceSelectionDoesNotNarrowCandidatesToAnExplicitPackage() {
        let metadata: [String: Any] = ["packages": ["app", "member"].map { name in
            ["name": name, "manifest_path": "/workspace/\(name)/Cargo.toml", "targets": [
                ["name": "integration", "src_path": "/workspace/\(name)/tests/integration.rs", "kind": ["test"]],
            ]]
        }]
        #expect(CargoTestTarget.read(metadata, arguments: ["test", "--workspace", "-p", "member"]).count == 2)
    }

    @Test func omitsAbsoluteDoctestPaths() {
        #expect(read(summary("test /private/tmp/checkout/src/lib.rs - store (line 2) ... ok", passed: 1), "Doc-tests store") ==
            nil)
    }

    @Test func supportsSeparateDoctestInvocationsAndAnsiColor() throws {
        let output = summary("test src/lib.rs - store (line 2) ... \u{1B}[32mok\u{1B}[0m", passed: 1)
        let report = try #require(read(output, "\u{1B}[32m   Doc-tests\u{1B}[0m store"))
        #expect(report.modules[0]["name"] as? String == "store::doctest/store")
    }

    @Test func readsFailuresWhoseCapturedOutputHoldsTheBinarysOwnChildRun() throws {
        // A test that reruns its own binary as a child (`--exact`) and fails prints the child's libtest run in its
        // captured output, before the binary's own summary.
        let child = """
        running 1 test
        test tests::spawns ... FAILED

        failures:

        failures:
            tests::spawns

        test result: FAILED. 0 passed; 1 failed; 0 ignored; 0 measured; 1 filtered out; finished in 0.00s
        """
        let lib = """
        running 2 tests
        test tests::passes ... ok
        test tests::spawns ... FAILED

        failures:

        ---- tests::spawns stdout ----
        \(child)

        failures:
            tests::spawns

        test result: FAILED. 1 passed; 1 failed; 0 ignored; 0 measured; 0 filtered out; finished in 0.50s

        """
        let headings = """
        Running unittests src/lib.rs (target/debug/deps/store-0123456789abcdef)
        Running tests/api.rs (target/debug/deps/api-0123456789abcdef)
        """
        let report = try #require(read(lib + summary("test reads ... ok", passed: 1), headings))
        #expect(report.modules.map { $0["name"] as? String } == ["store", "store::api"])
        let cases = try #require(report.modules[0]["test_cases"] as? [[String: Any]])
        #expect(cases.map { $0["name"] as? String } == ["passes", "spawns"])
        #expect(cases.map { $0["status"] as? String } == ["success", "failure"])
        #expect(report.duration == 750)
        // Without the binary's own summary, the child's never stands in for it.
        let ownTail = try #require(lib.range(of: "\nfailures:\n    tests::spawns\n\ntest result: FAILED. 1"))
        let truncated = String(lib[..<ownTail.lowerBound])
        #expect(read(truncated, headings) == nil)
    }

    @Test func readsBinariesWhoseTestsLetAChildRunThroughWhileListing() throws {
        let heading = "Running unittests src/lib.rs (target/debug/deps/store-0123456789abcdef)"
        // A passing test's child run, inherited by the runner's replay: libtest flushes the child's `test <name> ... `
        // only with its result, so the runner took that line as the test's own and passed the rest through.
        let replayed = summary("""
        test tests::passes ... ok

        running 1 test
        ok

        test result: ok. 1 passed; 0 failed; 0 ignored; 0 measured; 1 filtered out; finished in 0.01s

        test tests::spawns ... ok
        """, passed: 2)
        // Plain libtest: the child's whole run, among the binary's own lines.
        let interleaved = summary("""
        test tests::passes ... ok

        running 1 test
        test tests::spawns ... ok

        test result: ok. 1 passed; 0 failed; 0 ignored; 0 measured; 1 filtered out; finished in 0.01s

        test tests::spawns ... ok
        """, passed: 2)
        for output in [replayed, interleaved] {
            let report = try #require(read(output, heading))
            let cases = try #require(report.modules[0]["test_cases"] as? [[String: Any]])
            #expect(cases.map { $0["name"] as? String } == ["passes", "spawns"])
            #expect(cases.map { $0["status"] as? String } == ["success", "success"])
            #expect(report.duration == 250)
        }

        let headings = heading + "\nRunning tests/api.rs (target/debug/deps/api-0123456789abcdef)"
        // A binary that stopped before its summary, followed by the next binary's run.
        #expect(read("running 2 tests\ntest tests::passes ... ok\n" + summary("test reads ... ok", passed: 1), headings) == nil)
        // A line of the binary's own printed inside the child's run is never counted, so its summary doesn't match.
        #expect(read(summary("""
        test tests::passes ... ok

        running 1 test
        test tests::other ... ok
        test tests::spawns ... ok

        test result: ok. 1 passed; 0 failed; 0 ignored; 0 measured; 2 filtered out; finished in 0.01s

        test tests::spawns ... ok
        """, passed: 3), heading) == nil)
    }

    @Test func rejectsIncompleteMismatchedAndDuplicateResults() {
        let heading = "Running unittests src/lib.rs (target/debug/deps/store-0123456789abcdef)"
        #expect(read("running 2 tests\ntest one ... ok\n", heading) == nil)
        #expect(read(summary("test one ... ok", passed: 2), heading) == nil)
        #expect(read(summary("test one ... FAILED", passed: 1), heading) == nil)
        #expect(read(summary("test one ... ok\ntest one ... ok", passed: 2), heading) == nil)
        #expect(read(summary("test one ... ok", passed: 1), "") == nil)
        #expect(read(summary("test one ... ok", passed: 1), heading + "\nDoc-tests store") == nil)
    }

    @Test func doesNotAttributeUnknownOrAmbiguousTargets() {
        let output = summary("test one ... ok", passed: 1)
        #expect(read(output, "Running tests/other.rs (target/debug/deps/other-0123456789abcdef)") == nil)
        let ambiguous = targets + [CargoTestTarget(
            module: "other",
            name: "store",
            source: "/other/src/lib.rs",
            isLibrary: true,
            packageDirectory: "/other"
        )]
        #expect(CargoTestReport.read(
            stdout: Data(summary("test src/lib.rs - store (line 2) ... ok", passed: 1).utf8),
            stderr: Data("Doc-tests store".utf8), targets: ambiguous, directory: "/workspace"
        ) == nil)
    }

    @Test func rejectsOversizedSuitesAndAmbiguousMergedDoctestBoundaries() {
        #expect(read("running 100001 tests\n", "Doc-tests store") == nil)
        let output = (0 ..< 6).map { index in
            summary("test src/lib.rs - item (line \(index + 1)) ... ok", passed: 1)
                + ([2, 5].contains(index) ? "all doctests ran in 1.00s; merged doctests compilation took 0.50s\n" : "")
        }.joined()
        let libraries = ["one", "two", "three"].map {
            CargoTestTarget(
                module: $0,
                name: $0,
                source: "/workspace/\($0)/src/lib.rs",
                isLibrary: true,
                packageDirectory: "/workspace/\($0)"
            )
        }
        #expect(CargoTestReport.read(
            stdout: Data(output.utf8), stderr: Data("Doc-tests one\nDoc-tests two\nDoc-tests three\n".utf8),
            targets: libraries, directory: "/workspace"
        ) == nil)
    }

    @Test(.inTemporaryDirectory) func attributesSameNamedTargetsOfAWorkspaceByTheirBinariesPackage() throws {
        let directory = try #require(FileSystem.temporaryTestDirectory).pathString
        // ripgrep: `grep-matcher` and `ripgrep` both build `tests/tests.rs` as `integration`.
        let targets = [("grep-matcher", "\(directory)/crates/matcher"), ("ripgrep", directory)].map { package, root in
            CargoTestTarget(
                module: "\(package)::integration", name: "integration", source: "\(root)/tests/tests.rs", isLibrary: false,
                packageDirectory: root, workspaceRoot: directory
            )
        }
        let output = summary("test matches ... ok", passed: 1) + summary("test searches ... ok", passed: 1)
        func modules(_ errors: String) -> [String?]? {
            CargoTestReport.read(stdout: Data(output.utf8), stderr: Data(errors.utf8), targets: targets, directory: directory)?
                .modules.map { $0["name"] as? String }
        }
        // Cargo 1.100 builds each unit in `build/<package>/<hash>/out`.
        #expect(modules("""
             Running tests/tests.rs (target/debug/build/ripgrep/fedcba9876543210/out/integration-fedcba9876543210)
             Running tests/tests.rs (target/debug/build/grep-matcher/0123456789abcdef/out/integration-0123456789abcdef)
        """) == ["ripgrep::integration", "grep-matcher::integration"])
        // Earlier versions put both in `deps`, and each unit's fingerprint in `.fingerprint/<package>-<hash>`.
        let legacy = """
             Running tests/tests.rs (target/debug/deps/integration-0123456789abcdef)
             Running tests/tests.rs (target/debug/deps/integration-fedcba9876543210)
        """
        #expect(modules(legacy) == nil)
        for unit in ["grep-matcher-0123456789abcdef", "ripgrep-fedcba9876543210"] {
            try FileManager.default.createDirectory(
                atPath: "\(directory)/target/debug/.fingerprint/\(unit)", withIntermediateDirectories: true
            )
        }
        #expect(modules(legacy) == ["grep-matcher::integration", "ripgrep::integration"])
    }

    @Test func attributesMergedDoctestsOfSeveralWorkspacePackagesByTheirFiles() throws {
        // ripgrep's doctests: rustdoc prints a package's unmerged doctests, its merged ones, then one footer, and a
        // package without doctests an empty summary and no footer. By position alone, `grep_pcre2` could take
        // `grep_cli`'s merged summary and `grep_printer` the empty one; Cargo names each doctest by its file relative
        // to the workspace root, which says whose it is.
        let packages = ["globset", "grep", "grep-cli", "grep-pcre2", "grep-printer"]
        let libraries = packages.map { package in
            CargoTestTarget(
                module: package, name: package.replacingOccurrences(of: "-", with: "_"),
                source: "/w/crates/\(package)/src/lib.rs", isLibrary: true, packageDirectory: "/w/crates/\(package)",
                workspaceRoot: "/w"
            )
        }
        let footer = "all doctests ran in 0.12s; merged doctests compilation took 0.12s\n"
        let output = summary("test crates/globset/src/lib.rs - escape (line 1123) ... ok", passed: 1) + footer
            + summary("", passed: 0)
            + summary("test crates/grep-cli/src/lib.rs - (line 51) ... ignored", passed: 0, ignored: 1)
            + summary("test crates/grep-cli/src/lib.rs - is_tty (line 80) ... ok", passed: 1) + footer
            + summary("", passed: 0)
            + summary("test crates/grep-printer/src/lib.rs - (line 30) ... ok", passed: 1) + footer
        let headings = packages.map { "Doc-tests \($0.replacingOccurrences(of: "-", with: "_"))" }.joined(separator: "\n")
        let report = try #require(CargoTestReport.read(
            stdout: Data(output.utf8), stderr: Data(headings.utf8), targets: libraries, directory: "/w/crates/grep-cli"
        ))
        #expect(report.modules.map { ($0["test_cases"] as? [[String: Any]])?.count } == [1, 0, 2, 0, 1])
        #expect(report.modules.map { $0["name"] as? String } == packages
            .map { "\($0)::doctest/\($0.replacingOccurrences(of: "-", with: "_"))" })
    }

    @Test func leavesNonstandardHarnessesAndNonexecutingCommandsAlone() {
        for args in [
            ["test", "--no-run"], ["test", "--", "--list"], ["test", "--quiet"],
            ["test", "--", "--nocapture"], ["test", "--", "--no-capture"],
            ["test", "--", "--format", "terse"], ["test", "--", "--format=json"],
            ["test", "--message-format=json"], ["test", "--help"], ["nextest", "run"],
            ["test", "--verbose"], ["test", "-v"], ["test", "-vv"],
        ] {
            #expect(!CargoTestService.observes(CargoInvocation(args), environment: [:]))
        }
        #expect(!CargoTestService.observes(CargoInvocation(["test"]), environment: ["RUST_TEST_NOCAPTURE": "1"]))
        #expect(!CargoTestService.observes(CargoInvocation(["test"]), environment: ["CARGO_TERM_VERBOSE": "true"]))
        #expect(!CargoTestService.observes(CargoInvocation(["test"]), environment: ["CARGO_TERM_QUIET": "true"]))
        #expect(CargoTestService.observes(CargoInvocation(["test", "--doc"]), environment: [:]))
        #expect(CargoTestService.observes(
            CargoInvocation(["t", "--workspace", "--", "--exact", "tests::passes"]),
            environment: [:]
        ))
    }

    private func copyFixture(to directory: URL) throws {
        let fixture = TestPaths.fixturesDirectory.appending(component: "CargoTestReporting")
        for item in ["Cargo.toml", "src", "tests"] {
            try FileManager.default.copyItem(
                atPath: fixture.appending(component: item).pathString,
                toPath: directory.appendingPathComponent(item).path
            )
        }
    }

    @Test(.inTemporaryDirectory) func observesRealStableCargoTestsAndDoctests() async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        try copyFixture(to: URL(fileURLWithPath: directory.pathString))
        let runner = CommandRunner()
        let process = CargoProcess(runner: runner)
        var environment = ProcessInfo.processInfo.environment
        environment["TUIST_CARGO_ACTIVE"] = "1"
        environment["TUIST_FIXTURE_FAIL"] = nil
        let executable = try await process.executable(
            invocation: CargoInvocation(["test"]),
            environment: environment,
            directory: directory
        )
        environment["RUSTUP_TOOLCHAIN"] = executable.toolchain ?? environment["RUSTUP_TOOLCHAIN"]
        let reporting = CargoReporting(
            process: process,
            directory: directory,
            environment: environment,
            handle: "test/project",
            serverURL: URL(string: "https://tuist.dev")!
        )
        for (args, fails, count) in [
            (["test"], false, 10), (["test", "--doc"], false, 5),
            (["test"], true, 3), (["test", "--no-fail-fast"], true, 10),
        ] {
            environment["TUIST_FIXTURE_FAIL"] = fails ? "1" : nil
            let context = CargoExecutionContext(
                executable: executable.path,
                directory: directory,
                arguments: args,
                environment: environment,
                reporting: reporting
            )
            var result: CargoTestResult?
            do {
                try await CargoTestService(runner: runner).execute(context) { result = $0 }
                #expect(!fails)
            } catch let CommandError.terminated(code, stderr, _) {
                #expect(fails)
                #expect(code == 101)
                #expect(stderr.isEmpty)
            }
            let execution = try #require(result)
            let buildFinished = try #require(execution.buildFinished)
            #expect(buildFinished <= execution.finished)
            #expect(CargoBuildOutcome.test(execution, compilations: [])?.failed == false)
            let modules = try #require(execution.report?.modules)
            let cases = modules.flatMap { $0["test_cases"] as? [[String: Any]] ?? [] }
            #expect(cases.count == count)
            #expect(cases.contains { $0["status"] as? String == "failure" } == fails)
            let hasDoctests = modules
                .contains { $0["name"] as? String == "tuist-cargo-reporting-fixture::doctest/tuist_cargo_reporting_fixture" }
            #expect(hasDoctests == (!fails || args.contains("--no-fail-fast")))
        }
    }
}
