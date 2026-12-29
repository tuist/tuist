import ArgumentParser
import Foundation
import TuistEnvKey

public struct LogoutCommand: AsyncParsableCommand {
    public init() {}

    public static var configuration: CommandConfiguration {
        CommandConfiguration(
            commandName: "logout",
            _superCommandName: "auth",
            abstract: "Remove the stored Tuist authentication session for the server."
        )
    }

    @Option(
        name: .shortAndLong,
        help: "The path to the directory or a subdirectory of the project.",
        completion: .directory,
        envKey: .logoutPath
    )
    var path: String?

    @Option(
        name: .long,
        help: "The URL of the server."
    )
    var url: String?

    public func run() async throws {
        try await LogoutService().logout(
            directory: path,
            serverURL: url
        )
    }
}
