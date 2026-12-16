import FileSystem
import FileSystemTesting
import Foundation
import GRPCCore
import Mockable
import Path
import TestCoverageAttribution
import Testing
import TuistAlert
import TuistCache
import TuistCAS
import TuistConfig
import TuistConstants
import TuistCore
import TuistEnvironment
import TuistEnvironmentTesting
import TuistREAPI
import TuistServer
import TuistSupport
import XcodeGraph

@testable import TuistCacheEE
@testable import TuistSupport
@testable import TuistTesting

@Suite(.coverageAttribution)
struct CacheStorageFactoryTests {
    private struct TokenCarryingError: Error, LocalizedError {
        var errorDescription: String? { "The access token ey.super-secret-token is invalid." }
    }

    private static let signInTakeaway =
        "Run 'tuist auth login' to authenticate yourself, or set the TUIST_TOKEN environment variable on CI."

    private var cacheDirectoriesProvider: CacheDirectoriesProvider
    private var cacheURLStore: MockCacheURLStoring
    private var cacheTokenStore: MockCacheTokenStoring
    private var serverAuthenticationController: MockServerAuthenticationControlling
    private var subject: CacheStorageFactory
    private var serverEnvironmentService: MockServerEnvironmentServicing

    init() {
        cacheDirectoriesProvider = CacheDirectoriesProvider()
        cacheURLStore = MockCacheURLStoring()
        cacheTokenStore = MockCacheTokenStoring()
        serverAuthenticationController = MockServerAuthenticationControlling()
        serverEnvironmentService = MockServerEnvironmentServicing()
        subject = CacheStorageFactory(
            cacheDirectoriesProvider: cacheDirectoriesProvider,
            serverAuthenticationController: serverAuthenticationController,
            serverEnvironmentService: serverEnvironmentService,
            cacheURLStore: cacheURLStore,
            cacheTokenStore: cacheTokenStore,
            validateREAPI: { _ in }
        )
    }

    @Test(.withScopedAlertController(), .withMockedEnvironment())
    func anExhaustedPlanAtTheExchangeKeepsLocalModulesWithoutASecondWarning() async throws {
        given(serverEnvironmentService).url(configServerURL: .any).willReturn(Constants.URLs.production)
        given(serverAuthenticationController).authenticationToken(serverURL: .any, refreshIfNeeded: .any)
            .willReturn(.project("ci-token"))
        given(cacheURLStore).getCacheURL(for: .any, accountHandle: .any)
            .willReturn(URL(string: "https://tuist.cache.tuist.dev")!)
        let factory = CacheStorageFactory(
            cacheDirectoriesProvider: cacheDirectoriesProvider,
            serverAuthenticationController: serverAuthenticationController,
            serverEnvironmentService: serverEnvironmentService,
            cacheURLStore: cacheURLStore,
            cacheTokenStore: cacheTokenStore,
            validateREAPI: { _ in throw GetCacheTokenServiceError.freeTierExhausted("The plan is used up.") }
        )

        let storage = try await factory.cacheStorage(config: .test(fullHandle: "tuist/project"))

        #expect(storage is BinaryCacheStorage)
        #expect(AlertController.current.warnings().isEmpty)
    }

    @Test(
        .withMockedEnvironment(),
        arguments: ["", "account", "/project", "account/", "account/project/extra", " /project", "account/ "]
    )
    func rejectsInvalidFullHandlesBeforeResolvingRemote(fullHandle: String) async throws {
        await #expect(throws: CacheStorageFactoryError.invalidFullHandle(fullHandle)) {
            try await subject.cacheStorage(config: .test(fullHandle: fullHandle))
        }
        verify(cacheURLStore).getCacheURL(for: .any, accountHandle: .any).called(0)
        verify(serverAuthenticationController).authenticationToken(serverURL: .any, refreshIfNeeded: .any).called(0)
    }

    @Test
    func when_no_server_configuration() async throws {
        // Given
        given(serverEnvironmentService).url(configServerURL: .any).willReturn(Constants.URLs.production)

        // When
        let got = try await subject.cacheStorage(config: .test(fullHandle: nil))

        // Then
        #expect((await payloadStorage(got))?.remoteStorage == nil)
    }

    @Test
    func when_serverURL_configuration_and_valid_tokens() async throws {
        try await withMockedEnvironment {
            // Given
            given(serverEnvironmentService).url(configServerURL: .any).willReturn(Constants.URLs.production)
            let token: AuthenticationToken = .user(
                accessToken: .test(token: "access-token"),
                refreshToken: .test(token: "refresh-token")
            )
            given(serverAuthenticationController).authenticationToken(
                serverURL: .value(Constants.URLs.production),
                refreshIfNeeded: .any
            ).willReturn(token)
            given(cacheURLStore)
                .getCacheURL(for: .value(Constants.URLs.production), accountHandle: .value("tuist"))
                .willReturn(URL(string: "https://cache.example.com")!)

            // When
            let got = try await subject.cacheStorage(
                config: .test(
                    fullHandle: "tuist/tuist",
                    url: Constants.URLs.production
                )
            )

            // Then
            #expect((await payloadStorage(got))?.remoteStorage != nil)
        }
    }

    @Test(.withMockedEnvironment())
    func networkTrustEnablesModernModulesWithoutSelectiveTestAccess() async throws {
        let serverURL = try #require(URL(string: "https://tuist.example"))
        given(serverEnvironmentService).url(configServerURL: .any).willReturn(serverURL)
        given(serverAuthenticationController).authenticationToken(serverURL: .any, refreshIfNeeded: .any).willReturn(nil)
        given(serverAuthenticationController).authenticationToken(serverURL: .any).willReturn(nil)
        given(cacheURLStore).getCacheURL(for: .any, accountHandle: .any)
            .willReturn(try #require(URL(string: "http://127.0.0.1:1")))

        try await ServerCacheAccessMode.$serverAllowsNetworkCacheAccess.withValue({ _ in true }) {
            let storage = try await subject.cacheStorage(config: .test(fullHandle: "tuist/project", url: serverURL))
            #expect(storage is BinaryCacheStorage)
            #expect((await payloadStorage(storage))?.remoteStorage == nil)
        }
    }

    @Test
    func legacyModeKeepsLocalStorageOnExactHashes() async throws {
        try await withMockedEnvironment {
            Environment.mocked?.variables["TUIST_LEGACY_MODULE_CACHE"] = "1"
            let local = try await subject.cacheLocalStorage()
            let configured = try await subject.cacheStorage(config: .test(fullHandle: nil))
            #expect(local is CacheLocalStorage)
            #expect(configured is CacheStorage)
        }
    }

    @Test
    func when_serverURL_configuration_and_valid_tokens_legacy() async throws {
        try await withMockedEnvironment {
            Environment.mocked?.variables["TUIST_LEGACY_MODULE_CACHE"] = "1"
            // Given
            given(serverEnvironmentService).url(configServerURL: .any).willReturn(Constants.URLs.production)
            let token: AuthenticationToken = .user(
                accessToken: .test(token: "access-token"),
                refreshToken: .test(token: "refresh-token")
            )
            given(serverAuthenticationController).authenticationToken(
                serverURL: .value(Constants.URLs.production),
                refreshIfNeeded: .any
            ).willReturn(token)

            // When
            let got = try await subject.cacheStorage(
                config: .test(
                    fullHandle: "tuist/tuist",
                    url: Constants.URLs.production
                )
            )

            // Then
            #expect(got is CacheStorage)
            #expect((await payloadStorage(got))?.remoteStorage != nil)
        }
    }

    @Test
    func when_storages_local_only() async throws {
        // Given: no server mocks needed — serverURL should never be resolved

        // When
        let got = try await subject.cacheStorage(
            config: .test(
                project: .generated(.test(cacheOptions: .test(storages: [.local]))),
                fullHandle: "tuist/tuist",
                url: Constants.URLs.production
            )
        )

        // Then
        #expect((await payloadStorage(got))?.remoteStorage == nil)
    }

    @Test
    func when_serverURL_configuration_and_absent_token() async throws {
        // Given
        given(serverEnvironmentService).url(configServerURL: .any).willReturn(Constants.URLs.production)
        given(serverAuthenticationController).authenticationToken(
            serverURL: .value(Constants.URLs.production),
            refreshIfNeeded: .any
        ).willReturn(nil)

        // When/Then
        await #expect(throws: CacheStorageFactoryError.tokenNotFound) {
            try await subject.cacheStorage(
                config: .test(
                    fullHandle: "tuist/tuist",
                    url: Constants.URLs.production
                )
            )
        }
    }

    @Test
    func refreshes_expired_tokens_when_optional_authentication_is_enabled() async throws {
        // Regression: with `optionalAuthentication`, the factory used to pass
        // `refreshIfNeeded: false`, so an expired access token would silently
        // skip the remote cache even when the user had a valid refresh token in
        // their credentials. Refresh must be attempted on every call so
        // authenticated sessions stay live across the access token's TTL.
        try await withMockedEnvironment {
            // Given
            given(serverEnvironmentService).url(configServerURL: .any).willReturn(Constants.URLs.production)
            let token: AuthenticationToken = .user(
                accessToken: .test(token: "refreshed-access-token"),
                refreshToken: .test(token: "refresh-token")
            )
            given(serverAuthenticationController).authenticationToken(
                serverURL: .value(Constants.URLs.production),
                refreshIfNeeded: .value(true)
            ).willReturn(token)
            given(cacheURLStore)
                .getCacheURL(for: .value(Constants.URLs.production), accountHandle: .value("tuist"))
                .willReturn(URL(string: "https://cache.example.com")!)

            // When
            let got = try await subject.cacheStorage(
                config: .test(
                    project: .generated(.test(generationOptions: .test(optionalAuthentication: true))),
                    fullHandle: "tuist/tuist",
                    url: Constants.URLs.production
                )
            )

            // Then
            #expect((await payloadStorage(got))?.remoteStorage != nil)
            verify(serverAuthenticationController)
                .authenticationToken(
                    serverURL: .value(Constants.URLs.production),
                    refreshIfNeeded: .value(true)
                )
                .called(1)
        }
    }

    @Test(.withScopedAlertController())
    func swallows_refresh_errors_when_optional_authentication_is_enabled() async throws {
        // When refresh itself throws (network failure, refresh token revoked,
        // credentials wiped after a 401), `optionalAuthentication` should fall
        // through to the warning branch instead of crashing the generate
        // command. This is the safety valve that motivated the original
        // skip-refresh shortcut, but without losing the refresh.
        given(serverEnvironmentService).url(configServerURL: .any).willReturn(Constants.URLs.production)
        given(serverAuthenticationController).authenticationToken(
            serverURL: .value(Constants.URLs.production),
            refreshIfNeeded: .value(true)
        ).willThrow(RefreshAuthTokenServiceError.unauthorized("Invalid token"))

        // When
        let got = try await subject.cacheStorage(
            config: .test(
                project: .generated(.test(generationOptions: .test(optionalAuthentication: true))),
                fullHandle: "tuist/tuist",
                url: Constants.URLs.production
            )
        )

        // Then
        // A rejected refresh has already cost the user their credentials, so the
        // warning keeps pointing at the sign-in that gets the remote cache back.
        #expect((await payloadStorage(got))?.remoteStorage == nil)
        #expect(AlertController.current.warnings().map(\.message).map { $0.plain() } == [
            "Skipping the remote cache and continuing with the local one, as the authentication against https://tuist.dev failed: Invalid token",
        ])
        #expect(AlertController.current.warnings().compactMap(\.takeaway).map { $0.plain() } == [Self.signInTakeaway])
    }

    @Test(.withScopedAlertController())
    func warns_without_sign_in_advice_when_the_server_is_unreachable() async throws {
        // The server being down leaves the credentials untouched, so sending the
        // user to `tuist auth login` would be advice they cannot act on.
        given(serverEnvironmentService).url(configServerURL: .any).willReturn(Constants.URLs.production)
        given(serverAuthenticationController).authenticationToken(
            serverURL: .value(Constants.URLs.production),
            refreshIfNeeded: .value(true)
        ).willThrow(ServerAuthenticationControllerError.timedOut(seconds: 15, serverURL: Constants.URLs.production))

        // When
        let got = try await subject.cacheStorage(
            config: .test(
                project: .generated(.test(generationOptions: .test(optionalAuthentication: true))),
                fullHandle: "tuist/tuist",
                url: Constants.URLs.production
            )
        )

        // Then
        #expect((await payloadStorage(got))?.remoteStorage == nil)
        #expect(AlertController.current.warnings().map(\.message).map { $0.plain() } == [
            "Skipping the remote cache and continuing with the local one, as the authentication against https://tuist.dev failed: The refreshing of the access and refresh token pair for the URL https://tuist.dev failed after 15 seconds.",
        ])
        #expect(AlertController.current.warnings().compactMap(\.takeaway).isEmpty)
    }

    @Test(.withScopedAlertController())
    func does_not_print_the_description_of_unrecognized_authentication_errors() async throws {
        // Errors on the token path can quote the token itself, and this warning
        // reaches CI logs, so unknown errors are named by type instead.
        given(serverEnvironmentService).url(configServerURL: .any).willReturn(Constants.URLs.production)
        given(serverAuthenticationController).authenticationToken(
            serverURL: .value(Constants.URLs.production),
            refreshIfNeeded: .value(true)
        ).willThrow(TokenCarryingError())

        // When
        let got = try await subject.cacheStorage(
            config: .test(
                project: .generated(.test(generationOptions: .test(optionalAuthentication: true))),
                fullHandle: "tuist/tuist",
                url: Constants.URLs.production
            )
        )

        // Then
        #expect((await payloadStorage(got))?.remoteStorage == nil)
        #expect(AlertController.current.warnings().map(\.message).map { $0.plain() } == [
            "Skipping the remote cache and continuing with the local one, as the authentication against https://tuist.dev failed: an unexpected error (TokenCarryingError)",
        ])
        #expect(AlertController.current.warnings().compactMap(\.takeaway).isEmpty)
    }

    @Test(.withScopedAlertController())
    func warns_with_sign_in_advice_when_no_token_is_found() async throws {
        given(serverEnvironmentService).url(configServerURL: .any).willReturn(Constants.URLs.production)
        given(serverAuthenticationController).authenticationToken(
            serverURL: .value(Constants.URLs.production),
            refreshIfNeeded: .value(true)
        ).willReturn(nil)

        // When
        let got = try await subject.cacheStorage(
            config: .test(
                project: .generated(.test(generationOptions: .test(optionalAuthentication: true))),
                fullHandle: "tuist/tuist",
                url: Constants.URLs.production
            )
        )

        // Then
        #expect((await payloadStorage(got))?.remoteStorage == nil)
        #expect(AlertController.current.warnings().map(\.message).map { $0.plain() } == [
            "No authentication token for https://tuist.dev was found. Skipping the remote cache and continuing with the local one.",
        ])
        #expect(AlertController.current.warnings().compactMap(\.takeaway).map { $0.plain() } == [Self.signInTakeaway])
    }

    @Test
    func propagates_refresh_errors_when_optional_authentication_is_disabled() async throws {
        // Without `optionalAuthentication`, a refresh failure must bubble up so
        // the user gets an actionable error instead of an inexplicably missing
        // remote cache.
        given(serverEnvironmentService).url(configServerURL: .any).willReturn(Constants.URLs.production)
        let error = RefreshAuthTokenServiceError.unauthorized("Invalid token")
        given(serverAuthenticationController).authenticationToken(
            serverURL: .value(Constants.URLs.production),
            refreshIfNeeded: .value(true)
        ).willThrow(error)

        // When/Then
        await #expect(throws: error) {
            try await subject.cacheStorage(
                config: .test(
                    fullHandle: "tuist/tuist",
                    url: Constants.URLs.production
                )
            )
        }
    }

    @Test(.withScopedAlertController(), .withMockedEnvironment(), arguments: [false, true])
    func unsupportedEndpointsAndKillSwitchKeepLocalModules(disabled: Bool) async throws {
        Environment.mocked?.variables["TUIST_REAPI_MODULE_CACHE"] = disabled ? "0" : nil
        given(serverEnvironmentService).url(configServerURL: .any).willReturn(Constants.URLs.production)
        given(serverAuthenticationController).authenticationToken(serverURL: .any, refreshIfNeeded: .any)
            .willReturn(.user(accessToken: .test(token: "token"), refreshToken: .test(token: "refresh")))
        given(cacheURLStore).getCacheURL(for: .any, accountHandle: .any).willReturn(URL(string: "http://127.0.0.1:1")!)
        let factory = CacheStorageFactory(
            cacheDirectoriesProvider: cacheDirectoriesProvider,
            serverAuthenticationController: serverAuthenticationController,
            serverEnvironmentService: serverEnvironmentService,
            cacheURLStore: cacheURLStore,
            validateREAPI: { _ in
                #expect(!disabled)
                throw REAPICacheError.unsupportedEndpoint
            }
        )
        let result = try await factory.cacheStorage(config: .test(fullHandle: "tuist/project"))
        #expect(result is BinaryCacheStorage)
        #expect((await payloadStorage(result))?.remoteStorage != nil)
        #expect(AlertController.current.warnings().count == (disabled ? 0 : 1))
        if !disabled {
            #expect(AlertController.current.warnings().first?.message.plain().hasPrefix(
                "Remote module caching is unavailable at 127.0.0.1: "
                    + "/build.bazel.remote.execution.v2.Capabilities/GetCapabilities failed: "
                    + "The cache endpoint does not advertise REAPI caching with SHA-256. "
                    + "Configure a REAPI-capable endpoint. Using the local module cache."
            ) == true)
        }
    }

    @Test(.withScopedAlertController(), .withMockedEnvironment())
    func billingRefusalsSurfaceTheServerMessage() async throws {
        given(serverEnvironmentService).url(configServerURL: .any).willReturn(Constants.URLs.production)
        given(serverAuthenticationController).authenticationToken(serverURL: .any, refreshIfNeeded: .any)
            .willReturn(.user(accessToken: .test(token: "token"), refreshToken: .test(token: "refresh")))
        given(cacheURLStore).getCacheURL(for: .any, accountHandle: .any)
            .willReturn(URL(string: "https://tuist.cache.tuist.dev")!)
        let serverMessage =
            "A payment for the subscription of the account 'tuist' failed, so the account is limited to the free tier of the 'Tuist Air' plan, which it has used up. Update the payment method and pay the open invoice on the account's billing page to restore access."
        let factory = CacheStorageFactory(
            cacheDirectoriesProvider: cacheDirectoriesProvider,
            serverAuthenticationController: serverAuthenticationController,
            serverEnvironmentService: serverEnvironmentService,
            cacheURLStore: cacheURLStore,
            validateREAPI: { _ in
                throw RPCError(
                    code: .permissionDenied,
                    message: serverMessage,
                    metadata: ["tuist-refusal-reason": "payment_required"]
                )
            }
        )

        _ = try await factory.cacheStorage(config: .test(fullHandle: "tuist/project"))

        #expect(AlertController.current.warnings().map(\.message).map { $0.plain() } == [
            "Remote module caching is unavailable at tuist.cache.tuist.dev: \(serverMessage) Using the local module cache.",
        ])
    }

    private func payloadStorage(_ storage: CacheStoring) async -> CacheStorage? {
        if let indexed = storage as? BinaryCacheStorage {
            return await indexed.selectiveTestsStorage as? CacheStorage
        }
        return storage as? CacheStorage
    }
}

/// Which credential REAPI module cache calls send, and to which caches.
@Suite(.coverageAttribution)
struct CacheStorageFactoryREAPICredentialTests {
    private let cacheTokenStore = MockCacheTokenStoring()
    private let serverAuthenticationController = MockServerAuthenticationControlling()
    private let subject: CacheStorageFactory

    init() {
        subject = CacheStorageFactory(
            cacheDirectoriesProvider: CacheDirectoriesProvider(),
            serverAuthenticationController: serverAuthenticationController,
            serverEnvironmentService: MockServerEnvironmentServicing(),
            cacheURLStore: MockCacheURLStoring(),
            cacheTokenStore: cacheTokenStore,
            validateREAPI: { _ in }
        )
    }

    @Test(arguments: [("cache-token", "cache-token"), (nil, "ci-token")] as [(String?, String)])
    func reapiCallsSendTheExchangedCacheToken(exchanged: String?, sent: String) async throws {
        given(serverAuthenticationController).authenticationToken(serverURL: .value(Constants.URLs.production))
            .willReturn(.project("ci-token"))
        given(cacheTokenStore).cacheToken(
            authenticationURL: .value(Constants.URLs.production),
            fullHandle: .value("tuist/project")
        ).willReturn(exchanged)

        let credential = try await subject.reapiCredential(
            serverURL: Constants.URLs.production,
            cacheURL: URL(string: "https://tuist.cache.tuist.dev")!,
            fullHandle: "tuist/project",
            networkTrusted: false
        )

        #expect(credential == sent)
    }

    /// A node a Tuist-hosted server lists for an account, such as that account's own Kura, gets cache
    /// tokens only: the credential works for every organization of its owner.
    @Test(.withMockedEnvironment(), arguments: ["https://kura.acme.example", "http://tuist.cache.tuist.dev"])
    func reapiCallsNeverSendTheCredentialToACacheTuistDoesNotOperate(cacheURL: String) async throws {
        await #expect(throws: CacheCredentialError.untrustedCacheNode(URL(string: cacheURL)!)) {
            try await reapiCredentialWithoutCacheToken(serverURL: "https://tuist.dev", cacheURL: cacheURL)
        }
    }

    @Test(.withMockedEnvironment())
    func reapiCallsSendTheCacheTokenToACacheTuistDoesNotOperate() async throws {
        given(serverAuthenticationController).authenticationToken(serverURL: .any).willReturn(.project("ci-token"))
        given(cacheTokenStore).cacheToken(authenticationURL: .any, fullHandle: .any).willReturn("cache-token")

        let credential = try await subject.reapiCredential(
            serverURL: Constants.URLs.production,
            cacheURL: URL(string: "https://kura.acme.example")!,
            fullHandle: "tuist/project",
            networkTrusted: false
        )

        #expect(credential == "cache-token")
    }

    @Test(.withMockedEnvironment())
    func reapiCallsSendTheCredentialToASelfHostedServersCache() async throws {
        let credential = try await reapiCredentialWithoutCacheToken(
            serverURL: "https://tuist.acme.example",
            cacheURL: "https://cache.acme.example"
        )

        #expect(credential == "ci-token")
    }

    @Test(.withMockedEnvironment())
    func reapiCallsSendTheCredentialToTheCacheTheBuildNames() async throws {
        Environment.mocked?.variables["TUIST_CACHE_ENDPOINT"] = "http://kura.svc.cluster.local:4000"

        let credential = try await reapiCredentialWithoutCacheToken(
            serverURL: "https://tuist.dev",
            cacheURL: "http://kura.svc.cluster.local:4000"
        )

        #expect(credential == "ci-token")
    }

    private func reapiCredentialWithoutCacheToken(serverURL: String, cacheURL: String) async throws -> String? {
        given(serverAuthenticationController).authenticationToken(serverURL: .any).willReturn(.project("ci-token"))
        given(cacheTokenStore).cacheToken(authenticationURL: .any, fullHandle: .any).willReturn(nil)
        return try await subject.reapiCredential(
            serverURL: URL(string: serverURL)!,
            cacheURL: URL(string: cacheURL)!,
            fullHandle: "tuist/project",
            networkTrusted: false
        )
    }
}
