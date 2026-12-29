import ArgumentParser

public struct SandboxCommand: AsyncParsableCommand {
    public init() {}

    public static var configuration: CommandConfiguration {
        CommandConfiguration(
            commandName: "sandbox",
            abstract: "Manage your account's Tuist sandboxes and run commands in them.",
            subcommands: [
                SandboxListCommand.self,
                SandboxShowCommand.self,
                SandboxAnalyticsCommand.self,
                SandboxUsageCommand.self,
                SandboxCreateCommand.self,
                SandboxExecCommand.self,
                SandboxSyncCommand.self,
                SandboxCopyCommand.self,
                SandboxScreenshotCommand.self,
                SandboxScreenCommand.self,
                SandboxPortForwardCommand.self,
                SandboxSSHConfigCommand.self,
                SandboxExposeCommand.self,
                SandboxPortsCommand.self,
                SandboxUnexposeCommand.self,
                SandboxPauseCommand.self,
                SandboxResumeCommand.self,
                SandboxExtendCommand.self,
                SandboxEgressCommand.self,
                SandboxArchiveCommand.self,
                SandboxDeleteCommand.self,
                SandboxPrebuildsCommand.self,
                SandboxSnapshotsCommand.self,
                SandboxSettingsCommand.self,
                SandboxEnvironmentCommand.self,
            ]
        )
    }
}
