import ArgumentParser
import Foundation
import TuistEnvKey

public struct SetupCommand: AsyncParsableCommand {
    public init() {}

    public static var configuration: CommandConfiguration {
        CommandConfiguration(
            commandName: "setup",
            abstract: "Set up and configure Tuist local services (Xcode cache proxy and insights daemon).",
            discussion: "Running `tuist setup` without a subcommand sets up both the Xcode cache proxy and the insights daemon, installing their LaunchAgents.",
            subcommands: [
                SetupCacheCommand.self,
                SetupInsightsCommand.self,
            ]
        )
    }

    public func run() async throws {
        try await SetupCacheCommandService().run(
            path: nil,
            keepRunning: EnvKey.setupCacheKeepRunning.envValue() ?? false
        )
        try await SetupInsightsCommandService().run()
    }
}
