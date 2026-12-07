import Foundation
import Mockable
import OpenAPIRuntime

public typealias ServerSimulator = Components.Schemas.Simulator
public typealias ServerSimulatorInput = Operations.sendSimulatorInput.Input.Body.jsonPayload
public typealias ServerSimulatorButton = ServerSimulatorInput.buttonPayload
public typealias ServerSimulatorUI = Operations.getSimulatorUI.Output.Ok.Body.jsonPayload
public typealias ServerSimulatorScreenshot = Components.Schemas.SimulatorScreenshot

/// The cloud simulator API (`/api/accounts/:account_handle/sandboxes/simulators`): simulators on the account's own
/// Macs, driven by their ID. Errors are `SandboxesServiceError`s, as the server answers them like sandbox errors.
@Mockable
public protocol SimulatorsServicing: Sendable {
    func listSimulators(accountHandle: String, serverURL: URL) async throws -> [ServerSimulator]
    /// Boots a simulator of the device type, such as `iPhone 17 Pro`, on a Mac of the account, booting a new Mac
    /// when the account's are full. It answers once the simulator is ready.
    func createSimulator(accountHandle: String, serverURL: URL, device: String) async throws -> ServerSimulator
    func deleteSimulator(accountHandle: String, serverURL: URL, simulatorID: String) async throws
    func sendSimulatorInput(
        accountHandle: String,
        serverURL: URL,
        simulatorID: String,
        input: ServerSimulatorInput
    ) async throws
    func getSimulatorUI(accountHandle: String, serverURL: URL, simulatorID: String) async throws -> ServerSimulatorUI
    func getSimulatorScreenshot(accountHandle: String, serverURL: URL, simulatorID: String) async throws
        -> ServerSimulatorScreenshot
    /// Launches the app with `appID`, installing the .app at `appPath` on the simulator's Mac first when given.
    /// Answers the launched app's identifier.
    func launchSimulatorApp(
        accountHandle: String,
        serverURL: URL,
        simulatorID: String,
        appID: String?,
        appPath: String?
    ) async throws -> String
    func openSimulatorURL(accountHandle: String, serverURL: URL, simulatorID: String, url: String) async throws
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

    public func createSimulator(accountHandle: String, serverURL: URL, device: String) async throws -> ServerSimulator {
        let response = try await SandboxesServiceError.send {
            try await Client.authenticated(serverURL: serverURL).createSimulator(.init(
                path: .init(account_handle: accountHandle),
                body: .json(.init(device: device))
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
    ) async throws {
        let response = try await SandboxesServiceError.send {
            try await Client.authenticated(serverURL: serverURL).sendSimulatorInput(.init(
                path: .init(account_handle: accountHandle, simulator_id: simulatorID),
                body: .json(input)
            ))
        }
        switch response {
        case .ok: return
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

    public func getSimulatorUI(accountHandle: String, serverURL: URL, simulatorID: String) async throws -> ServerSimulatorUI {
        let response = try await SandboxesServiceError.send {
            try await Client.authenticated(serverURL: serverURL).getSimulatorUI(.init(
                path: .init(account_handle: accountHandle, simulator_id: simulatorID)
            ))
        }
        switch response {
        case let .ok(value): return try value.body.json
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
        case let .notFound(value): throw SandboxesServiceError.notFound(.init(try value.body.json))
        case let .conflict(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .badGateway(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case let .serviceUnavailable(value): throw SandboxesServiceError.unavailable(.init(try value.body.json))
        case let .gatewayTimeout(value): throw SandboxesServiceError.refused(.init(try value.body.json))
        case .tooManyRequests: throw SandboxesServiceError.limited
        case let .undocumented(statusCode, payload): throw await SandboxesServiceError.undocumented(statusCode, payload)
        }
    }

    public func launchSimulatorApp(
        accountHandle: String,
        serverURL: URL,
        simulatorID: String,
        appID: String?,
        appPath: String?
    ) async throws -> String {
        let response = try await SandboxesServiceError.send {
            try await Client.authenticated(serverURL: serverURL).launchSimulatorApp(.init(
                path: .init(account_handle: accountHandle, simulator_id: simulatorID),
                body: .json(.init(app_id: appID, app_path: appPath))
            ))
        }
        switch response {
        case let .ok(value): return try value.body.json.app_id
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
