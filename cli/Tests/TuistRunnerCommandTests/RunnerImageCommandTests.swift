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
        message: String? = nil,
        pending: String = "null"
    ) throws -> ServerAccountImage {
        let template = template.map { "\"\($0)\"" } ?? "null"
        let error = error.map { "\"\($0)\"" } ?? "null"
        let message = message.map { "\"\($0)\"" } ?? "null"
        return try RunnerVolumeTestData.decode("""
        {"id":"\(id)","name":"ubuntu","source":"\(source)","target_platform":"linux/amd64","state":"\(state)",
         "sandbox_template":\(template),"build_id":null,"build_error":\(error),"build_message":\(message),
         "pending_update":\(pending),
         "inserted_at":"2026-12-01T10:00:00Z","updated_at":"2026-12-01T10:05:00Z"}
        """)
    }

    private static let newSource = "ghcr.io/acme/ci-base@sha256:\(String(repeating: "12", count: 32))"

    private static func pending(state: String, message: String? = nil) -> String {
        let message = message.map { "\"\($0)\"" } ?? "null"
        return """
        {"source":"\(newSource)","state":"\(state)","build_id":null,"build_error":null,"build_message":\(message)}
        """
    }

    @Test func deletingRequiresConfirmation() throws {
        #expect(throws: (any Error).self) { try RunnerImageDeleteCommand.parse([Self.id]) }
        #expect(try RunnerImageDeleteCommand.parse([Self.id, "--yes"]).yes)
        #expect(try RunnerImageRegisterCommand.parse(["ubuntu", "--source", Self.source]).source == Self.source)
        #expect(throws: (any Error).self) { try RunnerImageRegisterCommand.parse(["ubuntu"]) }
        #expect(throws: (any Error).self) {
            try RunnerImageRegisterCommand.parse(["ubuntu", "--source", Self.source, "--dockerfile", "Dockerfile"])
        }
        #expect(try RunnerImageUpdateCommand.parse([Self.id]).source == nil)
    }

    @Test(.withMockedEnvironment(), .withMockedNoora)
    func showsADockerfileImageBeforeItsFirstBuild() async throws {
        let get = MockGetAccountImageServicing()
        let image: ServerAccountImage = try RunnerVolumeTestData.decode("""
        {"id":"\(Self.id)","name":"tools","source":null,"dockerfile":"FROM ubuntu:24.04","target_platform":"linux/amd64",
         "state":"building","sandbox_template":null,"build_id":null,"build_error":null,"build_message":null,
         "pending_update":null,"inserted_at":"2026-12-01T10:00:00Z","updated_at":"2026-12-01T10:05:00Z"}
        """)
        given(get).getAccountImage(accountHandle: .any, serverURL: .any, imageID: .any).willReturn(image)
        let subject = RunnerImageShowCommandService(
            configLoader: try await RunnerVolumeTestData.configLoader(),
            serverEnvironmentService: RunnerVolumeTestData.serverEnvironmentService(),
            getAccountImageService: get
        )

        try await subject.run(imageID: Self.id, account: "acme", path: "/project", json: false)

        #expect(ui().contains("Source: not built yet"))
        #expect(ui().contains("Built from: a Dockerfile"))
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

    @Test(.withMockedEnvironment(), .withMockedNoora)
    func updateWaitsUntilThePendingUpdateLands() async throws {
        let update = MockUpdateAccountImageServicing()
        let get = MockGetAccountImageServicing()
        given(update).updateAccountImage(
            accountHandle: .value("acme"),
            serverURL: .value(RunnerVolumeTestData.serverURL),
            imageID: .value(Self.id),
            source: .value(Self.newSource),
            dockerfile: .value(nil)
        ).willReturn(try Self.image(state: "converted", pending: Self.pending(state: "queued")))
        given(get).getAccountImage(accountHandle: .any, serverURL: .any, imageID: .any)
            .willReturn(try Self.image(state: "converted", template: "img-new"))
        let subject = RunnerImageUpdateCommandService(
            configLoader: try await RunnerVolumeTestData.configLoader(),
            serverEnvironmentService: RunnerVolumeTestData.serverEnvironmentService(),
            updateAccountImageService: update,
            getAccountImageService: get,
            sleep: { _ in }
        )

        try await subject.run(
            imageID: Self.id,
            source: Self.newSource,
            dockerfile: nil,
            wait: true,
            account: "acme",
            path: "/project",
            json: false
        )

        verify(get).getAccountImage(accountHandle: .any, serverURL: .any, imageID: .any).called(1)
        #expect(ui().contains("Image ubuntu now runs"))
    }

    @Test(.withMockedEnvironment(), .withMockedNoora)
    func reportsAFailedUpdateAsAnError() async throws {
        let update = MockUpdateAccountImageServicing()
        given(update).updateAccountImage(accountHandle: .any, serverURL: .any, imageID: .any, source: .any, dockerfile: .any)
            .willReturn(try Self.image(state: "converted", pending: Self.pending(state: "failed", message: "no /bin/sh")))
        let subject = RunnerImageUpdateCommandService(
            configLoader: try await RunnerVolumeTestData.configLoader(),
            serverEnvironmentService: RunnerVolumeTestData.serverEnvironmentService(),
            updateAccountImageService: update,
            getAccountImageService: MockGetAccountImageServicing(),
            sleep: { _ in }
        )

        let expected = RunnerImageError.updateFailed(name: "ubuntu", source: Self.newSource, reason: "no /bin/sh")
        await #expect(throws: expected) {
            try await subject.run(
                imageID: Self.id,
                source: Self.newSource,
                dockerfile: nil,
                wait: true,
                account: "acme",
                path: "/project",
                json: false
            )
        }
    }

    @Test(.withMockedEnvironment(), .withMockedNoora)
    func showPrintsThePendingUpdate() async throws {
        let get = MockGetAccountImageServicing()
        given(get).getAccountImage(accountHandle: .any, serverURL: .any, imageID: .any)
            .willReturn(try Self.image(state: "converted", pending: Self.pending(state: "building")))
        let subject = RunnerImageShowCommandService(
            configLoader: try await RunnerVolumeTestData.configLoader(),
            serverEnvironmentService: RunnerVolumeTestData.serverEnvironmentService(),
            getAccountImageService: get
        )

        try await subject.run(imageID: Self.id, account: "acme", path: "/project", json: false)

        #expect(ui().contains("Pending update: \(Self.newSource) (building)"))
    }

    @Test(.withMockedEnvironment(), .withMockedNoora)
    func listsVersionsWithTheCurrentOne() async throws {
        let service = MockListAccountImageVersionsServicing()
        let versions: [ServerAccountImageVersion] = try RunnerVolumeTestData.decode("""
        [{"id":"\(Self.id)","source":"\(Self.newSource)","sandbox_template":"img-new","build_id":"\(Self.id)",
          "current":true,"converted_at":"2026-12-10T10:00:00Z"},
         {"id":"\(Self.id)","source":"\(Self.source)","sandbox_template":null,"build_id":"\(Self.id)",
          "current":false,"converted_at":"2026-12-01T10:00:00Z"}]
        """)
        given(service).listAccountImageVersions(accountHandle: .any, serverURL: .any, imageID: .value(Self.id))
            .willReturn(versions)
        let subject = RunnerImageVersionsCommandService(
            configLoader: try await RunnerVolumeTestData.configLoader(),
            serverEnvironmentService: RunnerVolumeTestData.serverEnvironmentService(),
            listAccountImageVersionsService: service
        )

        try await subject.run(imageID: Self.id, account: "acme", path: "/project", json: false)

        #expect(ui().contains("ghcr.io/acme/ci-base@121212121212"))
        #expect(ui().contains("Current"))
        #expect(ui().contains("Replaced"))
    }

    @Test(.withMockedEnvironment(), .withMockedNoora)
    func reportsUsageTotalsAndDays() async throws {
        let service = MockGetAccountImageUsageServicing()
        let usage: ServerAccountImageUsage = try RunnerVolumeTestData.decode("""
        {"days":2,"jobs":5,"sandboxes":1,"last_used_at":null,
         "daily":[{"date":"2026-12-14","jobs":3,"sandboxes":0},{"date":"2026-12-15","jobs":2,"sandboxes":1}]}
        """)
        given(service).getAccountImageUsage(accountHandle: .any, serverURL: .any, imageID: .value(Self.id), days: .value(2))
            .willReturn(usage)
        let subject = RunnerImageUsageCommandService(
            configLoader: try await RunnerVolumeTestData.configLoader(),
            serverEnvironmentService: RunnerVolumeTestData.serverEnvironmentService(),
            getAccountImageUsageService: service
        )

        try await subject.run(imageID: Self.id, days: 2, account: "acme", path: "/project", json: false)

        #expect(ui().contains("Runner jobs: 5"))
        #expect(ui().contains("Last used: Never"))
        #expect(ui().contains("2026-12-14"))
        #expect(throws: (any Error).self) { try RunnerImageUsageCommand.parse([Self.id, "--days", "91"]) }
    }
}
