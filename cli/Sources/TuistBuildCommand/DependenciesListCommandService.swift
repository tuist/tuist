import Noora
import TuistConfigLoader
import TuistNooraExtension
import TuistServer

struct DependenciesListCommandService {
    private let listDependenciesService: ListDependenciesServicing
    private let serverEnvironmentService: ServerEnvironmentServicing
    private let configLoader: ConfigLoading

    init(
        listDependenciesService: ListDependenciesServicing = ListDependenciesService(),
        serverEnvironmentService: ServerEnvironmentServicing = ServerEnvironmentService(),
        configLoader: ConfigLoading = ConfigLoader()
    ) {
        self.listDependenciesService = listDependenciesService
        self.serverEnvironmentService = serverEnvironmentService
        self.configLoader = configLoader
    }

    func run(fullHandle: String?, path: String?, buildSystem: String?, buildId: String, page: Int, json: Bool) async throws {
        let context = try await BuildRunsContext.resolve(
            fullHandle: fullHandle,
            path: path,
            configLoader: configLoader,
            serverEnvironmentService: serverEnvironmentService
        )
        let inventory = try await listDependenciesService.listDependencies(
            fullHandle: context.fullHandle,
            serverURL: context.serverURL,
            buildSystem: buildSystem == "struo" ? "once" : buildSystem,
            buildId: buildId,
            page: page
        )

        if json {
            try Noora.current.json(inventory)
            return
        }

        var lines = ["Dependency inventory for \(inventory.build_system) build \(inventory.build_id): \(inventory.status)"]
        for package in inventory.dependencies {
            let name = package.namespace.isEmpty ? package.name : "\(package.namespace)/\(package.name)"
            let revision = package.revision.isEmpty ? "" : " (\(package.revision))"
            lines.append("[\(package.scope)] \(name) \(package.version)\(revision)")
        }
        if inventory.has_more {
            lines.append("Use --page \(page + 1) to see more dependencies.")
        }
        Noora.current.passthrough("\(lines.joined(separator: "\n"))")
    }
}
