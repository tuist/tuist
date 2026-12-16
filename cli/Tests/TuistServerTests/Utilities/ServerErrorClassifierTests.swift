import Foundation
import OpenAPIRuntime
import Testing
import TuistHTTP

import TestCoverageAttribution
@testable import TuistServer

@Suite(.coverageAttribution)
struct ServerErrorClassifierTests {
    @Test(arguments: [408, 429, 500, 503])
    func discoveryFailuresAreTransient(status: Int) {
        #expect(ServerErrorClassifier.isTransient(GetCacheEndpointServiceError.unknownError(status)))
        #expect(ServerErrorClassifier.isRetryable(GetCacheEndpointServiceError.unknownError(status)))
    }

    @Test(arguments: [401, 403, 404])
    func discoveryRejectionsAreNotTransient(status: Int) {
        #expect(!ServerErrorClassifier.isTransient(GetCacheEndpointServiceError.unknownError(status)))
        #expect(!ServerErrorClassifier.isRetryable(GetCacheEndpointServiceError.unknownError(status)))
    }

    @Test(
        arguments: [408, 429, 500, 502, 503, 599]
    )
    func transientStatusCodesAreTransient(statusCode: Int) {
        #expect(
            ServerErrorClassifier.isTransient(
                RefreshAuthTokenServiceError.unknownError(statusCode)
            )
        )
    }

    @Test(
        arguments: [400, 401, 403, 404]
    )
    func permanentStatusCodesAreNotTransient(statusCode: Int) {
        #expect(
            !ServerErrorClassifier.isTransient(
                RefreshAuthTokenServiceError.unknownError(statusCode)
            )
        )
    }

    @Test func authenticationAndPermissionErrorsAreNotTransient() {
        #expect(
            !ServerErrorClassifier.isTransient(
                RefreshAuthTokenServiceError.unauthorized("Invalid token")
            )
        )
        #expect(
            !ServerErrorClassifier.isTransient(
                RefreshAuthTokenServiceError.badRequest
            )
        )
    }

    @Test(
        arguments: [
            URLError.Code.timedOut,
            .cannotFindHost,
            .cannotConnectToHost,
            .networkConnectionLost,
            .dnsLookupFailed,
            .notConnectedToInternet,
            .resourceUnavailable,
        ]
    )
    func transientURLLoadingErrorsAreTransient(code: URLError.Code) {
        #expect(ServerErrorClassifier.isTransient(URLError(code)))
    }

    @Test func unrelatedErrorsAreNotTransient() {
        #expect(!ServerErrorClassifier.isTransient(NSError(domain: "Test", code: 1)))
    }

    @Test func shardRejectionsAreNotRetryableButStorageFailuresAre() {
        let rejections: [Error] = [
            GetShardServiceError.notFound("Not found"),
            StartShardUploadServiceError.forbidden("Forbidden"),
            MultipartUploadGenerateURLShardsServiceError.unauthorized("Unauthorized"),
            MultipartUploadCompleteShardsServiceError.badRequest("Bad request"),
        ]
        for rejection in rejections {
            #expect(!ServerErrorClassifier.isRetryable(rejection))
        }
        #expect(ServerErrorClassifier.isRetryable(MultipartUploadCompleteShardsServiceError.unknownError(500)))
        #expect(ServerErrorClassifier.isRetryable(GetShardServiceError.unknownError(503)))
    }

    @Test func permissionAndAuthenticationErrorsAreNotRetryable() {
        #expect(!ServerErrorClassifier.isRetryable(GetCacheServiceError.forbidden("Forbidden")))
        #expect(!ServerErrorClassifier.isRetryable(GetCacheServiceError.unauthorized("Unauthorized")))
        #expect(!ServerErrorClassifier.isRetryable(GetCacheServiceError.notFound("Not found")))
        #expect(!ServerErrorClassifier.isRetryable(GetCacheServiceError.paymentRequired("Payment required")))
        #expect(!ServerErrorClassifier.isRetryable(UploadCacheActionItemServiceError.badRequest("Bad request")))
        #expect(!ServerErrorClassifier.isRetryable(MultipartUploadCompleteCacheServiceError.conflict("Conflict")))
    }

    @Test(arguments: [408, 429, 500, 502, 503])
    func retryableStatusCodesAreRetryable(statusCode: Int) {
        #expect(ServerErrorClassifier.isRetryable(GetCacheServiceError.unknownError(statusCode)))
        #expect(ServerErrorClassifier.isRetryable(CreateCommandEventServiceError.unknownError(statusCode)))
    }

    @Test(arguments: [400, 401, 403, 404])
    func permanentStatusCodesAreNotRetryable(statusCode: Int) {
        #expect(!ServerErrorClassifier.isRetryable(GetCacheServiceError.unknownError(statusCode)))
        #expect(!ServerErrorClassifier.isRetryable(CreateCommandEventServiceError.unknownError(statusCode)))
    }

    @Test func throttledAuthorizationDenialsAreNotRetryable() {
        #expect(!ServerErrorClassifier.isRetryable(AuthorizationThrottledError(retryAfterSeconds: 30)))
        #expect(
            !ServerErrorClassifier.isRetryable(
                ClientError(
                    operationID: "downloadCacheArtifact",
                    operationInput: "",
                    causeDescription: "Middleware threw an error.",
                    underlyingError: AuthorizationThrottledError(retryAfterSeconds: nil)
                )
            )
        )
    }

    @Test func unrelatedErrorsAreRetryable() {
        #expect(ServerErrorClassifier.isRetryable(NSError(domain: "Test", code: 1)))
        #expect(ServerErrorClassifier.isRetryable(URLError(.timedOut)))
    }
}
