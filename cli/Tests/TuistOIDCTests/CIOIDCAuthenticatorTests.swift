import Foundation
import Mockable
import TestCoverageAttribution
import Testing
import TuistEnvironment
import TuistEnvironmentTesting

@testable import TuistOIDC

@Suite(.coverageAttribution)
struct CIOIDCAuthenticatorTests {
    private let oidcTokenFetcher: MockOIDCTokenFetching
    private let subject: CIOIDCAuthenticator

    init() {
        oidcTokenFetcher = MockOIDCTokenFetching()
        subject = CIOIDCAuthenticator(oidcTokenFetcher: oidcTokenFetcher)
    }

    @Test(.withMockedEnvironment())
    func fetchOIDCToken_throws_unsupportedCIEnvironment_when_not_in_github_actions() async throws {
        // Given
        let environment = try #require(Environment.mocked)
        environment.variables = [:]

        // When / Then
        await #expect(throws: CIOIDCAuthenticatorError.unsupportedCIEnvironment) {
            try await subject.fetchOIDCToken()
        }
    }

    @Test(.withMockedEnvironment())
    func fetchOIDCToken_throws_missingGitHubActionsOIDCPermissions_when_request_url_missing() async throws {
        // Given
        let environment = try #require(Environment.mocked)
        environment.variables = [
            "GITHUB_ACTIONS": "true",
            "ACTIONS_ID_TOKEN_REQUEST_TOKEN": "some-token",
        ]

        // When / Then
        await #expect(throws: CIOIDCAuthenticatorError.missingGitHubActionsOIDCPermissions) {
            try await subject.fetchOIDCToken()
        }
    }

    @Test(.withMockedEnvironment())
    func fetchOIDCToken_throws_missingGitHubActionsOIDCPermissions_when_request_token_missing() async throws {
        // Given
        let environment = try #require(Environment.mocked)
        environment.variables = [
            "GITHUB_ACTIONS": "true",
            "ACTIONS_ID_TOKEN_REQUEST_URL": "https://token.actions.githubusercontent.com",
        ]

        // When / Then
        await #expect(throws: CIOIDCAuthenticatorError.missingGitHubActionsOIDCPermissions) {
            try await subject.fetchOIDCToken()
        }
    }

    @Test(.withMockedEnvironment())
    func fetchOIDCToken_returns_token_on_success() async throws {
        // Given
        let environment = try #require(Environment.mocked)
        environment.variables = [
            "GITHUB_ACTIONS": "true",
            "ACTIONS_ID_TOKEN_REQUEST_URL": "https://token.actions.githubusercontent.com",
            "ACTIONS_ID_TOKEN_REQUEST_TOKEN": "some-token",
        ]

        let expectedToken = "oidc-token-value"
        given(oidcTokenFetcher)
            .fetchToken(requestURL: .any, requestToken: .any, audience: .any)
            .willReturn(expectedToken)

        // When
        let token = try await subject.fetchOIDCToken()

        // Then
        #expect(token == expectedToken)
    }

    @Test(.withMockedEnvironment())
    func fetchOIDCToken_wraps_github_actions_request_failures() async throws {
        // Given
        let environment = try #require(Environment.mocked)
        environment.variables = [
            "GITHUB_ACTIONS": "true",
            "ACTIONS_ID_TOKEN_REQUEST_URL": "https://token.actions.githubusercontent.com",
            "ACTIONS_ID_TOKEN_REQUEST_TOKEN": "some-token",
        ]

        given(oidcTokenFetcher)
            .fetchToken(requestURL: .any, requestToken: .any, audience: .any)
            .willThrow(
                OIDCTokenFetcherError.tokenRequestFailed(
                    statusCode: 503,
                    body: "upstream connect error"
                )
            )

        // When / Then
        await #expect(
            throws: CIOIDCAuthenticatorError.gitHubActionsOIDCTokenRequestFailed(
                statusCode: 503,
                body: "upstream connect error"
            )
        ) {
            try await subject.fetchOIDCToken()
        }
    }

    @Test
    func github_actions_request_failure_error_description_is_actionable() {
        let error = CIOIDCAuthenticatorError.gitHubActionsOIDCTokenRequestFailed(
            statusCode: 503,
            body: "upstream connect error"
        )

        #expect(error.localizedDescription.contains("GitHub Actions returned status code 503"))
        #expect(error.localizedDescription.contains("upstream GitHub Actions OIDC outage"))
        #expect(error.localizedDescription.contains("upstream connect error"))
    }

    @Test(.withMockedEnvironment())
    func fetchOIDCToken_returns_supplied_workload_token_without_ci_detection() async throws {
        let environment = try #require(Environment.mocked)
        environment.variables = ["TUIST_OIDC_TOKEN": "  fly-identity-token\n"]

        let token = try await subject.fetchOIDCToken()

        #expect(token == "fly-identity-token")
        verify(oidcTokenFetcher)
            .fetchToken(requestURL: .any, requestToken: .any, audience: .any)
            .called(0)
    }

    @Test(.withMockedEnvironment())
    func fetchOIDCToken_prefers_explicit_token_over_detected_ci_provider() async throws {
        let environment = try #require(Environment.mocked)
        environment.variables = [
            "TUIST_OIDC_TOKEN": "fly-identity-token",
            "GITHUB_ACTIONS": "true",
        ]

        #expect(try await subject.fetchOIDCToken() == "fly-identity-token")
    }

    @Test(.withMockedEnvironment(), arguments: ["", " \n\t"])
    func fetchOIDCToken_rejects_empty_supplied_tokens(token: String) async throws {
        let environment = try #require(Environment.mocked)
        environment.variables = ["TUIST_OIDC_TOKEN": token, "CIRCLECI": "true"]

        await #expect(throws: CIOIDCAuthenticatorError.emptyOIDCToken) {
            try await subject.fetchOIDCToken()
        }
    }

    // MARK: - CircleCI

    @Test(.withMockedEnvironment())
    func fetchOIDCToken_throws_missingCircleCIOIDCToken_when_token_missing() async throws {
        // Given
        let environment = try #require(Environment.mocked)
        environment.variables = [
            "CIRCLECI": "true",
        ]

        // When / Then
        await #expect(throws: CIOIDCAuthenticatorError.missingCircleCIOIDCToken) {
            try await subject.fetchOIDCToken()
        }
    }

    @Test(.withMockedEnvironment())
    func fetchOIDCToken_returns_circle_oidc_token_v2() async throws {
        // Given
        let environment = try #require(Environment.mocked)
        environment.variables = [
            "CIRCLECI": "true",
            "CIRCLE_OIDC_TOKEN_V2": "circle-oidc-token-v2",
            "CIRCLE_OIDC_TOKEN": "circle-oidc-token",
        ]

        // When
        let token = try await subject.fetchOIDCToken()

        // Then
        #expect(token == "circle-oidc-token-v2")
    }

    @Test(.withMockedEnvironment())
    func fetchOIDCToken_returns_circle_oidc_token_when_v2_missing() async throws {
        // Given
        let environment = try #require(Environment.mocked)
        environment.variables = [
            "CIRCLECI": "true",
            "CIRCLE_OIDC_TOKEN": "circle-oidc-token",
        ]

        // When
        let token = try await subject.fetchOIDCToken()

        // Then
        #expect(token == "circle-oidc-token")
    }

    // MARK: - Bitrise

    @Test(.withMockedEnvironment())
    func fetchOIDCToken_throws_missingBitriseOIDCToken_when_token_missing() async throws {
        // Given
        let environment = try #require(Environment.mocked)
        environment.variables = [
            "BITRISE_IO": "true",
        ]

        // When / Then
        await #expect(throws: CIOIDCAuthenticatorError.missingBitriseOIDCToken) {
            try await subject.fetchOIDCToken()
        }
    }

    @Test(.withMockedEnvironment())
    func fetchOIDCToken_returns_bitrise_oidc_id_token() async throws {
        // Given
        let environment = try #require(Environment.mocked)
        environment.variables = [
            "BITRISE_IO": "true",
            "BITRISE_OIDC_ID_TOKEN": "bitrise-oidc-id-token",
            "BITRISE_IDENTITY_TOKEN": "bitrise-identity-token",
        ]

        // When
        let token = try await subject.fetchOIDCToken()

        // Then
        #expect(token == "bitrise-oidc-id-token")
    }

    @Test(.withMockedEnvironment())
    func fetchOIDCToken_returns_bitrise_identity_token_when_oidc_id_token_missing() async throws {
        // Given
        let environment = try #require(Environment.mocked)
        environment.variables = [
            "BITRISE_IO": "true",
            "BITRISE_IDENTITY_TOKEN": "bitrise-identity-token",
        ]

        // When
        let token = try await subject.fetchOIDCToken()

        // Then
        #expect(token == "bitrise-identity-token")
    }

    @Test(
        .withMockedEnvironment(),
        arguments: [
            ([:], false),
            (["CI": "true"], false),
            (["GITHUB_ACTIONS": "true"], false),
            (["GITHUB_ACTIONS": "true", "ACTIONS_ID_TOKEN_REQUEST_URL": "https://example.com"], false),
            (
                [
                    "GITHUB_ACTIONS": "true",
                    "ACTIONS_ID_TOKEN_REQUEST_URL": "https://example.com",
                    "ACTIONS_ID_TOKEN_REQUEST_TOKEN": "request-token",
                ],
                true
            ),
            (["CIRCLECI": "true"], false),
            (["CIRCLECI": "true", "CIRCLE_OIDC_TOKEN_V2": "identity"], true),
            (["BITRISE_IO": "true"], false),
            (["BITRISE_IO": "true", "BITRISE_IDENTITY_TOKEN": "identity"], true),
            (["AMP_ORB": "1"], true),
            (["AMP_ORB": "0"], false),
            (["TUIST_OIDC_TOKEN": "identity"], true),
            (["DEVIN_OUTPOST_SESSION_ID": "devin-abc", "DEVIN_REMOTE_STATE_DIR": "/root/.devin/session"], true),
            (["DEVIN_OUTPOST_SESSION_ID": "devin-abc", "DEVIN_DIR": "/opt/.devin"], true),
            (["DEVIN_OUTPOST_SESSION_ID": "devin-abc"], false),
            (["DEVIN_REMOTE_STATE_DIR": "/root/.devin/session"], false),
        ] as [([String: String], Bool)]
    )
    func hasWorkloadIdentity_matches_the_environments_fetchOIDCToken_can_mint_in(
        variables: [String: String],
        expected: Bool
    ) throws {
        // Given
        let environment = try #require(Environment.mocked)
        environment.variables = variables

        // When / Then
        #expect(subject.hasWorkloadIdentity == expected)
    }

    @Test(.withMockedEnvironment())
    func fetchOIDCToken_mints_an_amp_orb_token_for_the_tuist_dev_audience() async throws {
        // Given
        let environment = try #require(Environment.mocked)
        environment.variables = ["AMP_ORB": "1"]
        given(oidcTokenFetcher)
            .fetchAmpOrbToken(audience: .value("https://tuist.dev"))
            .willReturn("amp-orb-token")

        // When
        let token = try await subject.fetchOIDCToken()

        // Then
        #expect(token == "amp-orb-token")
    }

    @Test(.withMockedEnvironment())
    func fetchOIDCToken_exchanges_a_devin_outpost_sessions_token_for_the_tuist_audience() async throws {
        // Given
        let environment = try #require(Environment.mocked)
        environment.variables = [
            "DEVIN_OUTPOST_SESSION_ID": "devin-abc",
            "DEVIN_REMOTE_STATE_DIR": "/root/.devin/worker/sessions/devin-abc",
        ]
        given(oidcTokenFetcher)
            .fetchDevinSessionToken(
                stateDirectory: .value("/root/.devin/worker/sessions/devin-abc"),
                exchangeURL: .value("https://app.devin.ai/api/oidc/token"),
                audience: .value("tuist")
            )
            .willReturn("devin-token-for-tuist")

        // When
        let token = try await subject.fetchOIDCToken()

        // Then
        #expect(token == "devin-token-for-tuist")
    }
}
