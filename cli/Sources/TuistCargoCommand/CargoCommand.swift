import ArgumentParser
import Foundation
import TuistAlert
import TuistProcess

public struct CargoCommand: AsyncParsableCommand {
    public init() {}

    public static let configuration = CommandConfiguration(
        commandName: "cargo",
        abstract: "Run Cargo with Tuist build and test insights.",
        discussion: "Cargo arguments are forwarded unchanged except Tuist shard options. Use 'test --no-run --shard-max N' to plan target-level shards, then set TUIST_SHARD_INDEX and TUIST_SHARD_PLAN_ID for 'test'. '--no-selective-testing' runs every test of a 'test' or 'nextest' run, or of a shard plan when given to the planning command. Plain tests apply mute/skip quarantine; TUIST_TEST_SKIP_QUARANTINE=1 disables it. With '[test_insights.coverage] upload = true' in tuist.toml (or '[workspace.metadata.tuist.test_insights.coverage]' in Cargo.toml), test runs report code coverage; once every test job of a commit has finished, 'coverage-complete [--commit <sha>]', an alias of 'tuist coverage complete', marks the commit's coverage complete."
    )

    private static let testBuildHelp = """
    OVERVIEW: Legacy archive-based Cargo shard planning.

    USAGE: tuist cargo [+toolchain] test-build [Cargo build options] [shard options]

    This compatibility command requires a separately installed archive runner.
    For native Cargo sharding, use:
      tuist cargo test --no-run --shard-max N
    Then set TUIST_SHARD_INDEX and TUIST_SHARD_PLAN_ID for tuist cargo test.

    SHARD OPTIONS:
      --shard-total <count>              Create exactly this many shards.
      --shard-min <count>                Minimum number of shards.
      --shard-max <count>                Maximum number of shards.
      --shard-max-duration <milliseconds> Target maximum duration per shard.

    Counts must be positive. Set TUIST_PROJECT or configure a project in tuist.toml or
    Cargo.toml's [workspace.metadata.tuist].
    Set TUIST_SHARD_REFERENCE to associate the plan with subsequent workers.
    Remaining arguments are forwarded to the archive build command.

    """

    @Argument(parsing: .unconditionalRemaining, help: "Cargo arguments, including the subcommand.")
    var arguments: [String] = []

    public static func delegatedArguments(in arguments: [String]) -> [String]? {
        let command = arguments.dropFirst().drop(while: { ["--verbose", "--quiet"].contains($0) })
        guard command.first == configuration.commandName else { return nil }
        return Array(command.dropFirst())
    }

    /// `tuist cargo coverage-complete` predates `tuist coverage complete` on Linux and stays as its alias: the command
    /// line that runs `tuist coverage complete` instead, or `nil` for any other command. Cargo setups name their project
    /// with `TUIST_PROJECT`, which the alias passes on as `--full-handle` unless the caller passed one. `--cargo-alias`
    /// makes the command's output name the alias.
    public static func coverageCompleteArguments(in arguments: [String], environment: [String: String]) -> [String]? {
        guard let cargoArguments = delegatedArguments(in: arguments), cargoArguments.first == "coverage-complete" else {
            return nil
        }
        let options = Array(cargoArguments.dropFirst())
        let namesProject = options.contains { $0 == "--full-handle" || $0.hasPrefix("--full-handle=") }
        let project = namesProject ? nil : environment["TUIST_PROJECT"].flatMap { $0.isEmpty ? nil : $0 }
        return Array(arguments.dropLast(cargoArguments.count + 1)) + ["coverage", "complete", "--cargo-alias"]
            + (project.map { ["--full-handle", $0] } ?? []) + options
    }

    /// The names of the links `CargoProcess.installLink` gives Tuist for the programs Cargo starts, and the hook each
    /// one runs. Like nextest, which starts its own executable rather than a shell, so what Cargo sets reaches them.
    static let links: [String: String] = [
        "tuist-cargo-rustc": "__compiler",
        "tuist-cargo-test-runner": "__test",
        CargoTestRunner.rustdocLinkName: CargoTestRunner.rustdocHook,
        CargoCoverage.runnerName: CargoCoverage.recordHook,
    ]

    /// Tells the module it runs in Tuist's executable, so it can give Cargo links to it (`links`). Only Tuist's entry
    /// point calls it, before anything else.
    public static func runsInTuistExecutable() {
        CargoProcess.startsLinks = true
    }

    /// The hook command line of a Tuist started through one of its links (`links`), or `nil` for any other start.
    public static func hookArguments(in arguments: [String]) -> [String]? {
        guard let name = arguments.first.map({ URL(fileURLWithPath: $0).lastPathComponent }), let hook = links[name]
        else { return nil }
        return [hook] + arguments.dropFirst()
    }

    /// Runs a per-compiler hook (`__compiler`, `__native`, `__script`) or the test runner (`__test`) without
    /// ArgumentParser: Cargo starts one for every compiler process and test binary, and parsing a command looks up
    /// protocol conformances across the whole binary.
    public static func runHook(_ arguments: [String]) async -> Int32 {
        if arguments.first == "__test" { return CargoTestRunner.run(Array(arguments.dropFirst())) }
        if arguments.first == CargoTestRunner.rustdocHook { CargoTestRunner.rustdoc(Array(arguments.dropFirst())) }
        if arguments.first == CargoCoverage.recordHook { CargoCoverage.record(Array(arguments.dropFirst())) }
        do {
            try await CargoCommandService().run(arguments: arguments)
            return 0
        } catch let CommandError.terminated(code, _, _) {
            return code
        } catch let CommandError.signalled(signal, _) {
            return 128 + signal
        } catch {
            FileHandle.standardError.write(Data("Error: \(error)\n".utf8))
            return 1
        }
    }

    public func run() async throws {
        if CargoInvocation(arguments).command == "test-build",
           arguments.prefix(while: { $0 != "--" }).contains(where: { $0 == "--help" || $0 == "-h" })
        {
            FileHandle.standardOutput.write(Data(Self.testBuildHelp.utf8))
            return
        }
        let hook = ["__compiler", "__native", "__script", "__test"].contains(arguments.first ?? "")
        // `tuist cargo` skips the CLI's completion output, which prints collected warnings; stdout is Cargo's.
        defer {
            if !hook {
                for warning in AlertController.current.warnings() {
                    FileHandle.standardError.write(Data("warning: Tuist: \(warning.message.plain())\n".utf8))
                }
            }
        }
        do {
            try await CargoCommandService().run(arguments: arguments)
        } catch let CommandError.terminated(code, stderr, _) {
            if !hook, !stderr.isEmpty {
                FileHandle.standardError.write(Data(stderr.utf8))
            }
            throw ExitCode(code)
        } catch let CommandError.signalled(signal, _) {
            throw ExitCode(128 + signal)
        }
    }
}
