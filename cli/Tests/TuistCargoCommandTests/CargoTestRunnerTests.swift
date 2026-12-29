import Foundation
import TestCoverageAttribution
import Testing
@testable import TuistCargoCommand

@Suite(.coverageAttribution)
struct CargoTestRunnerTests {
    @Test func takesOnlyTheHarnessOptionsItReplicates() {
        let options = CargoTestRunner.options(["glob", "--skip", "regex", "--exact", "--test-threads=3", "--color", "never"])
        #expect(options?.filters == ["glob"])
        #expect(options?.skips == ["regex"])
        #expect(options?.exact == true)
        #expect(options?.threads == 3)
        #expect(options?.color == "never")
        // Options that change what libtest prints or runs make the binary run unchanged.
        for unsupported in [
            ["--nocapture"],
            ["--list"],
            ["--format", "json"],
            ["-Z", "unstable-options"],
            ["--ignored", "--include-ignored"],
        ] {
            #expect(CargoTestRunner.options(unsupported) == nil)
        }
    }

    @Test func filtersAsLibtestThenLeavesOutWhatThePlanSkips() {
        let tests = ["shapes::area", "shapes_extra::area", "shapes::grow", "tests::adds", "tests::slow", "top"]
        let plan = CargoTestRunner.Plan(
            workspaceRoot: "/w", targets: [],
            quarantined: [.init(module: "calc", suite: "tests", name: "adds")],
            // A suite entry skips the suite and its sub-suites, not a suite it prefixes by name.
            skipped: [.init(module: "calc", suite: "shapes", name: nil), .init(module: "other", suite: nil, name: nil)]
        )
        let selection = CargoTestRunner.select(
            tests: tests, ignored: ["tests::slow"], options: CargoTestRunner.Options(skips: ["top"]), module: "calc", plan: plan
        )
        #expect(selection.run.map(\.name) == ["shapes_extra::area"])
        #expect(selection.ignored == ["tests::slow"])
        #expect(selection.quarantined == ["tests::adds"])
        #expect(selection.filteredOut == 3)

        // A whole-binary entry filters out every test, and `--ignored` runs ignored tests with the flag.
        let skippedBinary = CargoTestRunner.select(
            tests: tests, ignored: ["tests::slow"], options: CargoTestRunner.Options(), module: "other", plan: plan
        )
        #expect(skippedBinary.run.isEmpty && skippedBinary.ignored.isEmpty && skippedBinary.filteredOut == 6)
        let ignoredOnly = CargoTestRunner.select(
            tests: tests, ignored: ["tests::slow"], options: CargoTestRunner.Options(ignored: .only), module: "calc", plan: nil
        )
        #expect(ignoredOnly.run.map(\.name) == ["tests::slow"] && ignoredOnly.run.map(\.ignored) == [true])
        #expect(ignoredOnly.filteredOut == 5)
    }

    @Test func readsOneTestProcessesOutput() {
        let stdout = """
        stray line

        running 1 test
        test tests::boom - should panic ... FAILED

        failures:

        ---- tests::boom - should panic stdout ----
        captured
        note: test did not panic as expected

        failures:
            tests::boom - should panic

        test result: FAILED. 0 passed; 1 failed; 0 ignored; 0 measured; 5 filtered out; finished in 0.00s


        """
        let parsed = CargoTestRunner.parseLine(stdout: stdout, name: "tests::boom")
        #expect(parsed.display == "tests::boom - should panic")
        #expect(parsed.result == "FAILED")
        #expect(parsed.captured == "captured\nnote: test did not panic as expected")
        #expect(parsed.raw == "stray line\n")

        let ignored = CargoTestRunner.parseLine(
            stdout: "\nrunning 1 test\ntest slow ... ignored, needs network\n\ntest result: ok. 0 passed; 0 failed; 1 ignored; 0 measured; 0 filtered out; finished in 0.00s\n\n",
            name: "slow"
        )
        #expect(ignored.result == "ignored, needs network")
    }

    @Test func keepsAChildRunOfTheSameTestInsideTheCapturedOutput() {
        // Tests that rerun their own binary with `--exact` (process isolation) fail with the child's output in their
        // panic message, which repeats the parent's failures list and summary word for word.
        let tail = """
        failures:
            tests::isolated

        test result: FAILED. 0 passed; 1 failed; 0 ignored; 0 measured; 9 filtered out; finished in 0.00s
        """
        let captured = """

        thread 'tests::isolated' panicked at src/lib.rs:7:9:
        child: exit status: 101

        running 1 test
        test tests::isolated ... FAILED

        failures:

        \(tail)
        """
        let stdout = "\nrunning 1 test\ntest tests::isolated ... FAILED\n\nfailures:\n\n---- tests::isolated stdout ----\n"
            + captured + "\n\n\(tail)\n\n"
        let parsed = CargoTestRunner.parseLine(stdout: stdout, name: "tests::isolated")
        #expect(parsed.result == "FAILED")
        #expect(parsed.captured == captured)
        #expect(parsed.raw == "")
    }

    @Test func aCrashFailsItsTestWithANote() {
        let outcome = CargoTestRunner.outcome(test: "t", termination: .signalled(11), stdout: "\nrunning 1 test\n", stderr: "")
        #expect(!outcome.passed)
        #expect(outcome.captured.contains("process terminated by signal 11"))
        #expect(CargoTestRunner.outcome(test: "t", termination: .exited(0), stdout: "", stderr: "").passed)
    }

    @Test func attributesABinaryByItsPackageAndCrate() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let plan = CargoTestRunner.Plan(workspaceRoot: directory.path, targets: [
            .init(module: "app", directory: directory.path, crate: "app", source: directory.path + "/src/lib.rs", harness: true),
            .init(
                module: "app::bin/app",
                directory: directory.path,
                crate: "app",
                source: directory.path + "/src/main.rs",
                harness: true
            ),
            .init(
                module: "app::api",
                directory: directory.path,
                crate: "api",
                source: directory.path + "/tests/api.rs",
                harness: true
            ),
        ])
        let api = CargoTestRunner.target(binary: "/t/api-0123456789abcdef", plan: plan, manifestDirectory: directory.path)
        #expect(api?.module == "app::api")
        // A library and a binary named like the package: the root source in the binary's dep-info tells them apart.
        let binary = directory.appendingPathComponent("app-fedcba9876543210").path
        try "\(binary): src/main.rs src/util.rs\n\nsrc/main.rs:\n".write(toFile: binary + ".d", atomically: true, encoding: .utf8)
        #expect(CargoTestRunner.target(binary: binary, plan: plan, manifestDirectory: directory.path)?.module == "app::bin/app")
        #expect(CargoTestRunner.target(binary: "/t/api-0123456789abcdef", plan: plan, manifestDirectory: "/elsewhere") == nil)
    }
}
