import ArgumentParser
import TuistNooraExtension

/// Repository setups: the setup script that prepares the Macs created for a repository.
public struct SandboxSetupCommand: AsyncParsableCommand {
    public init() {}

    public static let configuration = CommandConfiguration(
        commandName: "setup",
        abstract: "Manage the setup scripts that prepare the Macs created for a repository.",
        discussion: """
        A Mac created for a repository (`tuist sandbox create --repository`, MCP create_sandbox, the Tuist Mac plugin) \
        boots from its ready snapshot: the default branch cloned to ~/work/<name>, the setup script run there and its \
        build products in place. Setting a script needs account administration.
        """,
        subcommands: [
            SandboxSetupListCommand.self,
            SandboxSetupShowCommand.self,
            SandboxSetupSetCommand.self,
            SandboxSetupDeleteCommand.self,
        ]
    )
}

struct SandboxSetupListCommand: AsyncParsableCommand, NooraReadyCommand {
    static let configuration = CommandConfiguration(commandName: "list", abstract: "List the account's repository setups.")

    @OptionGroup var options: SandboxOptions

    var jsonThroughNoora: Bool { true }

    func run() async throws {
        try await SandboxCommandService().listSetups(options: options.values)
    }
}

struct SandboxSetupShowCommand: AsyncParsableCommand, NooraReadyCommand {
    static let configuration = CommandConfiguration(commandName: "show", abstract: "Show a repository's setup script.")

    @OptionGroup var repository: SandboxRepository
    @OptionGroup var options: SandboxOptions

    var jsonThroughNoora: Bool { true }

    func run() async throws {
        try await SandboxCommandService().showSetup(options: options.values, repository: repository.repository)
    }
}

struct SandboxSetupSetCommand: AsyncParsableCommand, NooraReadyCommand {
    static let configuration = CommandConfiguration(
        commandName: "set",
        abstract: "Set a repository's setup script, which starts building its snapshot for the default Xcode."
    )

    @OptionGroup var repository: SandboxRepository
    @OptionGroup var options: SandboxOptions

    @Option(name: .long, help: "The setup script.")
    var script: String?

    @Option(name: .customLong("script-file"), help: "A file with the setup script, or - for stdin.", completion: .file())
    var scriptFile: String?

    var jsonThroughNoora: Bool { true }

    func validate() throws {
        guard (script == nil) != (scriptFile == nil) else {
            throw ValidationError("Pass the setup script with either --script or --script-file.")
        }
    }

    func run() async throws {
        try await SandboxCommandService().setSetup(
            options: options.values,
            repository: repository.repository,
            script: script,
            scriptFile: scriptFile
        )
    }
}

struct SandboxSetupDeleteCommand: AsyncParsableCommand, NooraReadyCommand {
    static let configuration = CommandConfiguration(
        commandName: "delete",
        abstract: "Delete a repository's setup and its snapshots. Its Macs then boot bare."
    )

    @OptionGroup var repository: SandboxRepository
    @OptionGroup var options: SandboxOptions

    @Flag(name: .long, help: "Confirm deleting the setup and its snapshots.")
    var yes = false

    var jsonThroughNoora: Bool { true }

    func validate() throws {
        guard yes else { throw ValidationError("Pass --yes to confirm deleting the setup and its snapshots.") }
    }

    func run() async throws {
        try await SandboxCommandService().deleteSetup(options: options.values, repository: repository.repository)
    }
}
