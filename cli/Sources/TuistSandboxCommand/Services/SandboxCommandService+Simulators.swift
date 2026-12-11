import Foundation
import Noora
import Path
import TuistEnvironment
import TuistServer

/// `tuist simulator`: cloud simulators on the account's Macs, driven by their ID through the simulator API, which
/// shares its contract with the MCP simulator tools (`server/lib/tuist/sandboxes/simulators.ex`).
extension SandboxCommandService {
    func listSimulators(options: SandboxOptions.Values) async throws {
        let (accountHandle, serverURL) = try await resolve(options)
        let simulators = try await simulatorsService.listSimulators(accountHandle: accountHandle, serverURL: serverURL)
        try output(simulators, options: options) { simulators in
            guard !simulators.isEmpty else { return "No simulators. Create one with `tuist simulator create --device <name>`." }
            return simulators.map(Self.simulatorLine).joined(separator: "\n")
        }
    }

    /// Boots a simulator and, with `previewID`, installs and launches that Preview on it.
    func createSimulator(options: SandboxOptions.Values, device: String, previewID: String? = nil) async throws {
        let (accountHandle, serverURL, previewID) = try await resolve(options, preview: previewID)
        let simulator = try await step("Booting a \(device) simulator...", done: "Simulator booted", options: options) {
            try await simulatorsService.createSimulator(accountHandle: accountHandle, serverURL: serverURL, device: device)
        }
        guard let previewID else {
            return try output(simulator, options: options) { "\(Self.simulatorLine($0))\n\(Self.exportHint($0))" }
        }
        let installed = try await step("Installing the Preview...", done: "App launched", options: options) {
            try await simulatorsService.installSimulatorApp(
                accountHandle: accountHandle,
                serverURL: serverURL,
                simulatorID: simulator.id,
                previewID: previewID,
                uploadID: nil,
                launch: true
            )
        }
        try output(SimulatorWithApp(simulator: simulator, appID: installed.app_id), options: options) {
            "\(Self.simulatorLine($0.simulator))\nLaunched \($0.appID).\n\(Self.exportHint($0.simulator))"
        }
    }

    /// Installs a Preview, or a local .app (or a zip holding one), on the simulator.
    func installSimulatorApp(
        options: SandboxOptions.Values,
        simulatorID: String,
        previewID: String?,
        localPath: String?,
        launch: Bool
    ) async throws {
        let (accountHandle, serverURL, previewID) = try await resolve(options, preview: previewID)
        let installed = try await step(
            launch ? "Installing and launching the app..." : "Installing the app...",
            done: launch ? "App launched" : "App installed",
            options: options
        ) {
            var uploadID: String?
            if let localPath {
                let path = try await Environment.current.pathRelativeToWorkingDirectory(localPath)
                uploadID = try await uploadApp(path, accountHandle: accountHandle, serverURL: serverURL, simulatorID: simulatorID)
            }
            return try await simulatorsService.installSimulatorApp(
                accountHandle: accountHandle,
                serverURL: serverURL,
                simulatorID: simulatorID,
                previewID: previewID,
                uploadID: uploadID,
                launch: launch
            )
        }
        try output(installed, options: options) { "\($0.launched ? "Launched" : "Installed") \($0.app_id)." }
    }

    /// A zip goes up as it is; an .app is packed into a gzipped tar first, as `tuist sandbox cp` packs directories.
    private func uploadApp(
        _ path: AbsolutePath,
        accountHandle: String,
        serverURL: URL,
        simulatorID: String
    ) async throws -> String {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path.pathString, isDirectory: &isDirectory) else {
            throw SandboxCommandError.stepFailed("Installing the app", "\(path.pathString) does not exist.")
        }
        if !isDirectory.boolValue, path.extension == "zip" {
            return try await simulatorsService.uploadSimulatorApp(
                accountHandle: accountHandle,
                serverURL: serverURL,
                simulatorID: simulatorID,
                file: path.url
            )
        }
        guard isDirectory.boolValue, path.extension == "app" else {
            throw SandboxCommandError.stepFailed(
                "Installing the app",
                "Pass a simulator .app, or a .zip holding one. An .ipa is a device build and does not run on a simulator."
            )
        }
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("tuist-simulator-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let archive = scratch.appendingPathComponent("app.tar.gz")
        try await commandRunner.run(
            arguments: ["tar", "-czf", archive.path, "-C", path.parentDirectory.pathString, path.basename],
            environment: ProcessInfo.processInfo.environment.merging(["COPYFILE_DISABLE": "1"]) { $1 }
        ).awaitCompletion()
        return try await simulatorsService.uploadSimulatorApp(
            accountHandle: accountHandle,
            serverURL: serverURL,
            simulatorID: simulatorID,
            file: archive
        )
    }

    func deleteSimulator(options: SandboxOptions.Values, simulatorID: String) async throws {
        let (accountHandle, serverURL) = try await resolve(options)
        try await simulatorsService.deleteSimulator(accountHandle: accountHandle, serverURL: serverURL, simulatorID: simulatorID)
        try output(SimulatorDeleted(id: simulatorID, deleted: true), options: options) { _ in
            "Deleted simulator \(simulatorID)."
        }
    }

    func sendSimulatorInput(
        options: SandboxOptions.Values,
        simulatorID: String,
        input: ServerSimulatorInput,
        done: String
    ) async throws {
        let (accountHandle, serverURL) = try await resolve(options)
        try await simulatorsService.sendSimulatorInput(
            accountHandle: accountHandle,
            serverURL: serverURL,
            simulatorID: simulatorID,
            input: input
        )
        try output(SimulatorInputSent(id: simulatorID, input: input.input.rawValue), options: options) { _ in done }
    }

    /// Prints the accessibility tree as JSON either way: its frames are what `tap` and `swipe` take.
    func describeSimulatorUI(options: SandboxOptions.Values, simulatorID: String) async throws {
        let (accountHandle, serverURL) = try await resolve(options)
        let ui = try await simulatorsService.getSimulatorUI(
            accountHandle: accountHandle,
            serverURL: serverURL,
            simulatorID: simulatorID
        )
        try Noora.current.json(ui)
    }

    func simulatorScreenshot(options: SandboxOptions.Values, simulatorID: String, localPath: String) async throws {
        let (accountHandle, serverURL) = try await resolve(options)
        let local = try await Environment.current.pathRelativeToWorkingDirectory(localPath)
        let screenshot = try await simulatorsService.getSimulatorScreenshot(
            accountHandle: accountHandle,
            serverURL: serverURL,
            simulatorID: simulatorID
        )
        try Data(screenshot.data.data).write(to: URL(fileURLWithPath: local.pathString))
        let saved = SimulatorScreenshotSaved(
            path: local.pathString,
            width: screenshot.width,
            height: screenshot.height,
            mimeType: screenshot.mime_type
        )
        try output(saved, options: options) { "Saved the screenshot (\($0.width)×\($0.height), \($0.mimeType)) to \($0.path)." }
    }

    func launchSimulatorApp(options: SandboxOptions.Values, simulatorID: String, appID: String) async throws {
        let (accountHandle, serverURL) = try await resolve(options)
        try await simulatorsService.launchSimulatorApp(
            accountHandle: accountHandle,
            serverURL: serverURL,
            simulatorID: simulatorID,
            appID: appID
        )
        try output(SimulatorAppLaunched(id: simulatorID, appID: appID), options: options) { "Launched \($0.appID)." }
    }

    func openSimulatorURL(options: SandboxOptions.Values, simulatorID: String, url: String) async throws {
        let (accountHandle, serverURL) = try await resolve(options)
        try await simulatorsService.openSimulatorURL(
            accountHandle: accountHandle,
            serverURL: serverURL,
            simulatorID: simulatorID,
            url: url
        )
        try output(SimulatorURLOpened(id: simulatorID, url: url), options: options) { "Opened \($0.url)." }
    }

    /// `--preview` takes a Preview's ID or, as `tuist run` does, its link
    /// (`https://tuist.dev/<account>/<project>/previews/<id>`), whose server and account then apply;
    /// `--account` still names the account.
    private func resolve(_ options: SandboxOptions.Values, preview: String?) async throws -> (String, URL, String?) {
        guard let preview, let link = URL(string: preview), let scheme = link.scheme, let host = link.host else {
            let (accountHandle, serverURL) = try await resolve(options)
            return (accountHandle, serverURL, preview)
        }
        guard link.pathComponents.count == 5, link.pathComponents[3] == "previews",
              let serverURL = URL(string: "\(scheme)://\(host)\(link.port.map { ":\($0)" } ?? "")")
        else { throw SandboxCommandError.invalidPreviewURL(preview) }
        return (options.account ?? link.pathComponents[1], serverURL, link.lastPathComponent)
    }

    private static func exportHint(_ simulator: ServerSimulator) -> String {
        "Run `export \(SimulatorID.environmentVariable)=\(simulator.id)` to leave the ID out of later commands."
    }

    private static func simulatorLine(_ simulator: ServerSimulator) -> String {
        let runtime = simulator.runtime.map { " (\($0))" } ?? ""
        return "\(simulator.id)  \(simulator.device_type)\(runtime)  \(simulator.state)  on sandbox \(simulator.sandbox_id)"
    }
}

private struct SimulatorDeleted: Codable {
    let id: String
    let deleted: Bool
}

private struct SimulatorInputSent: Codable {
    let id: String
    let input: String
}

private struct SimulatorScreenshotSaved: Codable {
    let path: String
    let width: Int
    let height: Int
    let mimeType: String

    enum CodingKeys: String, CodingKey {
        case path, width, height
        case mimeType = "mime_type"
    }
}

private struct SimulatorAppLaunched: Codable {
    let id: String
    let appID: String

    enum CodingKeys: String, CodingKey {
        case id
        case appID = "app_id"
    }
}

private struct SimulatorWithApp: Codable {
    let simulator: ServerSimulator
    let appID: String

    enum CodingKeys: String, CodingKey {
        case simulator
        case appID = "app_id"
    }
}

private struct SimulatorURLOpened: Codable {
    let id: String
    let url: String
}
