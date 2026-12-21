import Foundation
import Mockable
import TuistHTTP

@Mockable
public protocol CreateShardPlanServicing {
    func createShardPlan(
        fullHandle: String,
        serverURL: URL,
        reference: String,
        modules: [String]?,
        parallelizableModules: [String]?,
        testSuites: [String]?,
        skippedTestSuites: [String]?,
        shardMin: Int?,
        shardMax: Int?,
        shardTotal: Int?,
        shardMaxDuration: Int?,
        shardGranularity: Components.Schemas.CreateShardPlanParams.granularityPayload,
        buildRunId: String?,
        gitBranch: String?,
        testImpactRunId: String?
    ) async throws -> Components.Schemas.ShardPlan
}

public enum CreateShardPlanServiceError: LocalizedError, Equatable {
    case unknownError(Int)
    case forbidden(String)
    case notFound(String)
    case unauthorized(String)
    case badRequest(String)
    case serviceUnavailable(String)

    public var errorDescription: String? {
        switch self {
        case let .unknownError(statusCode):
            return "Failed to create shard plan due to an unknown server response of \(statusCode)."
        case let .forbidden(message), let .notFound(message), let .unauthorized(message),
             let .badRequest(message), let .serviceUnavailable(message):
            return message
        }
    }
}

public struct CreateShardPlanService: CreateShardPlanServicing {
    private let fullHandleService: FullHandleServicing
    private let concurrentModules: [String]?

    public init(
        fullHandleService: FullHandleServicing = FullHandleService(),
        concurrentModules: [String]? = nil
    ) {
        self.fullHandleService = fullHandleService
        self.concurrentModules = concurrentModules
    }

    public func createShardPlan(
        fullHandle: String,
        serverURL: URL,
        reference: String,
        modules: [String]?,
        parallelizableModules: [String]?,
        testSuites: [String]?,
        skippedTestSuites: [String]?,
        shardMin: Int?,
        shardMax: Int?,
        shardTotal: Int?,
        shardMaxDuration: Int?,
        shardGranularity: Components.Schemas.CreateShardPlanParams.granularityPayload,
        buildRunId: String?,
        gitBranch: String?,
        testImpactRunId: String?
    ) async throws -> Components.Schemas.ShardPlan {
        let client = Client.authenticated(serverURL: serverURL)
        let handles = try fullHandleService.parse(fullHandle)

        let response = try await client.createShardPlan(
            path: .init(
                account_handle: handles.accountHandle,
                project_handle: handles.projectHandle
            ),
            body: .json(
                .init(
                    build_run_id: buildRunId,
                    concurrent_modules: concurrentModules,
                    git_branch: gitBranch,
                    granularity: .init(rawValue: shardGranularity.rawValue),
                    modules: modules,
                    parallelizable_modules: parallelizableModules,
                    reference: reference,
                    shard_max: shardMax,
                    shard_max_duration: shardMaxDuration,
                    shard_min: shardMin,
                    shard_total: shardTotal,
                    skipped_test_suites: skippedTestSuites,
                    test_impact_run_id: testImpactRunId,
                    test_suites: testSuites
                )
            )
        )

        switch response {
        case let .ok(okResponse):
            switch okResponse.body {
            case let .json(session):
                return session
            }
        case let .forbidden(forbiddenResponse):
            switch forbiddenResponse.body {
            case let .json(error):
                throw CreateShardPlanServiceError.forbidden(error.message)
            }
        case let .unauthorized(unauthorized):
            switch unauthorized.body {
            case let .json(error):
                throw CreateShardPlanServiceError.unauthorized(error.message)
            }
        case let .notFound(notFoundResponse):
            switch notFoundResponse.body {
            case let .json(error):
                throw CreateShardPlanServiceError.notFound(error.message)
            }
        case let .badRequest(badRequestResponse):
            switch badRequestResponse.body {
            case let .json(error):
                throw CreateShardPlanServiceError.badRequest(error.message)
            }
        // The impact run `testImpactRunId` names can't be read yet.
        case let .serviceUnavailable(serviceUnavailable):
            switch serviceUnavailable.body {
            case let .json(error):
                throw CreateShardPlanServiceError.serviceUnavailable(error.message)
            }
        case let .tooManyRequests(tooManyRequests):
            throw AuthorizationThrottledError(
                retryAfterSeconds: tooManyRequests.headers.retry_hyphen_after.flatMap(Int.init)
            )
        case let .undocumented(statusCode, _):
            throw CreateShardPlanServiceError.unknownError(statusCode)
        }
    }
}
