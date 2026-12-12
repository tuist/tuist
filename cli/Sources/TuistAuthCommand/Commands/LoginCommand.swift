import ArgumentParser
import Foundation

public struct LoginCommand: AsyncParsableCommand {
    public init() {}

    public static var configuration: CommandConfiguration {
        CommandConfiguration(
            commandName: "login",
            _superCommandName: "auth",
            abstract: "Authenticate with the Tuist server and store credentials locally.",
            discussion: """
            Opens a browser to complete interactive device-code login. In CI, Amp orbs, or when \
            TUIST_OIDC_TOKEN is set, authenticates non-interactively via OIDC. Pass both --email \
            and --password for email/password authentication, or set TUIST_TOKEN to authenticate \
            without storing a session.
            """
        )
    }

    @Option(
        help: "Email to authenticate with."
    )
    var email: String?

    @Option(
        help: "Password to authenticate with."
    )
    var password: String?

    @Option(
        name: .long,
        help: "The URL of the server."
    )
    var url: String?

    public func run() async throws {
        try await LoginCommandService().run(
            email: email,
            password: password,
            serverURL: url
        )
    }
}
