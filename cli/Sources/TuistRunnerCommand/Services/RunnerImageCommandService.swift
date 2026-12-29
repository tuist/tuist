import Foundation
import Noora
import TuistConfigLoader
import TuistEnvironment
import TuistHTTP
import TuistNooraExtension
import TuistServer

enum RunnerImageOutput {
    static func row(_ image: ServerAccountImage) -> [String] {
        [image.name, image.id, image.state]
    }

    /// `docker.io/library/ubuntu@sha256:<64 hex>` as the repository and a short digest; `--json` keeps the full source.
    static func shortSource(_ source: String) -> String {
        guard let range = source.range(of: "@sha256:") else { return source }
        return "\(source[..<range.lowerBound])@\(source[range.upperBound...].prefix(12))"
    }

    /// What an update builds: its source, or its Dockerfile before that has pushed one.
    static func updateTarget(_ source: String?) -> String {
        source ?? "its Dockerfile"
    }

    static func details(_ image: ServerAccountImage) -> String {
        var lines = [
            "Image".bold(),
            "ID: \(image.id)",
            "Name: \(image.name)",
            "Source: \(image.source ?? "not built yet")",
            "Platform: \(image.target_platform)",
            "State: \(image.state)",
        ]
        if image.dockerfile != nil { lines.insert("Built from: a Dockerfile", at: 4) }
        if let template = image.sandbox_template { lines.append("Sandbox template: \(template)") }
        if let error = image.build_error { lines.append("Build error: \(error)") }
        if let message = image.build_message { lines.append("Build message: \(message)") }
        if let pending = image.pending_update {
            lines.append("Pending update: \(updateTarget(pending.source)) (\(pending.state))")
            if let reason = pending.build_message ?? pending.build_error { lines.append("Update error: \(reason)") }
        }
        lines.append("Used by: \(usedBy(image.used_by))")
        lines.append("Updated: \(Formatters.formatDate(image.updated_at))")
        return lines.joined(separator: "\n")
    }

    /// The runner profiles and agent environments that run the image, which keep it from being deleted.
    static func usedBy(_ references: [ServerAccountImage.used_byPayloadPayload]) -> String {
        guard !references.isEmpty else { return "nothing" }
        return references.map { reference in
            switch reference.kind {
            case "runner_profile": "runner profile \(reference.name)"
            case "agent_environment": "agent environment \(reference.name) (\(reference.id))"
            default: "\(reference.kind) \(reference.name)"
            }
        }
        .joined(separator: ", ")
    }
}

enum RunnerImageError: LocalizedError, Equatable {
    case buildFailed(name: String, reason: String?)
    case updateFailed(name: String, source: String, reason: String?)

    var errorDescription: String? {
        switch self {
        case let .buildFailed(name, reason):
            return "The build of image \(name) failed: \(reason ?? "no reason was reported")."
        case let .updateFailed(name, source, reason):
            return "The update of image \(name) to \(source) failed, and it still runs its current source: \(reason ?? "no reason was reported")."
        }
    }
}

protocol RunnerImageListCommandServicing {
    func run(account: String?, path: String?, json: Bool) async throws
}

struct RunnerImageListCommandService: RunnerImageListCommandServicing {
    private let configLoader: ConfigLoading
    private let serverEnvironmentService: ServerEnvironmentServicing
    private let fullHandleService: FullHandleServicing
    private let listAccountImagesService: ListAccountImagesServicing

    init(
        configLoader: ConfigLoading = ConfigLoader(),
        serverEnvironmentService: ServerEnvironmentServicing = ServerEnvironmentService(),
        fullHandleService: FullHandleServicing = FullHandleService(),
        listAccountImagesService: ListAccountImagesServicing = ListAccountImagesService()
    ) {
        self.configLoader = configLoader
        self.serverEnvironmentService = serverEnvironmentService
        self.fullHandleService = fullHandleService
        self.listAccountImagesService = listAccountImagesService
    }

    func run(account: String?, path: String?, json: Bool) async throws {
        let (accountHandle, serverURL) = try await RunnerAccount.resolve(
            account: account,
            path: path,
            configLoader: configLoader,
            serverEnvironmentService: serverEnvironmentService,
            fullHandleService: fullHandleService
        )
        let images = try await listAccountImagesService.listAccountImages(accountHandle: accountHandle, serverURL: serverURL)
        if json {
            try Noora.current.json(["images": images])
            return
        }
        guard !images.isEmpty else {
            Noora.current.passthrough("No images found.\n")
            return
        }
        let rows = images.map(RunnerImageOutput.row)
        try await Noora.current.paginatedTable(
            headers: ["Name", "ID", "State"],
            pageSize: rows.count,
            totalPages: 1,
            startPage: 0,
            loadPage: { _ in rows }
        )
    }
}

protocol RunnerImageShowCommandServicing {
    func run(imageID: String, account: String?, path: String?, json: Bool) async throws
}

struct RunnerImageShowCommandService: RunnerImageShowCommandServicing {
    private let configLoader: ConfigLoading
    private let serverEnvironmentService: ServerEnvironmentServicing
    private let fullHandleService: FullHandleServicing
    private let getAccountImageService: GetAccountImageServicing

    init(
        configLoader: ConfigLoading = ConfigLoader(),
        serverEnvironmentService: ServerEnvironmentServicing = ServerEnvironmentService(),
        fullHandleService: FullHandleServicing = FullHandleService(),
        getAccountImageService: GetAccountImageServicing = GetAccountImageService()
    ) {
        self.configLoader = configLoader
        self.serverEnvironmentService = serverEnvironmentService
        self.fullHandleService = fullHandleService
        self.getAccountImageService = getAccountImageService
    }

    func run(imageID: String, account: String?, path: String?, json: Bool) async throws {
        let (accountHandle, serverURL) = try await RunnerAccount.resolve(
            account: account,
            path: path,
            configLoader: configLoader,
            serverEnvironmentService: serverEnvironmentService,
            fullHandleService: fullHandleService
        )
        let image = try await getAccountImageService.getAccountImage(
            accountHandle: accountHandle,
            serverURL: serverURL,
            imageID: imageID
        )
        if json {
            try Noora.current.json(image)
        } else {
            Noora.current.passthrough("\(RunnerImageOutput.details(image))\n")
        }
    }
}

protocol RunnerImageRegisterCommandServicing {
    func run(name: String, source: String?, dockerfile: String?, account: String?, path: String?, json: Bool) async throws
}

struct RunnerImageRegisterCommandService: RunnerImageRegisterCommandServicing {
    private let configLoader: ConfigLoading
    private let serverEnvironmentService: ServerEnvironmentServicing
    private let fullHandleService: FullHandleServicing
    private let registerAccountImageService: RegisterAccountImageServicing

    init(
        configLoader: ConfigLoading = ConfigLoader(),
        serverEnvironmentService: ServerEnvironmentServicing = ServerEnvironmentService(),
        fullHandleService: FullHandleServicing = FullHandleService(),
        registerAccountImageService: RegisterAccountImageServicing = RegisterAccountImageService()
    ) {
        self.configLoader = configLoader
        self.serverEnvironmentService = serverEnvironmentService
        self.fullHandleService = fullHandleService
        self.registerAccountImageService = registerAccountImageService
    }

    func run(name: String, source: String?, dockerfile: String?, account: String?, path: String?, json: Bool) async throws {
        let (accountHandle, serverURL) = try await RunnerAccount.resolve(
            account: account,
            path: path,
            configLoader: configLoader,
            serverEnvironmentService: serverEnvironmentService,
            fullHandleService: fullHandleService
        )
        let image = try await registerAccountImageService.registerAccountImage(
            accountHandle: accountHandle,
            serverURL: serverURL,
            name: name,
            source: source,
            dockerfile: dockerfile
        )
        if json {
            try Noora.current.json(image)
            return
        }
        Noora.current.success(
            .alert(
                "Image \(image.name) registered with ID \(image.id).",
                takeaways: ["Build it with \(.command("tuist runner image build \(image.id) --wait"))"]
            )
        )
    }
}

protocol RunnerImageBuildCommandServicing {
    func run(imageID: String, wait: Bool, account: String?, path: String?, json: Bool) async throws
}

struct RunnerImageBuildCommandService: RunnerImageBuildCommandServicing {
    private let configLoader: ConfigLoading
    private let serverEnvironmentService: ServerEnvironmentServicing
    private let fullHandleService: FullHandleServicing
    private let buildAccountImageService: BuildAccountImageServicing
    private let getAccountImageService: GetAccountImageServicing
    private let pollInterval: TimeInterval
    private let sleep: @Sendable (TimeInterval) async throws -> Void

    init(
        configLoader: ConfigLoading = ConfigLoader(),
        serverEnvironmentService: ServerEnvironmentServicing = ServerEnvironmentService(),
        fullHandleService: FullHandleServicing = FullHandleService(),
        buildAccountImageService: BuildAccountImageServicing = BuildAccountImageService(),
        getAccountImageService: GetAccountImageServicing = GetAccountImageService(),
        pollInterval: TimeInterval = 10,
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }
    ) {
        self.configLoader = configLoader
        self.serverEnvironmentService = serverEnvironmentService
        self.fullHandleService = fullHandleService
        self.buildAccountImageService = buildAccountImageService
        self.getAccountImageService = getAccountImageService
        self.pollInterval = pollInterval
        self.sleep = sleep
    }

    func run(imageID: String, wait: Bool, account: String?, path: String?, json: Bool) async throws {
        let (accountHandle, serverURL) = try await RunnerAccount.resolve(
            account: account,
            path: path,
            configLoader: configLoader,
            serverEnvironmentService: serverEnvironmentService,
            fullHandleService: fullHandleService
        )
        var image = try await buildAccountImageService.buildAccountImage(
            accountHandle: accountHandle,
            serverURL: serverURL,
            imageID: imageID
        )
        if wait {
            image = try await waitForBuild(image, accountHandle: accountHandle, serverURL: serverURL, printsPhases: !json)
        }
        if json {
            try Noora.current.json(image)
            if image.state == "failed" {
                throw RunnerImageError.buildFailed(name: image.name, reason: image.build_message ?? image.build_error)
            }
            return
        }
        switch image.state {
        case "converted":
            Noora.current.success(
                .alert(
                    "Image \(image.name) is converted.",
                    takeaways: [
                        "Run a Linux profile's jobs on it with \(.command("tuist runner profile update <profile> --image \(image.id)"))",
                        "Start a Linux sandbox from template \(image.sandbox_template ?? "it")",
                    ]
                )
            )
        case "failed":
            if image.dockerfile != nil {
                Noora.current.passthrough("Its build output: tuist runner image logs \(image.id)\n")
            }
            throw RunnerImageError.buildFailed(name: image.name, reason: image.build_message ?? image.build_error)
        default:
            Noora.current.success(
                .alert(
                    "Image \(image.name) is \(image.state).",
                    takeaways: [
                        "Wait for it with \(.command("tuist runner image build \(image.id) --wait"))",
                        "Read its output with \(.command("tuist runner image logs \(image.id)"))",
                    ]
                )
            )
        }
    }

    /// Polls the image until its build ends, printing each phase it reaches.
    private func waitForBuild(
        _ image: ServerAccountImage,
        accountHandle: String,
        serverURL: URL,
        printsPhases: Bool
    ) async throws -> ServerAccountImage {
        var image = image
        var reported: String?
        while image.state == "queued" || image.state == "building" {
            if printsPhases, let phase = image.build_phase, phase != reported {
                Noora.current.passthrough("\(RunnerImagePhase.label(phase))…\n")
                reported = phase
            }
            try await sleep(pollInterval)
            image = try await getAccountImageService.getAccountImage(
                accountHandle: accountHandle,
                serverURL: serverURL,
                imageID: image.id
            )
        }
        return image
    }
}

enum RunnerImagePhase {
    static func label(_ phase: String) -> String {
        switch phase {
        case "queued": return "Queued"
        case "building": return "Building the Dockerfile"
        case "converting": return "Converting to a sandbox template"
        case "converted": return "Ready"
        case "failed": return "Failed"
        default: return phase
        }
    }
}

protocol RunnerImageBuildsCommandServicing {
    func run(imageID: String, account: String?, path: String?, json: Bool) async throws
}

struct RunnerImageBuildsCommandService: RunnerImageBuildsCommandServicing {
    private let configLoader: ConfigLoading
    private let serverEnvironmentService: ServerEnvironmentServicing
    private let fullHandleService: FullHandleServicing
    private let listAccountImageBuildsService: ListAccountImageBuildsServicing

    init(
        configLoader: ConfigLoading = ConfigLoader(),
        serverEnvironmentService: ServerEnvironmentServicing = ServerEnvironmentService(),
        fullHandleService: FullHandleServicing = FullHandleService(),
        listAccountImageBuildsService: ListAccountImageBuildsServicing = ListAccountImageBuildsService()
    ) {
        self.configLoader = configLoader
        self.serverEnvironmentService = serverEnvironmentService
        self.fullHandleService = fullHandleService
        self.listAccountImageBuildsService = listAccountImageBuildsService
    }

    func run(imageID: String, account: String?, path: String?, json: Bool) async throws {
        let (accountHandle, serverURL) = try await RunnerAccount.resolve(
            account: account,
            path: path,
            configLoader: configLoader,
            serverEnvironmentService: serverEnvironmentService,
            fullHandleService: fullHandleService
        )
        let builds = try await listAccountImageBuildsService.listAccountImageBuilds(
            accountHandle: accountHandle,
            serverURL: serverURL,
            imageID: imageID
        )
        if json {
            try Noora.current.json(builds)
            return
        }
        if builds.isEmpty {
            Noora.current.passthrough("The image has not been built yet.\n")
            return
        }
        // Three columns keep the full build ID, which `logs --build` takes, inside an 80-column terminal.
        let rows = builds.map { build in
            [
                build.build_id,
                build.state.rawValue == "converted" ? "Ready" : build.state.rawValue.capitalized,
                Formatters.formatDate(build.requested_at),
            ]
        }
        try await Noora.current.paginatedTable(
            headers: ["Build", "State", "Requested"],
            pageSize: rows.count,
            totalPages: 1,
            startPage: 0,
            loadPage: { _ in rows }
        )
    }
}

protocol RunnerImageLogsCommandServicing {
    func run(imageID: String, buildID: String?, account: String?, path: String?, json: Bool) async throws
}

struct RunnerImageLogsCommandService: RunnerImageLogsCommandServicing {
    private let configLoader: ConfigLoading
    private let serverEnvironmentService: ServerEnvironmentServicing
    private let fullHandleService: FullHandleServicing
    private let listAccountImageBuildsService: ListAccountImageBuildsServicing
    private let getAccountImageBuildService: GetAccountImageBuildServicing

    init(
        configLoader: ConfigLoading = ConfigLoader(),
        serverEnvironmentService: ServerEnvironmentServicing = ServerEnvironmentService(),
        fullHandleService: FullHandleServicing = FullHandleService(),
        listAccountImageBuildsService: ListAccountImageBuildsServicing = ListAccountImageBuildsService(),
        getAccountImageBuildService: GetAccountImageBuildServicing = GetAccountImageBuildService()
    ) {
        self.configLoader = configLoader
        self.serverEnvironmentService = serverEnvironmentService
        self.fullHandleService = fullHandleService
        self.listAccountImageBuildsService = listAccountImageBuildsService
        self.getAccountImageBuildService = getAccountImageBuildService
    }

    func run(imageID: String, buildID: String?, account: String?, path: String?, json: Bool) async throws {
        let (accountHandle, serverURL) = try await RunnerAccount.resolve(
            account: account,
            path: path,
            configLoader: configLoader,
            serverEnvironmentService: serverEnvironmentService,
            fullHandleService: fullHandleService
        )
        var buildID = buildID
        if buildID == nil {
            buildID = try await listAccountImageBuildsService.listAccountImageBuilds(
                accountHandle: accountHandle,
                serverURL: serverURL,
                imageID: imageID
            ).first?.build_id
        }
        guard let buildID else {
            Noora.current.passthrough("The image has not been built yet.\n")
            return
        }
        let build = try await getAccountImageBuildService.getAccountImageBuild(
            accountHandle: accountHandle,
            serverURL: serverURL,
            imageID: imageID,
            buildID: buildID
        )
        if json {
            try Noora.current.json(build)
            return
        }
        let kind = build.kind == .update ? "Update" : "Build"
        Noora.current.passthrough("\(kind) \(build.build_id): \(RunnerImagePhase.label(build.state.rawValue))\n\n")
        if let log = build.log, !log.isEmpty {
            Noora.current.passthrough("\(log.hasSuffix("\n") ? log : log + "\n")")
        } else {
            Noora.current.passthrough(
                "No build output. Images from a public source are only converted, and a Dockerfile build prints once it starts.\n"
            )
        }
    }
}

protocol RunnerImageDeleteCommandServicing {
    func run(imageID: String, account: String?, path: String?, json: Bool) async throws
}

struct RunnerImageDeleteCommandService: RunnerImageDeleteCommandServicing {
    private let configLoader: ConfigLoading
    private let serverEnvironmentService: ServerEnvironmentServicing
    private let fullHandleService: FullHandleServicing
    private let deleteAccountImageService: DeleteAccountImageServicing

    init(
        configLoader: ConfigLoading = ConfigLoader(),
        serverEnvironmentService: ServerEnvironmentServicing = ServerEnvironmentService(),
        fullHandleService: FullHandleServicing = FullHandleService(),
        deleteAccountImageService: DeleteAccountImageServicing = DeleteAccountImageService()
    ) {
        self.configLoader = configLoader
        self.serverEnvironmentService = serverEnvironmentService
        self.fullHandleService = fullHandleService
        self.deleteAccountImageService = deleteAccountImageService
    }

    func run(imageID: String, account: String?, path: String?, json: Bool) async throws {
        let (accountHandle, serverURL) = try await RunnerAccount.resolve(
            account: account,
            path: path,
            configLoader: configLoader,
            serverEnvironmentService: serverEnvironmentService,
            fullHandleService: fullHandleService
        )
        try await deleteAccountImageService.deleteAccountImage(
            accountHandle: accountHandle,
            serverURL: serverURL,
            imageID: imageID
        )
        if json {
            try Noora.current.json(["id": imageID])
        } else {
            Noora.current.success("Image \(imageID) deleted.")
        }
    }
}

protocol RunnerImageUpdateCommandServicing {
    func run(
        imageID: String,
        source: String?,
        dockerfile: String?,
        wait: Bool,
        account: String?,
        path: String?,
        json: Bool
    ) async throws
}

struct RunnerImageUpdateCommandService: RunnerImageUpdateCommandServicing {
    private let configLoader: ConfigLoading
    private let serverEnvironmentService: ServerEnvironmentServicing
    private let fullHandleService: FullHandleServicing
    private let updateAccountImageService: UpdateAccountImageServicing
    private let getAccountImageService: GetAccountImageServicing
    private let pollInterval: TimeInterval
    private let sleep: @Sendable (TimeInterval) async throws -> Void

    init(
        configLoader: ConfigLoading = ConfigLoader(),
        serverEnvironmentService: ServerEnvironmentServicing = ServerEnvironmentService(),
        fullHandleService: FullHandleServicing = FullHandleService(),
        updateAccountImageService: UpdateAccountImageServicing = UpdateAccountImageService(),
        getAccountImageService: GetAccountImageServicing = GetAccountImageService(),
        pollInterval: TimeInterval = 10,
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }
    ) {
        self.configLoader = configLoader
        self.serverEnvironmentService = serverEnvironmentService
        self.fullHandleService = fullHandleService
        self.updateAccountImageService = updateAccountImageService
        self.getAccountImageService = getAccountImageService
        self.pollInterval = pollInterval
        self.sleep = sleep
    }

    func run(
        imageID: String,
        source: String?,
        dockerfile: String?,
        wait: Bool,
        account: String?,
        path: String?,
        json: Bool
    ) async throws {
        let (accountHandle, serverURL) = try await RunnerAccount.resolve(
            account: account,
            path: path,
            configLoader: configLoader,
            serverEnvironmentService: serverEnvironmentService,
            fullHandleService: fullHandleService
        )
        var image = try await updateAccountImageService.updateAccountImage(
            accountHandle: accountHandle,
            serverURL: serverURL,
            imageID: imageID,
            source: source,
            dockerfile: dockerfile
        )
        if wait {
            // The update lands when the image no longer has it pending.
            while let pending = image.pending_update, pending.state != "failed" {
                try await sleep(pollInterval)
                image = try await getAccountImageService.getAccountImage(
                    accountHandle: accountHandle,
                    serverURL: serverURL,
                    imageID: imageID
                )
            }
        }
        if json {
            try Noora.current.json(image)
        }
        if let pending = image.pending_update, pending.state == "failed" {
            throw RunnerImageError.updateFailed(
                name: image.name,
                source: RunnerImageOutput.updateTarget(pending.source),
                reason: pending.build_message ?? pending.build_error
            )
        }
        if !json { Noora.current.success(Self.alert(image)) }
    }

    private static func alert(_ image: ServerAccountImage) -> SuccessAlert {
        if let pending = image.pending_update {
            return .alert(
                "Image \(image.name) is building \(RunnerImageOutput.updateTarget(pending.source)). It runs its current source until the update converts.",
                takeaways: ["Follow it with \(.command("tuist runner image show \(image.id)"))"]
            )
        }
        return .alert(
            "Image \(image.name) now runs \(image.source ?? "its new build").",
            takeaways: ["Runner profiles run it on their next job, and agent environments boot it on their next session"]
        )
    }
}

protocol RunnerImageVersionsCommandServicing {
    func run(imageID: String, account: String?, path: String?, json: Bool) async throws
}

struct RunnerImageVersionsCommandService: RunnerImageVersionsCommandServicing {
    private let configLoader: ConfigLoading
    private let serverEnvironmentService: ServerEnvironmentServicing
    private let fullHandleService: FullHandleServicing
    private let listAccountImageVersionsService: ListAccountImageVersionsServicing

    init(
        configLoader: ConfigLoading = ConfigLoader(),
        serverEnvironmentService: ServerEnvironmentServicing = ServerEnvironmentService(),
        fullHandleService: FullHandleServicing = FullHandleService(),
        listAccountImageVersionsService: ListAccountImageVersionsServicing = ListAccountImageVersionsService()
    ) {
        self.configLoader = configLoader
        self.serverEnvironmentService = serverEnvironmentService
        self.fullHandleService = fullHandleService
        self.listAccountImageVersionsService = listAccountImageVersionsService
    }

    func run(imageID: String, account: String?, path: String?, json: Bool) async throws {
        let (accountHandle, serverURL) = try await RunnerAccount.resolve(
            account: account,
            path: path,
            configLoader: configLoader,
            serverEnvironmentService: serverEnvironmentService,
            fullHandleService: fullHandleService
        )
        let versions = try await listAccountImageVersionsService.listAccountImageVersions(
            accountHandle: accountHandle,
            serverURL: serverURL,
            imageID: imageID
        )
        if json {
            try Noora.current.json(["versions": versions])
            return
        }
        guard !versions.isEmpty else {
            Noora.current.passthrough("The image has no versions yet. A successful build adds one.\n")
            return
        }
        let rows = versions.map { version in
            [
                RunnerImageOutput.shortSource(version.source),
                version.current ? "Current" : "Replaced",
                Formatters.formatDate(version.converted_at),
            ]
        }
        try await Noora.current.paginatedTable(
            headers: ["Source", "Status", "Converted"],
            pageSize: rows.count,
            totalPages: 1,
            startPage: 0,
            loadPage: { _ in rows }
        )
    }
}

protocol RunnerImageUsageCommandServicing {
    func run(imageID: String, days: Int, account: String?, path: String?, json: Bool) async throws
}

struct RunnerImageUsageCommandService: RunnerImageUsageCommandServicing {
    private let configLoader: ConfigLoading
    private let serverEnvironmentService: ServerEnvironmentServicing
    private let fullHandleService: FullHandleServicing
    private let getAccountImageUsageService: GetAccountImageUsageServicing

    init(
        configLoader: ConfigLoading = ConfigLoader(),
        serverEnvironmentService: ServerEnvironmentServicing = ServerEnvironmentService(),
        fullHandleService: FullHandleServicing = FullHandleService(),
        getAccountImageUsageService: GetAccountImageUsageServicing = GetAccountImageUsageService()
    ) {
        self.configLoader = configLoader
        self.serverEnvironmentService = serverEnvironmentService
        self.fullHandleService = fullHandleService
        self.getAccountImageUsageService = getAccountImageUsageService
    }

    func run(imageID: String, days: Int, account: String?, path: String?, json: Bool) async throws {
        let (accountHandle, serverURL) = try await RunnerAccount.resolve(
            account: account,
            path: path,
            configLoader: configLoader,
            serverEnvironmentService: serverEnvironmentService,
            fullHandleService: fullHandleService
        )
        let usage = try await getAccountImageUsageService.getAccountImageUsage(
            accountHandle: accountHandle,
            serverURL: serverURL,
            imageID: imageID,
            days: days
        )
        if json {
            try Noora.current.json(usage)
            return
        }
        let summary = [
            "Usage over the last \(usage.days) days (UTC)".bold(),
            "Runner jobs: \(usage.jobs)",
            "Sandboxes: \(usage.sandboxes)",
            "Last used: \(usage.last_used_at.map(Formatters.formatDate) ?? "Never")",
        ]
        Noora.current.passthrough("\(summary.joined(separator: "\n"))\n\n")
        let rows = usage.daily.map { [$0.date, String($0.jobs), String($0.sandboxes)] }
        try await Noora.current.paginatedTable(
            headers: ["Date", "Runner jobs", "Sandboxes"],
            pageSize: rows.count,
            totalPages: 1,
            startPage: 0,
            loadPage: { _ in rows }
        )
    }
}
