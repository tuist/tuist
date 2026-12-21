import Foundation
import TestCoverageAttribution
import Testing
import TuistEnvironment
import TuistEnvironmentTesting
@testable import TuistSandboxCommand

@Suite(.coverageAttribution)
struct SimulatorCommandTests {
    private static let fromEnvironment = "11111111-2222-3333-4444-555555555555"
    private static let explicit = "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"

    private func setEnvironment(_ value: String?) throws {
        let environment = try #require(Environment.mocked)
        environment.variables = value.map { [SimulatorID.environmentVariable: $0] } ?? [:]
    }

    @Test(.withMockedEnvironment())
    func aLoneValueIsTheCommandsOtherArgumentAndTheIDComesFromTheEnvironment() throws {
        try setEnvironment(Self.fromEnvironment)

        let type = try SimulatorTypeCommand.parse(["hello"])
        #expect(type.simulator.id == Self.fromEnvironment)
        #expect(type.text == "hello")

        let key = try SimulatorKeyCommand.parse(["40"])
        #expect(key.simulator.id == Self.fromEnvironment)
        #expect(key.code == "40")

        let install = try SimulatorInstallCommand.parse(["Build/App.app", "--launch"])
        #expect(install.simulator.id == Self.fromEnvironment)
        #expect(install.app == "Build/App.app")

        let tap = try SimulatorTapCommand.parse(["--label", "Login"])
        #expect(tap.simulator.id == Self.fromEnvironment)
    }

    @Test(.withMockedEnvironment())
    func anIDOnTheCommandLineWinsOverTheEnvironment() throws {
        try setEnvironment(Self.fromEnvironment)

        let type = try SimulatorTypeCommand.parse([Self.explicit, "hello"])
        #expect(type.simulator.id == Self.explicit)
        #expect(type.text == "hello")

        let install = try SimulatorInstallCommand.parse([Self.explicit, "--preview", "p"])
        #expect(install.simulator.id == Self.explicit)
        #expect(install.app == nil)

        let screenshot = try SimulatorScreenshotCommand.parse([Self.explicit, "--out", "s.jpg"])
        #expect(screenshot.simulator.id == Self.explicit)
    }

    @Test(.withMockedEnvironment())
    func simulatedWorldCommandsTakeOneModeAndKeepNegativeCoordinates() throws {
        try setEnvironment(Self.fromEnvironment)

        let fixed = try SimulatorLocationCommand.parse(["--latitude", "-33.8688", "--longitude", "151.2093"])
        #expect(fixed.latitude == -33.8688)
        let route = try SimulatorLocationCommand.parse(["--point", "-33.86,151.2", "--point", "-33.87, 151.21", "--speed", "2"])
        #expect(route.points.count == 2)
        #expect(throws: (any Error).self) { try SimulatorLocationCommand.parse(["--point", "1,2"]) }
        #expect(throws: (any Error).self) { try SimulatorLocationCommand.parse(["--point", "1,2", "--point", "north"]) }
        #expect(throws: (any Error).self) {
            try SimulatorLocationCommand.parse(["--latitude", "1", "--longitude", "2", "--clear"])
        }
        #expect(throws: (any Error).self) { try SimulatorLocationCommand.parse(["--latitude", "1"]) }
        #expect(throws: (any Error).self) { try SimulatorLocationCommand.parse(["--clear", "--speed", "3"]) }

        let rotate = try SimulatorRotateCommand.parse(["left"])
        #expect(rotate.simulator.id == Self.fromEnvironment)
        #expect(rotate.direction == "left")
        #expect(throws: (any Error).self) { try SimulatorRotateCommand.parse(["up"]) }
        #expect(throws: (any Error).self) { try SimulatorPinchCommand.parse(["--scale", "1"]) }
        #expect(throws: (any Error).self) { try SimulatorPinchCommand.parse(["--scale", "2", "--x", "10"]) }

        #expect(throws: (any Error).self) { try SimulatorPrivacyCommand.parse(["--grant", "photos"]) }
        #expect(throws: (any Error).self) { try SimulatorPrivacyCommand.parse(["--grant", "camera", "--app-id", "a"]) }
        #expect(throws: (any Error).self) { try SimulatorPrivacyCommand.parse([
            "--grant",
            "photos",
            "--reset",
            "all",
            "--app-id",
            "a",
        ]) }
        _ = try SimulatorPrivacyCommand.parse(["--reset", "all"])

        #expect(throws: (any Error).self) { try SimulatorStatusBarCommand.parse([]) }
        #expect(throws: (any Error).self) { try SimulatorStatusBarCommand.parse(["--clear", "--time", "9:41"]) }
        #expect(throws: (any Error).self) { try SimulatorStatusBarCommand.parse(["--data-network", "6g"]) }
        _ = try SimulatorStatusBarCommand.parse(["--operator-name", "", "--data-network", "5g+"])

        #expect(throws: (any Error).self) { try SimulatorSettingsCommand.parse(["--content-size", "huge"]) }
        #expect(try SimulatorSettingsCommand.parse(["--no-increase-contrast"]).increaseContrast == false)
    }

    @Test(.withMockedEnvironment())
    func aPushTitleAndBodyBecomeAnAPNsAlert() throws {
        try setEnvironment(Self.fromEnvironment)
        #expect(throws: (any Error).self) { try SimulatorPushCommand.parse(["--app-id", "a"]) }
        #expect(throws: (any Error).self) { try SimulatorPushCommand.parse(["--app-id", "a", "--title", "Hi", "--payload", "{}"])
        }
        #expect(throws: (any Error).self) { try SimulatorPushCommand.parse(["--app-id", "a", "--payload", "[1]"]) }

        let push = try SimulatorPushCommand.parse(["--app-id", "a", "--title", "Hi", "--body", "There"])
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(push.pushPayload())) as? NSDictionary
        #expect(json == ["aps": ["alert": ["title": "Hi", "body": "There"]]])
    }

    @Test(.withMockedEnvironment())
    func withoutAnIDOrAUUIDInTheEnvironmentParsingFails() throws {
        try setEnvironment(nil)
        #expect(throws: (any Error).self) { try SimulatorTypeCommand.parse(["hello"]) }
        #expect(throws: (any Error).self) { try SimulatorDescribeUICommand.parse([]) }

        try setEnvironment("not-a-uuid")
        #expect(throws: (any Error).self) { try SimulatorDescribeUICommand.parse([]) }
    }
}
