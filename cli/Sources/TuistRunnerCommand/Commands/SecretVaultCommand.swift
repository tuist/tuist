import ArgumentParser
import Foundation
import TuistServer

struct SecretVaultCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "vault",
        abstract: "Manage the vaults that hold the account's secrets.",
        subcommands: [
            SecretVaultCreateCommand.self,
            SecretVaultConnectCommand.self,
            SecretVaultDisconnectCommand.self,
            SecretVaultDeleteCommand.self,
        ]
    )
}

struct SecretVaultCreateCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "create",
        abstract: "Create an empty vault. Nothing receives its secrets until you connect it."
    )

    @Argument(help: "The vault's name, such as ios.")
    var name: String

    @OptionGroup var options: SecretOptions

    func run() async throws {
        try await SecretCommandService().createVault(name: name, account: options.account, path: options.path)
    }
}

struct SecretVaultDeleteCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "delete",
        abstract: "Delete a vault with all of its secrets."
    )

    @Argument(help: "The vault's name.")
    var name: String

    @Flag(name: .long, help: "Confirm deleting the vault.")
    var yes = false

    @OptionGroup var options: SecretOptions

    func validate() throws {
        guard yes else { throw ValidationError("Pass --yes to confirm deleting the vault.") }
    }

    func run() async throws {
        try await SecretCommandService().deleteVault(name: name, account: options.account, path: options.path)
    }
}

struct SecretVaultConnectCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "connect",
        abstract: "Let a project's remote builds or a repository's workflows receive all of a vault's secrets."
    )

    @Argument(help: "The vault's name.")
    var name: String

    @OptionGroup var target: SecretVaultTarget
    @OptionGroup var options: SecretOptions

    func run() async throws {
        try await SecretCommandService().connectVault(
            name: name,
            connection: target.connection,
            account: options.account,
            path: options.path
        )
    }
}

struct SecretVaultDisconnectCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "disconnect",
        abstract: "Stop a project's remote builds or a repository's workflows from receiving a vault's secrets."
    )

    @Argument(help: "The vault's name.")
    var name: String

    @OptionGroup var target: SecretVaultTarget
    @OptionGroup var options: SecretOptions

    func run() async throws {
        try await SecretCommandService().disconnectVault(
            name: name,
            connection: target.connection,
            account: options.account,
            path: options.path
        )
    }
}

struct SecretVaultTarget: ParsableArguments {
    @Option(name: .long, help: "The handle of the project whose remote builds to connect, such as app.")
    var project: String?

    @Flag(name: .long, help: "Connect the remote builds of all the account's projects, including later ones.")
    var allProjects = false

    @Option(name: .long, help: "The owner/name of the GitHub repository whose workflows to connect, such as acme/app.")
    var repository: String?

    var connection: ServerVaultConnection {
        if let repository { .workflows(repository: repository) } else { .remoteBuilds(project: project ?? "*") }
    }

    func validate() throws {
        guard [project != nil, allProjects, repository != nil].filter({ $0 }).count == 1 else {
            throw ValidationError("Pass one of --project, --all-projects and --repository.")
        }
    }
}
