import Foundation
import Noora
import TuistServer

extension SandboxCommandService {
    func listEnvironments(options: SandboxOptions.Values) async throws {
        let (accountHandle, serverURL) = try await resolve(options)
        let environments = try await agentEnvironmentsService.listAgentEnvironments(
            accountHandle: accountHandle,
            serverURL: serverURL
        )
        if options.json {
            try Noora.current.json(["agent_environments": environments])
            return
        }
        guard !environments.isEmpty else {
            Noora.current.passthrough("The account has no agent environments. Connect one in the dashboard's Integrations.\n")
            return
        }
        let rows = environments.map { environment in
            [
                String(environment.id),
                environment.name ?? "–",
                environment.kind ?? "–",
                environment.platform,
                environment.accountImageID ?? "Tuist image",
            ]
        }
        try await Noora.current.paginatedTable(
            headers: ["ID", "Name", "Kind", "Platform", "Image"],
            pageSize: rows.count,
            totalPages: 1,
            startPage: 0,
            loadPage: { _ in rows }
        )
    }

    /// Sets the image a Linux environment's sessions boot: an account image's ID, or nil for the Tuist image.
    func setEnvironmentImage(options: SandboxOptions.Values, environmentID: Int, imageID: String?) async throws {
        let (accountHandle, serverURL) = try await resolve(options)
        let environment = try await agentEnvironmentsService.setAgentEnvironmentImage(
            accountHandle: accountHandle,
            serverURL: serverURL,
            agentEnvironmentID: environmentID,
            // The server reads an empty ID as no image: the generated client can't send null.
            accountImageID: imageID ?? ""
        )
        if options.json {
            try Noora.current.json(environment)
            return
        }
        let name = environment.name ?? String(environment.id)
        let image = environment.accountImageID.map { "image \($0)" } ?? "the Tuist image"
        Noora.current.success(
            .alert(
                "Environment \(name) now boots \(image).",
                takeaways: ["New sessions boot it; sessions that already have a sandbox keep theirs"]
            )
        )
    }
}
