import Foundation
import Mockable
import OpenAPIRuntime

public struct ServerDeviceAuthorization: Equatable {
    public let deviceCode: String
    public let userCode: String
    public let verificationURL: URL
    public let expiresIn: Int
    public let interval: Int
}

@Mockable
public protocol CreateDeviceCodeServicing {
    /// Starts the device authorization flow (RFC 8628).
    /// - Returns: The device authorization, or nil when the server predates the flow and doesn't have the endpoint.
    func createDeviceCode(serverURL: URL) async throws -> ServerDeviceAuthorization?
}

enum CreateDeviceCodeServiceError: LocalizedError, Equatable {
    case unknownError(Int)
    case invalidVerificationURL(String)

    var errorDescription: String? {
        switch self {
        case let .unknownError(statusCode):
            "Starting the sign-in failed due to an unknown Tuist response of \(statusCode)."
        case let .invalidVerificationURL(url):
            "The server returned an invalid sign-in URL: \(url)"
        }
    }
}

public struct CreateDeviceCodeService: CreateDeviceCodeServicing {
    private let makeClient: (URL) -> Client

    public init() {
        makeClient = { Client.unauthenticated(serverURL: $0) }
    }

    init(makeClient: @escaping (URL) -> Client) {
        self.makeClient = makeClient
    }

    public func createDeviceCode(serverURL: URL) async throws -> ServerDeviceAuthorization? {
        let response = try await makeClient(serverURL).createDeviceCode()

        switch response {
        case let .ok(okResponse):
            switch okResponse.body {
            case let .json(authorization):
                guard URL(string: authorization.verification_uri) != nil else {
                    throw CreateDeviceCodeServiceError.invalidVerificationURL(authorization.verification_uri)
                }
                // Servers that return `verification_uri_complete` open the page with the code filled in, for the
                // person to check against the one the terminal shows. Both addresses come from the server, so only a
                // web page on its own origin is opened.
                let verificationURL = [authorization.verification_uri_complete, authorization.verification_uri]
                    .compactMap { $0.flatMap(URL.init(string:)) }
                    .first { sameOrigin($0, as: serverURL) }
                    ?? serverURL.appending(path: "auth/device")
                return ServerDeviceAuthorization(
                    deviceCode: authorization.device_code,
                    userCode: authorization.user_code,
                    verificationURL: verificationURL,
                    expiresIn: authorization.expires_in,
                    interval: authorization.interval
                )
            }
        // Servers released before the device authorization flow have no route for it.
        case .undocumented(statusCode: 404, _), .undocumented(statusCode: 405, _):
            return nil
        case let .undocumented(statusCode: statusCode, _):
            throw CreateDeviceCodeServiceError.unknownError(statusCode)
        }
    }

    private func sameOrigin(_ url: URL, as serverURL: URL) -> Bool {
        // Browsers read "\\" as "/", so an address with one, or with user info, could open another host.
        guard let scheme = url.scheme?.lowercased(), ["https", "http"].contains(scheme),
              url.user == nil, url.password == nil, !url.absoluteString.contains("\\"),
              !url.absoluteString.lowercased().contains("%5c")
        else { return false }
        return scheme == serverURL.scheme?.lowercased()
            && url.host?.lowercased() == serverURL.host?.lowercased()
            && effectivePort(url) == effectivePort(serverURL)
    }

    private func effectivePort(_ url: URL) -> Int? {
        url.port ?? (url.scheme?.lowercased() == "https" ? 443 : url.scheme?.lowercased() == "http" ? 80 : nil)
    }
}
