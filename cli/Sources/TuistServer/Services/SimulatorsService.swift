import Foundation
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif
import Mockable
import OpenAPIRuntime
import TuistHTTP

public typealias ServerSimulator = Components.Schemas.Simulator
public typealias ServerSimulatorInput = Operations.sendSimulatorInput.Input.Body.jsonPayload
public typealias ServerSimulatorButton = ServerSimulatorInput.buttonPayload
public typealias ServerSimulatorInputSent = Operations.sendSimulatorInput.Output.Ok.Body.jsonPayload
public typealias ServerSimulatorUI = Operations.getSimulatorUI.Output.Ok.Body.jsonPayload
public typealias ServerSimulatorScreenshot = Components.Schemas.SimulatorScreenshot
public typealias ServerSimulatorAppInstalled = Components.Schemas.SimulatorAppInstalled
public typealias ServerSimulatorLogs = Components.Schemas.SimulatorLogs
public typealias ServerSimulatorCrashes = Components.Schemas.SimulatorCrashes
public typealias ServerSimulatorCrash = Components.Schemas.SimulatorCrash
public typealias ServerSimulatorRecording = Components.Schemas.SimulatorRecording
public typealias ServerSimulatorRecorded = Components.Schemas.SimulatorRecorded
public typealias ServerSimulatorView = Components.Schemas.SimulatorView
public typealias ServerSimulatorLocationChange = Operations.setSimulatorLocation.Input.Body.jsonPayload
public typealias ServerSimulatorLocation = Components.Schemas.SimulatorLocation
public typealias ServerSimulatorPushPayload = Operations.pushSimulatorNotification.Input.Body.jsonPayload.payloadPayload
public typealias ServerSimulatorNotificationSent = Components.Schemas.SimulatorNotificationSent
public typealias ServerSimulatorSettingsChange = Operations.updateSimulatorSettings.Input.Body.jsonPayload
public typealias ServerSimulatorSettings = Components.Schemas.SimulatorSettings
public typealias ServerSimulatorStatusBarChange = Operations.setSimulatorStatusBar.Input.Body.jsonPayload
public typealias ServerSimulatorStatusBar = Components.Schemas.SimulatorStatusBar
public typealias ServerSimulatorClipboard = Components.Schemas.SimulatorClipboard
public typealias ServerSimulatorPrivacyChange = Operations.setSimulatorPrivacy.Input.Body.jsonPayload
public typealias ServerSimulatorPrivacy = Components.Schemas.SimulatorPrivacy
public typealias ServerSimulatorApps = Components.Schemas.SimulatorApps
public typealias ServerSimulatorNetworkRequests = Components.Schemas.SimulatorNetworkRequests
public typealias ServerSimulatorNetworkRequest = Components.Schemas.SimulatorNetworkRequestDetail
public typealias ServerSimulatorNetworkSettings = Components.Schemas.SimulatorNetworkSettings
public typealias ServerSimulatorNetworkHar = Components.Schemas.SimulatorNetworkHar

/// The cloud simulator API (`/api/accounts/:account_handle/sandboxes/simulators`): iOS simulators on the account's
/// own Macs and Android emulators on its Linux sandboxes, driven by their ID. Errors are `SandboxesServiceError`s, as
/// the server answers them like sandbox errors.
@Mockable
public protocol SimulatorsServicing: Sendable {
    func listSimulators(accountHandle: String, serverURL: URL) async throws -> [ServerSimulator]
    /// Boots a simulator of `platform` (`ios`, the server's default, or `android`) and the device type, such as
    /// `iPhone 18 Pro` or `pixel_7` (the platform's default when nil), on a host of the account: a Mac, or for Android
    /// a Linux sandbox, booting a new one when the account's are full. It answers once the simulator is ready, or,
    /// with `waitSeconds`, after that long with the simulator still `creating`, which keeps booting on the server
    /// (servers before it ignore the field and wait). An iOS simulator runs `runtime` (such as `iOS 27.2`) when given,
    /// else the Mac's newest.
    func createSimulator(
        accountHandle: String,
        serverURL: URL,
        platform: String?,
        device: String?,
        runtime: String?,
        waitSeconds: Int?
    ) async throws -> ServerSimulator
    func deleteSimulator(accountHandle: String, serverURL: URL, simulatorID: String) async throws
    /// Sends one input; with `then_describe`, the answer carries the screen it left once it stopped changing.
    func sendSimulatorInput(
        accountHandle: String,
        serverURL: URL,
        simulatorID: String,
        input: ServerSimulatorInput
    ) async throws -> ServerSimulatorInputSent
    /// The accessibility tree, or with `short` only what an agent acts on (`screen`).
    func getSimulatorUI(accountHandle: String, serverURL: URL, simulatorID: String, short: Bool) async throws
        -> ServerSimulatorUI
    func getSimulatorScreenshot(accountHandle: String, serverURL: URL, simulatorID: String) async throws
        -> ServerSimulatorScreenshot
    /// Launches the installed app with the bundle identifier `appID`, restarting a running copy.
    func launchSimulatorApp(accountHandle: String, serverURL: URL, simulatorID: String, appID: String) async throws
    /// Installs a Preview's simulator build (`previewID`) or an upload (`uploadID`, from `uploadSimulatorApp`), and
    /// launches it with `launch`.
    func installSimulatorApp(
        accountHandle: String,
        serverURL: URL,
        simulatorID: String,
        previewID: String?,
        uploadID: String?,
        launch: Bool
    ) async throws -> ServerSimulatorAppInstalled
    /// Uploads `file`, a zip or gzipped tar with a simulator .app at its root, or an Android APK, to the account's
    /// storage for the simulator, and answers the upload ID `installSimulatorApp` takes.
    func uploadSimulatorApp(accountHandle: String, serverURL: URL, simulatorID: String, file: URL) async throws -> String
    func openSimulatorURL(accountHandle: String, serverURL: URL, simulatorID: String, url: String) async throws
    /// The last `sinceSeconds` of the log of the installed app with the bundle identifier `appID`.
    func getSimulatorLogs(
        accountHandle: String,
        serverURL: URL,
        simulatorID: String,
        appID: String,
        sinceSeconds: Int?
    ) async throws -> ServerSimulatorLogs
    func listSimulatorCrashes(accountHandle: String, serverURL: URL, simulatorID: String) async throws
        -> ServerSimulatorCrashes
    func getSimulatorCrash(accountHandle: String, serverURL: URL, simulatorID: String, name: String) async throws
        -> ServerSimulatorCrash
    /// The requests the simulator's apps made past `cursor`, all the newest without one.
    func listSimulatorNetworkRequests(accountHandle: String, serverURL: URL, simulatorID: String, cursor: String?)
        async throws -> ServerSimulatorNetworkRequests
    func getSimulatorNetworkRequest(accountHandle: String, serverURL: URL, simulatorID: String, requestID: String)
        async throws -> ServerSimulatorNetworkRequest
    /// Pauses or resumes recording and keeps or drops headers and bodies; nil leaves a switch as it is.
    func updateSimulatorNetwork(
        accountHandle: String,
        serverURL: URL,
        simulatorID: String,
        paused: Bool?,
        headersAndBodies: Bool?
    ) async throws -> ServerSimulatorNetworkSettings
    func clearSimulatorNetwork(accountHandle: String, serverURL: URL, simulatorID: String) async throws
    /// Exports the newest requests as an HTTP Archive and answers where to download it from.
    func exportSimulatorNetworkHar(accountHandle: String, serverURL: URL, simulatorID: String) async throws
        -> ServerSimulatorNetworkHar
    func startSimulatorRecording(accountHandle: String, serverURL: URL, simulatorID: String) async throws
        -> ServerSimulatorRecording
    /// Starts the simulator's live view and answers the WebSocket to watch and drive it through.
    func openSimulatorView(accountHandle: String, serverURL: URL, simulatorID: String) async throws
        -> ServerSimulatorView
    /// Stops the recording and answers where to download the MP4 from.
    func stopSimulatorRecording(accountHandle: String, serverURL: URL, simulatorID: String) async throws
        -> ServerSimulatorRecorded
    /// Sets a fixed location, follows a route or a built-in scenario, or clears the simulated location.
    func setSimulatorLocation(
        accountHandle: String,
        serverURL: URL,
        simulatorID: String,
        location: ServerSimulatorLocationChange
    ) async throws -> ServerSimulatorLocation
    /// Delivers a push notification, an APNs payload with `aps`, to the installed app `appID`.
    func pushSimulatorNotification(
        accountHandle: String,
        serverURL: URL,
        simulatorID: String,
        appID: String,
        payload: ServerSimulatorPushPayload
    ) async throws -> ServerSimulatorNotificationSent
    func getSimulatorSettings(accountHandle: String, serverURL: URL, simulatorID: String) async throws
        -> ServerSimulatorSettings
    /// Changes the settings `settings` names and answers all of them.
    func updateSimulatorSettings(
        accountHandle: String,
        serverURL: URL,
        simulatorID: String,
        settings: ServerSimulatorSettingsChange
    ) async throws -> ServerSimulatorSettings
    func setSimulatorStatusBar(
        accountHandle: String,
        serverURL: URL,
        simulatorID: String,
        statusBar: ServerSimulatorStatusBarChange
    ) async throws -> ServerSimulatorStatusBar
    func getSimulatorClipboard(accountHandle: String, serverURL: URL, simulatorID: String) async throws
        -> ServerSimulatorClipboard
    func setSimulatorClipboard(accountHandle: String, serverURL: URL, simulatorID: String, text: String) async throws
        -> ServerSimulatorClipboard
    /// Grants, revokes or resets an app's access to a privacy-protected service without its prompt.
    func setSimulatorPrivacy(
        accountHandle: String,
        serverURL: URL,
        simulatorID: String,
        privacy: ServerSimulatorPrivacyChange
    ) async throws -> ServerSimulatorPrivacy
    /// The apps installed on the simulator, with the URL schemes each registered for deep links.
    func listSimulatorApps(accountHandle: String, serverURL: URL, simulatorID: String) async throws -> ServerSimulatorApps
}

public struct SimulatorsService: SimulatorsServicing { // swiftlint:disable:this type_body_length
    public init() {}

    public func listSimulators(accountHandle: String, serverURL: URL) async throws -> [ServerSimulator] {
        let response = try await SandboxesServiceError.send {
            try await Client.authenticated(serverURL: serverURL).listSimulators(.init(
                path: .init(account_handle: accountHandle)
            ))
        }
        switch response {
        case let .ok(value): return try Self.convert(value.body.json.simulators)
        case let .forbidden(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case .tooManyRequests: throw SandboxesServiceError.limited
        case let .undocumented(statusCode, payload): throw await SandboxesServiceError.undocumented(statusCode, payload)
        }
    }

    public func createSimulator(
        accountHandle: String,
        serverURL: URL,
        platform: String?,
        device: String?,
        runtime: String?,
        waitSeconds: Int?
    ) async throws -> ServerSimulator {
        let platform = platform.flatMap(Operations.createSimulator.Input.Body.jsonPayload.platformPayload.init(rawValue:))
        let response = try await SandboxesServiceError.send {
            try await Client.authenticated(serverURL: serverURL).createSimulator(.init(
                path: .init(account_handle: accountHandle),
                body: .json(.init(device: device, platform: platform, runtime: runtime, wait_seconds: waitSeconds))
            ))
        }
        switch response {
        case let .created(value): return try Self.convert(value.body.json)
        case let .badRequest(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .forbidden(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .conflict(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .badGateway(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .serviceUnavailable(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .gatewayTimeout(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        // A new Mac counts against the account's sandbox limits, which say what to do.
        case let .tooManyRequests(value):
            throw (try? value.body.json).map { SandboxesServiceError.refused(.init($0)) } ?? SandboxesServiceError.limited
        case let .undocumented(statusCode, payload): throw await SandboxesServiceError.undocumented(statusCode, payload)
        }
    }

    public func deleteSimulator(accountHandle: String, serverURL: URL, simulatorID: String) async throws {
        let response = try await SandboxesServiceError.send {
            try await Client.authenticated(serverURL: serverURL).deleteSimulator(.init(
                path: .init(account_handle: accountHandle, simulator_id: simulatorID)
            ))
        }
        switch response {
        case .noContent: return
        case let .forbidden(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .notFound(value): throw SandboxesServiceError.notFound(.init(try value.body.json))
        case .tooManyRequests: throw SandboxesServiceError.limited
        case let .undocumented(statusCode, payload): throw await SandboxesServiceError.undocumented(statusCode, payload)
        }
    }

    public func sendSimulatorInput(
        accountHandle: String,
        serverURL: URL,
        simulatorID: String,
        input: ServerSimulatorInput
    ) async throws -> ServerSimulatorInputSent {
        let response = try await SandboxesServiceError.send {
            try await Client.authenticated(serverURL: serverURL).sendSimulatorInput(.init(
                path: .init(account_handle: accountHandle, simulator_id: simulatorID),
                body: .json(input)
            ))
        }
        switch response {
        case let .ok(value): return try value.body.json
        case let .badRequest(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .forbidden(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .unprocessableContent(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .notFound(value): throw SandboxesServiceError.notFound(.init(try value.body.json))
        case let .conflict(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .badGateway(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .serviceUnavailable(value): throw SandboxesServiceError.unavailable(.init(try value.body.json))
        case let .gatewayTimeout(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case .tooManyRequests: throw SandboxesServiceError.limited
        case let .undocumented(statusCode, payload): throw await SandboxesServiceError.undocumented(statusCode, payload)
        }
    }

    public func getSimulatorUI(
        accountHandle: String,
        serverURL: URL,
        simulatorID: String,
        short: Bool
    ) async throws -> ServerSimulatorUI {
        let response = try await SandboxesServiceError.send {
            try await Client.authenticated(serverURL: serverURL).getSimulatorUI(.init(
                path: .init(account_handle: accountHandle, simulator_id: simulatorID),
                query: .init(short: short ? true : nil)
            ))
        }
        switch response {
        case let .ok(value): return try value.body.json
        case let .badRequest(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .forbidden(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .unprocessableContent(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .notFound(value): throw SandboxesServiceError.notFound(.init(try value.body.json))
        case let .conflict(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .badGateway(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .serviceUnavailable(value): throw SandboxesServiceError.unavailable(.init(try value.body.json))
        case let .gatewayTimeout(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case .tooManyRequests: throw SandboxesServiceError.limited
        case let .undocumented(statusCode, payload): throw await SandboxesServiceError.undocumented(statusCode, payload)
        }
    }

    public func getSimulatorScreenshot(
        accountHandle: String,
        serverURL: URL,
        simulatorID: String
    ) async throws -> ServerSimulatorScreenshot {
        let response = try await SandboxesServiceError.send {
            try await Client.authenticated(serverURL: serverURL).getSimulatorScreenshot(.init(
                path: .init(account_handle: accountHandle, simulator_id: simulatorID)
            ))
        }
        switch response {
        case let .ok(value): return try Self.convert(value.body.json)
        case let .badRequest(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .forbidden(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .unprocessableContent(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .notFound(value): throw SandboxesServiceError.notFound(.init(try value.body.json))
        case let .conflict(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .badGateway(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .serviceUnavailable(value): throw SandboxesServiceError.unavailable(.init(try value.body.json))
        case let .gatewayTimeout(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case .tooManyRequests: throw SandboxesServiceError.limited
        case let .undocumented(statusCode, payload): throw await SandboxesServiceError.undocumented(statusCode, payload)
        }
    }

    public func launchSimulatorApp(accountHandle: String, serverURL: URL, simulatorID: String, appID: String) async throws {
        let response = try await SandboxesServiceError.send {
            try await Client.authenticated(serverURL: serverURL).launchSimulatorApp(.init(
                path: .init(account_handle: accountHandle, simulator_id: simulatorID),
                body: .json(.init(app_id: appID))
            ))
        }
        switch response {
        case .ok: return
        case let .badRequest(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .forbidden(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .unprocessableContent(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .notFound(value): throw SandboxesServiceError.notFound(.init(try value.body.json))
        case let .conflict(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .badGateway(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .serviceUnavailable(value): throw SandboxesServiceError.unavailable(.init(try value.body.json))
        case let .gatewayTimeout(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case .tooManyRequests: throw SandboxesServiceError.limited
        case let .undocumented(statusCode, payload): throw await SandboxesServiceError.undocumented(statusCode, payload)
        }
    }

    public func installSimulatorApp(
        accountHandle: String,
        serverURL: URL,
        simulatorID: String,
        previewID: String?,
        uploadID: String?,
        launch: Bool
    ) async throws -> ServerSimulatorAppInstalled {
        let response = try await SandboxesServiceError.send {
            try await Client.authenticated(serverURL: serverURL).installSimulatorApp(.init(
                path: .init(account_handle: accountHandle, simulator_id: simulatorID),
                body: .json(.init(launch: launch, preview_id: previewID, upload_id: uploadID))
            ))
        }
        switch response {
        case let .ok(value): return try Self.convert(value.body.json)
        case let .unprocessableContent(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .badRequest(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .forbidden(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .notFound(value): throw SandboxesServiceError.notFound(.init(try value.body.json))
        case let .conflict(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .badGateway(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .serviceUnavailable(value): throw SandboxesServiceError.unavailable(.init(try value.body.json))
        case let .gatewayTimeout(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case .tooManyRequests: throw SandboxesServiceError.limited
        case let .undocumented(statusCode, payload): throw await SandboxesServiceError.undocumented(statusCode, payload)
        }
    }

    public func uploadSimulatorApp(accountHandle: String, serverURL: URL, simulatorID: String, file: URL) async throws -> String {
        let response = try await SandboxesServiceError.send {
            try await Client.authenticated(serverURL: serverURL).createSimulatorUpload(.init(
                path: .init(account_handle: accountHandle, simulator_id: simulatorID)
            ))
        }
        let upload: Operations.createSimulatorUpload.Output.Ok.Body.jsonPayload
        switch response {
        case let .ok(value): upload = try value.body.json
        case let .badRequest(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .forbidden(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .unprocessableContent(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .notFound(value): throw SandboxesServiceError.notFound(.init(try value.body.json))
        case let .conflict(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .badGateway(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .serviceUnavailable(value): throw SandboxesServiceError.unavailable(.init(try value.body.json))
        case let .gatewayTimeout(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case .tooManyRequests: throw SandboxesServiceError.limited
        case let .undocumented(statusCode, payload): throw await SandboxesServiceError.undocumented(statusCode, payload)
        }
        guard let uploadURL = URL(string: upload.upload_url) else {
            throw SandboxesServiceError.refused("Tuist answered an upload URL that is not valid.")
        }
        var request = URLRequest(url: uploadURL)
        request.httpMethod = "PUT"
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        request.addAzureBlobTypeHeaderIfNeeded()
        let (_, put) = try await RetryingURLTransfer(urlSession: .tuistLargeTransfer).upload(request, fromFile: file)
        let statusCode = (put as? HTTPURLResponse)?.statusCode ?? -1
        guard (200 ..< 300).contains(statusCode) else {
            throw SandboxesServiceError.refused("Uploading to the account's storage failed with status \(statusCode).")
        }
        return upload.id
    }

    public func openSimulatorURL(accountHandle: String, serverURL: URL, simulatorID: String, url: String) async throws {
        let response = try await SandboxesServiceError.send {
            try await Client.authenticated(serverURL: serverURL).openSimulatorURL(.init(
                path: .init(account_handle: accountHandle, simulator_id: simulatorID),
                body: .json(.init(url: url))
            ))
        }
        switch response {
        case .ok: return
        case let .badRequest(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .forbidden(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .unprocessableContent(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .notFound(value): throw SandboxesServiceError.notFound(.init(try value.body.json))
        case let .conflict(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .badGateway(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .serviceUnavailable(value): throw SandboxesServiceError.unavailable(.init(try value.body.json))
        case let .gatewayTimeout(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case .tooManyRequests: throw SandboxesServiceError.limited
        case let .undocumented(statusCode, payload): throw await SandboxesServiceError.undocumented(statusCode, payload)
        }
    }

    public func getSimulatorLogs(
        accountHandle: String,
        serverURL: URL,
        simulatorID: String,
        appID: String,
        sinceSeconds: Int?
    ) async throws -> ServerSimulatorLogs {
        let response = try await SandboxesServiceError.send {
            try await Client.authenticated(serverURL: serverURL).getSimulatorLogs(.init(
                path: .init(account_handle: accountHandle, simulator_id: simulatorID),
                query: .init(app_id: appID, since_seconds: sinceSeconds)
            ))
        }
        switch response {
        case let .ok(value): return try Self.convert(value.body.json)
        case let .badRequest(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .forbidden(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .unprocessableContent(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .notFound(value): throw SandboxesServiceError.notFound(.init(try value.body.json))
        case let .conflict(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .badGateway(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .serviceUnavailable(value): throw SandboxesServiceError.unavailable(.init(try value.body.json))
        case let .gatewayTimeout(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case .tooManyRequests: throw SandboxesServiceError.limited
        case let .undocumented(statusCode, payload): throw await SandboxesServiceError.undocumented(statusCode, payload)
        }
    }

    public func listSimulatorCrashes(
        accountHandle: String,
        serverURL: URL,
        simulatorID: String
    ) async throws -> ServerSimulatorCrashes {
        let response = try await SandboxesServiceError.send {
            try await Client.authenticated(serverURL: serverURL).listSimulatorCrashes(.init(
                path: .init(account_handle: accountHandle, simulator_id: simulatorID)
            ))
        }
        switch response {
        case let .ok(value): return try Self.convert(value.body.json)
        case let .badRequest(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .forbidden(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .unprocessableContent(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .notFound(value): throw SandboxesServiceError.notFound(.init(try value.body.json))
        case let .conflict(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .badGateway(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .serviceUnavailable(value): throw SandboxesServiceError.unavailable(.init(try value.body.json))
        case let .gatewayTimeout(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case .tooManyRequests: throw SandboxesServiceError.limited
        case let .undocumented(statusCode, payload): throw await SandboxesServiceError.undocumented(statusCode, payload)
        }
    }

    public func getSimulatorCrash(
        accountHandle: String,
        serverURL: URL,
        simulatorID: String,
        name: String
    ) async throws -> ServerSimulatorCrash {
        let response = try await SandboxesServiceError.send {
            try await Client.authenticated(serverURL: serverURL).getSimulatorCrash(.init(
                path: .init(account_handle: accountHandle, simulator_id: simulatorID, name: name)
            ))
        }
        switch response {
        case let .ok(value): return try Self.convert(value.body.json)
        case let .badRequest(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .forbidden(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .unprocessableContent(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .notFound(value): throw SandboxesServiceError.notFound(.init(try value.body.json))
        case let .conflict(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .badGateway(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .serviceUnavailable(value): throw SandboxesServiceError.unavailable(.init(try value.body.json))
        case let .gatewayTimeout(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case .tooManyRequests: throw SandboxesServiceError.limited
        case let .undocumented(statusCode, payload): throw await SandboxesServiceError.undocumented(statusCode, payload)
        }
    }

    public func startSimulatorRecording(
        accountHandle: String,
        serverURL: URL,
        simulatorID: String
    ) async throws -> ServerSimulatorRecording {
        let response = try await SandboxesServiceError.send {
            try await Client.authenticated(serverURL: serverURL).startSimulatorRecording(.init(
                path: .init(account_handle: accountHandle, simulator_id: simulatorID)
            ))
        }
        switch response {
        case let .ok(value): return try Self.convert(value.body.json)
        case let .badRequest(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .forbidden(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .unprocessableContent(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .notFound(value): throw SandboxesServiceError.notFound(.init(try value.body.json))
        case let .conflict(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .badGateway(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .serviceUnavailable(value): throw SandboxesServiceError.unavailable(.init(try value.body.json))
        case let .gatewayTimeout(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case .tooManyRequests: throw SandboxesServiceError.limited
        case let .undocumented(statusCode, payload): throw await SandboxesServiceError.undocumented(statusCode, payload)
        }
    }

    public func openSimulatorView(
        accountHandle: String,
        serverURL: URL,
        simulatorID: String
    ) async throws -> ServerSimulatorView {
        let response = try await SandboxesServiceError.send {
            try await Client.authenticated(serverURL: serverURL).openSimulatorView(.init(
                path: .init(account_handle: accountHandle, simulator_id: simulatorID),
                query: .init(frame: true)
            ))
        }
        switch response {
        case let .ok(value): return try Self.convert(value.body.json)
        case let .badRequest(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .forbidden(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .unprocessableContent(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .notFound(value): throw SandboxesServiceError.notFound(.init(try value.body.json))
        case let .conflict(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .badGateway(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .serviceUnavailable(value): throw SandboxesServiceError.unavailable(.init(try value.body.json))
        case let .gatewayTimeout(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case .tooManyRequests: throw SandboxesServiceError.limited
        case let .undocumented(statusCode, payload): throw await SandboxesServiceError.undocumented(statusCode, payload)
        }
    }

    public func stopSimulatorRecording(
        accountHandle: String,
        serverURL: URL,
        simulatorID: String
    ) async throws -> ServerSimulatorRecorded {
        let response = try await SandboxesServiceError.send {
            try await Client.authenticated(serverURL: serverURL).stopSimulatorRecording(.init(
                path: .init(account_handle: accountHandle, simulator_id: simulatorID)
            ))
        }
        switch response {
        case let .ok(value): return try Self.convert(value.body.json)
        case let .badRequest(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .forbidden(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .unprocessableContent(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .notFound(value): throw SandboxesServiceError.notFound(.init(try value.body.json))
        case let .conflict(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .badGateway(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .serviceUnavailable(value): throw SandboxesServiceError.unavailable(.init(try value.body.json))
        case let .gatewayTimeout(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case .tooManyRequests: throw SandboxesServiceError.limited
        case let .undocumented(statusCode, payload): throw await SandboxesServiceError.undocumented(statusCode, payload)
        }
    }

    public func setSimulatorLocation(
        accountHandle: String,
        serverURL: URL,
        simulatorID: String,
        location: ServerSimulatorLocationChange
    ) async throws -> ServerSimulatorLocation {
        let response = try await SandboxesServiceError.send {
            try await Client.authenticated(serverURL: serverURL).setSimulatorLocation(.init(
                path: .init(account_handle: accountHandle, simulator_id: simulatorID),
                body: .json(location)
            ))
        }
        switch response {
        case let .ok(value): return try Self.convert(value.body.json)
        case let .badRequest(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .forbidden(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .unprocessableContent(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .notFound(value): throw SandboxesServiceError.notFound(.init(try value.body.json))
        case let .conflict(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .badGateway(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .serviceUnavailable(value): throw SandboxesServiceError.unavailable(.init(try value.body.json))
        case let .gatewayTimeout(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case .tooManyRequests: throw SandboxesServiceError.limited
        case let .undocumented(statusCode, payload): throw await SandboxesServiceError.undocumented(statusCode, payload)
        }
    }

    public func pushSimulatorNotification(
        accountHandle: String,
        serverURL: URL,
        simulatorID: String,
        appID: String,
        payload: ServerSimulatorPushPayload
    ) async throws -> ServerSimulatorNotificationSent {
        let response = try await SandboxesServiceError.send {
            try await Client.authenticated(serverURL: serverURL).pushSimulatorNotification(.init(
                path: .init(account_handle: accountHandle, simulator_id: simulatorID),
                body: .json(.init(app_id: appID, payload: payload))
            ))
        }
        switch response {
        case let .ok(value): return try Self.convert(value.body.json)
        case let .badRequest(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .forbidden(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .unprocessableContent(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .notFound(value): throw SandboxesServiceError.notFound(.init(try value.body.json))
        case let .conflict(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .badGateway(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .serviceUnavailable(value): throw SandboxesServiceError.unavailable(.init(try value.body.json))
        case let .gatewayTimeout(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case .tooManyRequests: throw SandboxesServiceError.limited
        case let .undocumented(statusCode, payload): throw await SandboxesServiceError.undocumented(statusCode, payload)
        }
    }

    public func getSimulatorSettings(
        accountHandle: String,
        serverURL: URL,
        simulatorID: String
    ) async throws -> ServerSimulatorSettings {
        let response = try await SandboxesServiceError.send {
            try await Client.authenticated(serverURL: serverURL).getSimulatorSettings(.init(
                path: .init(account_handle: accountHandle, simulator_id: simulatorID)
            ))
        }
        switch response {
        case let .ok(value): return try Self.convert(value.body.json)
        case let .badRequest(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .forbidden(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .unprocessableContent(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .notFound(value): throw SandboxesServiceError.notFound(.init(try value.body.json))
        case let .conflict(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .badGateway(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .serviceUnavailable(value): throw SandboxesServiceError.unavailable(.init(try value.body.json))
        case let .gatewayTimeout(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case .tooManyRequests: throw SandboxesServiceError.limited
        case let .undocumented(statusCode, payload): throw await SandboxesServiceError.undocumented(statusCode, payload)
        }
    }

    public func updateSimulatorSettings(
        accountHandle: String,
        serverURL: URL,
        simulatorID: String,
        settings: ServerSimulatorSettingsChange
    ) async throws -> ServerSimulatorSettings {
        let response = try await SandboxesServiceError.send {
            try await Client.authenticated(serverURL: serverURL).updateSimulatorSettings(.init(
                path: .init(account_handle: accountHandle, simulator_id: simulatorID),
                body: .json(settings)
            ))
        }
        switch response {
        case let .ok(value): return try Self.convert(value.body.json)
        case let .badRequest(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .forbidden(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .unprocessableContent(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .notFound(value): throw SandboxesServiceError.notFound(.init(try value.body.json))
        case let .conflict(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .badGateway(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .serviceUnavailable(value): throw SandboxesServiceError.unavailable(.init(try value.body.json))
        case let .gatewayTimeout(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case .tooManyRequests: throw SandboxesServiceError.limited
        case let .undocumented(statusCode, payload): throw await SandboxesServiceError.undocumented(statusCode, payload)
        }
    }

    public func setSimulatorStatusBar(
        accountHandle: String,
        serverURL: URL,
        simulatorID: String,
        statusBar: ServerSimulatorStatusBarChange
    ) async throws -> ServerSimulatorStatusBar {
        let response = try await SandboxesServiceError.send {
            try await Client.authenticated(serverURL: serverURL).setSimulatorStatusBar(.init(
                path: .init(account_handle: accountHandle, simulator_id: simulatorID),
                body: .json(statusBar)
            ))
        }
        switch response {
        case let .ok(value): return try Self.convert(value.body.json)
        case let .badRequest(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .forbidden(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .unprocessableContent(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .notFound(value): throw SandboxesServiceError.notFound(.init(try value.body.json))
        case let .conflict(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .badGateway(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .serviceUnavailable(value): throw SandboxesServiceError.unavailable(.init(try value.body.json))
        case let .gatewayTimeout(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case .tooManyRequests: throw SandboxesServiceError.limited
        case let .undocumented(statusCode, payload): throw await SandboxesServiceError.undocumented(statusCode, payload)
        }
    }

    public func getSimulatorClipboard(
        accountHandle: String,
        serverURL: URL,
        simulatorID: String
    ) async throws -> ServerSimulatorClipboard {
        let response = try await SandboxesServiceError.send {
            try await Client.authenticated(serverURL: serverURL).getSimulatorClipboard(.init(
                path: .init(account_handle: accountHandle, simulator_id: simulatorID)
            ))
        }
        switch response {
        case let .ok(value): return try Self.convert(value.body.json)
        case let .badRequest(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .forbidden(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .unprocessableContent(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .notFound(value): throw SandboxesServiceError.notFound(.init(try value.body.json))
        case let .conflict(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .badGateway(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .serviceUnavailable(value): throw SandboxesServiceError.unavailable(.init(try value.body.json))
        case let .gatewayTimeout(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case .tooManyRequests: throw SandboxesServiceError.limited
        case let .undocumented(statusCode, payload): throw await SandboxesServiceError.undocumented(statusCode, payload)
        }
    }

    public func setSimulatorClipboard(
        accountHandle: String,
        serverURL: URL,
        simulatorID: String,
        text: String
    ) async throws -> ServerSimulatorClipboard {
        let response = try await SandboxesServiceError.send {
            try await Client.authenticated(serverURL: serverURL).setSimulatorClipboard(.init(
                path: .init(account_handle: accountHandle, simulator_id: simulatorID),
                body: .json(.init(text: text))
            ))
        }
        switch response {
        case let .ok(value): return try Self.convert(value.body.json)
        case let .badRequest(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .forbidden(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .unprocessableContent(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .notFound(value): throw SandboxesServiceError.notFound(.init(try value.body.json))
        case let .conflict(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .badGateway(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .serviceUnavailable(value): throw SandboxesServiceError.unavailable(.init(try value.body.json))
        case let .gatewayTimeout(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case .tooManyRequests: throw SandboxesServiceError.limited
        case let .undocumented(statusCode, payload): throw await SandboxesServiceError.undocumented(statusCode, payload)
        }
    }

    public func setSimulatorPrivacy(
        accountHandle: String,
        serverURL: URL,
        simulatorID: String,
        privacy: ServerSimulatorPrivacyChange
    ) async throws -> ServerSimulatorPrivacy {
        let response = try await SandboxesServiceError.send {
            try await Client.authenticated(serverURL: serverURL).setSimulatorPrivacy(.init(
                path: .init(account_handle: accountHandle, simulator_id: simulatorID),
                body: .json(privacy)
            ))
        }
        switch response {
        case let .ok(value): return try Self.convert(value.body.json)
        case let .badRequest(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .forbidden(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .unprocessableContent(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .notFound(value): throw SandboxesServiceError.notFound(.init(try value.body.json))
        case let .conflict(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .badGateway(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .serviceUnavailable(value): throw SandboxesServiceError.unavailable(.init(try value.body.json))
        case let .gatewayTimeout(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case .tooManyRequests: throw SandboxesServiceError.limited
        case let .undocumented(statusCode, payload): throw await SandboxesServiceError.undocumented(statusCode, payload)
        }
    }

    public func listSimulatorApps(
        accountHandle: String,
        serverURL: URL,
        simulatorID: String
    ) async throws -> ServerSimulatorApps {
        let response = try await SandboxesServiceError.send {
            try await Client.authenticated(serverURL: serverURL).listSimulatorApps(.init(
                path: .init(account_handle: accountHandle, simulator_id: simulatorID)
            ))
        }
        switch response {
        case let .ok(value): return try Self.convert(value.body.json)
        case let .badRequest(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .forbidden(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .unprocessableContent(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .notFound(value): throw SandboxesServiceError.notFound(.init(try value.body.json))
        case let .conflict(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .badGateway(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .serviceUnavailable(value): throw SandboxesServiceError.unavailable(.init(try value.body.json))
        case let .gatewayTimeout(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case .tooManyRequests: throw SandboxesServiceError.limited
        case let .undocumented(statusCode, payload): throw await SandboxesServiceError.undocumented(statusCode, payload)
        }
    }

    public func listSimulatorNetworkRequests(
        accountHandle: String,
        serverURL: URL,
        simulatorID: String,
        cursor: String?
    ) async throws -> ServerSimulatorNetworkRequests {
        let response = try await SandboxesServiceError.send {
            try await Client.authenticated(serverURL: serverURL).listSimulatorNetworkRequests(.init(
                path: .init(account_handle: accountHandle, simulator_id: simulatorID),
                query: .init(cursor: cursor)
            ))
        }
        switch response {
        case let .ok(value): return try Self.convert(value.body.json)
        case let .badRequest(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .forbidden(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .unprocessableContent(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .notFound(value): throw SandboxesServiceError.notFound(.init(try value.body.json))
        case let .conflict(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .badGateway(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .serviceUnavailable(value): throw SandboxesServiceError.unavailable(.init(try value.body.json))
        case let .gatewayTimeout(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case .tooManyRequests: throw SandboxesServiceError.limited
        case let .undocumented(statusCode, payload): throw await SandboxesServiceError.undocumented(statusCode, payload)
        }
    }

    public func getSimulatorNetworkRequest(
        accountHandle: String,
        serverURL: URL,
        simulatorID: String,
        requestID: String
    ) async throws -> ServerSimulatorNetworkRequest {
        let response = try await SandboxesServiceError.send {
            try await Client.authenticated(serverURL: serverURL).getSimulatorNetworkRequest(.init(
                path: .init(account_handle: accountHandle, request_id: requestID, simulator_id: simulatorID)
            ))
        }
        switch response {
        case let .ok(value): return try Self.convert(value.body.json)
        case let .badRequest(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .forbidden(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .unprocessableContent(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .notFound(value): throw SandboxesServiceError.notFound(.init(try value.body.json))
        case let .conflict(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .badGateway(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .serviceUnavailable(value): throw SandboxesServiceError.unavailable(.init(try value.body.json))
        case let .gatewayTimeout(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case .tooManyRequests: throw SandboxesServiceError.limited
        case let .undocumented(statusCode, payload): throw await SandboxesServiceError.undocumented(statusCode, payload)
        }
    }

    public func updateSimulatorNetwork(
        accountHandle: String,
        serverURL: URL,
        simulatorID: String,
        paused: Bool?,
        headersAndBodies: Bool?
    ) async throws -> ServerSimulatorNetworkSettings {
        let response = try await SandboxesServiceError.send {
            try await Client.authenticated(serverURL: serverURL).updateSimulatorNetwork(.init(
                path: .init(account_handle: accountHandle, simulator_id: simulatorID),
                body: .json(.init(headers_and_bodies: headersAndBodies, paused: paused))
            ))
        }
        switch response {
        case let .ok(value): return try Self.convert(value.body.json)
        case let .badRequest(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .forbidden(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .unprocessableContent(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .notFound(value): throw SandboxesServiceError.notFound(.init(try value.body.json))
        case let .conflict(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .badGateway(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .serviceUnavailable(value): throw SandboxesServiceError.unavailable(.init(try value.body.json))
        case let .gatewayTimeout(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case .tooManyRequests: throw SandboxesServiceError.limited
        case let .undocumented(statusCode, payload): throw await SandboxesServiceError.undocumented(statusCode, payload)
        }
    }

    public func clearSimulatorNetwork(accountHandle: String, serverURL: URL, simulatorID: String) async throws {
        let response = try await SandboxesServiceError.send {
            try await Client.authenticated(serverURL: serverURL).clearSimulatorNetwork(.init(
                path: .init(account_handle: accountHandle, simulator_id: simulatorID)
            ))
        }
        switch response {
        case .ok: return
        case let .badRequest(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .forbidden(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .unprocessableContent(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .notFound(value): throw SandboxesServiceError.notFound(.init(try value.body.json))
        case let .conflict(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .badGateway(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .serviceUnavailable(value): throw SandboxesServiceError.unavailable(.init(try value.body.json))
        case let .gatewayTimeout(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case .tooManyRequests: throw SandboxesServiceError.limited
        case let .undocumented(statusCode, payload): throw await SandboxesServiceError.undocumented(statusCode, payload)
        }
    }

    public func exportSimulatorNetworkHar(
        accountHandle: String,
        serverURL: URL,
        simulatorID: String
    ) async throws -> ServerSimulatorNetworkHar {
        let response = try await SandboxesServiceError.send {
            try await Client.authenticated(serverURL: serverURL).exportSimulatorNetworkHar(.init(
                path: .init(account_handle: accountHandle, simulator_id: simulatorID)
            ))
        }
        switch response {
        case let .ok(value): return try Self.convert(value.body.json)
        case let .badRequest(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .forbidden(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .unprocessableContent(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .notFound(value): throw SandboxesServiceError.notFound(.init(try value.body.json))
        case let .conflict(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .badGateway(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .serviceUnavailable(value): throw SandboxesServiceError.unavailable(.init(try value.body.json))
        case let .gatewayTimeout(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case .tooManyRequests: throw SandboxesServiceError.limited
        case let .undocumented(statusCode, payload): throw await SandboxesServiceError.undocumented(statusCode, payload)
        }
    }

    /// Each operation's generated response type has the shape of the shared component schema.
    private static func convert<Value: Decodable>(_ payload: some Encodable) throws -> Value {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(Value.self, from: encoder.encode(payload))
    }
}
