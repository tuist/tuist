import ArgumentParser
import Foundation
import Mockable
import Synchronization
import TestCoverageAttribution
import Testing
import TuistConfig
import TuistConfigLoader
import TuistEnvironment
import TuistEnvironmentTesting
import TuistNooraTesting
import TuistServer
@testable import TuistSandboxCommand

@Suite(.coverageAttribution)
struct SandboxCommandServiceTests { // swiftlint:disable:this type_body_length
    private static let serverURL = URL(string: "https://sandbox-tests.tuist.dev")!
    private static let id = "a57a427c-1ffc-476f-9282-558ff3f61585"
    private static let pagination = """
    {"current_page":1,"page_size":20,"total_count":1,"total_pages":1,"has_next_page":false,"has_previous_page":false}
    """

    private let sandboxesService = MockSandboxesServicing()
    private let prebuildsService = MockPrebuildsServicing()
    private let simulatorsService = MockSimulatorsServicing()
    private let snapshotsService = MockSandboxSnapshotsServicing()
    private let agentEnvironmentsService = MockAgentEnvironmentsServicing()

    private func subject(
        fullHandle: String? = "resolved-account/project",
        clock: FakeClock? = nil,
        path: String = "/project"
    ) async throws -> SandboxCommandService {
        let configLoader = MockConfigLoading()
        let directory = try await Environment.current.pathRelativeToWorkingDirectory(path)
        given(configLoader).loadConfig(path: .value(directory)).willReturn(.test(fullHandle: fullHandle))
        let serverEnvironmentService = MockServerEnvironmentServicing()
        given(serverEnvironmentService).url(configServerURL: .value(Tuist.test().url)).willReturn(Self.serverURL)
        guard let clock else {
            return SandboxCommandService(
                configLoader: configLoader,
                serverEnvironmentService: serverEnvironmentService,
                sandboxesService: sandboxesService,
                simulatorsService: simulatorsService,
                prebuildsService: prebuildsService,
                snapshotsService: snapshotsService,
                agentEnvironmentsService: agentEnvironmentsService
            )
        }
        return SandboxCommandService(
            configLoader: configLoader,
            serverEnvironmentService: serverEnvironmentService,
            sandboxesService: sandboxesService,
            simulatorsService: simulatorsService,
            now: { clock.now },
            sleep: { clock.advance($0) },
            onWait: { clock.notice($0) }
        )
    }

    private static func sandbox(status: String?) -> String {
        let status = status.map { ",\"status\":\"\($0)\"" } ?? ""
        return """
        {"id":"\(id)","state":"running"\(status),"template":"default","vcpus":4,"memory_mb":8192,"workspace_gb":10,
         "inserted_at":"2026-11-01T10:00:00Z","updated_at":"2026-11-01T10:00:00Z"}
        """
    }

    private static func decode<T: Decodable>(_ json: String) throws -> T {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(T.self, from: Data(json.utf8))
    }

    private static func values(account: String? = nil, json: Bool = false, path: String = "/project") -> SandboxOptions.Values {
        SandboxOptions.Values(account: account, path: path, json: json)
    }

    @Test(.withMockedEnvironment(), .withMockedNoora, arguments: [false, true])
    func exposesAMembersOnlyURLWithoutStartingAForward(json: Bool) async throws {
        let exposure = ServerSandboxPort(
            access_token: "token", access_url: "https://preview.example.net/?tuist_port_token=token",
            id: Self.id, port: 3200, url: "https://preview.example.net/", visibility: .members
        )
        given(sandboxesService).exposeSandboxPort(
            accountHandle: .value("resolved-account"), serverURL: .value(Self.serverURL),
            sandboxID: .value(Self.id), port: .value(3200), wake: .value(json ? true : nil)
        ).willReturn(exposure)
        given(sandboxesService).getSandbox(
            accountHandle: .value("resolved-account"), serverURL: .value(Self.serverURL), sandboxID: .value(Self.id)
        ).willReturn(try Self.decode(Self.sandbox(status: "active")))

        try await subject().expose(
            options: Self.values(json: json), sandboxID: Self.id, port: 3200, wake: json ? true : nil
        )

        if json {
            let output: ServerSandboxPort = try Self.decode(ui())
            #expect(output == exposure)
        } else {
            #expect(ui().contains(exposure.url))
        }
    }

    @Test(arguments: [
        // Ten minutes before a two-hour lifetime ends.
        (7200.0, 6600.0),
        // Halfway through a five-minute one, so keep-alive extends every two and a half minutes, not continuously.
        (300.0, 150.0),
        // An ended lifetime is acted on at once.
        (-30.0, 0.0),
    ])
    func actsOnALifetimeShortlyBeforeItEnds(remaining: Double, expected: Double) {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let wait = SandboxLifetime.secondsBeforeActing(expiresAt: now.addingTimeInterval(remaining), now: now)
        #expect(wait == expected)
    }

    @Test(.withMockedEnvironment(), .withMockedNoora)
    func listsAndRevokesExposedPorts() async throws {
        given(sandboxesService).listSandboxPorts(
            accountHandle: .value("other-account"), serverURL: .value(Self.serverURL), sandboxID: .value(Self.id)
        ).willReturn(.init(ports: [.init(
            access_token: "token", access_url: "https://preview.example.net/?tuist_port_token=token",
            id: Self.id, port: 4000, url: "https://preview.example.net/", visibility: .members
        )]))
        given(sandboxesService).unexposeSandboxPort(
            accountHandle: .value("other-account"), serverURL: .value(Self.serverURL),
            sandboxID: .value(Self.id), port: .value(4000)
        ).willReturn(())

        try await subject(fullHandle: nil).ports(options: Self.values(account: "other-account"), sandboxID: Self.id)
        #expect(ui().contains("4000\thttps://preview.example.net/\tmembers"))
        try await subject(fullHandle: nil).unexpose(
            options: Self.values(account: "other-account"), sandboxID: Self.id, port: 4000
        )
        #expect(ui().contains("HTTPS URL revoked"))
    }

    private static func simulator(state: String, sandbox: Bool = true, error: Bool = false) -> String {
        let host = sandbox ? #""sandbox_id":"\#(id)","device_id":"UDID","runtime":"iOS 27.2","# : ""
        let failure = error ? #""error_code":"fleet_busy","error_message":"Every sandbox host is busy.","# : ""
        return """
        {"id":"\(id)","platform":"ios",\(host)\(failure)"session":"\(id)","device_type":"iPhone 18 Pro",\
        "state":"\(state)","last_active_at":"2026-12-17T10:00:00Z","inserted_at":"2026-12-17T10:00:00Z"}
        """
    }

    @Test(.withMockedEnvironment(), .withMockedNoora)
    func aSimulatorAnsweredCreatingIsFollowedUntilItIsReady() async throws {
        let clock = FakeClock()
        given(simulatorsService).createSimulator(
            accountHandle: .value("resolved-account"),
            serverURL: .value(Self.serverURL),
            platform: .value("ios"),
            device: .value(nil),
            runtime: .value("iOS 27.2"),
            waitSeconds: .value(SandboxCommandService.createWaitSeconds)
        ).willReturn(try Self.decode(Self.simulator(state: "creating", sandbox: false)))
        given(simulatorsService).listSimulators(accountHandle: .any, serverURL: .any)
            .willReturn([try Self.decode(Self.simulator(state: "creating", sandbox: false))])
            .listSimulators(accountHandle: .any, serverURL: .any)
            .willReturn([try Self.decode(Self.simulator(state: "ready"))])

        try await subject(clock: clock).createSimulator(
            options: Self.values(json: true), platform: "ios", device: nil, runtime: "iOS 27.2"
        )

        #expect(clock.elapsed == 10)
        #expect(ui().contains("ready"))
    }

    @Test(.withMockedEnvironment(), .withMockedNoora)
    func aSimulatorWhoseCreateFailedAfterAnsweringFailsWithTheServersError() async throws {
        given(simulatorsService).createSimulator(
            accountHandle: .any, serverURL: .any, platform: .any, device: .any, runtime: .any, waitSeconds: .any
        ).willReturn(try Self.decode(Self.simulator(state: "creating", sandbox: false)))
        given(simulatorsService).listSimulators(accountHandle: .any, serverURL: .any)
            .willReturn([try Self.decode(Self.simulator(state: "failed", sandbox: false, error: true))])

        await #expect(throws: SandboxesServiceError.refused(.init(message: "Every sandbox host is busy.", code: "fleet_busy"))) {
            try await self.subject(clock: FakeClock()).createSimulator(
                options: Self.values(json: true), platform: "ios", device: nil
            )
        }
    }

    private static let resuming = SandboxesServiceError.refused(.init(message: "Still restoring.", code: "simulator_resuming"))

    /// Answers each request to open the simulator with the next of `answers`, 45 seconds later, as the server does
    /// while it restores one, and the last of them from then on.
    private func givenOpening(_ answers: [SandboxesServiceError?], clock: FakeClock) throws {
        let view: ServerSimulatorView = try Self.decode("""
        {"simulator_id":"\(Self.id)","websocket_url":"wss://example.net/stream","url":"https://example.net",
         "dashboard_url":"https://tuist.dev/simulator","access_token":"access","stream_token":"stream"}
        """)
        given(simulatorsService).openSimulatorView(
            accountHandle: .value("resolved-account"), serverURL: .value(Self.serverURL), simulatorID: .value(Self.id)
        ).willProduce { _, _, _ in
            let attempt = clock.attempt()
            clock.advance(45)
            if let error = answers[min(attempt, answers.count - 1)] { throw error }
            return view
        }
    }

    @Test(.withMockedEnvironment(), .withMockedNoora)
    func openingAPausedSimulatorWaitsUntilItIsRestored() async throws {
        let clock = FakeClock()
        try givenOpening([Self.resuming, .unknownError(502), Self.resuming, nil], clock: clock)

        try await subject(clock: clock).openSimulator(options: Self.values(json: true), simulatorID: Self.id)

        #expect(clock.attemptTimes == [0, 45, 90, 135])
        #expect(clock.notices.count == 1)
        #expect(ui().contains("websocket_url"))
    }

    private static let hopelessRestores: [([SandboxesServiceError?], SandboxesServiceError, Int)] = [
        // The restore failed, which waiting does not change.
        ([resuming, fleetBusy, nil], fleetBusy, 2),
        // Nothing is being restored: no request is repeated.
        ([.unknownError(502), nil], .unknownError(502), 1),
        // The server never comes back.
        ([resuming, .unknownError(502)], .unknownError(502), 7),
        // The restore never ends: 15 minutes of 45-second requests.
        ([resuming], resuming, 20),
    ]

    @Test(.withMockedEnvironment(), .withMockedNoora, arguments: hopelessRestores)
    func openingASimulatorStopsWaitingWhenItsRestoreCannotFinish(
        answers: [SandboxesServiceError?], expected: SandboxesServiceError, attempts: Int
    ) async throws {
        let clock = FakeClock()
        try givenOpening(answers, clock: clock)

        await #expect(throws: expected) {
            try await self.subject(clock: clock).openSimulator(options: Self.values(json: true), simulatorID: Self.id)
        }

        #expect(clock.attemptTimes.count == attempts)
    }

    @Test(.withMockedEnvironment(), .withMockedNoora)
    func aSimulatorScreenshotIsWrittenAsTheDecodedImage() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let out = directory.appendingPathComponent("screen.jpg").path
        given(simulatorsService).getSimulatorScreenshot(
            accountHandle: .value("resolved-account"),
            serverURL: .value(Self.serverURL),
            simulatorID: .value(Self.id)
        ).willReturn(try Self.decode(
            #"{"data":"/9j/AA==","device":"UDID","width":393,"height":852,"mime_type":"image/jpeg"}"#
        ))

        try await subject().simulatorScreenshot(options: Self.values(json: true), simulatorID: Self.id, localPath: out)

        #expect(try Data(contentsOf: URL(fileURLWithPath: out)) == Data([0xFF, 0xD8, 0xFF, 0x00]))
        #expect(ui().contains("393"))
        #expect(ui().contains("852"))
    }

    @Test(.withMockedEnvironment(), .withMockedNoora)
    func theScreenWithJSONPrintsTheSandboxesViewInsteadOfOpeningAWindow() async throws {
        given(sandboxesService).openSandboxView(
            accountHandle: .value("resolved-account"),
            serverURL: .value(Self.serverURL),
            sandboxID: .value(Self.id)
        ).willReturn(try Self.decode("""
        {"url":"https://view.ports.tuist.run/","access_token":"access","stream_token":"stream",
         "websocket_url":"wss://view.ports.tuist.run/?tuist_port_grant=g",
         "dashboard_url":"https://tuist.dev/tuist/sandboxes/\(Self.id)?tab=screen","sandbox_id":"\(Self.id)"}
        """))

        try await subject().openScreen(options: Self.values(json: true), sandboxID: Self.id)

        #expect(ui().contains("tuist_port_grant=g"))
        #expect(ui().contains("tab=screen"))
        verify(sandboxesService).getSandbox(accountHandle: .any, serverURL: .any, sandboxID: .any).called(0)
    }

    @Test(.withMockedEnvironment(), .withMockedNoora)
    func aPreviewLinkInstallsThatPreviewFromTheLinksServerAndAccount() async throws {
        given(simulatorsService).installSimulatorApp(
            accountHandle: .value("linked-account"),
            serverURL: .value(URL(string: "https://canary.tuist.dev:8443")!),
            simulatorID: .value(Self.id),
            previewID: .value("01a241d9-94c8-718b-acc1-55f7b9d7700b"),
            uploadID: .value(nil),
            launch: .value(false)
        ).willReturn(try Self.decode(#"{"app_id":"dev.tuist.app","device":"UDID","launched":false}"#))

        try await subject(fullHandle: nil).installSimulatorApp(
            options: Self.values(),
            simulatorID: Self.id,
            previewID: "https://canary.tuist.dev:8443/linked-account/app/previews/01a241d9-94c8-718b-acc1-55f7b9d7700b",
            localPath: nil,
            launch: false
        )
        #expect(ui().contains("Installed dev.tuist.app."))

        let notAPreview = "https://tuist.dev/linked-account/app/bundles/01a241d9-94c8-718b-acc1-55f7b9d7700b"
        await #expect(throws: SandboxCommandError.invalidPreviewURL(notAPreview)) {
            try await subject().installSimulatorApp(
                options: Self.values(), simulatorID: Self.id, previewID: notAPreview, localPath: nil, launch: false
            )
        }
    }

    @Test(.withMockedEnvironment(), .withMockedNoora)
    func installingALocalAppUploadsItPackedAtTheArchiveRootAndInstallsThatUpload() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let app = directory.appendingPathComponent("Build/App.app")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        try Data("plist".utf8).write(to: app.appendingPathComponent("Info.plist"))
        defer { try? FileManager.default.removeItem(at: directory) }
        let kept = directory.appendingPathComponent("uploaded.tar.gz")
        given(simulatorsService).uploadSimulatorApp(
            accountHandle: .value("resolved-account"),
            serverURL: .value(Self.serverURL),
            simulatorID: .value(Self.id),
            file: .any
        ).willProduce { _, _, _, file in
            try? FileManager.default.copyItem(at: file, to: kept)
            return "upload-1"
        }
        given(simulatorsService).installSimulatorApp(
            accountHandle: .value("resolved-account"),
            serverURL: .value(Self.serverURL),
            simulatorID: .value(Self.id),
            previewID: .value(nil),
            uploadID: .value("upload-1"),
            launch: .value(true)
        ).willReturn(try Self.decode(#"{"app_id":"dev.tuist.app","device":"UDID","launched":true}"#))

        try await subject().installSimulatorApp(
            options: Self.values(),
            simulatorID: Self.id,
            previewID: nil,
            localPath: app.path,
            launch: true
        )

        let list = Process()
        let pipe = Pipe()
        list.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        list.arguments = ["-tzf", kept.path]
        list.standardOutput = pipe
        try list.run()
        list.waitUntilExit()
        let entries = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        #expect(entries.split(separator: "\n").contains { $0.hasPrefix("App.app/Info.plist") })
        #expect(!entries.contains("Build/"))
        #expect(ui().contains("Launched dev.tuist.app."))
    }

    @Test(.withMockedEnvironment(), .withMockedNoora)
    func anAndroidAPKIsUploadedAsItIs() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let apk = directory.appendingPathComponent("app-debug.apk")
        try Data("PK apk".utf8).write(to: apk)
        given(simulatorsService).uploadSimulatorApp(
            accountHandle: .value("resolved-account"),
            serverURL: .value(Self.serverURL),
            simulatorID: .value(Self.id),
            file: .value(apk)
        ).willReturn("upload-1")
        given(simulatorsService).installSimulatorApp(
            accountHandle: .value("resolved-account"),
            serverURL: .value(Self.serverURL),
            simulatorID: .value(Self.id),
            previewID: .value(nil),
            uploadID: .value("upload-1"),
            launch: .value(false)
        ).willReturn(try Self.decode(#"{"app_id":"dev.tuist.android","device":"emulator-5554","launched":false}"#))

        try await subject().installSimulatorApp(
            options: Self.values(),
            simulatorID: Self.id,
            previewID: nil,
            localPath: apk.path,
            launch: false
        )

        #expect(ui().contains("Installed dev.tuist.android."))
    }

    @Test
    func simulatorTapTakesExactlyOneTarget() throws {
        #expect(throws: (any Error).self) { try SimulatorTapCommand.parse([Self.id, "--x", "10"]) }
        #expect(throws: (any Error).self) { try SimulatorTapCommand.parse([Self.id, "--x", "10", "--y", "20", "--label", "OK"]) }
        #expect(throws: (any Error).self) { try SimulatorTapCommand.parse([Self.id]) }
        _ = try SimulatorTapCommand.parse([Self.id, "--x", "10", "--y", "20"])
        _ = try SimulatorTapCommand.parse([Self.id, "--label", "Settings"])
    }

    @Test(.withMockedEnvironment(), .withMockedNoora)
    func listsTheProjectAccountsSandboxesWithTheirDashboardStatus() async throws {
        let page: SandboxesPage = try Self.decode(
            "{\"sandboxes\":[\(Self.sandbox(status: "active"))],\"pagination_metadata\":\(Self.pagination)}"
        )
        given(sandboxesService).listSandboxes(
            accountHandle: .value("resolved-account"),
            serverURL: .value(Self.serverURL),
            search: .value("orb"),
            name: .value("thread-42"),
            labels: .value(["team": "ios"]),
            status: .value("active"),
            vcpus: .value(4),
            sortBy: .value("last_active"),
            sortOrder: .value("asc"),
            page: .value(1),
            pageSize: .value(20)
        ).willReturn(page)

        try await subject().list(
            options: Self.values(),
            search: "orb",
            name: "thread-42",
            labels: ["team": "ios"],
            status: "active",
            vcpus: 4,
            sortBy: "last_active",
            sortOrder: "asc",
            page: 1,
            pageSize: 20
        )

        // The table truncates cells to the terminal width, so check the rendered row instead of the table text.
        #expect(ui().contains("Never"))
        #expect(Array(SandboxOutput.row(page.sandboxes[0]).prefix(6)) == [Self.id, "-", "Active", "Linux", "4", "8 GB"])
    }

    @Test(.withMockedEnvironment(), .withMockedNoora)
    func usageShowsTheValueCreditsAndBilledAmountOfThePlatformsAndSimulatorsThatRan() async throws {
        given(sandboxesService).getSandboxUsage(
            accountHandle: .value("resolved-account"),
            serverURL: .value(Self.serverURL)
        ).willReturn(try Self.decode("""
        {"period":{"start":"2026-10-01","end":"2026-11-01"},"currency":"USD","value_cents":950,"billed_cents":121,
         "macos":{"minutes":180,"previous_period_minutes":0,"projected_minutes":293,"cents_per_minute":5,"value_cents":900,
                  "early_access_credit_cents":600,"trial_credit_cents":0,"free_minutes_credit_cents":200,"billed_cents":100},
         "simulators":{"value_cents":50,"billed_cents":21,"cents_per_minute":2,
                  "ios":{"minutes":25,"previous_period_minutes":0,"projected_minutes":40,"value_cents":50,
                         "trial_credit_cents":0,"free_minutes_credit_cents":29,"billed_cents":21},
                  "android":{"minutes":0,"previous_period_minutes":0,"projected_minutes":0,"value_cents":0,
                         "trial_credit_cents":0,"free_minutes_credit_cents":0,"billed_cents":0}},
         "linux":{"vcpu_hours":0,"memory_gib_hours":0,"previous_period_vcpu_hours":0,"projected_vcpu_hours":null,
                  "cents_per_vcpu_hour":4.8,"cents_per_gib_hour":0.6,"value_cents":0,"early_access_credit_cents":0,
                  "trial_credit_cents":0,"free_minutes_credit_cents":0,"billed_cents":0},
         "days":[{"date":"2026-10-05","value_cents":600,"simulators_value_cents":0},
                 {"date":"2026-10-12","value_cents":350,"simulators_value_cents":50}]}
        """))

        try await subject().usage(options: Self.values())

        let lines = ui().components(separatedBy: "\n")
        let line = { (prefix: String) in lines.first { $0.hasPrefix(prefix) } }
        #expect(ui().contains("· resolved-account"))
        #expect(ui().contains("Oct 1 – Oct 31, 2026"))
        #expect(line("  macOS    180 min × $0.05/min")?.hasSuffix(" $9.00") == true)
        #expect(line("  iOS      25 min × $0.02/min")?.hasSuffix(" $0.50") == true)
        #expect(line("  Usage value")?.hasSuffix(" $9.50") == true)
        #expect(line("  Early access")?.hasSuffix(" −$6.00") == true)
        #expect(line("  Free runner minutes")?.hasSuffix(" −$2.29") == true)
        #expect(lines.contains { $0.contains("Billed this period") && $0.contains(" $1.21") })
        #expect(ui().contains("On track for about 293 minutes this period. Nothing ran last period."))
        // Amounts share one right edge, and platforms and credits that are zero get no row.
        let rows = ["  macOS", "  iOS", "  Usage value", "  Early access", "  Free runner minutes"]
        #expect(Set(rows.compactMap { line($0)?.count }).count == 1)
        #expect(line("  Linux") == nil)
        #expect(line("  Android") == nil)
        #expect(line("  Covered by your trial") == nil)
    }

    @Test(.withMockedEnvironment(), .withMockedNoora)
    func updatingSettingsSendsOnlyTheGivenFieldsAndShowsTheResult() async throws {
        given(sandboxesService).updateSandboxSettings(
            accountHandle: .value("resolved-account"),
            serverURL: .value(Self.serverURL),
            memberLimitEnabled: .value(true),
            runningSandboxesPerMember: .value(nil),
            creatorOnlyAccess: .value(nil)
        ).willReturn(try Self.decode("{\"member_limit_enabled\":true,\"running_sandboxes_per_member\":2}"))

        try await subject().updateSettings(options: Self.values(), memberLimitEnabled: true, runningPerMember: nil)

        #expect(ui().contains("Limit running sandboxes per member: on"))
        #expect(ui().contains("Running sandboxes per member: 2"))
        #expect(!ui().contains("Limit sandbox access to their creator"))
    }

    @Test(.withMockedEnvironment(), .withMockedNoora)
    func turningOnCreatorOnlyAccessSendsItAndShowsIt() async throws {
        given(sandboxesService).updateSandboxSettings(
            accountHandle: .value("resolved-account"),
            serverURL: .value(Self.serverURL),
            memberLimitEnabled: .value(nil),
            runningSandboxesPerMember: .value(nil),
            creatorOnlyAccess: .value(true)
        ).willReturn(try Self.decode(
            "{\"member_limit_enabled\":false,\"running_sandboxes_per_member\":null,\"creator_only_access\":true}"
        ))

        try await subject().updateSettings(
            options: Self.values(),
            memberLimitEnabled: nil,
            runningPerMember: nil,
            creatorOnlyAccess: true
        )

        #expect(ui().contains("Limit sandbox access to their creator: on"))
    }

    @Test(.withMockedEnvironment(), .withMockedNoora)
    func listsAgentEnvironmentsWithTheImageEachBoots() async throws {
        let imageID = "01a29000-0000-7000-8000-0000000000aa"
        given(agentEnvironmentsService).listAgentEnvironments(
            accountHandle: .value("resolved-account"),
            serverURL: .value(Self.serverURL)
        ).willReturn([
            .init(id: 7, name: "web", kind: "claude_code", platform: "linux", accountImageID: imageID, template: "img-1"),
            .init(id: 8, name: "ios", kind: "claude_code", platform: "macos", accountImageID: nil, template: "default"),
        ])

        try await subject().listEnvironments(options: Self.values())

        #expect(ui().contains(imageID))
        #expect(ui().contains("Tuist image"))
    }

    @Test(.withMockedEnvironment(), .withMockedNoora)
    func goingBackToTheTuistImageSendsAnEmptyImageID() async throws {
        // The generated client drops nil fields, so only an empty string reaches the server as "no image".
        given(agentEnvironmentsService).setAgentEnvironmentImage(
            accountHandle: .value("resolved-account"),
            serverURL: .value(Self.serverURL),
            agentEnvironmentID: .value(7),
            accountImageID: .value("")
        ).willReturn(.init(
            id: 7,
            name: "web",
            kind: "claude_code",
            platform: "linux",
            accountImageID: nil,
            template: "default"
        ))

        try await subject().setEnvironmentImage(options: Self.values(), environmentID: 7, imageID: nil)

        #expect(ui().contains("Environment web now boots the Tuist image."))
    }

    @Test(.withMockedEnvironment(), .withMockedNoora)
    func anExplicitAccountNeedsNoFullHandleAndAnOlderServersStateStandsInForStatus() async throws {
        given(sandboxesService).getSandbox(
            accountHandle: .value("other-account"),
            serverURL: .value(Self.serverURL),
            sandboxID: .value(Self.id)
        ).willReturn(try Self.decode(Self.sandbox(status: nil)))

        try await subject(fullHandle: nil).show(options: Self.values(account: "other-account"), sandboxID: Self.id)

        #expect(ui().contains("Status: Running"))
    }

    @Test(.withMockedEnvironment(), .withMockedNoora, arguments: [false, true])
    func showsProgressWhileWaitingButKeepsJSONClean(json: Bool) async throws {
        given(sandboxesService).transitionSandbox(
            .value(.resume),
            accountHandle: .value("resolved-account"),
            serverURL: .value(Self.serverURL),
            sandboxID: .value(Self.id)
        ).willReturn(try Self.decode(Self.sandbox(status: "active")))

        try await subject().transition(.resume, options: Self.values(json: json), sandboxID: Self.id)

        if json {
            #expect(!ui().contains("Resum"))
            #expect(ui().contains("\"status\" : \"active\""))
        } else {
            #expect(ui().contains("Resumed sandbox \(Self.id)"))
        }
    }

    @Test(.withMockedEnvironment(), .withMockedNoora, arguments: ["paused", "running"])
    func pausingASandboxTheServerAlreadyPausedSucceeds(state: String) async throws {
        given(sandboxesService).transitionSandbox(
            .value(.pause),
            accountHandle: .value("resolved-account"),
            serverURL: .value(Self.serverURL),
            sandboxID: .value(Self.id)
        ).willThrow(SandboxesServiceError.refused("The sandbox is \(state)."))
        given(sandboxesService).getSandbox(
            accountHandle: .value("resolved-account"),
            serverURL: .value(Self.serverURL),
            sandboxID: .value(Self.id)
        ).willReturn(try Self.decode(Self.sandbox(status: nil).replacingOccurrences(of: "running", with: state)))

        let pause = { try await subject().transition(.pause, options: Self.values(), sandboxID: Self.id) }

        if state == "paused" {
            try await pause()
            #expect(ui().contains("Sandbox \(Self.id) is paused"))
        } else {
            await #expect(throws: SandboxesServiceError.refused("The sandbox is running.")) { try await pause() }
        }
    }

    @Test(.withMockedEnvironment(), .withMockedNoora)
    func createsALinuxSandboxWithAGuarantee() async throws {
        let created = Self.sandbox(status: "starting")
            .replacingOccurrences(
                of: "\"vcpus\":4",
                with: "\"vcpus\":16,\"guaranteed_vcpus\":2,\"lifetime_seconds\":1800,\"expires_at\":\"2026-11-01T10:30:00Z\","
                    + "\"name\":\"thread-42\",\"labels\":{\"thread\":\"42\",\"team\":\"ios\"}"
            )
        given(sandboxesService).createSandbox(
            accountHandle: .value("resolved-account"),
            serverURL: .value(Self.serverURL),
            platform: .value(.linux),
            template: .value(nil),
            xcodeVersion: .value(nil),
            osVersion: .value(nil),
            vcpus: .value(nil),
            memoryMB: .value(nil),
            workspaceGB: .value(nil),
            guaranteedVCPUs: .value(2),
            lifetimeSeconds: .value(1800),
            persistent: .any, retentionDays: .any,
            repository: .value(nil),
            name: .value("thread-42"),
            labels: .value(["team": "ios", "thread": "42"]),
            egress: .value(nil),
            egressPolicy: .value(nil),
            snapshotID: .value(nil)
        ).willReturn(try Self.decode(created))

        let command = try SandboxCreateCommand.parse([
            "--guaranteed-vcpus", "2", "--lifetime-minutes", "30",
            "--name", "thread-42", "--label", "team=ios", "--label", "thread=42",
        ])
        try await subject().create(
            options: Self.values(),
            platform: command.resolvedPlatform.server,
            template: command.template,
            xcodeVersion: command.xcode,
            osVersion: command.os,
            vcpus: command.vcpus,
            memoryGB: command.memoryGB,
            workspaceGB: command.workspaceGb,
            guaranteedVCPUs: command.guaranteedVCPUs,
            lifetimeMinutes: command.lifetimeMinutes,
            name: command.name,
            labels: try SandboxLabels.parse(command.labels)
        )

        #expect(ui().contains("Guaranteed: 2 vCPUs"))
        #expect(ui().contains("Name: thread-42"))
        #expect(ui().contains("Labels: team=ios, thread=42"))
        #expect(ui().contains("Lifetime: 30m, expires"))
        // The server takes 5 minutes to a day.
        #expect(throws: (any Error).self) { try SandboxCreateCommand.parse(["--lifetime-minutes", "4"]) }
        #expect(throws: (any Error).self) { try SandboxCreateCommand.parse(["--lifetime-minutes", "1441"]) }
        // A macOS sandbox holds every vCPU, and only the offered guarantees go.
        #expect(throws: (any Error).self) { try SandboxCreateCommand.parse(["--platform", "macos", "--guaranteed-vcpus", "2"]) }
        #expect(throws: (any Error).self) { try SandboxCreateCommand.parse(["--guaranteed-vcpus", "3"]) }
    }

    @Test(.withMockedEnvironment(), .withMockedNoora)
    func createsAPersistentLinuxSandbox() async throws {
        let created = Self.sandbox(status: "starting")
            .replacingOccurrences(of: "\"vcpus\":4", with: "\"vcpus\":16,\"persistent\":true,\"retention_days\":30")
        given(sandboxesService).createSandbox(
            accountHandle: .any, serverURL: .any, platform: .value(.linux), template: .any, xcodeVersion: .any,
            osVersion: .any, vcpus: .any, memoryMB: .any, workspaceGB: .any, guaranteedVCPUs: .any,
            lifetimeSeconds: .value(nil), persistent: .value(true), retentionDays: .value(30), repository: .any, name: .any,
            labels: .any, egress: .any, egressPolicy: .value(nil), snapshotID: .any
        ).willReturn(try Self.decode(created))

        let command = try SandboxCreateCommand.parse(["--persistent", "--retention-days", "30"])
        try await subject().create(
            options: Self.values(),
            platform: command.resolvedPlatform.server,
            template: nil,
            vcpus: nil,
            memoryGB: nil,
            workspaceGB: nil,
            lifetimeMinutes: command.lifetimeMinutes,
            persistent: command.persistent,
            retentionDays: command.retentionDays
        )

        #expect(ui().contains("Persistent: sleeps when idle, deleted after 30 days asleep"))
        #expect(!ui().contains("Lifetime:"))
        // Linux only, and it has no lifetime.
        #expect(throws: (any Error).self) { try SandboxCreateCommand.parse(["--persistent", "--platform", "macos"]) }
        #expect(throws: (any Error).self) { try SandboxCreateCommand.parse(["--persistent", "--lifetime-minutes", "30"]) }
        // A retention needs --persistent, within 1 to 3650 days.
        #expect(throws: (any Error).self) { try SandboxCreateCommand.parse(["--retention-days", "30"]) }
        #expect(throws: (any Error).self) { try SandboxCreateCommand.parse(["--persistent", "--retention-days", "0"]) }
    }

    private static let fleetBusy = SandboxesServiceError.unavailable(
        SandboxServerError(message: "Every sandbox host is busy right now.", code: "fleet_busy")
    )

    /// Every create takes 25 seconds on the clock, as the server's wait for a host does, and answers `answers` in
    /// turn (the last one repeats). Past 100 attempts it fails differently, so a loop that ignores its deadline
    /// fails the test instead of hanging it.
    private func givenCreates(_ answers: [Result<String, SandboxesServiceError>], clock: FakeClock) {
        given(sandboxesService).createSandbox(
            accountHandle: .any, serverURL: .any, platform: .any, template: .any, xcodeVersion: .any, osVersion: .any,
            vcpus: .any, memoryMB: .any, workspaceGB: .any, guaranteedVCPUs: .any, lifetimeSeconds: .any,
            persistent: .any, retentionDays: .any, repository: .any, name: .any, labels: .any, egress: .any,
            egressPolicy: .value(nil),
            snapshotID: .any
        ).willProduce { _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _ in
            let attempt = clock.attempt()
            guard attempt < 100 else { throw SandboxesServiceError.unknownError(599) }
            clock.advance(25)
            switch answers[min(attempt, answers.count - 1)] {
            case let .success(json): return try Self.decode(json)
            case let .failure(error): throw error
            }
        }
    }

    private func create(clock: FakeClock, waitTimeout: String?) async throws {
        let command = try SandboxCreateCommand.parse(
            ["--platform", "macos"] + (waitTimeout.map { ["--wait-timeout", $0] } ?? [])
        )
        try await subject(clock: clock).create(
            options: Self.values(),
            platform: command.resolvedPlatform.server,
            template: nil,
            vcpus: nil,
            memoryGB: nil,
            workspaceGB: nil,
            waitTimeout: try command.waitTimeoutSeconds
        )
    }

    @Test(.withMockedEnvironment(), .withMockedNoora)
    func waitTimeoutRetriesFleetBusyUntilAHostFreesUp() async throws {
        let clock = FakeClock()
        givenCreates(
            [
                .failure(Self.fleetBusy),
                .failure(Self.fleetBusy),
                .failure(Self.fleetBusy),
                .success(Self.sandbox(status: "active")),
            ],
            clock: clock
        )

        try await create(clock: clock, waitTimeout: "5m")

        #expect(clock.attemptTimes == [0, 30, 60, 90])
        #expect(ui().contains("Sandbox booted"))
        // The server's reason, once at the start and then about once a minute.
        #expect(clock.notices.count == 2)
        #expect(clock.notices.allSatisfy { $0.contains("Every sandbox host is busy right now. (fleet_busy)") })
        #expect(clock.notices.first?.contains("Waiting up to 5 minutes") == true)
        #expect(clock.notices.last?.contains("after 1 min") == true)
    }

    @Test(.withMockedEnvironment(), .withMockedNoora)
    func waitTimeoutFailsWithFleetBusyAtItsDeadline() async throws {
        let clock = FakeClock()
        givenCreates([.failure(Self.fleetBusy)], clock: clock)

        await #expect(throws: Self.fleetBusy) { try await create(clock: clock, waitTimeout: "5m") }

        // About two creates a minute, well under the account's 10, and none started at or past the deadline.
        #expect(clock.attemptTimes == stride(from: 0, to: 300, by: 30).map { TimeInterval($0) })
        #expect(clock.elapsed <= 300)
        #expect(clock.notices.count == 5)
    }

    @Test(.withMockedEnvironment(), .withMockedNoora, arguments: [
        SandboxesServiceError.refused(SandboxServerError(message: "The account's limit.", code: "account_limit")),
        SandboxesServiceError.refused(SandboxServerError(message: "Too many creates.", code: "rate_limited")),
        SandboxesServiceError.unavailable(SandboxServerError(message: "The node went away.", code: "node_disconnected")),
        SandboxesServiceError.unavailable(SandboxServerError(message: "Busy, says an older server.")),
        SandboxesServiceError.unknownError(502),
    ])
    func waitTimeoutRetriesNothingButFleetBusy(error: SandboxesServiceError) async throws {
        let clock = FakeClock()
        givenCreates([.failure(error), .success(Self.sandbox(status: "active"))], clock: clock)

        await #expect(throws: error) { try await create(clock: clock, waitTimeout: "5m") }

        #expect(clock.attemptTimes == [0])
    }

    @Test(.withMockedEnvironment(), .withMockedNoora)
    func createWithoutAWaitTimeoutLeavesFleetBusyToTheCaller() async throws {
        let clock = FakeClock()
        givenCreates([.failure(Self.fleetBusy), .success(Self.sandbox(status: "active"))], clock: clock)

        await #expect(throws: Self.fleetBusy) { try await create(clock: clock, waitTimeout: nil) }

        #expect(clock.attemptTimes == [0])
        #expect(clock.notices.isEmpty)
    }

    @Test
    func waitTimeoutTakesADurationUpToAnHour() throws {
        func seconds(_ value: String) throws -> TimeInterval? {
            try SandboxCreateCommand.parse(["--wait-timeout", value]).waitTimeoutSeconds
        }
        #expect(try seconds("5m") == 300)
        #expect(try seconds("90s") == 90)
        #expect(try seconds("90") == 90)
        #expect(try seconds("1h") == 3600)
        #expect(try SandboxCreateCommand.parse([]).waitTimeoutSeconds == nil)
        for invalid in ["0", "61m", "2h", "5x", "m", "-5m", "1.5m"] {
            #expect(throws: (any Error).self) { try SandboxCreateCommand.parse(["--wait-timeout", invalid]) }
        }
    }

    @Test(.withMockedEnvironment(), .withMockedNoora)
    func createsAMacOSSandbox() async throws {
        let created = Self.sandbox(status: "starting")
            .replacingOccurrences(of: "\"vcpus\":4", with: "\"platform\":\"darwin\",\"vcpus\":8")
        given(sandboxesService).createSandbox(
            accountHandle: .value("resolved-account"),
            serverURL: .value(Self.serverURL),
            platform: .value(.darwin),
            template: .value(nil),
            xcodeVersion: .value(nil),
            osVersion: .value(nil),
            vcpus: .value(8),
            memoryMB: .value(24576),
            workspaceGB: .value(nil),
            guaranteedVCPUs: .value(nil),
            lifetimeSeconds: .value(nil),
            persistent: .any, retentionDays: .any,
            repository: .value(nil),
            name: .value(nil),
            labels: .value([:]),
            egress: .value(nil),
            egressPolicy: .value(nil),
            snapshotID: .value(nil)
        ).willReturn(try Self.decode(created))

        let command = try SandboxCreateCommand.parse(["--platform", "macos", "--vcpus", "8", "--memory-gb", "24"])
        try await subject().create(
            options: Self.values(),
            platform: command.resolvedPlatform.server,
            template: command.template,
            xcodeVersion: command.xcode,
            osVersion: command.os,
            vcpus: command.vcpus,
            memoryGB: command.memoryGB,
            workspaceGB: command.workspaceGb
        )

        #expect(ui().contains("Platform: macOS"))
        #expect(ui().contains("vCPUs: 8"))
    }

    @Test(.withMockedEnvironment(), .withMockedNoora)
    func anXcodeVersionAsksForAMacOSSandboxWithIt() async throws {
        let created = Self.sandbox(status: "starting")
            .replacingOccurrences(of: "\"vcpus\":4", with: "\"platform\":\"darwin\",\"vcpus\":8")
        given(sandboxesService).createSandbox(
            accountHandle: .value("resolved-account"),
            serverURL: .value(Self.serverURL),
            platform: .value(.darwin),
            template: .value(nil),
            xcodeVersion: .value("26.1.1"),
            osVersion: .value(nil),
            vcpus: .value(nil),
            memoryMB: .value(nil),
            workspaceGB: .value(nil),
            guaranteedVCPUs: .value(nil),
            lifetimeSeconds: .value(nil),
            persistent: .any, retentionDays: .any,
            repository: .value(nil),
            name: .value(nil),
            labels: .value([:]),
            egress: .value(nil),
            egressPolicy: .value(nil),
            snapshotID: .value(nil)
        ).willReturn(try Self.decode(created))

        let command = try SandboxCreateCommand.parse(["--xcode", "26.1.1"])
        try await subject().create(
            options: Self.values(),
            platform: command.resolvedPlatform.server,
            template: command.template,
            xcodeVersion: command.xcode,
            osVersion: command.os,
            vcpus: command.vcpus,
            memoryGB: command.memoryGB,
            workspaceGB: command.workspaceGb
        )

        #expect(ui().contains("Platform: macOS"))
        #expect(throws: (any Error).self) { try SandboxCreateCommand.parse(["--platform", "linux", "--xcode", "26.1.1"]) }
    }

    @Test(.withMockedEnvironment(), .withMockedNoora)
    func aMacOSReleaseAsksForAMacOSSandboxOnItNextToItsXcode() async throws {
        let created = Self.sandbox(status: "starting")
            .replacingOccurrences(of: "\"vcpus\":4", with: "\"platform\":\"darwin\",\"vcpus\":8")
        given(sandboxesService).createSandbox(
            accountHandle: .value("resolved-account"),
            serverURL: .value(Self.serverURL),
            platform: .value(.darwin),
            template: .value(nil),
            xcodeVersion: .value("27.2"),
            osVersion: .value("macos-27"),
            vcpus: .value(nil),
            memoryMB: .value(nil),
            workspaceGB: .value(nil),
            guaranteedVCPUs: .value(nil),
            lifetimeSeconds: .value(nil),
            persistent: .any, retentionDays: .any,
            repository: .value(nil),
            name: .value(nil),
            labels: .value([:]),
            egress: .value(nil),
            egressPolicy: .value(nil),
            snapshotID: .value(nil)
        ).willReturn(try Self.decode(created))

        let command = try SandboxCreateCommand.parse(["--xcode", "27.2", "--os", "macos-27"])
        try await subject().create(
            options: Self.values(),
            platform: command.resolvedPlatform.server,
            template: command.template,
            xcodeVersion: command.xcode,
            osVersion: command.os,
            vcpus: command.vcpus,
            memoryGB: command.memoryGB,
            workspaceGB: command.workspaceGb
        )

        #expect(ui().contains("Platform: macOS"))
        // A release alone is a Mac too, and never a Linux sandbox's.
        #expect(try SandboxCreateCommand.parse(["--os", "macos-27"]).resolvedPlatform == .macos)
        #expect(throws: (any Error).self) { try SandboxCreateCommand.parse(["--platform", "linux", "--os", "macos-27"]) }
    }

    @Test(.withMockedEnvironment(), .withMockedNoora)
    func aRepositoryAsksForAMacOSSandboxPreparedForIt() async throws {
        let created = Self.sandbox(status: "starting")
            .replacingOccurrences(of: "\"vcpus\":4", with: "\"platform\":\"darwin\",\"vcpus\":8")
        given(sandboxesService).createSandbox(
            accountHandle: .value("resolved-account"),
            serverURL: .value(Self.serverURL),
            platform: .value(.darwin),
            template: .value(nil),
            xcodeVersion: .value(nil),
            osVersion: .value(nil),
            vcpus: .value(nil),
            memoryMB: .value(nil),
            workspaceGB: .value(nil),
            guaranteedVCPUs: .value(nil),
            lifetimeSeconds: .value(nil),
            persistent: .any, retentionDays: .any,
            repository: .value("acme/app"),
            name: .value(nil),
            labels: .value([:]),
            egress: .value(nil),
            egressPolicy: .value(nil),
            snapshotID: .value(nil)
        ).willReturn(try Self.decode(created))

        let command = try SandboxCreateCommand.parse(["--repository", "acme/app"])
        try await subject().create(
            options: Self.values(),
            platform: command.resolvedPlatform.server,
            template: command.template,
            xcodeVersion: command.xcode,
            osVersion: command.os,
            vcpus: command.vcpus,
            memoryGB: command.memoryGB,
            workspaceGB: command.workspaceGb,
            repository: command.repository
        )

        #expect(ui().contains("Platform: macOS"))
        #expect(throws: (any Error).self) { try SandboxCreateCommand.parse(["--repository", "acme"]) }
        #expect(throws: (any Error).self) { try SandboxCreateCommand.parse(["--repository", "acme/my app"]) }
        // GitLab paths and clone URLs pass through; the server resolves them.
        #expect(try SandboxCreateCommand.parse(["--repository", "gitlab.com/group/sub/app"])
            .repository == "gitlab.com/group/sub/app")
        #expect(try SandboxCreateCommand.parse(["--repository", "https://github.com/acme/app"]).repository != nil)
        #expect(throws: (any Error).self) {
            try SandboxCreateCommand.parse(["--platform", "linux", "--repository", "acme/app"])
        }
    }

    @Test(.withMockedEnvironment(), .withMockedNoora)
    func startsARepositorysPrebuildOnDemandAndShowsItsOutput() async throws {
        let buildID = "0b6f1e5c-55a8-4b3e-9a51-8a9d2a1c3f00"
        let build = """
        {"id":"\(buildID)","account_id":1,"repository":"acme/app","platform":"darwin","state":"failed","vcpus":8,
         "template":"macos-xcode-27-2","error_message":"The setup script exited with 65.","logs_available":true,
         "logs_complete":true,"logs_truncated":false,"started_at":"2026-12-01T10:00:00Z",
         "finished_at":"2026-12-01T10:05:00Z","inserted_at":"2026-12-01T10:00:00Z","updated_at":"2026-12-01T10:05:00Z"}
        """
        let details = build.replacingOccurrences(
            of: "\"logs_truncated\":false",
            with: "\"logs_truncated\":false,\"stdout\":\"Resolving packages\\\\n\",\"stderr\":\"error: no such scheme\\\\n\""
        )
        given(prebuildsService).createPrebuild(
            accountHandle: .value("resolved-account"),
            serverURL: .value(Self.serverURL),
            repository: .value("acme/app"),
            platform: .value(.darwin),
            xcodeVersion: .value("27.2"),
            osVersion: .value("macos-26")
        ).willReturn(try Self.decode(build))
        given(prebuildsService).getPrebuild(
            accountHandle: .value("resolved-account"),
            serverURL: .value(Self.serverURL),
            buildID: .value(buildID)
        ).willReturn(try Self.decode(details))

        let command = try SandboxPrebuildsCreateCommand.parse(
            ["acme/app", "--platform", "macos", "--xcode", "27.2", "--os", "macos-26"]
        )
        try await subject().createPrebuild(
            options: Self.values(),
            repository: command.repository.repository,
            platform: command.serverPlatform,
            xcodeVersion: command.xcode,
            osVersion: command.os
        )
        try await subject().showPrebuild(options: Self.values(), buildID: buildID)

        #expect(ui().contains("Started prebuild \(buildID) for acme/app"))
        #expect(ui().contains("Error: The setup script exited with 65."))
        #expect(ui().contains("error: no such scheme"))
        #expect(throws: (any Error).self) {
            try SandboxPrebuildsCreateCommand.parse(["acme/app", "--platform", "linux", "--xcode", "27.2"])
        }
        #expect(throws: (any Error).self) {
            try SandboxPrebuildsCreateCommand.parse(["acme/app", "--platform", "linux", "--os", "macos-26"])
        }
    }

    @Test(.withMockedEnvironment(), .withMockedNoora)
    func snapshotsASandboxForTheHoursGivenAndCreatesASandboxFromIt() async throws {
        let snapshotID = "6d1f0a2e-3c4b-4d5e-8f90-a1b2c3d4e5f6"
        let snapshot = """
        {"id":"\(snapshotID)","name":"seeded","sandbox_id":"\(Self.id)","platform":"darwin","template":"xcode-27.2",
         "workspace_gb":30,"memory":false,"status":"ready","size_bytes":2048,"created_at":"2026-12-01T10:00:00Z",
         "expires_at":"2026-12-01T13:00:00Z"}
        """
        given(snapshotsService).createSnapshot(
            accountHandle: .value("resolved-account"),
            serverURL: .value(Self.serverURL),
            sandboxID: .value(Self.id),
            name: .value("seeded"),
            expiresInSeconds: .value(3 * 3600)
        ).willReturn(try Self.decode(snapshot))
        // The snapshot fixes the platform, so a create from it sends none, not the Linux default.
        given(sandboxesService).createSandbox(
            accountHandle: .any, serverURL: .any, platform: .value(nil), template: .value(nil), xcodeVersion: .value(nil),
            osVersion: .value(nil), vcpus: .any, memoryMB: .any, workspaceGB: .value(nil), guaranteedVCPUs: .any,
            lifetimeSeconds: .any, persistent: .any, retentionDays: .any, repository: .value(nil), name: .any, labels: .any,
            egress: .value(nil), egressPolicy: .value(nil),
            snapshotID: .value(snapshotID)
        ).willReturn(try Self.decode(Self.sandbox(status: "starting")))

        let snapshotCommand = try SandboxSnapshotsCreateCommand.parse([Self.id, "--name", "seeded", "--expires-in-hours", "3"])
        try await subject().createSnapshot(
            options: Self.values(),
            sandboxID: snapshotCommand.sandbox.sandboxID,
            name: snapshotCommand.name,
            expiresInSeconds: snapshotCommand.expiresInHours.map { $0 * 3600 }
        )
        let create = try SandboxCreateCommand.parse(["--snapshot", snapshotID])
        try await subject().create(
            options: Self.values(),
            platform: create.serverPlatform,
            template: create.template,
            vcpus: create.vcpus,
            memoryGB: create.memoryGB,
            workspaceGB: create.workspaceGb,
            snapshotID: create.snapshot
        )

        #expect(ui().contains("Platform: macOS"))
        #expect(ui().contains("tuist sandbox create --snapshot \(snapshotID)"))
        #expect(throws: (any Error).self) { try SandboxCreateCommand.parse(["--snapshot", snapshotID, "--platform", "linux"]) }
        #expect(throws: (any Error).self) { try SandboxCreateCommand.parse(["--snapshot", snapshotID, "--workspace-gb", "10"]) }
        #expect(throws: (any Error).self) { try SandboxSnapshotsCreateCommand.parse([Self.id, "--expires-in-hours", "721"]) }
    }

    @Test(.withMockedEnvironment(), .withMockedNoora)
    func createsASandboxWithAnEgressPolicy() async throws {
        let created = Self.sandbox(status: "starting")
            .replacingOccurrences(
                of: "\"vcpus\":4",
                with: "\"vcpus\":4,\"egress\":{\"cidrs\":[\"203.0.113.0/24\"],\"domains\":[\"api.github.com\"]}"
            )
        given(sandboxesService).createSandbox(
            accountHandle: .any, serverURL: .any, platform: .value(.linux), template: .any, xcodeVersion: .any,
            osVersion: .any, vcpus: .any, memoryMB: .any, workspaceGB: .any, guaranteedVCPUs: .any, lifetimeSeconds: .any,
            persistent: .any, retentionDays: .any, repository: .any, name: .any, labels: .any,
            egress: .value(ServerSandboxEgress(
                cidrs: ["203.0.113.0/24", "10.0.0.5"],
                domains: ["api.github.com", "*.npmjs.org"]
            )),
            egressPolicy: .value(nil),
            snapshotID: .value(nil)
        ).willReturn(try Self.decode(created))

        let command = try SandboxCreateCommand.parse([
            "--egress-allow", "203.0.113.0/24", "--egress-allow", "api.github.com",
            "--egress-allow", "10.0.0.5", "--egress-allow", "*.npmjs.org",
        ])
        try await subject().create(
            options: Self.values(),
            platform: command.serverPlatform,
            template: command.template,
            vcpus: command.vcpus,
            memoryGB: command.memoryGB,
            workspaceGB: command.workspaceGb,
            egress: command.egress
        )

        #expect(ui().contains("Egress: 203.0.113.0/24, api.github.com (and Tuist)"))
        // No flag leaves the sandbox open; --no-internet alone allows nothing past Tuist.
        #expect(try SandboxCreateCommand.parse([]).egress == nil)
        #expect(try SandboxCreateCommand.parse(["--no-internet"]).egress == ServerSandboxEgress(cidrs: [], domains: []))
        // A name that starts with digits is a domain, not an address.
        #expect(try SandboxCreateCommand.parse(["--egress-allow", "1.2.3.example.com"]).egress?.domains == ["1.2.3.example.com"])
        #expect(throws: (any Error).self) { try SandboxCreateCommand.parse(["--platform", "macos", "--no-internet"]) }
        #expect(throws: (any Error).self) {
            try SandboxCreateCommand.parse(["--snapshot", "6d1f0a2e-3c4b-4d5e-8f90-a1b2c3d4e5f6", "--no-internet"])
        }
    }

    @Test(.withMockedEnvironment(), .withMockedNoora)
    func changesASandboxsEgressAndPrintsTheCommandThatEnforcesItsLog() async throws {
        let observing = Self.sandbox(status: "active").replacingOccurrences(
            of: "\"vcpus\":4",
            with: "\"vcpus\":4,\"egress\":{\"cidrs\":[],\"domains\":[\"github.com\"],\"mode\":\"observe\"}"
        )
        given(sandboxesService).updateSandboxEgress(
            accountHandle: .any, serverURL: .any, sandboxID: .value(Self.id),
            egress: .value(ServerSandboxEgress(cidrs: [], domains: ["github.com"], mode: .observe))
        ).willReturn(try Self.decode(observing))
        given(sandboxesService).updateSandboxEgress(
            accountHandle: .any, serverURL: .any, sandboxID: .value(Self.id), egress: .value(nil)
        ).willReturn(try Self.decode(Self.sandbox(status: "active")))
        let log: ServerSandboxEgressLog = try Self.decode("""
        {"since":"2026-11-01T10:00:00Z","suggested_egress":{"cidrs":["104.16.27.34"],"domains":["github.com","registry.npmjs.org"],
         "mode":"enforce"},"history_since":"2026-10-12T08:00:00Z","new_destinations":["registry.npmjs.org"],
         "records":[{"kind":"dns","host":"registry.npmjs.org","verdict":"observed","count":31,
         "first_seen":"2026-11-01T10:00:00Z","last_seen":"2026-11-01T10:05:00Z","account_first_seen":"2026-11-01T10:00:00Z",
         "new":true},{"kind":"connection","host":null,
         "addr":"104.16.27.34","port":443,"protocol":"tcp","verdict":"allowed","count":2,
         "first_seen":"2026-11-01T10:00:00Z","last_seen":"2026-11-01T10:05:00Z","account_first_seen":"2026-10-20T09:00:00Z",
         "new":false}]}
        """)
        given(sandboxesService).getSandboxEgressLog(
            accountHandle: .any, serverURL: .any, sandboxID: .value(Self.id), since: .value(nil)
        ).willReturn(log)

        let set = try SandboxEgressSetCommand.parse([Self.id, "--allow", "github.com", "--observe"])
        try await subject().updateEgress(
            options: Self.values(),
            sandboxID: Self.id,
            egress: SandboxEgress.policy(allow: set.allow, noInternet: set.noInternet, observe: set.observe)
        )
        try await subject().updateEgress(options: Self.values(), sandboxID: Self.id, egress: nil)
        try await subject().egressLog(options: Self.values(), sandboxID: Self.id, since: nil)

        #expect(ui().contains("egress: github.com (and Tuist), observing: nothing is blocked."))
        #expect(ui().contains("Sandbox \(Self.id) reaches the internet."))
        #expect(ui().contains("1 new destination no sandbox in this account reached before: registry.npmjs.org"))
        #expect(ui().contains("NEW\tregistry.npmjs.org\tlookup\twould block\t31"))
        #expect(ui().contains("\n\t104.16.27.34:443\ttcp\tallowed\t2"))
        let onlyNew = SandboxEgress.log(log, sandboxID: Self.id, onlyNew: true)
        #expect(onlyNew.contains("NEW\tregistry.npmjs.org"))
        #expect(!onlyNew.contains("104.16.27.34:443"))
        #expect(ui().contains(
            "tuist sandbox egress set \(Self.id) --allow 104.16.27.34 --allow github.com --allow registry.npmjs.org"
        ))
        #expect(throws: (any Error).self) { try SandboxEgressSetCommand.parse([Self.id]) }
    }

    @Test(.withMockedEnvironment(), .withMockedNoora)
    func managesEgressPoliciesAndGivesOneToASandbox() async throws {
        let policy = """
        {"id":"7d5bb2a4-3e0f-4b8e-9a51-8a9d2a1c3f02","name":"ci-github","default":true,
         "egress":{"cidrs":[],"domains":["api.github.com"],"mode":"enforce"},
         "created_at":"2026-12-01T10:00:00Z","updated_at":"2026-12-01T10:00:00Z"}
        """
        given(sandboxesService).createSandboxEgressPolicy(
            accountHandle: .any, serverURL: .any, name: .value("ci-github"),
            egress: .value(ServerSandboxEgress(cidrs: [], domains: ["api.github.com"])), isDefault: .value(true)
        ).willReturn(try Self.decode(policy))
        given(sandboxesService).listSandboxEgressPolicies(accountHandle: .any, serverURL: .any)
            .willReturn([try Self.decode(policy)])
        given(sandboxesService).applySandboxEgressPolicy(
            accountHandle: .any, serverURL: .any, sandboxID: .value(Self.id), policy: .value("ci-github")
        ).willReturn(try Self.decode(Self.sandbox(status: "active").replacingOccurrences(
            of: "\"vcpus\":4",
            with: "\"vcpus\":4,\"egress\":{\"cidrs\":[],\"domains\":[\"api.github.com\"],\"mode\":\"enforce\"}"
        )))

        let create = try SandboxEgressPoliciesCreateCommand.parse(["ci-github", "--allow", "api.github.com", "--default"])
        try await subject().createEgressPolicy(
            options: Self.values(),
            name: create.name,
            egress: try #require(create.rules.egress),
            isDefault: create.default
        )
        try await subject().listEgressPolicies(options: Self.values())
        let set = try SandboxEgressSetCommand.parse([Self.id, "--policy", "ci-github"])
        try await subject().applyEgressPolicy(options: Self.values(), sandboxID: Self.id, policy: try #require(set.policy))

        #expect(ui().contains("Created egress policy ci-github (default): api.github.com (and Tuist)"))
        #expect(ui().contains("Sandbox \(Self.id) follows egress policy ci-github: api.github.com (and Tuist)."))
        // A policy replaces the sandbox's own rules, so they can't be passed together.
        #expect(throws: (any Error).self) { try SandboxEgressSetCommand.parse([Self.id, "--policy", "ci", "--no-internet"]) }
        #expect(throws: (any Error).self) {
            try SandboxCreateCommand.parse(["--egress-policy", "ci", "--egress-allow", "github.com"])
        }
        #expect(try SandboxCreateCommand.parse(["--egress-policy", "ci"]).egressPolicy == "ci")
        #expect(throws: (any Error).self) { try SandboxEgressPoliciesUpdateCommand.parse(["ci"]) }
        #expect(try SandboxEgressPoliciesUpdateCommand.parse(["ci", "--no-default"]).default == false)
    }

    @Test(.withMockedEnvironment(), .withMockedNoora)
    func waitsForAPrebuildPrintingItsOutputOnceAndFailsWhenItFails() async throws {
        let buildID = "0b6f1e5c-55a8-4b3e-9a51-8a9d2a1c3f01"
        func build(state: String, stdout: String?) -> String {
            let stdout = stdout.map { "\"stdout\":\"\($0)\"," } ?? ""
            return """
            {"id":"\(buildID)","account_id":1,"repository":"acme/app","platform":"darwin","state":"\(state)","vcpus":8,
             "error_message":\(state == "failed" ? "\"The setup script exited with 65.\"" : "null"),
             "logs_available":true,"logs_complete":\(state != "building"),"logs_truncated":false,
             \(stdout)"inserted_at":"2026-12-01T10:00:00Z","updated_at":"2026-12-01T10:05:00Z"}
            """
        }
        given(prebuildsService).createPrebuild(
            accountHandle: .any, serverURL: .any, repository: .value("acme/app"), platform: .any, xcodeVersion: .any,
            osVersion: .any
        ).willReturn(try Self.decode(build(state: "building", stdout: nil)))
        let polls: [ServerPrebuildDetails] = [
            try Self.decode(build(state: "building", stdout: "step one\\n")),
            try Self.decode(build(state: "failed", stdout: "step one\\nstep two\\n")),
        ]
        let poll = Mutex(0)
        given(prebuildsService).getPrebuild(
            accountHandle: .any, serverURL: .any, buildID: .value(buildID)
        ).willProduce { _, _, _ in
            polls[poll.withLock { index in
                defer { index += 1 }
                return min(index, polls.count - 1)
            }]
        }

        let command = try SandboxPrebuildsCreateCommand.parse(["acme/app", "--wait"])
        #expect(command.wait)
        await #expect(throws: SandboxCommandError.prebuildFailed(buildID, "The setup script exited with 65.")) {
            try await subject().createPrebuild(
                options: Self.values(),
                repository: "acme/app",
                platform: nil,
                xcodeVersion: nil,
                wait: command.wait
            )
        }

        // Each line once, though both polls returned "step one".
        #expect(ui().components(separatedBy: "step one").count == 2)
        #expect(ui().contains("step two"))
        // Once the server's last-MiB window moves past the start, printing resumes after the last printed text.
        let printed = String(repeating: "x", count: 10) + String(repeating: "a", count: 5000) + "b"
        #expect(SandboxCommandService.unprinted(String(repeating: "a", count: 5000) + "bc", after: printed) == "c")
    }

    @Test(.withMockedEnvironment(), .withMockedNoora)
    func extendsASandboxsLifetimeInMinutes() async throws {
        let extended = Self.sandbox(status: "active")
            .replacingOccurrences(
                of: "\"vcpus\":4",
                with: "\"vcpus\":4,\"lifetime_seconds\":14400,\"expires_at\":\"2026-11-01T14:00:00Z\""
            )
        given(sandboxesService).extendSandbox(
            accountHandle: .value("resolved-account"),
            serverURL: .value(Self.serverURL),
            sandboxID: .value(Self.id),
            lifetimeSeconds: .value(14400)
        ).willReturn(try Self.decode(extended))

        let command = try SandboxExtendCommand.parse([Self.id, "--lifetime-minutes", "240"])
        try await subject().extend(options: Self.values(), sandboxID: Self.id, lifetimeMinutes: command.lifetimeMinutes)

        #expect(ui().contains("Extended sandbox \(Self.id) until"))
        #expect(throws: (any Error).self) { try SandboxExtendCommand.parse([Self.id, "--lifetime-minutes", "0"]) }
    }

    @Test
    func sshConfigNeedsOpenSSHThatExpandsTokensInUser() throws {
        #expect(SandboxSSHConfigCommand.openSSHMajorVersion("OpenSSH_10.0p2, LibreSSL 3.3.6") == 10)
        #expect(SandboxSSHConfigCommand.openSSHMajorVersion("OpenSSH_9.9p2, LibreSSL 3.3.6") == 9)
        #expect(SandboxSSHConfigCommand.openSSHMajorVersion("ssh: command not found") == nil)
        #expect(
            SandboxSSHConfigCommand.rule(host: "staging.tuist.run").contains(
                "Host *+*.staging.tuist.run\n  HostName staging.tuist.run\n  User +%n\n\n"
                    + "Host *.staging.tuist.run\n  HostName staging.tuist.run\n  User %n\n"
            )
        )
    }

    @Test(.withMockedEnvironment(), .withMockedNoora)
    func failsWithoutAnAccount() async throws {
        await #expect(throws: SandboxCommandError.missingAccount) {
            try await subject(fullHandle: nil).show(options: Self.values(), sandboxID: Self.id)
        }
    }

    @Test(.withMockedEnvironment(), .withMockedNoora)
    func execWithJSONPrintsTheWholeOutputAndExitsWithTheCommandsStatus() async throws {
        let commandID = "6a1c0d2e-3b4f-4a5b-9c6d-7e8f90a1b2c3"
        given(sandboxesService).startSandboxCommand(
            accountHandle: .value("resolved-account"),
            serverURL: .value(Self.serverURL),
            sandboxID: .value(Self.id),
            id: .any,
            command: .value("make test"),
            cwd: .value("/work"),
            environment: .value(["CI": "1"]),
            stdin: .value(false),
            timeoutMs: .value(30000), background: .any, waitSeconds: .any
        ).willReturn(try Self.decode("""
        {"id":"\(commandID)","command":"make test","stdin":false,"status":"running",
         "started_at":"2026-11-08T10:00:00Z","deadline_at":"2026-11-08T11:00:00Z"}
        """) as ServerSandboxCommand)
        let lines = try [
            #"{"type":"stdout","data":"ok\n","offset":3}"#,
            #"{"type":"stderr","data":"1 failure","offset":9}"#,
            #"{"type":"exit","status":"exited","exit_code":2}"#,
        ].map { try JSONDecoder().decode(ServerSandboxCommandLogLine.self, from: Data($0.utf8)) }
        given(sandboxesService).streamSandboxCommandLogs(
            accountHandle: .any, serverURL: .any, sandboxID: .any, commandID: .value(commandID),
            stdoutOffset: .value(0), stderrOffset: .value(0)
        ).willReturn(AsyncThrowingStream { continuation in
            lines.forEach { continuation.yield($0) }
            continuation.finish()
        })

        await #expect(throws: ExitCode(2)) {
            try await subject().exec(
                options: Self.values(json: true),
                sandboxID: Self.id,
                command: "make test",
                cwd: "/work",
                environment: ["CI": "1"],
                timeoutMs: 30000
            )
        }
        let output = ui()
        let json = try #require(output.firstIndex(of: "{").map { output[$0...] })
        let printed = try #require(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        #expect(printed["stdout"] as? String == "ok\n")
        #expect(printed["stderr"] as? String == "1 failure")
        #expect(printed["exit_code"] as? Int == 2)
    }

    @Test(.withMockedEnvironment(), .withMockedNoora)
    func execOfAShortCommandTakesItsOutputFromTheStartWithoutStreamingLogs() async throws {
        let commandID = "6a1c0d2e-3b4f-4a5b-9c6d-7e8f90a1b2c3"
        given(sandboxesService).startSandboxCommand(
            accountHandle: .any, serverURL: .any, sandboxID: .any, id: .any, command: .value("swift --version"),
            cwd: .any, environment: .any, stdin: .any, timeoutMs: .any, background: .any,
            waitSeconds: .value(SandboxCommandService.startWaitSeconds)
        ).willReturn(try Self.decode("""
        {"id":"\(commandID)","command":"swift --version","stdin":false,"status":"exited","exit_code":3,
         "stdout":"Swift 6\\n","stderr":"warn","stdout_offset":8,"stderr_offset":4,"complete":true,
         "started_at":"2026-11-08T10:00:00Z","deadline_at":"2026-11-08T11:00:00Z"}
        """) as ServerSandboxCommand)

        await #expect(throws: ExitCode(3)) {
            try await subject().exec(
                options: Self.values(json: true),
                sandboxID: Self.id,
                command: "swift --version",
                cwd: nil,
                environment: [:],
                timeoutMs: nil
            )
        }
        let output = ui()
        let json = try #require(output.firstIndex(of: "{").map { output[$0...] })
        let printed = try #require(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        #expect(printed["stdout"] as? String == "Swift 6\n")
        #expect(printed["stderr"] as? String == "warn")
        #expect(printed["stdout_offset"] as? Int == 8)
        verify(sandboxesService).streamSandboxCommandLogs(
            accountHandle: .any, serverURL: .any, sandboxID: .any, commandID: .any, stdoutOffset: .any, stderrOffset: .any
        ).called(0)
    }

    @Test(.withMockedEnvironment(), .withMockedNoora)
    func execInTheBackgroundReturnsOnceTheServerRunsWithoutFollowingIt() async throws {
        let commandID = "6a1c0d2e-3b4f-4a5b-9c6d-7e8f90a1b2c3"
        given(sandboxesService).startSandboxCommand(
            accountHandle: .any, serverURL: .any, sandboxID: .any, id: .any, command: .value("t3 serve"),
            cwd: .any, environment: .any, stdin: .any, timeoutMs: .value(nil), background: .value(true),
            waitSeconds: .any
        ).willReturn(try Self.decode("""
        {"id":"\(commandID)","command":"t3 serve","stdin":false,"status":"running","background":true,
         "stdout":"listening\\n","stderr":"","stdout_offset":10,"stderr_offset":0,"complete":false,
         "started_at":"2026-11-08T10:00:00Z","deadline_at":"9999-12-31T23:59:59Z"}
        """) as ServerSandboxCommand)

        try await subject().exec(
            options: Self.values(json: true),
            sandboxID: Self.id,
            command: "t3 serve",
            cwd: nil,
            environment: [:],
            timeoutMs: nil,
            background: true
        )

        let output = ui()
        let json = try #require(output.firstIndex(of: "{").map { output[$0...] })
        let printed = try #require(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        #expect(printed["status"] as? String == "running")
        #expect(printed["command_id"] as? String == commandID)
        #expect(printed["stdout"] as? String == "listening\n")
        verify(sandboxesService).streamSandboxCommandLogs(
            accountHandle: .any, serverURL: .any, sandboxID: .any, commandID: .any, stdoutOffset: .any, stderrOffset: .any
        ).called(0)
    }

    @Test(.withMockedEnvironment(), .withMockedNoora)
    func execAttachingWithAWaitContinuesFromTheOffsetsAndReturnsWhereItStoppedWhileTheCommandRuns() async throws {
        let commandID = "6a1c0d2e-3b4f-4a5b-9c6d-7e8f90a1b2c3"
        let open = OpenStreams()
        let line = try JSONDecoder().decode(
            ServerSandboxCommandLogLine.self,
            from: Data(#"{"type":"stdout","data":"Compiling\n","offset":130}"#.utf8)
        )
        given(sandboxesService).streamSandboxCommandLogs(
            accountHandle: .value("resolved-account"), serverURL: .any, sandboxID: .value(Self.id),
            commandID: .value(commandID), stdoutOffset: .value(120), stderrOffset: .value(7)
        ).willReturn(open.stream(AsyncThrowingStream { continuation in
            continuation.yield(line)
            continuation.finish()
        }))

        await #expect(throws: ExitCode(75)) {
            try await subject().exec(
                options: Self.values(json: true),
                sandboxID: Self.id,
                command: "",
                cwd: nil,
                environment: [:],
                timeoutMs: nil,
                waitSeconds: 1,
                attach: commandID,
                offsets: .init(stdout: 120, stderr: 7)
            )
        }
        let output = ui()
        let json = try #require(output.firstIndex(of: "{").map { output[$0...] })
        let printed = try #require(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        #expect(printed["status"] as? String == "running")
        #expect(printed["command_id"] as? String == commandID)
        #expect(printed["stdout"] as? String == "Compiling\n")
        #expect(printed["stdout_offset"] as? Int == 130)
        #expect(printed["stderr_offset"] as? Int == 7)
        #expect(printed["exit_code"] == nil)
        verify(sandboxesService).startSandboxCommand(
            accountHandle: .any, serverURL: .any, sandboxID: .any, id: .any, command: .any, cwd: .any,
            environment: .any, stdin: .any, timeoutMs: .any, background: .any, waitSeconds: .any
        ).called(0)
    }

    private func givenScreenshotCommand(emitting lines: [String]) throws {
        let commandID = "7b2d1e3f-4c5a-4b6c-8d7e-9f0a1b2c3d4e"
        given(sandboxesService).startSandboxCommand(
            accountHandle: .value("resolved-account"),
            serverURL: .value(Self.serverURL),
            sandboxID: .value(Self.id),
            id: .any,
            command: .value(SandboxScreenshot.script),
            cwd: .value(nil),
            environment: .value(["TUIST_TARGET": "simulator", "TUIST_DEVICE": "booted"]),
            stdin: .value(false),
            timeoutMs: .any, background: .any, waitSeconds: .any
        ).willReturn(try Self.decode("""
        {"id":"\(commandID)","command":"","stdin":false,"status":"running",
         "started_at":"2026-11-08T10:00:00Z","deadline_at":"2026-11-08T11:00:00Z"}
        """) as ServerSandboxCommand)
        let decoded = try lines.map { try JSONDecoder().decode(ServerSandboxCommandLogLine.self, from: Data($0.utf8)) }
        given(sandboxesService).streamSandboxCommandLogs(
            accountHandle: .any, serverURL: .any, sandboxID: .any, commandID: .value(commandID),
            stdoutOffset: .any, stderrOffset: .any
        ).willReturn(AsyncThrowingStream { continuation in
            decoded.forEach { continuation.yield($0) }
            continuation.finish()
        })
    }

    private static func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("sandbox-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.resolvingSymlinksInPath()
    }

    /// A PNG's signature and IHDR chunk, 1179 × 2556 pixels, then the rest of the file.
    private static let png = Data(
        [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13, 0x49, 0x48, 0x44, 0x52]
            + [0, 0, 0x04, 0x9B, 0, 0, 0x09, 0xFC, 8, 6, 0, 0, 0]
    ) + Data(repeating: 7, count: 300)

    @Test(.withMockedEnvironment(), .withMockedNoora)
    func screenshotWritesThePNGTheSandboxSentAndReportsItsSize() async throws {
        let directory = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let png = Self.png
        let encoded = png.base64EncodedString(options: .lineLength76Characters)
        // Split mid-line so the header spans two log lines, as a stream can.
        let split = encoded.index(encoded.startIndex, offsetBy: 17)
        try givenScreenshotCommand(emitting: [
            #"{"type":"stdout","data":"\#(encoded[..<split])","offset":17}"#,
            #"{"type":"stderr","data":"Wrote screenshot to: /tmp/x\n","offset":28}"#,
            #"{"type":"stdout","data":"\#(encoded[split...].replacingOccurrences(of: "\r\n", with: "\\n"))","offset":500}"#,
            #"{"type":"exit","status":"exited","exit_code":0}"#,
        ])
        let out = directory.appendingPathComponent("shots/home.png")

        try await subject().screenshot(
            options: Self.values(json: true), sandboxID: Self.id, target: .simulator, device: nil, localPath: out.path
        )

        #expect(FileManager.default.contents(atPath: out.path) == png)
        #expect(try FileManager.default.contentsOfDirectory(atPath: out.deletingLastPathComponent().path) == ["home.png"])
        let output = ui()
        let json = try #require(output.firstIndex(of: "{").map { output[$0...] })
        let printed = try #require(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        #expect(printed["path"] as? String == out.path)
        #expect(printed["width"] as? Int == 1179)
        #expect(printed["height"] as? Int == 2556)
    }

    @Test(.withMockedEnvironment(), .withMockedNoora)
    func screenshotWithoutABootedSimulatorSaysToBootOneAndLeavesTheDestinationAlone() async throws {
        let directory = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let out = directory.appendingPathComponent("home.png")
        FileManager.default.createFile(atPath: out.path, contents: Data("old".utf8))
        try givenScreenshotCommand(emitting: [#"{"type":"exit","status":"exited","exit_code":4}"#])

        await #expect(throws: SandboxCommandError.noBootedSimulator(nil)) {
            try await subject().screenshot(
                options: Self.values(), sandboxID: Self.id, target: .simulator, device: nil, localPath: out.path
            )
        }
        #expect(FileManager.default.contents(atPath: out.path) == Data("old".utf8))
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["home.png"])
    }

    @Test
    func screenshotNeedsADestinationAndTakesADeviceOnlyForTheSimulator() throws {
        #expect(try SandboxScreenshotCommand.parse([Self.id, "--out", "a.png"]).target == .simulator)
        #expect(try SandboxScreenshotCommand.parse([Self.id, "--screen", "-o", "a.png"]).target == .screen)
        #expect(throws: Never.self) { try SandboxScreenshotCommand.parse([Self.id, "--device", "iPhone 18 Pro", "-o", "a.png"]) }
        #expect(throws: (any Error).self) { try SandboxScreenshotCommand.parse([Self.id]) }
        #expect(throws: (any Error).self) { try SandboxScreenshotCommand.parse([Self.id, "--screen", "--device", "x", "-o", "a"])
        }
    }

    @Test
    func deleteRequiresConfirmationAndCreateRequiresAnOfferedShape() throws {
        #expect(throws: (any Error).self) { try SandboxDeleteCommand.parse([Self.id]) }
        #expect(throws: Never.self) { try SandboxDeleteCommand.parse([Self.id, "--yes"]) }
        #expect(throws: (any Error).self) { try SandboxCreateCommand.parse(["--vcpus", "4", "--memory-gb", "4"]) }
        #expect(throws: (any Error).self) { try SandboxCreateCommand.parse(["--vcpus", "4"]) }
        #expect(throws: Never.self) { try SandboxCreateCommand.parse(["--vcpus", "4", "--memory-gb", "8"]) }
        #expect(throws: (any Error).self) { try SandboxCreateCommand.parse(["--vcpus", "8", "--memory-gb", "24"]) }
        #expect(throws: Never.self) {
            try SandboxCreateCommand.parse(["--platform", "macos", "--vcpus", "8", "--memory-gb", "24"])
        }
        #expect(throws: (any Error).self) {
            try SandboxCreateCommand.parse(["--platform", "macos", "--vcpus", "4", "--memory-gb", "8"])
        }
        #expect(throws: (any Error).self) { try SandboxShowCommand.parse(["not-a-uuid"]) }
    }

    @Test(.withMockedEnvironment(), .withMockedNoora, arguments: [false, true])
    func runDeletesTheSandboxItCreatedWhenAStepFailsUnlessKept(keep: Bool) async throws {
        let repository = FileManager.default.temporaryDirectory.appendingPathComponent("tuist-exec-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: repository) }
        try FileManager.default.createDirectory(atPath: repository, withIntermediateDirectories: true)
        try "test\n".write(toFile: "\(repository)/README.md", atomically: true, encoding: .utf8)
        for arguments in [
            ["init", "--quiet"],
            ["add", "-A"],
            ["-c", "user.name=T", "-c", "user.email=t@t", "commit", "--quiet", "-m", "c"],
        ] {
            let git = Process()
            git.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            git.arguments = ["git", "-C", repository] + arguments
            try git.run()
            git.waitUntilExit()
            #expect(git.terminationStatus == 0)
        }
        given(sandboxesService).createSandbox(
            accountHandle: .any, serverURL: .any, platform: .value(.linux), template: .any, xcodeVersion: .any,
            osVersion: .any, vcpus: .any, memoryMB: .any, workspaceGB: .any, guaranteedVCPUs: .any, lifetimeSeconds: .any,
            persistent: .any, retentionDays: .any, repository: .any, name: .any, labels: .any, egress: .any,
            egressPolicy: .value(nil),
            snapshotID: .any
        ).willReturn(try Self.decode(Self.sandbox(status: "starting")))
        given(sandboxesService).startSandboxCommand(
            accountHandle: .any, serverURL: .any, sandboxID: .any, id: .any, command: .any, cwd: .any,
            environment: .any, stdin: .any, timeoutMs: .any, background: .any, waitSeconds: .any
        ).willThrow(SandboxesServiceError.invalidShape)
        given(sandboxesService).deleteSandbox(accountHandle: .any, serverURL: .any, sandboxID: .any).willReturn(())

        await #expect(throws: SandboxesServiceError.invalidShape) {
            try await subject(path: repository).run(
                options: Self.values(path: repository),
                sandbox: nil,
                keep: keep,
                platform: .linux,
                snapshotID: nil,
                lifetimeMinutes: nil,
                waitTimeout: nil,
                command: "npm test",
                environment: [:],
                timeoutMs: nil,
                copyBack: []
            )
        }
        verify(sandboxesService).deleteSandbox(
            accountHandle: .value("resolved-account"), serverURL: .value(Self.serverURL), sandboxID: .value(Self.id)
        ).called(keep ? 0 : 1)
    }

    @Test
    func execRefusesCreationFlagsWithAnExistingSandboxAndPathsOutsideTheDirectory() throws {
        #expect(throws: (any Error).self) { try ExecCommand.parse(["--sandbox", "brisk-otter", "--keep", "--", "ls"]) }
        #expect(throws: (any Error).self) { try ExecCommand.parse(["--copy-back", "../secrets", "--", "ls"]) }
        #expect(throws: (any Error).self) { try ExecCommand.parse(["--copy-back", "/etc/hosts", "--", "ls"]) }
        #expect(throws: (any Error).self) { try ExecCommand.parse(["--keep"]) }
        let command = try ExecCommand.parse(["--sandbox", "brisk-otter", "--copy-back", "reports/", "--", "npm", "test"])
        #expect(command.command == ["npm", "test"])
        #expect(command.copyBack == ["reports/"])
    }

    @Test
    func execKeepsEachArgumentWholeButRunsASingleOneAsAShellLine() {
        #expect(ExecCommand.shellLine(["npm", "test", "--", "--grep", "login flow"]) == "npm test -- --grep 'login flow'")
        #expect(ExecCommand.shellLine(["echo", "it's", "$HOME", ""]) == #"echo 'it'\''s' '$HOME' ''"#)
        #expect(ExecCommand.shellLine(["npm ci && npm test"]) == "npm ci && npm test")
    }

    @Test
    func execJoinsTheCommandAfterTheSeparator() throws {
        let command = try SandboxExecCommand.parse([
            Self.id, "--timeout", "3600", "--env", "TOKEN=a=b", "--", "ls", "-la", "/workspace",
        ])
        #expect(command.command == ["ls", "-la", "/workspace"])
        #expect(command.sandbox.sandboxID == Self.id)
        #expect(command.environment == ["TOKEN": "a=b"])
        #expect(throws: (any Error).self) { try SandboxExecCommand.parse([Self.id, "--env", "TOKEN", "--", "ls"]) }
        #expect(throws: (any Error).self) { try SandboxExecCommand.parse([Self.id, "--timeout", "21601", "--", "ls"]) }
        let commandID = "6a1c0d2e-3b4f-4a5b-9c6d-7e8f90a1b2c3"
        #expect(throws: Never.self) {
            try SandboxExecCommand.parse([
                Self.id, "--attach", commandID, "--stdout-offset", "10", "--stderr-offset", "0", "--wait", "100",
            ])
        }
        #expect(throws: (any Error).self) { try SandboxExecCommand.parse([Self.id, "--attach", commandID, "--", "ls"]) }
        #expect(throws: (any Error).self) { try SandboxExecCommand.parse([Self.id, "--stdout-offset", "10", "--", "ls"]) }
        #expect(throws: (any Error).self) { try SandboxExecCommand.parse([Self.id, "--wait", "0", "--", "ls"]) }
    }

    @Test
    func cpTreatsOnlyASandboxIDBeforeTheColonAsTheSandboxSide() throws {
        #expect(SandboxCopyCommand.Location("\(Self.id):/tmp/screen.png") == .sandbox(id: Self.id, path: "/tmp/screen.png"))
        #expect(SandboxCopyCommand.Location("\(Self.id):a:b") == .sandbox(id: Self.id, path: "a:b"))
        #expect(SandboxCopyCommand.Location("build:out/App.app") == .local("build:out/App.app"))
        #expect(SandboxCopyCommand.Location("/tmp/\(Self.id):x") == .local("/tmp/\(Self.id):x"))

        #expect(throws: Never.self) { try SandboxCopyCommand.parse(["\(Self.id):App.app", "."]) }
        #expect(throws: Never.self) { try SandboxCopyCommand.parse(["fixtures", "\(Self.id):work/fixtures"]) }
        #expect(throws: (any Error).self) { try SandboxCopyCommand.parse(["a", "b"]) }
        #expect(throws: (any Error).self) { try SandboxCopyCommand.parse(["\(Self.id):a", "\(Self.id):b"]) }
        #expect(throws: (any Error).self) { try SandboxCopyCommand.parse(["\(Self.id):", "."]) }
    }
}

/// A clock that create attempts and the waits between them move forward, recording when each attempt started.
final class FakeClock: @unchecked Sendable {
    private let lock = NSLock()
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private var current = Date(timeIntervalSince1970: 1_800_000_000)
    private var attempts: [TimeInterval] = []
    private var recorded: [String] = []

    var now: Date { lock.withLock { current } }
    var elapsed: TimeInterval { lock.withLock { current.timeIntervalSince(start) } }
    var attemptTimes: [TimeInterval] { lock.withLock { attempts } }
    var notices: [String] { lock.withLock { recorded } }

    func advance(_ seconds: TimeInterval) {
        lock.withLock { current = current.addingTimeInterval(seconds) }
    }

    /// Records an attempt now and returns how many came before it.
    func attempt() -> Int {
        lock.withLock {
            attempts.append(current.timeIntervalSince(start))
            return attempts.count - 1
        }
    }

    func notice(_ message: String) {
        lock.withLock { recorded.append(message) }
    }
}
