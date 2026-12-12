import ArgumentParser
import Foundation
import TuistEnvKey

public struct WhoamiCommand: AsyncParsableCommand {
    public init() {}

    public static var configuration: CommandConfiguration {
        CommandConfiguration(
            commandName: "whoami",
            _superCommandName: "auth",
            abstract: "Display the handle of the currently authenticated user or account."
        )
    }

    @Option(
        name: .shortAndLong,
        help: "The path to the directory or a subdirectory of the project.",
        completion: .directory,
        envKey: .whoamiPath
    )
    var path: String?

    @Option(
        name: .long,
        help: "The URL of the server."
    )
    var url: String?

    @Flag(
        help: "The output in JSON format."
    )
    var json: Bool = false

    public func run() async throws {
        try await WhoamiService().run(
            directory: path,
            serverURL: url,
            json: json
        )
    }
}
