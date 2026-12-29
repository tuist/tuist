import ArgumentParser

public struct RunnerImageCommand: AsyncParsableCommand {
    public init() {}
    public static var configuration: CommandConfiguration {
        CommandConfiguration(
            commandName: "image",
            abstract: "Manage account images: digest-pinned OCI images that, once built, run Linux runner profiles' jobs and Linux sandboxes. Early access.",
            subcommands: [
                RunnerImageListCommand.self,
                RunnerImageShowCommand.self,
                RunnerImageRegisterCommand.self,
                RunnerImageBuildCommand.self,
                RunnerImageUpdateCommand.self,
                RunnerImageVersionsCommand.self,
                RunnerImageUsageCommand.self,
                RunnerImageBuildsCommand.self,
                RunnerImageLogsCommand.self,
                RunnerImageDeleteCommand.self,
            ]
        )
    }
}
