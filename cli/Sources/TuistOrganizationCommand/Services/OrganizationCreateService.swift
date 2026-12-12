import Foundation
import Path
import TuistConfigLoader
import TuistEncodable
import TuistEnvironment
import TuistLogging
import TuistServer

protocol OrganizationCreateServicing {
    func run(
        organizationName: String,
        json: Bool,
        directory: String?
    ) async throws
}

struct OrganizationCreateService: OrganizationCreateServicing {
    private let createOrganizationService: CreateOrganizationServicing
    private let serverEnvironmentService: ServerEnvironmentServicing
    private let configLoader: ConfigLoading

    init(
        createOrganizationService: CreateOrganizationServicing = CreateOrganizationService(),
        serverEnvironmentService: ServerEnvironmentServicing = ServerEnvironmentService(),
        configLoader: ConfigLoading = ConfigLoader()
    ) {
        self.createOrganizationService = createOrganizationService
        self.serverEnvironmentService = serverEnvironmentService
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

        let organization = try await createOrganizationService.createOrganization(
            name: organizationName,
            serverURL: serverURL
        )

        if json {
            let encoded = try organization.toJSON()
            Logger.current.info(.init(stringLiteral: encoded.toString(prettyPrint: true)), metadata: .json)
            return
        }

        Logger.current.info("Tuist organization \(organization.name) was successfully created 🎉")
    }
}
