import ArgumentParser
import Foundation
import TuistEnvKey
import TuistNooraExtension
import TuistSupport

/// Tells the server that every test run gathering coverage for a commit has reported. Meant for
/// the last job of a CI pipeline, the one that depends on every test job: the commit's coverage
/// is then complete, it chains into its branch's trend, and the pull request's `tuist/coverage`
/// check, pending until now, gets its verdict.
public struct CoverageCompleteCommand: AsyncParsableCommand, NooraReadyCommand {
    public init() {}

    public static var configuration: CommandConfiguration {
        CommandConfiguration(
            commandName: "complete",
            _superCommandName: "coverage",
            abstract: "Signal that the coverage pipeline of a commit has finished, so its coverage is complete."
        )
    }

    @Option(
        name: .shortAndLong,
        help: "The path to the directory containing the Tuist project.",
        completion: .directory,
        envKey: .coverageCompletePath
    )
    var path: String?

    @Option(
        help: "The full handle of the project (account-handle/project-handle). Defaults to the one in the project's configuration.",
        envKey: .coverageCompleteFullHandle
    )
    var fullHandle: String?

    @Option(
        help: "The commit whose coverage pipeline finished. Defaults to the checkout's HEAD, or the commit the CI provider reports.",
        envKey: .coverageCompleteCommit
    )
    var commit: String?

    @Flag(help: "Print the commit's coverage as JSON.", envKey: .coverageCompleteJSON)
    var json: Bool = false

    /// Set by `tuist cargo coverage-complete`, which rewrites itself to this command, so its output names the alias.
    @Flag(name: .customLong("cargo-alias"), help: .hidden)
    var cargoAlias: Bool = false

    public var jsonThroughNoora: Bool = true

    public func run() async throws {
        try await CoverageCompleteCommandService(
            commandName: cargoAlias ? "tuist cargo coverage-complete" : "tuist coverage complete"
        ).run(
            path: path,
            fullHandle: fullHandle,
            commit: commit,
            json: json
        )
    }
}
