import Foundation
import TuistServer

protocol RunnerVNCSessionServicing: Sendable {
    func create(jobRef: String, serverURL: URL) async throws -> RunnerShellSession
}

struct RunnerVNCSessionService: RunnerVNCSessionServicing {
    func create(jobRef: String, serverURL: URL) async throws -> RunnerShellSession {
        let client = Client.authenticated(serverURL: serverURL)
        switch try await client.createRunnerVNCSession(query: .init(job_ref: jobRef)) {
        case let .ok(ok):
            switch ok.body {
            case let .json(session):
                guard let websocketURL = URL(string: session.websocket_url) else {
                    throw RunnerShellSessionServiceError.invalidResponse
                }
                return RunnerShellSession(
                    sessionID: session.session_id,
                    workflowJobID: session.workflow_job_id,
                    websocketURL: websocketURL,
                    websocketProtocol: session.websocket_protocol
                )
            }
        case .notFound:
            throw RunnerShellSessionServiceError.runnerSessionNotFound(jobRef: jobRef)
        case let .badRequest(response):
            switch response.body {
            case let .json(error):
                throw RunnerShellSessionServiceError.requestFailed(statusCode: 400, message: error.message)
            }
        case let .unauthorized(response):
            switch response.body {
            case let .json(error):
                throw RunnerShellSessionServiceError.requestFailed(statusCode: 401, message: error.message)
            }
        case let .forbidden(response):
            switch response.body {
            case let .json(error):
                throw RunnerShellSessionServiceError.requestFailed(statusCode: 403, message: error.message)
            }
        case let .unprocessableContent(response):
            switch response.body {
            case let .json(error):
                throw RunnerShellSessionServiceError.requestFailed(statusCode: 422, message: error.message)
            }
        case let .undocumented(statusCode, _):
            throw RunnerShellSessionServiceError.requestFailed(statusCode: statusCode, message: "unexpected response")
        }
    }
}
