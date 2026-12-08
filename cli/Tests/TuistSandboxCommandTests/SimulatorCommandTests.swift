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
    func withoutAnIDOrAUUIDInTheEnvironmentParsingFails() throws {
        try setEnvironment(nil)
        #expect(throws: (any Error).self) { try SimulatorTypeCommand.parse(["hello"]) }
        #expect(throws: (any Error).self) { try SimulatorDescribeUICommand.parse([]) }

        try setEnvironment("not-a-uuid")
        #expect(throws: (any Error).self) { try SimulatorDescribeUICommand.parse([]) }
    }
}
