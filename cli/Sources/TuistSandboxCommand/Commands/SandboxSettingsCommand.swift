import ArgumentParser
import Foundation
import TuistNooraExtension

/// The account's sandbox settings, such as the per-member limit on running sandboxes.
public struct SandboxSettingsCommand: AsyncParsableCommand {
    public init() {}

    public static let configuration = CommandConfiguration(
        commandName: "settings",
        abstract: "Show or change the account's sandbox settings.",
        subcommands: [SandboxSettingsShowCommand.self, SandboxSettingsUpdateCommand.self],
        defaultSubcommand: SandboxSettingsShowCommand.self
    )
}

struct SandboxSettingsShowCommand: AsyncParsableCommand, NooraReadyCommand {
    static let configuration = CommandConfiguration(
        commandName: "show",
        abstract: "Show the account's sandbox settings."
    )

    @OptionGroup var options: SandboxOptions

    var jsonThroughNoora: Bool { true }

    func run() async throws {
        try await SandboxCommandService().showSettings(options: options.values)
    }
}

struct SandboxSettingsUpdateCommand: AsyncParsableCommand, NooraReadyCommand {
    enum Toggle: String, ExpressibleByArgument, CaseIterable {
        case on, off
    }

    static let configuration = CommandConfiguration(
        commandName: "update",
        abstract: "Change the account's sandbox settings. Requires an account admin.",
        discussion: """
        Only the options given change. For example, `--member-limit on --running-per-member 2` lets each member \
        run at most two sandboxes at once, Linux and macOS together; paused sandboxes don't count. \
        `--creator-only on` lets only a sandbox's creator run commands in it, reach its files and ports or use its \
        devices; members and admins still list, pause and delete every sandbox.
        """
    )

    @OptionGroup var options: SandboxOptions

    @Option(name: .long, help: "Turn the per-member limit on running sandboxes on or off.")
    var memberLimit: Toggle?

    @Option(name: .long, help: "How many sandboxes each member may run at once while the limit is on.")
    var runningPerMember: Int?

    @Option(name: .long, help: "Limit running commands in a sandbox, and reaching its files, ports and devices, to its creator.")
    var creatorOnly: Toggle?

    var jsonThroughNoora: Bool { true }

    func validate() throws {
        guard memberLimit != nil || runningPerMember != nil || creatorOnly != nil else {
            throw ValidationError("Pass --member-limit, --running-per-member, --creator-only or a combination of them.")
        }
        if let runningPerMember, runningPerMember < 1 {
            throw ValidationError("--running-per-member must be at least 1.")
        }
    }

    func run() async throws {
        try await SandboxCommandService().updateSettings(
            options: options.values,
            memberLimitEnabled: memberLimit.map { $0 == .on },
            runningPerMember: runningPerMember,
            creatorOnlyAccess: creatorOnly.map { $0 == .on }
        )
    }
}
