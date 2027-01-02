import FileSystem
import FileSystemTesting
import Foundation
import Mockable
import OpenAPIRuntime
import Path
import Testing
import TuistConstants
import TuistEnvironment
import TuistLogging
import TuistProcess
import TuistSupport
import TuistTesting

import TestCoverageAttribution
@testable import TuistServer

// swiftlint:disable:next type_body_length
@Suite(.coverageAttribution)
struct ServerAuthenticationControllerTests {
    struct TestError: Error, Equatable {}

    private var subject: ServerAuthenticationController!
    private let refreshAuthTokenService: MockRefreshAuthTokenServicing!
    private let refreshOAuthTokenService: MockRefreshOAuthTokenServicing
    private let cachedValueStore: MockCachedValueStoring

    private let accessToken =
        "eyJhbGciOiJIUzUxMiIsInR5cCI6IkpXVCJ9.eyJhdWQiOiJ0dWlzdF9jbG91ZCIsImV4cCI6MTcyMDQyOTgxMiwiaWF0IjoxNzIwNDI5NzUyLCJpc3MiOiJ0dWlzdF9jbG91ZCIsImp0aSI6IjlmZGEwYmRmLTE0MjMtNDhmNi1iNWRmLWM2MDVjMGMwMzBiMiIsIm5iZiI6MTcyMDQyOTc1MSwicmVzb3VyY2UiOiJ1c2VyIiwic3ViIjoiMSIsInR5cCI6ImFjY2VzcyJ9.qsxjD51lHHaQo6NWs-gUxVUhQfyWEe3v3-okM0NIV72vDY-fGgzq9JU2F8DQbdOD8POqWkseCbtO66m_4J9uFw"
    private let refreshToken =
        "eyJhbGciOiJIUzUxMiIsInR5cCI6IkpXVCJ9.eyJhdWQiOiJ0dWlzdF9jbG91ZCIsImV4cCI6MTcyMDQyOTgxMCwiaWF0IjoxNzIwNDI5NzUyLCJpc3MiOiJ0dWlzdF9jbG91ZCIsImp0aSI6IjlmZGEwYmRmLTE0MjMtNDhmNi1iNWRmLWM2MDVjMGMwMzBiMiIsIm5iZiI6MTcyMDQyOTc1MSwicmVzb3VyY2UiOiJ1c2VyIiwic3ViIjoiMSIsInR5cCI6ImFjY2VzcyJ9.UGMOA4nysabRCO0px9ixCW3JTCA6OgYSeVA6X--Xkc8b-YA8ui2SeCL8gV9WvOYeLJA5pvzKUSulVfV1qM4LKg"

    init() throws {
        cachedValueStore = MockCachedValueStoring()
        refreshAuthTokenService = MockRefreshAuthTokenServicing()
        refreshOAuthTokenService = MockRefreshOAuthTokenServicing()
        subject = ServerAuthenticationController(
            refreshAuthTokenService: refreshAuthTokenService,
            refreshOAuthTokenService: refreshOAuthTokenService,
            cachedValueStore: cachedValueStore
        )
    }

    @Test(.withMockedEnvironment(), .withMockedDependencies()) func when_config_token_is_present_and_is_ci() async throws {
        // Given
        let mockEnvironment = try #require(Environment.mocked)
        let serverURL: URL = .test()
        mockEnvironment.variables = [
            Constants.EnvironmentVariables.token: "project-token",
            "CI": "1",
        ]
        let authenticationToken: AuthenticationToken? = nil
        let cachedValueStore = try #require(CachedValueStore.mocked)
        given(cachedValueStore).getValue(
            key: .value("authentication-token-\(serverURL.absoluteString)"),
            computeIfNeeded: .matching { closure in
                Task { try await closure() }
                return true
            }
        ).willReturn(authenticationToken)

        // When
        let got = try await subject.authenticationToken(serverURL: serverURL)

        // Then
        #expect(
            got ==
                .project("project-token")
        )
    }

    @Test(
        .withMockedEnvironment(),
        .withMockedDependencies()
    ) func when_config_token_is_present_and_is_not_ci() async throws {
        // Given
        let mockEnvironment = try #require(Environment.mocked)
        mockEnvironment.variables = [
            Constants.EnvironmentVariables.token: "project-token",
        ]
        let serverCredentialsStore = try #require(ServerCredentialsStore.mocked)
        given(serverCredentialsStore)
            .read(serverURL: .any)
            .willReturn(nil)

        // When
        let got = try await subject.authenticationToken(serverURL: .test())

        // Then
        #expect(got == .project("project-token"))
    }

    @Test(.withMockedEnvironment(), .withMockedDependencies()) func non_expired_access_token_and_is_ci() async throws {
        let date = Date()
        let mockEnvironment = try #require(Environment.mocked)
        mockEnvironment.variables = [
            "CI": "1",
        ]
        try await Date.$now.withValue({ date }) {
            // Given
            let serverURL: URL = .test()
            let serverCredentialsStore = try #require(ServerCredentialsStore.mocked)
            let accessToken = try JWT.make(expiryDate: date.addingTimeInterval(+60), typ: "access")
            let refreshToken = try JWT.make(expiryDate: date.addingTimeInterval(+60), typ: "refresh")

            let authenticationToken: AuthenticationToken? = .user(
                accessToken: try JWT.parse(accessToken.token),
                refreshToken: try JWT.parse(refreshToken.token)
            )

            let storeCredentials: ServerCredentials = .test(
                accessToken: accessToken.token,
                refreshToken: refreshToken.token
            )

            given(serverCredentialsStore).read(serverURL: .value(serverURL)).willReturn(storeCredentials)
            given(cachedValueStore).getValue(
                key: .value("authentication-token-\(serverURL.absoluteString)"),
                computeIfNeeded: .matching { closure in
                    Task { try await closure() }
                    return true
                }
            ).willReturn(authenticationToken)

            // When
            let got = try await subject.authenticationToken(serverURL: .test())

            // Then
            #expect(got == authenticationToken)
        }
    }

    @Test(.withMockedEnvironment(), .withMockedDependencies()) func non_expired_access_token_and_not_ci() async throws {
        let date = Date()
        try await Date.$now.withValue({ date }) {
            // Given
            let serverURL: URL = .test()
            let serverCredentialsStore = try #require(ServerCredentialsStore.mocked)
            let accessToken = try JWT.make(expiryDate: date.addingTimeInterval(+60), typ: "access")
            let refreshToken = try JWT.make(expiryDate: date.addingTimeInterval(+60), typ: "refresh")

            let authenticationToken: AuthenticationToken? = .user(
                accessToken: try JWT.parse(accessToken.token),
                refreshToken: try JWT.parse(refreshToken.token)
            )

            let storeCredentials: ServerCredentials = .test(
                accessToken: accessToken.token,
                refreshToken: refreshToken.token
            )

            given(serverCredentialsStore).read(serverURL: .value(serverURL)).willReturn(storeCredentials)
            given(cachedValueStore).getValue(
                key: .value("authentication-token-\(serverURL.absoluteString)"),
                computeIfNeeded: .matching { closure in
                    Task { try await closure() }
                    return true
                }
            ).willReturn(authenticationToken)

            // When
            let got = try await subject.authenticationToken(serverURL: .test())

            // Then
            #expect(got == authenticationToken)
        }
    }

    @Test(.withMockedEnvironment(), .withMockedDependencies()) func expired_access_token_and_not_ci_and_locking() async throws {
        let date = Date()
        try await Date.$now.withValue({ date }) {
            // Given
            let serverURL: URL = .test()
            let serverCredentialsStore = try #require(ServerCredentialsStore.mocked)
            let accessToken = try JWT.make(expiryDate: date.addingTimeInterval(-100), typ: "access")
            let refreshToken = try JWT.make(expiryDate: date.addingTimeInterval(+60), typ: "refresh")

            let authenticationToken: AuthenticationToken? = .user(
                accessToken: try JWT.parse(accessToken.token),
                refreshToken: try JWT.parse(refreshToken.token)
            )

            let storeCredentials: ServerCredentials = .test(
                accessToken: accessToken.token,
                refreshToken: refreshToken.token
            )

            given(cachedValueStore).getValue(key: .any, computeIfNeeded: .any).willReturn(authenticationToken)

            given(serverCredentialsStore).read(serverURL: .value(serverURL)).willReturn(storeCredentials)

            // When/Then
            try await subject.refreshToken(
                serverURL: serverURL,
                inBackground: false,
                locking: true,
                forceInProcessLock: true
            )
        }
    }

    @Test(.withMockedEnvironment(), .withMockedDependencies()) func non_expired_account_token() async throws {
        let date = Date()
        let mockEnvironment = try #require(Environment.mocked)
        mockEnvironment.variables = [
            "CI": "1",
        ]
        try await Date.$now.withValue({ date }) {
            // Given
            let serverURL: URL = .test()
            let serverCredentialsStore = try #require(ServerCredentialsStore.mocked)
            let accessToken = try JWT.make(expiryDate: date.addingTimeInterval(+60), typ: "access", type: "account")

            let authenticationToken: AuthenticationToken? = .account(try JWT.parse(accessToken.token))

            let storeCredentials: ServerCredentials = .test(
                accessToken: accessToken.token,
                refreshToken: ""
            )

            given(serverCredentialsStore).read(serverURL: .value(serverURL)).willReturn(storeCredentials)
            given(cachedValueStore).getValue(
                key: .value("authentication-token-\(serverURL.absoluteString)"),
                computeIfNeeded: .matching { closure in
                    Task { try await closure() }
                    return true
                }
            ).willReturn(authenticationToken)

            // When
            let got = try await subject.authenticationToken(serverURL: .test())

            // Then
            #expect(got == authenticationToken)
        }
    }

    @Test(.withMockedEnvironment(), .withMockedDependencies()) mutating func memoizes_a_valid_token_across_calls() async throws {
        // A burst of resolutions of the same valid token reads the credential store
        // (the keychain on macOS) once, not per call — this is what kept the CAS
        // daemon from paying a per-op keychain read on every artifact request.
        let date = Date()
        subject = ServerAuthenticationController(
            refreshAuthTokenService: refreshAuthTokenService,
            cachedValueStore: CachedValueStore()
        )
        try await Date.$now.withValue({ date }) {
            let serverURL: URL = .test()
            let serverCredentialsStore = try #require(ServerCredentialsStore.mocked)
            let accessToken = try JWT.make(expiryDate: date.addingTimeInterval(+600), typ: "access")
            let refreshToken = try JWT.make(expiryDate: date.addingTimeInterval(+3600), typ: "refresh")
            let storeCredentials: ServerCredentials = .test(
                accessToken: accessToken.token,
                refreshToken: refreshToken.token
            )
            given(serverCredentialsStore).read(serverURL: .value(serverURL)).willReturn(storeCredentials)

            let expected: AuthenticationToken = .user(
                accessToken: try JWT.parse(accessToken.token),
                refreshToken: try JWT.parse(refreshToken.token)
            )
            for _ in 0 ..< 10 {
                #expect(try await subject.authenticationToken(serverURL: serverURL) == expected)
            }

            verify(serverCredentialsStore).read(serverURL: .value(serverURL)).called(1)
        }
    }

    @Test(
        .withMockedEnvironment(),
        .withMockedDependencies(),
        arguments: [false, true]
    ) func expired_account_token_renews_only_with_a_workload_identity(hasWorkloadIdentity: Bool) async throws {
        let exchangeOIDCTokenService = MockExchangeOIDCTokenServicing()
        let subject = ServerAuthenticationController(
            refreshAuthTokenService: refreshAuthTokenService,
            refreshOAuthTokenService: refreshOAuthTokenService,
            exchangeOIDCTokenService: exchangeOIDCTokenService,
            cachedValueStore: CachedValueStore(backend: .inSystemProcess)
        )
        let mockEnvironment = try #require(Environment.mocked)
        mockEnvironment.variables = hasWorkloadIdentity ? ["TUIST_OIDC_TOKEN": "workload-identity-token"] : ["CI": "1"]
        let date = Date()
        try await Date.$now.withValue({ date }) {
            // Given
            let serverURL: URL = .test()
            let serverCredentialsStore = try #require(ServerCredentialsStore.mocked)
            let expiredToken = try JWT.make(expiryDate: date.addingTimeInterval(-100), typ: "access", type: "account")
            let renewedToken = try JWT.make(expiryDate: date.addingTimeInterval(+3600), typ: "access", type: "account")
            let stored = TestStore(ServerCredentials.test(accessToken: expiredToken.token, refreshToken: nil))
            given(serverCredentialsStore).read(serverURL: .value(serverURL)).willProduce { _ in stored.value }
            given(serverCredentialsStore).store(credentials: .any, serverURL: .any).willProduce { credentials, _ in
                stored.value = credentials
            }
            given(exchangeOIDCTokenService)
                .exchangeOIDCToken(oidcToken: .any, serverURL: .any)
                .willReturn(renewedToken.token)

            // When / Then
            if hasWorkloadIdentity {
                let got = try await subject.authenticationToken(serverURL: serverURL)
                #expect(got == .account(try JWT.parse(renewedToken.token)))
            } else {
                // Nothing can renew it, so the lookup fails at once rather than retrying under the refresh lock.
                await #expect(throws: ServerAuthenticationControllerError.workloadSessionExpired(serverURL: serverURL)) {
                    try await subject.authenticationToken(serverURL: serverURL)
                }
                verify(exchangeOIDCTokenService).exchangeOIDCToken(oidcToken: .any, serverURL: .any).called(0)
            }
        }
    }

    @Test(.withMockedEnvironment(), .withMockedDependencies())
    func expired_account_token_fails_at_once_when_the_server_refuses_the_workload_identity() async throws {
        let exchangeOIDCTokenService = MockExchangeOIDCTokenServicing()
        let subject = ServerAuthenticationController(
            refreshAuthTokenService: refreshAuthTokenService,
            refreshOAuthTokenService: refreshOAuthTokenService,
            exchangeOIDCTokenService: exchangeOIDCTokenService,
            cachedValueStore: CachedValueStore(backend: .inSystemProcess)
        )
        let mockEnvironment = try #require(Environment.mocked)
        mockEnvironment.variables = ["TUIST_OIDC_TOKEN": "ended-command-token"]
        let date = Date()
        try await Date.$now.withValue({ date }) {
            // Given
            let serverURL: URL = .test()
            let serverCredentialsStore = try #require(ServerCredentialsStore.mocked)
            let expiredToken = try JWT.make(expiryDate: date.addingTimeInterval(-100), typ: "access", type: "account")
            given(serverCredentialsStore).read(serverURL: .value(serverURL))
                .willReturn(.test(accessToken: expiredToken.token, refreshToken: nil))
            let reason = "The sandbox command this token was minted for is no longer running."
            given(exchangeOIDCTokenService)
                .exchangeOIDCToken(oidcToken: .any, serverURL: .any)
                .willThrow(ExchangeOIDCTokenServiceError.unauthorized(reason))

            // When / Then: the CLI refreshes in the background, which polled a helper process until timing out.
            try await ServerAuthenticationConfig.$current.withValue(ServerAuthenticationConfig(backgroundRefresh: true)) {
                await #expect(
                    throws: ServerAuthenticationControllerError.workloadSessionRenewalRefused(
                        serverURL: serverURL, reason: reason
                    )
                ) {
                    try await subject.authenticationToken(serverURL: serverURL)
                }
            }
            verify(exchangeOIDCTokenService).exchangeOIDCToken(oidcToken: .any, serverURL: .any).called(1)
        }
    }

    @Test(
        .withMockedEnvironment(),
        .withMockedDependencies()
    ) mutating func expired_access_token_and_not_ci_and_locking_and_failing_refresh() async throws {
        let date = Date()
        subject = ServerAuthenticationController(
            refreshAuthTokenService: refreshAuthTokenService,
            cachedValueStore: CachedValueStore()
        )
        let serverCredentialsStore = MockServerCredentialsStoring()
        let serverURL: URL = .test()
        let error = RefreshAuthTokenServiceError.unauthorized("Invalid token")
        given(refreshAuthTokenService).refreshTokens(serverURL: .value(serverURL), refreshToken: .any).willThrow(error)
        given(serverCredentialsStore).delete(serverURL: .value(serverURL)).willReturn()
        given(serverCredentialsStore).store(credentials: .any, serverURL: .value(serverURL)).willReturn()

        try await ServerCredentialsStore.$current.withValue(serverCredentialsStore) {
            try await Date.$now.withValue({ date }) {
                // Given
                let serverCredentialsStore = try #require(ServerCredentialsStore.mocked)
                let accessToken = try JWT.make(expiryDate: date.addingTimeInterval(-100), typ: "access")
                let refreshToken = try JWT.make(expiryDate: date.addingTimeInterval(+60), typ: "refresh")

                let storeCredentials: ServerCredentials = .test(
                    accessToken: accessToken.token,
                    refreshToken: refreshToken.token
                )

                given(serverCredentialsStore).read(serverURL: .value(serverURL)).willReturn(storeCredentials)

                // When/Then
                await #expect(throws: error, performing: {
                    try await subject.refreshToken(
                        serverURL: serverURL,
                        inBackground: false,
                        locking: true,
                        forceInProcessLock: true
                    )
                })
            }
        }
    }

    @Test(
        .withMockedEnvironment(),
        .withMockedDependencies()
    ) func authenticationToken_without_refresh_returns_nil_for_expired_token() async throws {
        let date = Date()
        try await Date.$now.withValue({ date }) {
            // Given
            let serverURL: URL = .test()
            let serverCredentialsStore = try #require(ServerCredentialsStore.mocked)
            let accessToken = try JWT.make(expiryDate: date.addingTimeInterval(-100), typ: "access")
            let refreshToken = try JWT.make(expiryDate: date.addingTimeInterval(+60), typ: "refresh")
            let storeCredentials: ServerCredentials = .test(
                accessToken: accessToken.token,
                refreshToken: refreshToken.token
            )
            given(serverCredentialsStore).read(serverURL: .value(serverURL)).willReturn(storeCredentials)

            // When
            let got = try await subject.authenticationToken(serverURL: serverURL, refreshIfNeeded: false)

            // Then
            #expect(got == nil)
            verify(refreshAuthTokenService)
                .refreshTokens(serverURL: .any, refreshToken: .any)
                .called(0)
        }
    }

    @Test(
        .withMockedEnvironment(),
        .withMockedDependencies()
    ) func authenticationToken_without_refresh_returns_valid_token() async throws {
        let date = Date()
        try await Date.$now.withValue({ date }) {
            // Given
            let serverURL: URL = .test()
            let serverCredentialsStore = try #require(ServerCredentialsStore.mocked)
            let accessToken = try JWT.make(expiryDate: date.addingTimeInterval(+600), typ: "access")
            let refreshToken = try JWT.make(expiryDate: date.addingTimeInterval(+3600), typ: "refresh")
            let storeCredentials: ServerCredentials = .test(
                accessToken: accessToken.token,
                refreshToken: refreshToken.token
            )
            given(serverCredentialsStore).read(serverURL: .value(serverURL)).willReturn(storeCredentials)

            // When
            let got = try await subject.authenticationToken(serverURL: serverURL, refreshIfNeeded: false)

            // Then
            #expect(
                got == .user(
                    accessToken: try JWT.parse(accessToken.token),
                    refreshToken: try JWT.parse(refreshToken.token)
                )
            )
            verify(refreshAuthTokenService)
                .refreshTokens(serverURL: .any, refreshToken: .any)
                .called(0)
        }
    }

    @Test(
        .withMockedEnvironment(),
        .withMockedDependencies()
    ) mutating func force_refresh_refreshes_non_expired_user_token() async throws {
        let date = Date()
        subject = ServerAuthenticationController(
            refreshAuthTokenService: refreshAuthTokenService,
            cachedValueStore: CachedValueStore()
        )
        try await Date.$now.withValue({ date }) {
            // Given
            let serverURL: URL = .test()
            let serverCredentialsStore = try #require(ServerCredentialsStore.mocked)
            let accessToken = try JWT.make(expiryDate: date.addingTimeInterval(+600), typ: "access")
            let refreshToken = try JWT.make(expiryDate: date.addingTimeInterval(+3600), typ: "refresh")
            let refreshedAccessToken = try JWT.make(expiryDate: date.addingTimeInterval(+1200), typ: "access")
            let refreshedRefreshToken = try JWT.make(expiryDate: date.addingTimeInterval(+7200), typ: "refresh")
            let storeCredentials: ServerCredentials = .test(
                accessToken: accessToken.token,
                refreshToken: refreshToken.token
            )
            let refreshedTokens = ServerAuthenticationTokens(
                accessToken: refreshedAccessToken.token,
                refreshToken: refreshedRefreshToken.token
            )

            given(serverCredentialsStore).read(serverURL: .value(serverURL)).willReturn(storeCredentials)
            given(serverCredentialsStore).store(credentials: .any, serverURL: .value(serverURL)).willReturn()
            given(refreshAuthTokenService)
                .refreshTokens(serverURL: .value(serverURL), refreshToken: .value(refreshToken.token))
                .willReturn(refreshedTokens)

            // When
            try await subject.refreshToken(
                serverURL: serverURL,
                inBackground: false,
                locking: true,
                forceInProcessLock: true
            )

            // Then
            verify(refreshAuthTokenService)
                .refreshTokens(serverURL: .value(serverURL), refreshToken: .value(refreshToken.token))
                .called(1)
        }
    }

    @Test(
        .withMockedEnvironment(),
        .withMockedDependencies()
    ) func executeRefresh_sets_cache_expiration_before_access_token_expiry() async throws {
        let date = Date(timeIntervalSince1970: TimeInterval(Int(Date().timeIntervalSince1970)))
        try await Date.$now.withValue({ date }) {
            // Given
            let subject = ServerAuthenticationController(cachedValueStore: CachedValueStore())
            let serverURL: URL = .test()
            let serverCredentialsStore = try #require(ServerCredentialsStore.mocked)

            let accessToken = try JWT.make(expiryDate: date.addingTimeInterval(+600), typ: "access")
            let refreshToken = try JWT.make(expiryDate: date.addingTimeInterval(+3600), typ: "refresh")
            let storeCredentials: ServerCredentials = .test(
                accessToken: accessToken.token,
                refreshToken: refreshToken.token
            )

            given(serverCredentialsStore).read(serverURL: .value(serverURL)).willReturn(storeCredentials)

            // When
            let result = try await subject.executeRefresh(serverURL: serverURL, forceRefresh: false)

            // Then
            let expiresAt = try #require(result?.expiresAt)
            #expect(expiresAt == date.addingTimeInterval(+570))
        }
    }

    @Test(
        .withMockedEnvironment(),
        .withMockedDependencies()
    ) func executeRefresh_preserves_transient_client_errors() async throws {
        let subject = ServerAuthenticationController(
            refreshAuthTokenService: refreshAuthTokenService,
            cachedValueStore: CachedValueStore(backend: .inSystemProcess)
        )
        let date = Date()
        try await Date.$now.withValue({ date }) {
            let serverURL: URL = .test()
            let serverCredentialsStore = try #require(ServerCredentialsStore.mocked)
            let accessToken = try JWT.make(expiryDate: date.addingTimeInterval(-100), typ: "access")
            let refreshToken = try JWT.make(expiryDate: date.addingTimeInterval(+3600), typ: "refresh")
            let storeCredentials: ServerCredentials = .test(
                accessToken: accessToken.token,
                refreshToken: refreshToken.token
            )
            let error = ClientError(
                operationID: "refreshToken",
                operationInput: "",
                causeDescription: "Request timed out",
                underlyingError: URLError(.timedOut)
            )

            given(serverCredentialsStore).read(serverURL: .value(serverURL)).willReturn(storeCredentials)
            given(refreshAuthTokenService)
                .refreshTokens(serverURL: .value(serverURL), refreshToken: .value(refreshToken.token))
                .willThrow(error)

            await #expect(throws: ClientError.self) {
                try await subject.executeRefresh(serverURL: serverURL, forceRefresh: false)
            }
        }
    }

    @Test(
        .withMockedEnvironment(),
        .withMockedDependencies()
    ) mutating func cached_token_expires_before_refresh_buffer_so_long_running_process_refreshes() async throws {
        let realNow = Date(timeIntervalSince1970: TimeInterval(Int(Date().timeIntervalSince1970)))
        let firstRequestTime = realNow.addingTimeInterval(-20)
        let accessTokenExpiryDate = realNow.addingTimeInterval(+20)
        let refreshedTokens = try Self.makeTokens(date: realNow)
        let countingRefreshService = CountingRefreshAuthTokenService(tokens: refreshedTokens)
        subject = ServerAuthenticationController(
            refreshAuthTokenService: countingRefreshService,
            cachedValueStore: CachedValueStore(backend: .inSystemProcess)
        )

        // Given
        let serverURL: URL = .test()
        let serverCredentialsStore = try #require(ServerCredentialsStore.mocked)
        let accessToken = try JWT.make(expiryDate: accessTokenExpiryDate, typ: "access")
        let refreshToken = try JWT.make(expiryDate: realNow.addingTimeInterval(+3600), typ: "refresh")
        let storeCredentials: ServerCredentials = .test(
            accessToken: accessToken.token,
            refreshToken: refreshToken.token
        )

        given(serverCredentialsStore).read(serverURL: .value(serverURL)).willReturn(storeCredentials)
        given(serverCredentialsStore).store(credentials: .any, serverURL: .value(serverURL)).willReturn()

        // When
        let firstToken = try await Date.$now.withValue({ firstRequestTime }) {
            try await subject.inProcessLockedRefresh(serverURL: serverURL, forceRefresh: false)
        }
        let secondToken = try await Date.$now.withValue({ realNow }) {
            try await subject.inProcessLockedRefresh(serverURL: serverURL, forceRefresh: false)
        }

        // Then
        #expect(firstToken?.value == accessToken.token)
        #expect(secondToken?.value == refreshedTokens.accessToken)
        #expect(await countingRefreshService.callCount == 1)
    }

    @Test(
        .withMockedEnvironment(),
        .withMockedDependencies()
    ) mutating func concurrent_force_refreshes_for_same_token_coalesce_into_single_request() async throws {
        let date = Date()
        let countingRefreshService = CountingRefreshAuthTokenService(
            tokens: try Self.makeTokens(date: date)
        )
        subject = ServerAuthenticationController(
            refreshAuthTokenService: countingRefreshService,
            cachedValueStore: CachedValueStore(backend: .inSystemProcess)
        )
        let serverCredentialsStore = try #require(ServerCredentialsStore.mocked)
        let serverURL: URL = .test()

        let accessToken = try JWT.make(expiryDate: date.addingTimeInterval(+600), typ: "access")
        let refreshToken = try JWT.make(expiryDate: date.addingTimeInterval(+3600), typ: "refresh")
        let storeCredentials: ServerCredentials = .test(
            accessToken: accessToken.token,
            refreshToken: refreshToken.token
        )

        given(serverCredentialsStore).read(serverURL: .value(serverURL)).willReturn(storeCredentials)
        given(serverCredentialsStore).store(credentials: .any, serverURL: .value(serverURL)).willReturn()

        let subjectCopy = subject!
        try await Date.$now.withValue({ date }) {
            try await withThrowingTaskGroup(of: Void.self) { group in
                for _ in 0 ..< 10 {
                    group.addTask {
                        try await subjectCopy.refreshToken(
                            serverURL: serverURL,
                            inBackground: false,
                            locking: true,
                            forceInProcessLock: true
                        )
                    }
                }
                try await group.waitForAll()
            }
        }

        let callCount = await countingRefreshService.callCount
        #expect(callCount == 1, "Expected forced refreshes for the same token to coalesce, got \(callCount) calls")
    }

    @Test(
        .inTemporaryDirectory,
        .withMockedEnvironment(),
        .withMockedDependencies(),
        arguments: [
            (false, false, false), (false, true, false), (true, false, false), (true, true, false),
            (false, false, true), (false, true, true), (true, false, true), (true, true, true),
        ]
    ) func concurrent_helper_and_foreground_refreshes_preserve_the_session(
        forceRefresh: Bool,
        trailingSlash: Bool,
        inProcess: Bool
    ) async throws {
        let date = Date()
        let serverURL: URL = .test()
        let foregroundURL = try #require(URL(string: serverURL.absoluteString + (trailingSlash ? "/" : "")))
        let accessToken = try JWT.make(expiryDate: date.addingTimeInterval(-100), typ: "access")
        let refreshToken = try JWT.make(expiryDate: date.addingTimeInterval(3600), typ: "refresh")
        let refreshedTokens = try Self.makeTokens(date: date)
        let forcedTokens = try Self.makeTokens(date: date.addingTimeInterval(1))
        let expectedTokens = forceRefresh ? forcedTokens : refreshedTokens
        let rotatingService = RotatingRefreshAuthTokenService(
            refreshToken: refreshToken.token,
            tokens: [refreshedTokens, forcedTokens]
        )
        let credentialsStore = ServerCredentialsStore(
            backend: .fileSystem,
            configDirectory: try #require(FileSystem.temporaryTestDirectory)
        )
        try await credentialsStore.store(
            credentials: .test(accessToken: accessToken.token, refreshToken: refreshToken.token),
            serverURL: serverURL
        )
        let helperCache = CachedValueStore(backend: inProcess ? .inSystemProcess : .fileSystem)
        let helper = ServerAuthenticationController(
            refreshAuthTokenService: rotatingService,
            cachedValueStore: helperCache
        )
        let gateAttempt = AsyncStream<Bool>.makeStream()
        let foreground = ServerAuthenticationController(
            refreshAuthTokenService: rotatingService,
            cachedValueStore: inProcess ? helperCache : CachedValueStore(backend: .fileSystem)
        )
        let logger = Logger(label: "refresh-contention") { _ in
            RefreshContentionLogHandler(attempted: gateAttempt.continuation)
        }

        try await ServerCredentialsStore.$current.withValue(credentialsStore) {
            let helperTask = Task {
                try await helper.refreshToken(
                    serverURL: serverURL,
                    inBackground: false,
                    locking: false,
                    forceInProcessLock: false
                )
            }
            await rotatingService.waitUntilRefreshing()
            let foregroundTask = Task {
                try await Logger.$current.withValue(logger) {
                    if forceRefresh {
                        try await foreground.refreshToken(serverURL: foregroundURL)
                    } else {
                        let token = try await foreground.authenticationToken(serverURL: foregroundURL)
                        #expect(token?.value == refreshedTokens.accessToken)
                    }
                }
            }
            let deadline = Task {
                try await Task.sleep(for: .seconds(5))
                gateAttempt.continuation.yield(false)
                gateAttempt.continuation.finish()
            }
            for await attempted in gateAttempt.stream {
                #expect(attempted, "The foreground caller must reach the refresh gate before the helper completes")
            }
            deadline.cancel()
            await rotatingService.completeFirstRefresh()
            let helperResult = await helperTask.result
            let foregroundResult = await foregroundTask.result
            try helperResult.get()
            try foregroundResult.get()
        }

        let credentials = try await credentialsStore.get(serverURL: serverURL)
        #expect(credentials.accessToken == expectedTokens.accessToken)
        #expect(credentials.refreshToken == expectedTokens.refreshToken)
    }

    @Test(
        .withMockedEnvironment(),
        .withMockedDependencies()
    ) mutating func concurrent_refresh_with_in_process_locking_coalesces_into_single_request() async throws {
        // Confirms the fix: routing expired tokens through
        // `inProcessLockedRefresh` serialises concurrent callers on the
        // `CachedValueStore` actor, so only a single refresh request reaches
        // the server regardless of how many API calls fire in parallel. This
        // is the path the iOS `#else` branch now uses after #10276.
        let date = Date()
        let countingRefreshService = CountingRefreshAuthTokenService(
            tokens: try Self.makeTokens(date: date)
        )
        subject = ServerAuthenticationController(
            refreshAuthTokenService: countingRefreshService,
            cachedValueStore: CachedValueStore()
        )
        let serverCredentialsStore = MockServerCredentialsStoring()
        let serverURL: URL = .test()

        let accessToken = try JWT.make(expiryDate: date.addingTimeInterval(-100), typ: "access")
        let refreshToken = try JWT.make(expiryDate: date.addingTimeInterval(+3600), typ: "refresh")
        let storeCredentials: ServerCredentials = .test(
            accessToken: accessToken.token,
            refreshToken: refreshToken.token
        )

        given(serverCredentialsStore).read(serverURL: .value(serverURL)).willReturn(storeCredentials)
        given(serverCredentialsStore).store(credentials: .any, serverURL: .value(serverURL)).willReturn()

        let subjectCopy = subject!
        try await ServerCredentialsStore.$current.withValue(serverCredentialsStore) {
            try await Date.$now.withValue({ date }) {
                try await withThrowingTaskGroup(of: Void.self) { group in
                    for _ in 0 ..< 10 {
                        group.addTask {
                            try await subjectCopy.refreshToken(
                                serverURL: serverURL,
                                inBackground: false,
                                locking: true,
                                forceInProcessLock: true
                            )
                        }
                    }
                    try await group.waitForAll()
                }
            }
        }

        let callCount = await countingRefreshService.callCount
        #expect(callCount == 1, "Expected coalesced callers to issue exactly one refresh, got \(callCount) calls")
    }

    @Test(
        .withMockedEnvironment(),
        .withMockedDependencies()
    ) mutating func background_refresh_times_out_when_lockfile_holder_does_not_finish_in_time() async throws {
        // Regression test for users hitting "The refreshing of the access and refresh token pair
        // for the URL https://tuist.dev failed after N seconds."
        //
        // The default CLI flow takes the (.expired, true, true) branch (background refresh with
        // locking) which polls for at most maxAttempts*retryInterval = 30*500ms = 15s waiting for
        // a `tuist auth refresh-token` subprocess to write the new credentials. If another
        // process is already refreshing (its `auth-locks` lockfile is fresh, < 10s old) the
        // current process just polls and times out if the holder doesn't finish in time.
        //
        // We pre-create a fresh lockfile to simulate an in-flight peer subprocess that never
        // completes. That deterministically drives the polling loop to its 15s timeout without
        // needing a real subprocess.
        let date = Date()
        let serverURL: URL = .test()

        // The polling loop now extends past the 10s lockfile-staleness window,
        // so the controller will eventually try to spawn a refresh subprocess
        // via `BackgroundProcessRunning`. Stub it out with a no-op so the test
        // doesn't try to launch the test runner binary as `tuist auth refresh-token`.
        let backgroundProcessRunner = MockBackgroundProcessRunning()
        given(backgroundProcessRunner).runInBackground(.any, environment: .any).willReturn()

        subject = ServerAuthenticationController(
            refreshAuthTokenService: refreshAuthTokenService,
            backgroundProcessRunner: backgroundProcessRunner,
            cachedValueStore: CachedValueStore(backend: .fileSystem)
        )

        let serverCredentialsStore = try #require(ServerCredentialsStore.mocked)
        let accessToken = try JWT.make(expiryDate: date.addingTimeInterval(-100), typ: "access")
        let refreshToken = try JWT.make(expiryDate: date.addingTimeInterval(+3600), typ: "refresh")
        let storeCredentials: ServerCredentials = .test(
            accessToken: accessToken.token,
            refreshToken: refreshToken.token
        )
        given(serverCredentialsStore).read(serverURL: .value(serverURL)).willReturn(storeCredentials)

        let fileSystem = FileSystem()
        let key = "token_\(serverURL.absoluteString)"
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
            .replacingOccurrences(of: " ", with: "_")
        let lockfilePath = Environment.current.stateDirectory
            .appending(component: "auth-locks")
            .appending(component: "\(key).lock")
        try await fileSystem.makeDirectory(at: lockfilePath.parentDirectory)
        try await fileSystem.touch(lockfilePath)

        // When/Then
        let subjectCopy = subject!
        try await Date.$now.withValue({ date }) {
            try await ServerAuthenticationConfig.$current
                .withValue(ServerAuthenticationConfig(backgroundRefresh: true)) {
                    await #expect(
                        throws: ServerAuthenticationControllerError.timedOut(
                            seconds: 15,
                            serverURL: serverURL
                        )
                    ) {
                        try await subjectCopy.authenticationToken(serverURL: serverURL)
                    }
                }
        }
    }

    @Test(
        .withMockedEnvironment(),
        .withMockedDependencies()
    ) func executeRefresh_refreshes_expired_oauth_account_token_through_oauth_grant() async throws {
        let subject = ServerAuthenticationController(
            refreshAuthTokenService: refreshAuthTokenService,
            refreshOAuthTokenService: refreshOAuthTokenService,
            cachedValueStore: CachedValueStore(backend: .inSystemProcess)
        )
        let date = Date()
        try await Date.$now.withValue({ date }) {
            // Given
            let serverURL: URL = .test()
            let serverCredentialsStore = try #require(ServerCredentialsStore.mocked)
            let accessToken = try JWT.make(expiryDate: date.addingTimeInterval(-100), typ: "access_token", type: "account")
            let refreshToken = try JWT.make(expiryDate: date.addingTimeInterval(+3600), typ: "refresh_token", type: "account")
            let newAccessToken = try JWT.make(expiryDate: date.addingTimeInterval(+86400), typ: "access_token", type: "account")
            let newRefreshToken = try JWT.make(
                expiryDate: date.addingTimeInterval(+2_592_000),
                typ: "refresh_token",
                type: "account"
            )

            given(serverCredentialsStore).read(serverURL: .value(serverURL)).willReturn(
                .test(accessToken: accessToken.token, refreshToken: refreshToken.token)
            )
            given(serverCredentialsStore).store(credentials: .any, serverURL: .any).willReturn()
            given(refreshOAuthTokenService)
                .refreshTokens(serverURL: .value(serverURL), refreshToken: .value(refreshToken.token))
                .willReturn(ServerAuthenticationTokens(accessToken: newAccessToken.token, refreshToken: newRefreshToken.token))

            // When
            let result = try await subject.executeRefresh(serverURL: serverURL, forceRefresh: false)

            // Then
            #expect(
                result?.value == .user(
                    accessToken: try JWT.parse(newAccessToken.token),
                    refreshToken: try JWT.parse(newRefreshToken.token)
                )
            )
            verify(serverCredentialsStore)
                .store(
                    credentials: .value(ServerCredentials(
                        accessToken: newAccessToken.token,
                        refreshToken: newRefreshToken.token
                    )),
                    serverURL: .value(serverURL)
                )
                .called(1)
            verify(refreshAuthTokenService).refreshTokens(serverURL: .any, refreshToken: .any).called(0)
        }
    }

    @Test(
        .withMockedEnvironment(),
        .withMockedDependencies(),
        arguments: ["account", "personal"]
    ) mutating func authenticationToken_refreshes_an_expired_oauth_token_once(type: String) async throws {
        let date = Date(timeIntervalSince1970: TimeInterval(Int(Date().timeIntervalSince1970)))
        subject = ServerAuthenticationController(
            refreshAuthTokenService: refreshAuthTokenService,
            refreshOAuthTokenService: refreshOAuthTokenService,
            cachedValueStore: CachedValueStore(backend: .inSystemProcess)
        )
        let serverURL: URL = .test()
        let serverCredentialsStore = MockServerCredentialsStoring()
        let accessToken = try JWT.make(expiryDate: date.addingTimeInterval(-100), typ: "access_token", type: type)
        let refreshToken = try JWT.make(expiryDate: date.addingTimeInterval(+3600), typ: "refresh_token", type: type)
        let newAccessToken = try JWT.make(expiryDate: date.addingTimeInterval(+86400), typ: "access_token", type: type)
        let newRefreshToken = try JWT.make(
            expiryDate: date.addingTimeInterval(+2_592_000),
            typ: "refresh_token",
            type: type
        )
        let credentialsBox = TestStore<ServerCredentials?>(
            .test(accessToken: accessToken.token, refreshToken: refreshToken.token, oauthClientID: "self-hosted-client")
        )
        given(serverCredentialsStore).read(serverURL: .value(serverURL)).willProduce { _ in credentialsBox.value }
        given(serverCredentialsStore).store(credentials: .any, serverURL: .value(serverURL)).willProduce { credentials, _ in
            credentialsBox.value = credentials
        }
        given(refreshOAuthTokenService)
            .refreshTokens(serverURL: .value(serverURL), refreshToken: .value(refreshToken.token))
            .willReturn(ServerAuthenticationTokens(accessToken: newAccessToken.token, refreshToken: newRefreshToken.token))

        let expected: AuthenticationToken = .user(
            accessToken: try JWT.parse(newAccessToken.token),
            refreshToken: try JWT.parse(newRefreshToken.token)
        )
        let subject = subject!
        let tokens = try await ServerCredentialsStore.$current.withValue(serverCredentialsStore) {
            try await Date.$now.withValue({ date }) {
                [
                    try await subject.authenticationToken(serverURL: serverURL),
                    try await subject.authenticationToken(serverURL: serverURL),
                ]
            }
        }

        #expect(tokens == [expected, expected])
        #expect(credentialsBox.value?.oauthClientID == "self-hosted-client")
        verify(refreshOAuthTokenService).refreshTokens(serverURL: .any, refreshToken: .any).called(1)
        verify(refreshAuthTokenService).refreshTokens(serverURL: .any, refreshToken: .any).called(0)
    }

    @Test(
        .withMockedEnvironment(),
        .withMockedDependencies()
    ) func executeRefresh_does_not_refresh_account_token_without_account_refresh_token() async throws {
        let subject = ServerAuthenticationController(
            refreshAuthTokenService: refreshAuthTokenService,
            refreshOAuthTokenService: refreshOAuthTokenService,
            cachedValueStore: CachedValueStore(backend: .inSystemProcess)
        )
        let date = Date()
        try await Date.$now.withValue({ date }) {
            // Given
            let serverURL: URL = .test()
            let serverCredentialsStore = try #require(ServerCredentialsStore.mocked)
            let accessToken = try JWT.make(expiryDate: date.addingTimeInterval(-100), typ: "access", type: "account")
            let userRefreshToken = try JWT.make(expiryDate: date.addingTimeInterval(+3600), typ: "refresh")

            for refreshToken in [nil, "", userRefreshToken.token] {
                given(serverCredentialsStore).read(serverURL: .value(serverURL)).willReturn(
                    .test(accessToken: accessToken.token, refreshToken: refreshToken)
                )

                // When
                let result = try await subject.executeRefresh(serverURL: serverURL, forceRefresh: false)

                // Then
                #expect(result?.value == .account(try JWT.parse(accessToken.token)))
            }
            verify(refreshOAuthTokenService).refreshTokens(serverURL: .any, refreshToken: .any).called(0)
            verify(refreshAuthTokenService).refreshTokens(serverURL: .any, refreshToken: .any).called(0)
        }
    }

    @Test(
        .withMockedEnvironment(),
        .withMockedDependencies()
    ) func executeRefresh_renews_an_expiring_workload_identity_session() async throws {
        let exchangeOIDCTokenService = MockExchangeOIDCTokenServicing()
        let subject = ServerAuthenticationController(
            refreshAuthTokenService: refreshAuthTokenService,
            refreshOAuthTokenService: refreshOAuthTokenService,
            exchangeOIDCTokenService: exchangeOIDCTokenService,
            cachedValueStore: CachedValueStore(backend: .inSystemProcess)
        )
        let mockEnvironment = try #require(Environment.mocked)
        mockEnvironment.variables = ["TUIST_OIDC_TOKEN": "workload-identity-token"]
        let date = Date()
        try await Date.$now.withValue({ date }) {
            // Given
            let serverURL: URL = .test()
            let serverCredentialsStore = try #require(ServerCredentialsStore.mocked)
            let expiringToken = try JWT.make(expiryDate: date.addingTimeInterval(+10), typ: "access", type: "account")
            let validToken = try JWT.make(expiryDate: date.addingTimeInterval(+600), typ: "access", type: "account")
            let renewedToken = try JWT.make(expiryDate: date.addingTimeInterval(+3600), typ: "access", type: "account")
            given(serverCredentialsStore).store(credentials: .any, serverURL: .any).willReturn()
            given(exchangeOIDCTokenService)
                .exchangeOIDCToken(oidcToken: .value("workload-identity-token"), serverURL: .value(serverURL))
                .willReturn(renewedToken.token)

            // When
            given(serverCredentialsStore).read(serverURL: .value(serverURL)).willReturn(
                .test(accessToken: validToken.token, refreshToken: nil)
            )
            let validResult = try await subject.executeRefresh(serverURL: serverURL, forceRefresh: false)
            given(serverCredentialsStore).read(serverURL: .value(serverURL)).willReturn(
                .test(accessToken: expiringToken.token, refreshToken: nil)
            )
            let expiringResult = try await subject.executeRefresh(serverURL: serverURL, forceRefresh: false)

            // Then
            #expect(validResult?.value == .account(try JWT.parse(validToken.token)))
            #expect(expiringResult?.value == .account(try JWT.parse(renewedToken.token)))
            verify(exchangeOIDCTokenService).exchangeOIDCToken(oidcToken: .any, serverURL: .any).called(1)
            verify(serverCredentialsStore)
                .store(credentials: .value(ServerCredentials(accessToken: renewedToken.token)), serverURL: .value(serverURL))
                .called(1)
        }
    }

    @Test(
        .withMockedEnvironment(),
        .withMockedDependencies()
    ) func authenticationToken_signs_in_with_the_workload_identity_when_signed_out() async throws {
        let exchangeOIDCTokenService = MockExchangeOIDCTokenServicing()
        let subject = ServerAuthenticationController(
            refreshAuthTokenService: refreshAuthTokenService,
            refreshOAuthTokenService: refreshOAuthTokenService,
            exchangeOIDCTokenService: exchangeOIDCTokenService,
            cachedValueStore: CachedValueStore(backend: .inSystemProcess)
        )
        let mockEnvironment = try #require(Environment.mocked)
        mockEnvironment.variables = ["TUIST_OIDC_TOKEN": "workload-identity-token"]
        let date = Date()
        let serverURL: URL = .test()
        let serverCredentialsStore = MockServerCredentialsStoring()
        let accessToken = try JWT.make(expiryDate: date.addingTimeInterval(+3600), typ: "access", type: "account")
        let credentialsBox = TestStore<ServerCredentials?>(nil)
        given(serverCredentialsStore).read(serverURL: .value(serverURL)).willProduce { _ in credentialsBox.value }
        given(serverCredentialsStore).store(credentials: .any, serverURL: .value(serverURL)).willProduce { credentials, _ in
            credentialsBox.value = credentials
        }
        given(exchangeOIDCTokenService)
            .exchangeOIDCToken(oidcToken: .value("workload-identity-token"), serverURL: .value(serverURL))
            .willReturn(accessToken.token)

        // When
        let tokens = try await ServerCredentialsStore.$current.withValue(serverCredentialsStore) {
            try await Date.$now.withValue({ date }) {
                [
                    try await subject.authenticationToken(serverURL: serverURL, refreshIfNeeded: false),
                    try await subject.authenticationToken(serverURL: serverURL),
                ]
            }
        }

        // Then
        let expected: AuthenticationToken = .account(try JWT.parse(accessToken.token))
        #expect(tokens == [expected, expected])
        #expect(credentialsBox.value == ServerCredentials(accessToken: accessToken.token))
        verify(exchangeOIDCTokenService).exchangeOIDCToken(oidcToken: .any, serverURL: .any).called(1)
    }

    @Test(
        .withMockedEnvironment(),
        .withMockedDependencies(),
        .inTemporaryDirectory
    ) func authenticationToken_keeps_another_origins_session_instead_of_signing_in_with_the_workload_identity() async throws {
        let exchangeOIDCTokenService = MockExchangeOIDCTokenServicing()
        let subject = ServerAuthenticationController(
            refreshAuthTokenService: refreshAuthTokenService,
            refreshOAuthTokenService: refreshOAuthTokenService,
            exchangeOIDCTokenService: exchangeOIDCTokenService,
            cachedValueStore: CachedValueStore(backend: .inSystemProcess)
        )
        let mockEnvironment = try #require(Environment.mocked)
        mockEnvironment.variables = ["TUIST_OIDC_TOKEN": "workload-identity-token"]
        let credentialsStore = ServerCredentialsStore(
            backend: .fileSystem,
            configDirectory: try #require(FileSystem.temporaryTestDirectory)
        )
        let httpsURL = try #require(URL(string: "https://tuist.example"))
        let session = ServerCredentials(accessToken: "https-access-token", refreshToken: "https-refresh-token")
        try await credentialsStore.store(credentials: session, serverURL: httpsURL)

        let token = try await ServerCredentialsStore.$current.withValue(credentialsStore) {
            try await subject.authenticationToken(serverURL: try #require(URL(string: "http://tuist.example")))
        }

        #expect(token == nil)
        #expect(try await credentialsStore.read(serverURL: httpsURL) == session)
        verify(exchangeOIDCTokenService).exchangeOIDCToken(oidcToken: .any, serverURL: .any).called(0)
    }

    @Test(
        .withMockedEnvironment(),
        .withMockedDependencies()
    ) func authenticationToken_stays_signed_out_when_the_workload_identity_is_refused() async throws {
        let exchangeOIDCTokenService = MockExchangeOIDCTokenServicing()
        let subject = ServerAuthenticationController(
            refreshAuthTokenService: refreshAuthTokenService,
            refreshOAuthTokenService: refreshOAuthTokenService,
            exchangeOIDCTokenService: exchangeOIDCTokenService,
            cachedValueStore: CachedValueStore(backend: .inSystemProcess)
        )
        let mockEnvironment = try #require(Environment.mocked)
        mockEnvironment.variables = ["TUIST_OIDC_TOKEN": "workload-identity-token"]
        let serverURL: URL = .test()
        let serverCredentialsStore = MockServerCredentialsStoring()
        given(serverCredentialsStore).read(serverURL: .value(serverURL)).willReturn(nil)
        given(exchangeOIDCTokenService)
            .exchangeOIDCToken(oidcToken: .any, serverURL: .any)
            .willThrow(TestError())

        // When
        let tokens = try await ServerCredentialsStore.$current.withValue(serverCredentialsStore) {
            [
                try await subject.authenticationToken(serverURL: serverURL),
                try await subject.authenticationToken(serverURL: serverURL),
            ]
        }

        // Then
        #expect(tokens == [nil, nil])
        verify(exchangeOIDCTokenService).exchangeOIDCToken(oidcToken: .any, serverURL: .any).called(1)
    }

    @Test(
        .withMockedEnvironment(),
        .withMockedDependencies()
    ) func executeRefresh_preserves_credentials_when_oauth_refresh_token_is_rejected() async throws {
        let subject = ServerAuthenticationController(
            refreshOAuthTokenService: refreshOAuthTokenService,
            cachedValueStore: CachedValueStore(backend: .inSystemProcess)
        )
        let date = Date()
        try await Date.$now.withValue({ date }) {
            // Given
            let serverURL: URL = .test()
            let serverCredentialsStore = try #require(ServerCredentialsStore.mocked)
            let accessToken = try JWT.make(expiryDate: date.addingTimeInterval(-100), typ: "access_token", type: "account")
            let refreshToken = try JWT.make(expiryDate: date.addingTimeInterval(+3600), typ: "refresh_token", type: "account")
            let error = RefreshAuthTokenServiceError.unauthorized("Given refresh token is invalid, revoked, or expired.")

            given(serverCredentialsStore).read(serverURL: .value(serverURL)).willReturn(
                .test(accessToken: accessToken.token, refreshToken: refreshToken.token)
            )
            given(serverCredentialsStore).delete(serverURL: .value(serverURL)).willReturn()
            given(serverCredentialsStore).store(credentials: .any, serverURL: .value(serverURL)).willReturn()
            given(refreshOAuthTokenService)
                .refreshTokens(serverURL: .value(serverURL), refreshToken: .value(refreshToken.token))
                .willThrow(error)

            // When / Then
            await #expect(throws: error) {
                try await subject.executeRefresh(serverURL: serverURL, forceRefresh: false)
            }
            verify(serverCredentialsStore).delete(serverURL: .value(serverURL)).called(0)
        }
    }

    @Test(.withMockedEnvironment(), .withMockedDependencies())
    mutating func rejected_credentials_fail_fast_in_later_authenticated_and_network_workflows() async throws {
        subject = ServerAuthenticationController(
            refreshAuthTokenService: refreshAuthTokenService,
            cachedValueStore: CachedValueStore()
        )
        let store = try #require(ServerCredentialsStore.mocked)
        let url: URL = .test()
        let access = try JWT.make(expiryDate: Date().addingTimeInterval(-100), typ: "access")
        let refresh = try JWT.make(expiryDate: Date().addingTimeInterval(100), typ: "refresh")
        let credentials = TestStore(ServerCredentials(accessToken: access.token, refreshToken: refresh.token))
        given(store).read(serverURL: .value(url)).willProduce { _ in credentials.value }
        given(store).store(credentials: .any, serverURL: .value(url)).willProduce { value, _ in credentials.value = value }
        let rejected = RefreshAuthTokenServiceError.unauthorized("revoked")
        given(refreshAuthTokenService).refreshTokens(serverURL: .any, refreshToken: .any).willThrow(rejected)
        await #expect(throws: rejected) { try await subject.executeRefresh(serverURL: url, forceRefresh: false) }
        #expect(credentials.value.rejected == true)
        for enabled in ["false", "true"] {
            try await Environment.$current.withValue(Environment(
                variables: ["TUIST_NETWORK_TRUSTED_PUBLISHING": enabled],
                arguments: []
            )) {
                let start = ContinuousClock.now
                await #expect(throws: ServerReportPublishingError.invalidCredentials) {
                    try await subject.authenticationToken(serverURL: url)
                }
                #expect(start.duration(to: .now) < .seconds(1))
            }
        }
        verify(refreshAuthTokenService).refreshTokens(serverURL: .any, refreshToken: .any).called(1)
        verify(store).delete(serverURL: .any).called(0)
    }

    @Test(
        .withMockedEnvironment(),
        .withMockedDependencies()
    ) func executeRefresh_preserves_credentials_on_transient_oauth_refresh_errors() async throws {
        let subject = ServerAuthenticationController(
            refreshOAuthTokenService: refreshOAuthTokenService,
            cachedValueStore: CachedValueStore(backend: .inSystemProcess)
        )
        let date = Date()
        try await Date.$now.withValue({ date }) {
            // Given
            let serverURL: URL = .test()
            let serverCredentialsStore = try #require(ServerCredentialsStore.mocked)
            let accessToken = try JWT.make(expiryDate: date.addingTimeInterval(-100), typ: "access_token", type: "account")
            let refreshToken = try JWT.make(expiryDate: date.addingTimeInterval(+3600), typ: "refresh_token", type: "account")

            given(serverCredentialsStore).read(serverURL: .value(serverURL)).willReturn(
                .test(accessToken: accessToken.token, refreshToken: refreshToken.token)
            )
            given(refreshOAuthTokenService)
                .refreshTokens(serverURL: .value(serverURL), refreshToken: .value(refreshToken.token))
                .willThrow(URLError(.notConnectedToInternet))

            // When / Then
            await #expect(throws: URLError.self) {
                try await subject.executeRefresh(serverURL: serverURL, forceRefresh: false)
            }
            verify(serverCredentialsStore).delete(serverURL: .any).called(0)
        }
    }

    @Test(
        .withMockedEnvironment(),
        .withMockedDependencies()
    ) mutating func unauthorized_refresh_does_not_delete_credentials_when_peer_rotated_them() async throws {
        // When two `tuist` processes race on a token refresh, the slower one
        // ends up POSTing an already-rotated refresh token and the server
        // returns 401. The credentials file on disk has already been updated
        // by the peer with valid tokens, so wiping it is what surfaces as
        // "Token for Tuist was not found" on the next invocation. This test
        // pins the fix: detect that the on-disk refresh token has changed
        // since we started the action and preserve the rotated credentials.
        let date = Date()
        subject = ServerAuthenticationController(
            refreshAuthTokenService: refreshAuthTokenService,
            cachedValueStore: CachedValueStore()
        )
        let serverCredentialsStore = MockServerCredentialsStoring()
        let serverURL: URL = .test()

        let accessToken = try JWT.make(expiryDate: date.addingTimeInterval(-100), typ: "access")
        let staleRefreshToken = try JWT.make(expiryDate: date.addingTimeInterval(+60), typ: "refresh")
        let rotatedRefreshToken = try JWT.make(expiryDate: date.addingTimeInterval(+120), typ: "refresh")

        let staleCredentials: ServerCredentials = .test(
            accessToken: accessToken.token,
            refreshToken: staleRefreshToken.token
        )
        let rotatedCredentials: ServerCredentials = .test(
            accessToken: accessToken.token,
            refreshToken: rotatedRefreshToken.token
        )

        let credentialsBox = TestStore<ServerCredentials?>(staleCredentials)
        given(serverCredentialsStore).read(serverURL: .value(serverURL)).willProduce { _ in
            credentialsBox.value
        }
        given(serverCredentialsStore).delete(serverURL: .value(serverURL)).willReturn()

        let unauthorizedError = RefreshAuthTokenServiceError.unauthorized("Refresh token revoked")
        given(refreshAuthTokenService)
            .refreshTokens(serverURL: .value(serverURL), refreshToken: .any)
            .willProduce { _, _ in
                // Simulate a peer process rotating the refresh token on disk
                // while our request was in flight, then the server rejecting
                // our request because we used the now-revoked token.
                credentialsBox.value = rotatedCredentials
                throw unauthorizedError
            }

        try await ServerCredentialsStore.$current.withValue(serverCredentialsStore) {
            try await Date.$now.withValue({ date }) {
                await #expect(throws: unauthorizedError, performing: {
                    try await subject.refreshToken(
                        serverURL: serverURL,
                        inBackground: false,
                        locking: true,
                        forceInProcessLock: true
                    )
                })
            }
        }

        verify(serverCredentialsStore)
            .delete(serverURL: .value(serverURL))
            .called(0)
        #expect(credentialsBox.value == rotatedCredentials)
    }

    @Test(
        .withMockedEnvironment(),
        .withMockedDependencies()
    ) mutating func refresh_keeps_credentials_a_peer_rotated_while_the_exchange_was_in_flight() async throws {
        let date = Date()
        subject = ServerAuthenticationController(
            refreshAuthTokenService: refreshAuthTokenService,
            cachedValueStore: CachedValueStore()
        )
        let serverCredentialsStore = MockServerCredentialsStoring()
        let serverURL: URL = .test()

        let spentAccessToken = try JWT.make(expiryDate: date.addingTimeInterval(-100), typ: "access")
        let spentRefreshToken = try JWT.make(expiryDate: date.addingTimeInterval(+60), typ: "refresh")
        let replayedTokens = try Self.makeTokens(date: date)
        let rotatedAccessToken = try JWT.make(expiryDate: date.addingTimeInterval(+900), typ: "access")
        let rotatedRefreshToken = try JWT.make(expiryDate: date.addingTimeInterval(+9000), typ: "refresh")
        let rotatedCredentials: ServerCredentials = .test(
            accessToken: rotatedAccessToken.token,
            refreshToken: rotatedRefreshToken.token
        )

        let credentialsBox = TestStore<ServerCredentials?>(.test(
            accessToken: spentAccessToken.token,
            refreshToken: spentRefreshToken.token
        ))
        given(serverCredentialsStore).read(serverURL: .value(serverURL)).willProduce { _ in
            credentialsBox.value
        }
        given(serverCredentialsStore).store(credentials: .any, serverURL: .value(serverURL)).willProduce { credentials, _ in
            credentialsBox.value = credentials
        }
        given(refreshAuthTokenService)
            .refreshTokens(serverURL: .value(serverURL), refreshToken: .value(spentRefreshToken.token))
            .willProduce { _, _ in
                credentialsBox.value = rotatedCredentials
                return replayedTokens
            }

        let got = try await ServerCredentialsStore.$current.withValue(serverCredentialsStore) {
            try await Date.$now.withValue({ date }) {
                try await subject.executeRefresh(serverURL: serverURL, forceRefresh: true)
            }
        }

        #expect(credentialsBox.value == rotatedCredentials)
        #expect(got?.value == .user(
            accessToken: try JWT.parse(rotatedAccessToken.token),
            refreshToken: try JWT.parse(rotatedRefreshToken.token)
        ))
        verify(serverCredentialsStore).store(credentials: .any, serverURL: .any).called(0)
    }

    private static func makeTokens(date: Date) throws -> ServerAuthenticationTokens {
        let newAccessToken = try JWT.make(expiryDate: date.addingTimeInterval(+600), typ: "access")
        let newRefreshToken = try JWT.make(expiryDate: date.addingTimeInterval(+7200), typ: "refresh")
        return ServerAuthenticationTokens(
            accessToken: newAccessToken.token,
            refreshToken: newRefreshToken.token
        )
    }
}

private final class TestStore<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: T

    init(_ value: T) {
        _value = value
    }

    var value: T {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _value
        }
        set {
            lock.lock()
            defer { lock.unlock() }
            _value = newValue
        }
    }
}

private actor CountingRefreshAuthTokenService: RefreshAuthTokenServicing {
    private let tokens: ServerAuthenticationTokens
    private(set) var callCount = 0

    init(tokens: ServerAuthenticationTokens) {
        self.tokens = tokens
    }

    func refreshTokens(
        serverURL _: URL,
        refreshToken _: String
    ) async throws -> ServerAuthenticationTokens {
        callCount += 1
        // Yield and sleep to give every concurrent caller a chance to enter
        // this method before any of them returns. Without the delay the
        // unlocked path can still serialise naturally if tasks happen to
        // resume before others get scheduled.
        await Task.yield()
        try await Task.sleep(nanoseconds: 100_000_000)
        return tokens
    }
}

private actor RotatingRefreshAuthTokenService: RefreshAuthTokenServicing {
    private var validRefreshToken: String
    private var tokens: [ServerAuthenticationTokens]
    private let started = AsyncStream<Void>.makeStream()
    private let release = AsyncStream<Void>.makeStream()
    private var isFirstRefresh = true

    init(refreshToken: String, tokens: [ServerAuthenticationTokens]) {
        validRefreshToken = refreshToken
        self.tokens = tokens
    }

    func waitUntilRefreshing() async {
        for await _ in started.stream {
            return
        }
    }

    func completeFirstRefresh() {
        release.continuation.finish()
    }

    func refreshTokens(serverURL _: URL, refreshToken: String) async throws -> ServerAuthenticationTokens {
        guard refreshToken == validRefreshToken else {
            throw RefreshAuthTokenServiceError.unauthorized("Refresh token revoked")
        }
        let tokens = tokens.removeFirst()
        validRefreshToken = tokens.refreshToken
        if isFirstRefresh {
            isFirstRefresh = false
            started.continuation.yield()
            started.continuation.finish()
            for await _ in release.stream {}
        }
        return tokens
    }
}

private struct RefreshContentionLogHandler: LogHandler {
    let attempted: AsyncStream<Bool>.Continuation
    var metadata: Logger.Metadata = [:]
    var logLevel: Logger.Level = .debug

    subscript(metadataKey key: String) -> Logger.Metadata.Value? {
        get { metadata[key] }
        set { metadata[key] = newValue }
    }

    func log(
        level _: Logger.Level,
        message: Logger.Message,
        metadata _: Logger.Metadata?,
        source _: String,
        file _: String,
        function _: String,
        line _: UInt
    ) {
        if message.description.hasPrefix("Waiting for credential refresh lock ") {
            attempted.yield(true)
            attempted.finish()
        }
    }
}
