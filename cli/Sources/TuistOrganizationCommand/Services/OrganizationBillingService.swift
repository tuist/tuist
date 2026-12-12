import Foundation
import Path
import TuistConfigLoader
import TuistEncodable
import TuistEnvironment
import TuistLogging
import TuistOpener
import TuistServer

private struct OrganizationBillingJSONOutput: Encodable {
    let url: String
}

protocol OrganizationBillingServicing {
    func run(
        organizationName: String,
        json: Bool,
        directory: String?
    ) async throws
}

struct OrganizationBillingService: OrganizationBillingServicing {
    private let serverEnvironmentService: ServerEnvironmentServicing
    private let opener: Opening
    private let configLoader: ConfigLoading

    init(
        serverEnvironmentService: ServerEnvironmentServicing = ServerEnvironmentService(),
        opener: Opening = Opener(),
        configLoader: ConfigLoading = ConfigLoader()
    ) {
        self.serverEnvironmentService = serverEnvironmentService
        self.opener = opener
        self.configLoader = configLoader
    }

    func run(
        organizationName: String,
        json: Bool = false,
        directory: String?
    ) async throws {
        let directoryPath = try await Environment.current.pathRelativeToWorkingDirectory(directory)
        let config = try await configLoader.loadConfig(path: directoryPath)
        let serverURL = try serverEnvironmentService.url(configServerURL: config.url)
        let billingURL = serverURL
            .appendingPathComponent(organizationName)
            .appendingPathComponent("billing")

        if json {
            let encoded = try OrganizationBillingJSONOutput(url: billingURL.absoluteString).toJSON()
            Logger.current.info(.init(stringLiteral: encoded.toString(prettyPrint: true)), metadata: .json)
            return
        }

        if !Environment.current.isStandardOutputInteractive || Environment.current.isCI {
            Logger.current.info("\(billingURL.absoluteString)")
            return
        }

        try opener.open(url: billingURL)
    }
}
