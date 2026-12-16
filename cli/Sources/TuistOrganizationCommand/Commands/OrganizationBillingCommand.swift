import ArgumentParser
import Foundation
import TuistEnvKey

public struct OrganizationBillingCommand: AsyncParsableCommand {
    public init() {}
    public static var configuration: CommandConfiguration {
        CommandConfiguration(
            commandName: "billing",
            _superCommandName: "organization",
            abstract: "Open the billing dashboard for the specified organization (prints the URL in non-interactive environments or with --json)."
        )
    }

    @Argument(
        help: "The name of the organization to show billing dashboard for.",
        envKey: .organizationBillingOrganizationName
    )
    var organizationName: String

    @Flag(
        help: "Output the billing dashboard URL in JSON format without opening the browser."
    )
    var json: Bool = false

    @Option(
        name: .shortAndLong,
        help: "The path to the directory or a subdirectory of the project.",
        completion: .directory,
        envKey: .organizationBillingPath
    )
    var path: String?

    public func run() async throws {
        try await OrganizationBillingService().run(
            organizationName: organizationName,
            json: json,
            directory: path
        )
    }
}
