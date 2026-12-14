import FileSystem
import FileSystemTesting
import Mockable
import ProjectDescription
import TestCoverageAttribution
import Testing
import TuistCore
import TuistEnvironment
import TuistMacOSSDK
import TuistSupport
@testable import TuistLoader
@testable import TuistTesting

@Suite(.coverageAttribution)
struct ProjectDescriptionHelpersHasherTests {
    private var subject: ProjectDescriptionHelpersHasher!
    private var machineEnvironment: MockMachineEnvironmentRetrieving!

    init() throws {
        let swiftVersionProviderMock = try #require(SwiftVersionProvider.mocked)
        given(swiftVersionProviderMock)
            .swiftlangVersion()
            .willReturn("5.7.0.127.4")
        let macOSSDKVersionProviderMock = try #require(MacOSSDKVersionProvider.mocked)
        given(macOSSDKVersionProviderMock)
            .macOSSDKVersion()
            .willReturn("26.5")
        machineEnvironment = .init()
        given(machineEnvironment)
            .macOSVersion
            .willReturn("15.2.4")
        subject = ProjectDescriptionHelpersHasher(
            tuistVersion: "3.2.1",
            machineEnvironment: machineEnvironment
        )
    }

    @Test(
        .withMockedSwiftVersionProvider,
        .withMockedMacOSSDKVersionProvider,
        .withMockedEnvironment(),
        .inTemporaryDirectory
    ) func hash() async throws {
        // Given
        let environmentMock = try #require(TuistEnvironment.Environment.mocked)
        let temporaryDir = try #require(FileSystem.temporaryTestDirectory)
        let helperPath = temporaryDir.appending(component: "Project+Templates.swift")
        try await FileSystem().writeText("import ProjectDescription", at: helperPath)
        environmentMock.manifestLoadingVariables = ["TUIST_VARIABLE": "TEST"]

        // Then
        var firstHash: String?
        for _ in 0 ..< 20 {
            let got = try await subject.hash(helpersDirectory: temporaryDir)
            if let firstHash {
                #expect(got == firstHash)
            } else {
                firstHash = got
            }
        }
    }

    @Test(
        .withMockedSwiftVersionProvider,
        .withMockedMacOSSDKVersionProvider,
        .withMockedEnvironment(),
        .inTemporaryDirectory
    ) func hash_ignores_variables_a_sandbox_sets_per_command() async throws {
        // Given
        let environmentMock = try #require(TuistEnvironment.Environment.mocked)
        let temporaryDir = try #require(FileSystem.temporaryTestDirectory)
        try await FileSystem().writeText(
            "import ProjectDescription",
            at: temporaryDir.appending(component: "Project+Templates.swift")
        )

        // When
        environmentMock.manifestLoadingVariables = [
            "TUIST_VARIABLE": "TEST", "TUIST_CACHE_ENDPOINT": "https://larch.example",
        ]
        let prebuild = try await subject.hash(helpersDirectory: temporaryDir)
        environmentMock.manifestLoadingVariables = [
            "TUIST_VARIABLE": "TEST", "TUIST_COMMAND_ID": "command", "TUIST_OIDC_TOKEN": "token",
            "TUIST_CACHE_ENDPOINT": "https://ber1.example", "TUIST_CONFIG_VERBOSE": "true",
        ]
        let session = try await subject.hash(helpersDirectory: temporaryDir)
        environmentMock.manifestLoadingVariables = ["TUIST_VARIABLE": "OTHER"]
        let otherVariable = try await subject.hash(helpersDirectory: temporaryDir)

        // Then
        #expect(session == prebuild)
        #expect(otherVariable != prebuild)
    }
}
