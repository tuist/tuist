import ArgumentParser
import FileSystem
import FileSystemTesting
import Foundation
import Path
import TestCoverageAttribution
import Testing
import TuistEnvironment
import TuistEnvironmentTesting
import TuistProcess
@testable import TuistCargoCommand

@Suite(.coverageAttribution)
struct CargoTests {
    @Test func helpRecommendsNativeCargoTests() {
        let help = CargoCommand.helpMessage().split(whereSeparator: \.isWhitespace).joined(separator: " ")
        #expect(help.contains("test --no-run --shard-max N"))
        #expect(!help.lowercased().contains("nextest"))
    }

    @Test func preservesCargoArguments() throws {
        let args = ["+nightly", "--config", "build.jobs=2", "test", "--workspace", "--", "--exact", "tests::case"]
        let command = try CargoCommand.parse(args)
        #expect(command.arguments == args)
        let invocation = CargoInvocation(args)
        #expect(invocation.command == "test")
        #expect(invocation.commandIndex == 3)
    }

    @Test func separatesNextestExecutionFromBuildReports() {
        #expect(CargoInvocation(["nextest", "run"]).observesBuild)
        #expect(!CargoInvocation(["nextest", "run"]).reportsBuild)
        #expect(!CargoInvocation(["nextest", "list"]).reportsBuild)
        #expect(CargoInvocation(["build"]).reportsBuild)
        #expect(CargoInvocation(["test-build"]).reportsBuild)
    }

    @Test func preservesPlusPrefixedHarnessArguments() {
        let invocation = CargoInvocation(["+nightly", "test", "--", "+case"])
        #expect(invocation.toolchain == "nightly")
        #expect(invocation.cargoArguments == ["test", "--", "+case"])
        let config = CargoInvocation(["--config", "+config.toml", "build"])
        #expect(config.toolchain == nil)
        #expect(config.cargoArguments == ["--config", "+config.toml", "build"])
    }

    @Test(.inTemporaryDirectory) func preservesExitStatusAndSelectedToolchain() async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let log = directory.appending(component: "arguments")
        let executable = directory.appending(component: "cargo")
        try "#!/bin/sh\nprintf '%s\\n' \"$RUSTUP_TOOLCHAIN\" \"$@\" > \(CargoInvocation.shellQuote(log.pathString))\nexit 23\n"
            .write(
                toFile: executable.pathString,
                atomically: true,
                encoding: .utf8
            )
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.pathString)
        do {
            try await CargoCommandService().run(
                arguments: ["+nightly", "test", "--", "+case"],
                environment: [
                    "TUIST_CARGO_EXECUTABLE": executable.pathString,
                    "TUIST_CARGO_ACTIVE": "1",
                ],
                directory: directory
            )
            Issue.record("Cargo's failing exit status was lost")
        } catch let CommandError.terminated(code, _, _) { #expect(code == 23) }
        #expect(try String(contentsOfFile: log.pathString, encoding: .utf8) == "nightly\ntest\n--\n+case\n")
    }

    @Test(.inTemporaryDirectory) func observesCompilerFailuresWithoutReplacingTheCompilerWrapper() async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let compiler = directory.appending(component: "compiler")
        let wrapper = directory.appending(component: "wrapper")
        let log = directory.appending(component: "wrapper-log")
        try "#!/bin/sh\necho '{\"level\":\"error\",\"message\":\"type mismatch\",\"spans\":[]}' >&2\nexit 7\n".write(
            toFile: compiler.pathString,
            atomically: true,
            encoding: .utf8
        )
        try "#!/bin/sh\necho invoked > \(CargoInvocation.shellQuote(log.pathString))\nexec \"$@\"\n".write(
            toFile: wrapper.pathString,
            atomically: true,
            encoding: .utf8
        )
        for path in [compiler, wrapper] {
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o700],
                ofItemAtPath: path.pathString
            )
        }
        do {
            try await CargoCommandService().run(
                arguments: ["__compiler", compiler.pathString, "--crate-name", "widgets", "src/lib.rs"],
                environment: [
                    "TUIST_CARGO_INNER_WRAPPER": wrapper.pathString, "TUIST_CARGO_SESSION": directory.pathString,
                    "TUIST_CARGO_STARTED": String(Date().timeIntervalSince1970),
                ],
                directory: directory
            )
            Issue.record("The compiler's failing status was lost")
        } catch let CommandError.terminated(code, _, _) { #expect(code == 7) }
        #expect(FileManager.default.fileExists(atPath: log.pathString))
        let records = try FileManager.default.contentsOfDirectory(
            at: URL(fileURLWithPath: directory.pathString),
            includingPropertiesForKeys: nil
        ).filter { $0.pathExtension == "json" }
        let record = try #require(records.first)
        let compilation = try JSONDecoder().decode(CargoCompilation.self, from: Data(contentsOf: record))
        #expect(compilation.name == "widgets")
        #expect(compilation.status == "failure")
        #expect(compilation.diagnostics.first?.message == "type mismatch")
    }
}

@Suite(.coverageAttribution)
struct CargoReportingTests {
    /// A CI system Tuist doesn't detect that checks out a bare commit: `CI` makes the run a CI run, as `tuist test`
    /// reports it, without naming a provider an older server would refuse, and git's `HEAD` is not a branch.
    @Test(.inTemporaryDirectory, .withMockedEnvironment())
    func reportsUndetectedCIWithoutAProviderAndADetachedCheckoutWithoutABranch() async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let mockEnvironment = try #require(Environment.mocked)
        func metadata(_ environment: [String: String], branch: String) async -> [String: Any] {
            mockEnvironment.variables = environment
            return await CargoReporting(
                process: CargoProcess(runner: GitRevisionRunner(branch: branch)), directory: directory,
                environment: environment, handle: "example/project", serverURL: URL(string: "https://example.com")!
            ).metadata()
        }
        let machine = ["FLY_APP_NAME": "runner", "FLY_MACHINE_ID": "3d8d9e1c", "FLY_REGION": "iad"]

        let detached = await metadata(machine.merging(["CI": "true"]) { $1 }, branch: "HEAD")
        #expect(detached["is_ci"] as? Bool == true)
        #expect(detached["ci_provider"] == nil)
        #expect(detached["git_commit_sha"] as? String == "0123abcd")
        #expect(detached["git_branch"] == nil)

        let named = await metadata(machine.merging(["CI": "1", "TUIST_GIT_BRANCH": "main"]) { $1 }, branch: "HEAD")
        #expect(named["git_branch"] as? String == "main")

        let local = await metadata(machine, branch: "feature/widgets")
        #expect(local["is_ci"] as? Bool == false)
        #expect(local["git_branch"] as? String == "feature/widgets")
    }

    @Test(.inTemporaryDirectory) func omitsNewMetadataUntilClusterWideSupportIsAdvertised() throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let reporting = CargoReporting(
            process: CargoProcess(runner: RustupProbeRunner()), directory: directory,
            environment: ["TUIST_BUILD_TAGS": "ci, nightly", "TUIST_BUILD_VALUE_TUIST.OS.TYPE": "explicit"],
            handle: "example/project", serverURL: URL(string: "https://example.com")!
        )
        #expect(reporting.buildMetadata(limit: 20) == nil)
        let metadata = try #require(reporting.buildMetadata(limit: 64))
        #expect(metadata["tags"] as? [String] == ["ci", "nightly"])
        let values = try #require(metadata["values"] as? [String: String])
        #expect(values["tuist.os.type"] == "explicit")
        #expect(values["tuist.cpu.available_processors"] != nil)
    }

    @Test(.inTemporaryDirectory) func aDetachedBuildReportAppliesTheServersMetadataLimitWhenSent() async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let reporting = CargoReporting(
            process: CargoProcess(runner: RustupProbeRunner()), directory: directory,
            environment: ["TUIST_BUILD_TAGS": "ci, nightly", "TUIST_BUILD_VALUE_TUIST.OS.TYPE": "explicit"],
            handle: "example/project", serverURL: URL(string: "https://example.com")!
        )
        // As the detached sender reads it: the report file is JSON.
        func written() throws -> [String: Any] {
            let data = try JSONSerialization.data(withJSONObject: [
                "id": "build", CargoReporting.pendingMetadataKey: reporting.pendingMetadata(),
            ])
            return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        }

        var supported = try written()
        #expect(await CargoReporting.resolveMetadata(&supported) { 64 } == false)
        #expect(supported[CargoReporting.pendingMetadataKey] == nil)
        let metadata = try #require(supported["custom_metadata"] as? [String: Any])
        #expect(metadata["tags"] as? [String] == ["ci", "nightly"])
        #expect((metadata["values"] as? [String: String])?["tuist.os.type"] == "explicit")

        var unsupported = try written()
        // A server without custom metadata support drops it without its being invalid.
        #expect(await CargoReporting.resolveMetadata(&unsupported) { 20 } == false)
        #expect(unsupported[CargoReporting.pendingMetadataKey] == nil)
        #expect(unsupported["custom_metadata"] == nil)
        #expect(unsupported["id"] as? String == "build")

        // 40 values fit the largest limit, so only the server's own limit of 30 makes them invalid.
        let forty = Dictionary(uniqueKeysWithValues: (1 ... 40).map { ("TUIST_BUILD_VALUE_KEY\($0)", "value") })
        let many = CargoReporting(
            process: CargoProcess(runner: RustupProbeRunner()), directory: directory, environment: forty,
            handle: "example/project", serverURL: URL(string: "https://example.com")!
        )
        var lower: [String: Any] = [CargoReporting.pendingMetadataKey: many.pendingMetadata()]
        #expect(await CargoReporting.resolveMetadata(&lower) { 30 } == true)
        #expect(lower["custom_metadata"] == nil)
        var largest: [String: Any] = [CargoReporting.pendingMetadataKey: many.pendingMetadata()]
        #expect(await CargoReporting.resolveMetadata(&largest) { 64 } == false)
        #expect(largest["custom_metadata"] != nil)
    }

    @Test(.inTemporaryDirectory) func invalidNewCargoMetadataIsOmittedRatherThanRejectingTheBuildReport() throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let oversized = Dictionary(uniqueKeysWithValues: (1 ... 65).map { ("TUIST_BUILD_VALUE_KEY\($0)", "value") })
        for environment in [
            ["TUIST_BUILD_TAGS": "v1.2"],
            ["TUIST_BUILD_TAGS": String(repeating: "a", count: 51)],
            ["TUIST_BUILD_VALUE_LARGE": String(repeating: "x", count: 501)],
            oversized,
        ] {
            let reporting = CargoReporting(
                process: CargoProcess(runner: RustupProbeRunner()), directory: directory,
                environment: environment, handle: "example/project", serverURL: URL(string: "https://example.com")!
            )
            #expect(reporting.buildMetadata(limit: 64) == nil)
        }
    }

    @Test func distinguishesMeasuredNextestLabelsFromReservedCargoSchemes() {
        #expect(CargoNextestRun.scheme(label: nil) == "nextest")
        #expect(CargoNextestRun.scheme(label: "ci") == "ci")
        #expect(CargoNextestRun.scheme(label: "cargo test") == "cargo nextest run · cargo test")
        #expect(CargoNextestRun.scheme(label: "cargo test · ci") == "cargo nextest run · cargo test · ci")
        #expect(CargoNextestRun.scheme(label: "cargo nextest run · cargo test") == "cargo nextest run · cargo test")
    }

    @Test(.inTemporaryDirectory) func respectsConfiguredCompilerWrappers() async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let root = URL(fileURLWithPath: directory.pathString)
        try FileManager.default.createDirectory(at: root.appendingPathComponent(".cargo"), withIntermediateDirectories: true)
        try "[build]\nrustc-wrapper = './scripts/cache'\n".write(
            to: root.appendingPathComponent(".cargo/config.toml"),
            atomically: true,
            encoding: .utf8
        )
        #expect(try CargoConfiguration.compilerWrapper(
            directory: root,
            arguments: ["build"],
            environment: ["CARGO_HOME": root.appendingPathComponent("home").path]
        ) == root.appendingPathComponent("scripts/cache").path)
        #expect(try CargoConfiguration
            .compilerWrapper(directory: root, arguments: ["build"], environment: ["RUSTC_WRAPPER": ""]) == nil)
        #expect(try CargoConfiguration.compilerWrapper(
            directory: root,
            arguments: ["build"],
            environment: ["CARGO_BUILD_RUSTC_WRAPPER": ""]
        ) == nil)
        #expect(try CargoConfiguration.compilerWrapper(
            directory: root,
            arguments: ["build", "--config", "build.rustc-wrapper=''"],
            environment: [:]
        ) == nil)
        #expect(try CargoConfiguration.compilerWrapper(
            directory: root,
            arguments: ["build"],
            environment: ["RUSTC_WRAPPER": "./scripts/cache"]
        ) == root.appendingPathComponent("scripts/cache").path)
    }

    @Test(.inTemporaryDirectory) func honorsUserNextestJUnitConfiguration() async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let root = URL(fileURLWithPath: directory.pathString)
        try FileManager.default.createDirectory(at: root.appendingPathComponent(".config"), withIntermediateDirectories: true)
        try "[profile.ci.junit]\npath = 'reports/results.xml'\n".write(
            to: root.appendingPathComponent(".config/nextest.toml"),
            atomically: true,
            encoding: .utf8
        )
        let target = root.appendingPathComponent("target")
        let fallback = root.appendingPathComponent("fallback.xml")
        #expect(try NextestConfiguration.junitPath(
            workspace: root,
            target: target,
            arguments: ["nextest", "run", "--profile", "ci"],
            environment: [:],
            fallback: fallback
        ) == target.appendingPathComponent("nextest/ci/reports/results.xml"))
    }

    @Test func enumerationRemovesRunnerOnlyOptions() {
        #expect(CargoCommandService.listArguments([
            "nextest",
            "list",
            "--workspace",
            "--retries=2",
            "--test-threads",
            "4",
            "-E",
            "none()",
            "--",
            "ignored",
        ]) == ["nextest", "list", "--workspace"])
    }

    @Test(.inTemporaryDirectory) func invalidReportingConfigurationDoesNotReplaceCargoFailure() async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let executable = directory.appending(component: "cargo")
        try "#!/bin/sh\nexit 31\n".write(toFile: executable.pathString, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.pathString)
        do {
            try await CargoCommandService().run(arguments: ["build"], environment: [
                "TUIST_CARGO_EXECUTABLE": executable.pathString, "TUIST_PROJECT": "example/project", "TUIST_URL": "relative-url",
            ], directory: directory)
            Issue.record("Cargo's failing status was lost")
        } catch let CommandError.terminated(code, _, _) { #expect(code == 31) }
    }

    @Test(.inTemporaryDirectory) func pinsTheDefaultRustupToolchainBeforeCargoChangesDirectories() async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let process = CargoProcess(runner: RustupProbeRunner())
        let home = directory.appending(component: "rustup").pathString
        let resolved = try await process.executable(
            invocation: CargoInvocation(["build"]),
            environment: ["RUSTUP_HOME": home],
            directory: directory
        )
        #expect(resolved.path == "/toolchains/stable/bin/cargo")
        #expect(resolved.toolchain == "stable-aarch64-apple-darwin")
        // An installed active toolchain names Cargo's directory without asking rustup again.
        let installed = home + "/toolchains/stable-aarch64-apple-darwin/bin/cargo"
        try FileManager.default.createDirectory(
            atPath: (installed as NSString).deletingLastPathComponent, withIntermediateDirectories: true
        )
        try "#!/bin/sh\n".write(toFile: installed, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: installed)
        let direct = try await process.executable(
            invocation: CargoInvocation(["build"]), environment: ["RUSTUP_HOME": home], directory: directory
        )
        #expect(direct.path == installed)
        #expect(direct.toolchain == "stable-aarch64-apple-darwin")
        let explicit = try await process.executable(
            invocation: CargoInvocation(["build"]),
            environment: ["RUSTUP_TOOLCHAIN": "nightly"],
            directory: directory
        )
        #expect(explicit.toolchain == nil)
        let custom = try await CargoProcess(runner: RustupProbeRunner(activeToolchain: "/toolchains/my rust")).executable(
            invocation: CargoInvocation(["build"]),
            environment: ["RUSTUP_HOME": home],
            directory: directory
        )
        #expect(custom.toolchain == "/toolchains/my rust")
    }

    @Test func forwardsNightlyDirectoryChangesWithoutReplacingTheirCompilerConfiguration() {
        let invocation = CargoInvocation(["+nightly", "-C", "member", "build"])
        #expect(invocation.command == "build")
        #expect(invocation.changesDirectory)
        #expect(!invocation.observesBuild)
    }

    @Test func cargoOwnsItsGlobalFlagsAndHarnessArguments() {
        #expect(CargoCommand.delegatedArguments(in: ["tuist", "cargo", "test", "--quiet", "--verbose", "--", "--json"]) == [
            "test",
            "--quiet",
            "--verbose",
            "--",
            "--json",
        ])
        #expect(CargoCommand.delegatedArguments(in: ["tuist", "--verbose", "cargo", "build", "--quiet"]) == ["build", "--quiet"])
        #expect(CargoCommand.delegatedArguments(in: ["tuist", "generate", "cargo", "--quiet"]) == nil)
    }

    @Test func coverageCompleteIsAnAliasThatPassesOnTuistProject() {
        let project = ["TUIST_PROJECT": "acme/rust"]
        #expect(CargoCommand.coverageCompleteArguments(
            in: ["tuist", "--verbose", "cargo", "coverage-complete", "--commit", "abc1234"], environment: project
        ) == ["tuist", "--verbose", "coverage", "complete", "--cargo-alias", "--full-handle", "acme/rust", "--commit", "abc1234"])
        #expect(CargoCommand.coverageCompleteArguments(
            in: ["tuist", "cargo", "coverage-complete", "--full-handle=acme/explicit"], environment: project
        ) == ["tuist", "coverage", "complete", "--cargo-alias", "--full-handle=acme/explicit"])
        #expect(CargoCommand.coverageCompleteArguments(
            in: ["tuist", "cargo", "coverage-complete", "--json"], environment: ["TUIST_PROJECT": ""]
        ) == ["tuist", "coverage", "complete", "--cargo-alias", "--json"])
        #expect(CargoCommand.coverageCompleteArguments(in: ["tuist", "cargo", "test"], environment: project) == nil)
        #expect(CargoCommand.coverageCompleteArguments(in: ["tuist", "coverage", "complete"], environment: project) == nil)
    }

    @Test func passesThroughOtherCommands() {
        #expect(!CargoInvocation(["metadata", "--format-version", "1"]).observesBuild)
        #expect(!CargoInvocation(["build", "--help"]).observesBuild)
        #expect(CargoInvocation(["--color=never", "check"]).observesBuild)
        #expect(CargoInvocation(["nextest", "run"]).isNextestRun)
        #expect(!CargoInvocation(["nextest", "list"]).isNextestRun)
    }

    @Test func filtersAreExactAndEscaped() {
        #expect(CargoInvocation.filterset(modules: []) == "none()")
        #expect(CargoInvocation.filterset(modules: ["parser::tests"]) == "binary_id(=parser::tests)")
        #expect(CargoInvocation.shellQuote("a'b") == "'a'\\''b'")
        #expect(CargoInvocation.quote("a\"b") == "\"a\\\"b\"")
        #expect(CargoInvocation.filterLiteral("a(b,c)") == "a\\(b\\,c\\)")
    }

    @Test func shardFiltersIntersectUserFiltersInsteadOfBroadeningTheShard() {
        let args = CargoInvocation.restrictingToModules(
            ["parser"],
            arguments: ["nextest", "run", "-E", "all()", "--filterset=none()", "--", "--ignored"]
        )
        #expect(args == ["nextest", "run", "-E", "(binary_id(=parser)) and ((all()) or (none()))", "--", "--ignored"])
        #expect(CargoInvocation.restrictingToModules([], arguments: ["nextest", "run", "-Eall()"]) == [
            "nextest",
            "run",
            "-E",
            "(none()) and ((all()))",
        ])
    }

    @Test func parsesShardPlanningOptionsAndRejectsInvalidLimits() throws {
        let parsed = try CargoShardService.planningArguments([
            "--color=never",
            "test-build",
            "--workspace",
            "--shard-total=4",
            "--shard-max-duration",
            "60",
        ])
        #expect(parsed.arguments == ["--color=never", "nextest", "archive", "--workspace"])
        #expect(parsed.options == ["--shard-total": 4, "--shard-max-duration": 60])
        #expect(throws: (any Error).self) { try CargoShardService.planningArguments(["test-build", "--shard-total", "0"]) }
        #expect(throws: (any Error).self) { try CargoShardService.planningArguments([
            "test-build",
            "--shard-total=1",
            "--shard-total=2",
        ]) }
    }

    @Test(.inTemporaryDirectory) func doesNotMistakeAnUnchangedJUnitReportForNewExecution() async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let url = URL(fileURLWithPath: directory.appending(component: "report.xml").pathString)
        #expect(CargoNextestRun.fingerprint(url) == nil)
        try "<testsuites uuid='old' />".write(to: url, atomically: true, encoding: .utf8)
        let old = CargoNextestRun.fingerprint(url)
        #expect(old == CargoNextestRun.fingerprint(url))
        try "<testsuites uuid='new' />".write(to: url, atomically: true, encoding: .utf8)
        #expect(old != CargoNextestRun.fingerprint(url))
    }

    @Test func insertsBeforeHarnessSeparator() {
        #expect(CargoInvocation.inserting(["-E", "none()"], into: ["nextest", "run", "--", "--ignored"]) == [
            "nextest",
            "run",
            "-E",
            "none()",
            "--",
            "--ignored",
        ])
    }
}

@Suite(.coverageAttribution)
struct CargoNextestReportTests {
    @Test func separatesRustNamespaceFromName() {
        let nested = NextestReport.identity("tests::parser::unicode")
        #expect(nested.suite == "tests::parser")
        #expect(nested.name == "unicode")
        #expect(NextestReport.identity("top_level").suite.isEmpty)
    }

    @Test(.inTemporaryDirectory) func parsesFailuresAndRetries() async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let url = URL(fileURLWithPath: directory.appending(component: "junit.xml").pathString)
        try """
        <testsuites time="0.03"><testsuite name="parser::integration">
          <testcase name="tests::flaky" time="0.012"><flakyFailure time="0.02" message="first attempt failed" /></testcase>
          <testcase name="tests::failed" time="0.005"><failure message="assertion">expected a</failure></testcase>
          <testcase name="ignored" time="0"><skipped /></testcase>
        </testsuite></testsuites>
        """.write(to: url, atomically: true, encoding: .utf8)
        let report = try NextestReport.read(url)
        #expect(report.tests.count == 3)
        #expect(report.duration == 30)
        #expect(report.tests[0].status == "success")
        #expect(report.tests[0].retries.count == 1)
        #expect(report.tests[0].retries[0].duration == 20)
        #expect(report.tests[1].status == "failure")
        #expect(report.tests[2].status == "skipped")
        let cases = try #require(report.modules[0]["test_cases"] as? [[String: Any]])
        #expect(cases[0]["test_suite_name"] as? String == "tests")
        #expect((cases[0]["repetitions"] as? [[String: Any]])?.count == 2)
    }

    @Test(.inTemporaryDirectory) func measuresParallelBinaryWallTimeAndRetryGaps() async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let url = URL(fileURLWithPath: directory.appending(component: "parallel.xml").pathString)
        try """
        <testsuites time="30">
          <testsuite name="store::lib">
            <testcase name="tests::one" time="10" timestamp="2026-10-07T12:00:00.000Z" />
            <testcase name="tests::two" time="10" timestamp="2026-10-07T12:00:00Z" />
            <testcase name="tests::ignored" time="0"><skipped /></testcase>
          </testsuite>
          <testsuite name="store::test/api">
            <testcase name="api::flaky" time="1" timestamp="2026-10-07T12:00:10.000Z">
              <flakyFailure time="1" timestamp="2026-10-07T12:00:00.000Z" />
            </testcase>
          </testsuite>
          <testsuite name="store::test/serial">
            <testcase name="serial::one" time="2" timestamp="2026-10-07T12:00:00Z" />
            <testcase name="serial::two" time="2" timestamp="2026-10-07T12:00:03Z" />
          </testsuite>
        </testsuites>
        """.write(to: url, atomically: true, encoding: .utf8)
        let report = try NextestReport.read(url)
        let modules = report.modules
        #expect(report.duration == 30000)
        #expect(modules.map { $0["duration"] as? Int } == [10000, 11000, 5000])
        #expect(modules.allSatisfy { $0["execution_mode"] as? String == "parallel" })
        let suites = try #require(modules[0]["test_suites"] as? [[String: Any]])
        #expect(suites[0]["duration"] as? Int == 10000)
        let cases = try #require(modules[1]["test_cases"] as? [[String: Any]])
        #expect(cases[0]["duration"] as? Int == 2000)
    }

    @Test(.inTemporaryDirectory) func doesNotCalibrateConcurrencyWithoutCompleteTimestamps() async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let url = URL(fileURLWithPath: directory.appending(component: "unmeasured.xml").pathString)
        try """
        <testsuites time="10"><testsuite name="store::lib">
          <testcase name="one" time="3" timestamp="2026-10-07T12:00:00Z" />
          <testcase name="two" time="3" />
        </testsuite></testsuites>
        """.write(to: url, atomically: true, encoding: .utf8)
        let report = try NextestReport.read(url)
        #expect(report.modules[0]["duration"] as? Int == 6000)
        #expect(report.modules[0]["execution_mode"] == nil)
    }

    @Test(.inTemporaryDirectory) func rejectsEntitiesAndMalformedReports() async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let url = URL(fileURLWithPath: directory.appending(component: "report.xml").pathString)
        try "<!DOCTYPE x [<!ENTITY secret SYSTEM 'file:///etc/passwd'>]><x>&secret;</x>".write(
            to: url,
            atomically: true,
            encoding: .utf8
        )
        #expect(throws: (any Error).self) { try NextestReport.read(url) }
        try "<testsuites><testsuite>".write(to: url, atomically: true, encoding: .utf8)
        #expect(throws: (any Error).self) { try NextestReport.read(url) }
    }

    @Test func parsesInventoryWithoutArtifactIdentities() throws {
        let data = Data("""
        {"rust-suites":{"hash-does-not-matter":{"binary-id":"parser::integration","testcases":{
        "tests::enabled":{"ignored":false,"filter-match":{"status":"matches"}},
        "ignored":{"ignored":true,"filter-match":{"status":"mismatch"}}
        }}}}
        """.utf8)
        let inventory = try JSONDecoder().decode(NextestInventory.self, from: data)
        #expect(inventory.modules == ["parser::integration"])
        #expect(inventory.enumeration.count == 2)
    }
}

/// Answers the reporting's `git rev-parse HEAD --abbrev-ref HEAD` with a commit and the given branch, `HEAD` when detached.
private struct GitRevisionRunner: CommandRunning {
    let branch: String
    func run(
        arguments: [String],
        environment _: [String: String],
        workingDirectory _: AbsolutePath?
    ) -> AsyncThrowingStream<ProcessEvent, any Error> {
        AsyncThrowingStream { continuation in
            if arguments.contains("rev-parse") {
                continuation.yield(.standardOutput(Array("0123abcd\n\(branch)\n".utf8)))
            }
            continuation.finish()
        }
    }
}
