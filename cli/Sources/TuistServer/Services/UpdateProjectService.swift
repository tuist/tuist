import Foundation
import Mockable
import OpenAPIRuntime
import TuistHTTP

@Mockable
public protocol UpdateProjectServicing {
    func updateProject(
        fullHandle: String,
        serverURL: URL,
        defaultBranch: String?,
        visibility: ServerProject.Visibility?,
        sandboxPrebuildIntervalHours: Int?
    ) async throws -> ServerProject
}

enum UpdateProjectServiceError: LocalizedError {
    case unknownError(Int)
    case notFound(String)
    case forbidden(String)
    case unauthorized(String)
    case badRequest(String)

    var errorDescription: String? {
        switch self {
        case let .unknownError(statusCode):
            return "We could not update the project due to an unknown Tuist response of \(statusCode)."
        case let .forbidden(message), let .notFound(message), let .unauthorized(message), let .badRequest(message):
            return message
        }
    }
}

public struct UpdateProjectService: UpdateProjectServicing {
    private let fullHandleService: FullHandleServicing
    private let makeClient: @Sendable (URL) -> Client

    public init() {
        self.init(
            fullHandleService: FullHandleService()
        )
    }

    init(
        fullHandleService: FullHandleServicing,
        makeClient: @escaping @Sendable (URL) -> Client = { Client.authenticated(serverURL: $0) }
    ) {
        self.fullHandleService = fullHandleService
        self.makeClient = makeClient
    }

    public func updateProject(
        fullHandle: String,
        serverURL: URL,
        defaultBranch: String?,
        visibility: ServerProject.Visibility?,
        sandboxPrebuildIntervalHours: Int? = nil
    ) async throws -> ServerProject {
        let client = makeClient(serverURL)

        let handles = try fullHandleService.parse(fullHandle)

        let visibility: Operations.updateProject.Input.Body.jsonPayload.visibilityPayload? = switch visibility {
        case .private:
            ._private
        case .public:
            ._public
        case .none:
            .none
        }

        let interval = try sandboxPrebuildIntervalHours.map { hours in
            guard let value = Operations.updateProject.Input.Body.jsonPayload
                .sandbox_prebuild_interval_hoursPayload(rawValue: hours)
            else {
                throw UpdateProjectServiceError.badRequest("Prebuild interval must be 0, 6, 24, or 168 hours.")
            }
            return value
        }

        let response = try await client.updateProject(
            .init(
                path: .init(
                    account_handle: handles.accountHandle,
                    project_handle: handles.projectHandle
                ),
                body: .json(
                    .init(
                        default_branch: defaultBranch,
                        sandbox_prebuild_interval_hours: interval,
                        visibility: visibility
                    )
                )
            )
        )
        switch response {
        case let .ok(okResponse):
            switch okResponse.body {
            case let .json(project):
                return ServerProject(project)
            }
        case let .notFound(notFound):
            switch notFound.body {
            case let .json(error):
                throw UpdateProjectServiceError.notFound(error.message)
            }
        case let .forbidden(forbidden):
            switch forbidden.body {
            case let .json(error):
                throw UpdateProjectServiceError.forbidden(error.message)
            }
        case let .unauthorized(unauthorized):
            switch unauthorized.body {
            case let .json(error):
                throw UpdateProjectServiceError.unauthorized(error.message)
            }
        case let .undocumented(statusCode: statusCode, _):
            throw UpdateProjectServiceError.unknownError(statusCode)
        case let .badRequest(badRequest):
            switch badRequest.body {
            case let .json(error):
                throw UpdateProjectServiceError.badRequest(error.message)
            }
        }
    }
}
