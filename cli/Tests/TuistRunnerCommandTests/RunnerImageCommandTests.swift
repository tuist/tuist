import ArgumentParser
import Foundation
import Mockable
import TestCoverageAttribution
import Testing
import TuistEnvironmentTesting
import TuistNooraTesting
import TuistServer
@testable import TuistRunnerCommand

@Suite(.coverageAttribution)
struct RunnerImageCommandTests {
    private static let id = "01a25f81-3ec3-75c8-9e4b-8d52bff50f5e"
    private static let source = "docker.io/library/ubuntu@sha256:\(String(repeating: "ab", count: 32))"

    private static func image(
        state: String,
        template: String? = nil,
        error: String? = nil,
        message: String? = nil
    ) throws -> ServerAccountImage {
        let template = template.map { "\"\($0)\"" } ?? "null"
        let error = error.map { "\"\($0)\"" } ?? "null"
        let message = message.map { "\"\($0)\"" } ?? "null"
        return try RunnerVolumeTestData.decode("""
        {"id":"\(id)","name":"ubuntu","source":"\(source)","target_platform":"linux/amd64","state":"\(state)",
         "sandbox_template":\(template),"build_id":null,"build_error":\(error),"build_message":\(message),
         "inserted_at":"2026-12-01T10:00:00Z","updated_at":"2026-12-01T10:05:00Z"}
        """)
    }

    @Test func deletingRequiresConfirmation() throws {
        #expect(throws: (any Error).self) { try RunnerImageDeleteCommand.parse([Self.id]) }
        #expect(try RunnerImageDeleteCommand.parse([Self.id, "--yes"]).yes)
        #expect(try RunnerImageRegisterCommand.parse(["ubuntu", "--source", Self.source]).source == Self.source)
    }

    @Test(.withMockedEnvironment(), .withMockedNoora, arguments: [false, true])
    func listsImagesWithTheirStates(json: Bool) async throws {
        let service = MockListAccountImagesServicing()
        given(service).listAccountImages(
            accountHandle: .value("resolved-account"),
            serverURL: .value(RunnerVolumeTestData.serverURL)
        ).willReturn([try Self.image(state: "converted", template: "acct-ubuntu")])
        let subject = RunnerImageListCommandService(
            configLoader: try await RunnerVolumeTestData.configLoader(),
            serverEnvironmentService: RunnerVolumeTestData.serverEnvironmentService(),
            listAccountImagesService: service
        )

        try await subject.run(account: nil, path: "/project", json: json)

        #expect(ui().contains(json ? "\"sandbox_template\"" : "converted"))
        #expect(ui().contains(Self.id))
    }

    @Test(.withMockedEnvironment(), .withMockedNoora)
    func waitsForTheBuildToConvert() async throws {
        let build = MockBuildAccountImageServicing()
        let get = MockGetAccountImageServicing()
        given(build).buildAccountImage(
            accountHandle: .value("acme"),
            serverURL: .value(RunnerVolumeTestData.serverURL),
            imageID: .value(Self.id)
        ).willReturn(try Self.image(state: "queued"))
        given(get).getAccountImage(
            accountHandle: .value("acme"),
            serverURL: .value(RunnerVolumeTestData.serverURL),
            imageID: .value(Self.id)
        ).willReturn(try Self.image(state: "converted", template: "acct-ubuntu"))
        let subject = RunnerImageBuildCommandService(
            configLoader: try await RunnerVolumeTestData.configLoader(),
            serverEnvironmentService: RunnerVolumeTestData.serverEnvironmentService(),
            buildAccountImageService: build,
            getAccountImageService: get,
            sleep: { _ in }
        )

        try await subject.run(imageID: Self.id, wait: true, account: "acme", path: "/project", json: false)

        verify(get).getAccountImage(accountHandle: .any, serverURL: .any, imageID: .any).called(1)
        #expect(ui().contains("Image ubuntu is converted."))
        #expect(ui().contains("--image \(Self.id)"))
        #expect(ui().contains("acct-ubuntu"))
    }

    @Test(.withMockedEnvironment(), .withMockedNoora)
    func reportsAFailedBuildAsAnError() async throws {
        let build = MockBuildAccountImageServicing()
        given(build).buildAccountImage(accountHandle: .any, serverURL: .any, imageID: .any)
            .willReturn(try Self.image(state: "failed", error: "conversion_failed", message: "missing /bin/sh"))
        let subject = RunnerImageBuildCommandService(
            configLoader: try await RunnerVolumeTestData.configLoader(),
            serverEnvironmentService: RunnerVolumeTestData.serverEnvironmentService(),
            buildAccountImageService: build,
            getAccountImageService: MockGetAccountImageServicing(),
            sleep: { _ in }
        )

        await #expect(throws: RunnerImageError.buildFailed(name: "ubuntu", reason: "missing /bin/sh")) {
            try await subject.run(imageID: Self.id, wait: true, account: "acme", path: "/project", json: false)
        }
    }

    @Test(.withMockedEnvironment(), .withMockedNoora)
    func returnsWithoutWaitingByDefault() async throws {
        let build = MockBuildAccountImageServicing()
        let get = MockGetAccountImageServicing()
        given(build).buildAccountImage(accountHandle: .any, serverURL: .any, imageID: .any)
            .willReturn(try Self.image(state: "queued"))
        let subject = RunnerImageBuildCommandService(
            configLoader: try await RunnerVolumeTestData.configLoader(),
            serverEnvironmentService: RunnerVolumeTestData.serverEnvironmentService(),
            buildAccountImageService: build,
            getAccountImageService: get,
            sleep: { _ in }
        )

        try await subject.run(imageID: Self.id, wait: false, account: "acme", path: "/project", json: false)

        verify(get).getAccountImage(accountHandle: .any, serverURL: .any, imageID: .any).called(0)
        #expect(ui().contains("Image ubuntu is queued."))
    }
}
