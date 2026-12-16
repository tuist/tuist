import Foundation
import TestCoverageAttribution
import Testing

@testable import TuistOIDC

@Suite(.coverageAttribution)
struct OIDCTokenFetcherTests {
    @Test
    func fetchToken_throws_invalidTokenRequestURL_when_url_cannot_be_parsed() async throws {
        // Given
        let subject = OIDCTokenFetcher()

        // When / Then
        // A URL with spaces that cannot be parsed by URLComponents
        await #expect(throws: OIDCTokenFetcherError.invalidTokenRequestURL("http://[invalid")) {
            try await subject.fetchToken(
                requestURL: "http://[invalid",
                requestToken: "token",
                audience: "tuist"
            )
        }
    }

    @Test
    func fetchDevinSessionToken_throws_when_the_session_holds_no_token() async throws {
        // Given
        let subject = OIDCTokenFetcher()
        let stateDirectory = "/nonexistent/devin-\(UUID().uuidString)"

        // When / Then
        await #expect(throws: OIDCTokenFetcherError.missingDevinSessionToken(path: "\(stateDirectory)/oidc_token")) {
            try await subject.fetchDevinSessionToken(
                stateDirectory: stateDirectory,
                exchangeURL: "https://app.devin.ai/api/oidc/token",
                audience: "tuist"
            )
        }
    }
}
