import ArgumentParser
import Foundation

public struct RunnerCommand: AsyncParsableCommand {
    public init() {}

    public static var configuration: CommandConfiguration {
        CommandConfiguration(
            commandName: "runner",
            abstract: "Interact with Tuist runners.",
            subcommands: [
                RunnerSSHCommand.self,
                RunnerVNCCommand.self,
                RunnerVolumeCommand.self,
                RunnerProfileCommand.self,
                RunnerImageCommand.self,
                RunnerJobCommand.self,
                RunnerSecretCommand.self,
            ]
        )
    }
}
