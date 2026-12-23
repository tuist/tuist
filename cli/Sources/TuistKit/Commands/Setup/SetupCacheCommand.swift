import ArgumentParser
import Foundation
import TuistEnvKey

struct SetupCacheCommand: AsyncParsableCommand {
    static var configuration: CommandConfiguration {
        CommandConfiguration(
            commandName: "cache",
            _superCommandName: "setup",
            abstract: "Set up the Tuist Xcode cache"
        )
    }

    @Option(
        name: .shortAndLong,
        help: "The path to the directory or a subdirectory of the project.",
        completion: .directory
    )
    var path: String?

    @Flag(
        help: "Keep the cache service running, with the TUIST_TOKEN it was given, after a self-hosted GitHub Actions job ends. By default it stops with the job. Use it when later jobs rely on this setup without running it themselves.",
        envKey: .setupCacheKeepRunning
    )
    var keepRunning: Bool = false

    func run() async throws {
        try await SetupCacheCommandService().run(
            path: path,
            keepRunning: keepRunning
        )
    }
}
