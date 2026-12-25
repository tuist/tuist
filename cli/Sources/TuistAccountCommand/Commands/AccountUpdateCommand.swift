import ArgumentParser
import Path

public struct AccountUpdateCommand: AsyncParsableCommand {
    public init() {}
    public static var configuration: CommandConfiguration {
        CommandConfiguration(
            commandName: "update",
            _superCommandName: "account",
            abstract: "Update an account's handle and refresh the local authentication token."
        )
    }

    @Argument(
        help: "The account handle to update. Required if your session has no default account."
    )
    var accountHandle: String?

    @Option(
        help: "The new handle."
    )
    var handle: String

    @Option(
        name: .shortAndLong,
        help: "The path to the directory or a subdirectory of the project.",
        completion: .directory
    )
    var path: String?

    public func run() async throws {
        try await AccountUpdateService().run(
            accountHandle: accountHandle,
            handle: handle,
            directory: path
        )
    }
}
