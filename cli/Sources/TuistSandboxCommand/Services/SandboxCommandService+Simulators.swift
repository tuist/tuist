import Foundation
import Noora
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

    func createSimulator(options: SandboxOptions.Values, device: String) async throws {
        let (accountHandle, serverURL) = try await resolve(options)
        let simulator = try await step("Booting a \(device) simulator...", done: "Simulator booted", options: options) {
            try await simulatorsService.createSimulator(accountHandle: accountHandle, serverURL: serverURL, device: device)
        }
        try output(simulator, options: options, human: Self.simulatorLine)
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

    func launchSimulatorApp(options: SandboxOptions.Values, simulatorID: String, appID: String?, appPath: String?) async throws {
        let (accountHandle, serverURL) = try await resolve(options)
        let launched = try await step(
            appPath == nil ? "Launching the app..." : "Installing and launching the app...",
            done: "App launched",
            options: options
        ) {
            try await simulatorsService.launchSimulatorApp(
                accountHandle: accountHandle,
                serverURL: serverURL,
                simulatorID: simulatorID,
                appID: appID,
                appPath: appPath
            )
        }
        try output(SimulatorAppLaunched(id: simulatorID, appID: launched), options: options) { "Launched \($0.appID)." }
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

private struct SimulatorURLOpened: Codable {
    let id: String
    let url: String
}
