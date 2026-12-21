import Noora
import TuistConfigLoader
import TuistServer

struct BuildReleaseCommandService {
    private let recordBuildReleaseService: RecordBuildReleaseServicing
    private let serverEnvironmentService: ServerEnvironmentServicing
    private let configLoader: ConfigLoading

    init(
        recordBuildReleaseService: RecordBuildReleaseServicing = RecordBuildReleaseService(),
        serverEnvironmentService: ServerEnvironmentServicing = ServerEnvironmentService(),
        configLoader: ConfigLoading = ConfigLoader()
    ) {
        self.recordBuildReleaseService = recordBuildReleaseService
        self.serverEnvironmentService = serverEnvironmentService
        self.configLoader = configLoader
    }

    func run(
        fullHandle: String?,
        path: String?,
        buildId: String,
        version: String,
        channel: String?,
        releasedAt: String?,
        json: Bool
    ) async throws {
        let context = try await BuildRunsContext.resolve(
            fullHandle: fullHandle,
            path: path,
            configLoader: configLoader,
            serverEnvironmentService: serverEnvironmentService
        )
        let release = try await recordBuildReleaseService.recordBuildRelease(
            fullHandle: context.fullHandle,
            serverURL: context.serverURL,
            buildId: buildId,
            version: version,
            channel: channel,
            releasedAt: releasedAt
        )
        if json {
            try Noora.current.json(release)
            return
        }
        Noora.current.passthrough(
            "Recorded release \(release.version) for \(release.build_system) build \(release.build_id) on \(release.channel) at \(release.released_at)."
        )
    }
}
