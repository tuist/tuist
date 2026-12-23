import FileSystem
import FileSystemTesting
import Foundation
import Mockable
import Testing
import TSCBasic
import TuistCore
import TuistEnvironment
import TuistLoggerTesting
import TuistLogging
import TuistProcess
import TuistSupport

import TestCoverageAttribution
@testable import TuistAutomation
@testable import TuistTesting

final class MockFormatter: Formatting {
    func format(_ line: String) -> String? {
        line
    }
}

@Suite(.coverageAttribution)
struct XcodeBuildControllerTests {
    var subject: XcodeBuildController!
    var formatter = MockFormatter()
    var commandRunner = MockCommandRunner()

    init() {
        subject = XcodeBuildController(
            formatter: formatter,
            commandRunner: commandRunner
        )
    }

    @Test(.withMockedEnvironment())
    func run_uses_xcrun_by_default() async throws {
        // Given
        let command = ["/usr/bin/xcrun", "xcodebuild", "build"]
        commandRunner.succeedCommand(command)

        // When
        try await subject.run(arguments: ["build"])

        // Then
        #expect(commandRunner.called(command))
    }

    @Test(.inTemporaryDirectory, .withMockedEnvironment())
    func default_controller_runs_environment_wrapper_with_spaces() async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let path = directory.appending(component: "custom xcodebuild")
        let wrapper = """
        #!/bin/sh
        case "$1" in
          build) [ "$#" = 3 ] && [ "$2" = -scheme ] && [ "$3" = 'My App' ] ;;
          archive) [ "$2" = -showBuildSettings ] || exit 1
                   echo 'Build settings for action build and target App:' ;;
          -version) echo 'Xcode 16.0.0' ;;
          *) exit 1 ;;
        esac
        """
        try wrapper.write(toFile: path.pathString, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path.pathString)
        let environment = try #require(Environment.mocked)
        environment.variables["TUIST_XCODEBUILD_PATH"] = path.pathString
        let controller = XcodeBuildController()

        try await controller.run(arguments: ["build", "-scheme", "My App"])
        let settings = try await controller.showBuildSettings(
            .workspace(directory.appending(component: "App.xcworkspace")),
            scheme: "App",
            configuration: "Debug",
            derivedDataPath: nil
        )
        #expect(settings["App"] != nil)
        let version = try await controller.version()
        #expect(version?.description == "16.0.0")
    }

    @Test(.inTemporaryDirectory, .withMockedEnvironment(), .withMockedLogger())
    func run_logs_no_build_setting_values() async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let path = directory.appending(component: "xcodebuild")
        let script = """
        #!/bin/sh
        printf 'one\\n    API_KEY = S3C'
        sleep 0.5
        printf 'RET\\ntwo'
        exit 1
        """
        try script.write(toFile: path.pathString, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path.pathString)
        let subject = XcodeBuildController(formatter: formatter, commandRunner: CommandRunner(), xcodebuildPath: path)
        Logger.testingLogHandler.logLevel = .debug

        await #expect(throws: (any Error).self) {
            try await subject.run(arguments: ["build", "API_KEY=S3CRET"])
        }

        let output = Logger.testingLogHandler.collected[.debug, <=]
        #expect(output.contains("xcodebuild build API_KEY=[REDACTED]"))
        #expect(output.contains("one\n    API_KEY = [REDACTED]\ntwo"))
        #expect(!output.contains("S3C"))
    }

    @Test(.withMockedEnvironment())
    func relative_wrapper_path_fails_before_launch() async throws {
        let environment = try #require(Environment.mocked)
        environment.variables["TUIST_XCODEBUILD_PATH"] = "relative/wrapper"
        await #expect(throws: (any Error).self) {
            try await subject.run(arguments: ["build"])
        }
        #expect(commandRunner.calls.isEmpty)
    }

    @Test(.inTemporaryDirectory, .withMockedEnvironment())
    func run_uses_custom_xcodebuild_path() async throws {
        // Given
        let environment = try #require(Environment.mocked)
        environment.variables["TUIST_XCODEBUILD_PATH"] = "/other/wrapper"
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let path = directory.appending(component: "custom xcodebuild")
        let subject = XcodeBuildController(formatter: formatter, commandRunner: commandRunner, xcodebuildPath: path)
        let command = [path.pathString, "build"]
        commandRunner.succeedCommand(command)

        // When
        try await subject.run(arguments: ["build"])

        // Then
        #expect(commandRunner.called(command))
    }

    @Test(.inTemporaryDirectory, .withMockedEnvironment())
    func show_build_settings_uses_xcrun_by_default() async throws {
        // Given
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let target = XcodeBuildTarget.workspace(directory.appending(component: "App.xcworkspace"))
        let command = [
            "/usr/bin/xcrun", "xcodebuild", "archive", "-showBuildSettings", "-skipUnavailableActions",
            "-configuration", "Debug", "-scheme", "App",
        ] + target.xcodebuildArguments
        commandRunner.succeedCommand(command)

        // When
        _ = try await subject.showBuildSettings(target, scheme: "App", configuration: "Debug", derivedDataPath: nil)

        // Then
        #expect(commandRunner.called(command))
    }

    @Test(.inTemporaryDirectory, .withMockedEnvironment())
    func show_build_settings_uses_custom_xcodebuild_path() async throws {
        // Given
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let path = directory.appending(component: "custom xcodebuild")
        let subject = XcodeBuildController(formatter: formatter, commandRunner: commandRunner, xcodebuildPath: path)
        let target = XcodeBuildTarget.workspace(directory.appending(component: "App.xcworkspace"))
        let command = [
            path.pathString, "archive", "-showBuildSettings", "-skipUnavailableActions",
            "-configuration", "Debug", "-scheme", "App",
        ] + target.xcodebuildArguments
        commandRunner.succeedCommand(command)

        // When
        _ = try await subject.showBuildSettings(target, scheme: "App", configuration: "Debug", derivedDataPath: nil)

        // Then
        #expect(commandRunner.called(command))
    }

    @Test(.withMockedEnvironment())
    func version_uses_xcodebuild_when_path_is_nil() async throws {
        // Given
        let subject = XcodeBuildController(formatter: formatter, commandRunner: commandRunner, xcodebuildPath: nil)
        let command = ["xcodebuild", "-version"]
        commandRunner.succeedCommand(command, output: "Xcode 16.0.0")

        // When
        _ = try await subject.version()

        // Then
        #expect(commandRunner.called(command))
    }

    @Test(.inTemporaryDirectory)
    func version_uses_custom_xcodebuild_path() async throws {
        // Given
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let path = directory.appending(component: "custom xcodebuild")
        let subject = XcodeBuildController(formatter: formatter, commandRunner: commandRunner, xcodebuildPath: path)
        let command = [path.pathString, "-version"]
        commandRunner.succeedCommand(command, output: "Xcode 16.0.0")

        // When
        _ = try await subject.version()

        // Then
        #expect(commandRunner.called(command))
    }

    @Test(.inTemporaryDirectory, .withMockedEnvironment())
    func build_without_device_id() async throws {
        // Given
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let environment = try #require(Environment.mocked)

        let xcworkspacePath = temporaryDirectory.appending(component: "Project.xcworkspace")
        let target = XcodeBuildTarget.workspace(xcworkspacePath)
        let scheme = "Scheme"
        let shouldOutputBeColoured = true
        environment.shouldOutputBeColoured = shouldOutputBeColoured

        var command = ["/usr/bin/xcrun", "xcodebuild", "clean", "build", "-scheme", scheme]
        command.append(contentsOf: target.xcodebuildArguments)
        commandRunner.succeedCommand(command, output: "output")

        // When
        try await subject.build(
            target,
            scheme: scheme,
            destination: nil,
            rosetta: false,
            derivedDataPath: nil,
            clean: true,
            arguments: [],
            passthroughXcodeBuildArguments: []
        )
    }

    @Test(.inTemporaryDirectory, .withMockedEnvironment())
    func build_without_device_id_but_arch() async throws {
        // Given
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let environment = try #require(Environment.mocked)
        let xcworkspacePath = temporaryDirectory.appending(component: "Project.xcworkspace")
        let target = XcodeBuildTarget.workspace(xcworkspacePath)
        let scheme = "Scheme"
        let shouldOutputBeColoured = true
        environment.shouldOutputBeColoured = shouldOutputBeColoured

        var command = ["/usr/bin/xcrun", "xcodebuild", "clean", "build", "-scheme", scheme]
        command.append(contentsOf: target.xcodebuildArguments)
        commandRunner.succeedCommand(command, output: "output")

        // When
        try await subject.build(
            target,
            scheme: scheme,
            destination: nil,
            rosetta: true,
            derivedDataPath: nil,
            clean: true,
            arguments: [],
            passthroughXcodeBuildArguments: []
        )
    }

    @Test(.inTemporaryDirectory, .withMockedEnvironment())
    func build_with_device_id() async throws {
        // Given
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let environment = try #require(Environment.mocked)
        let xcworkspacePath = temporaryDirectory.appending(component: "Project.xcworkspace")
        let target = XcodeBuildTarget.workspace(xcworkspacePath)
        let scheme = "Scheme"
        let shouldOutputBeColoured = true
        environment.shouldOutputBeColoured = shouldOutputBeColoured

        var command = ["/usr/bin/xcrun", "xcodebuild", "clean", "build", "-scheme", scheme]
        command.append(contentsOf: target.xcodebuildArguments)
        command.append(contentsOf: ["-destination", "id=this_is_a_udid"])
        commandRunner.succeedCommand(command, output: "output")

        // When
        try await subject.build(
            target,
            scheme: scheme,
            destination: .device("this_is_a_udid"),
            rosetta: false,
            derivedDataPath: nil,
            clean: true,
            arguments: [],
            passthroughXcodeBuildArguments: []
        )
    }

    @Test(.inTemporaryDirectory, .withMockedEnvironment())
    func build_with_device_id_and_arch() async throws {
        // Given
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let environment = try #require(Environment.mocked)
        let xcworkspacePath = temporaryDirectory.appending(component: "Project.xcworkspace")
        let target = XcodeBuildTarget.workspace(xcworkspacePath)
        let scheme = "Scheme"
        let shouldOutputBeColoured = true
        environment.shouldOutputBeColoured = shouldOutputBeColoured

        var command = ["/usr/bin/xcrun", "xcodebuild", "clean", "build", "-scheme", scheme]
        command.append(contentsOf: target.xcodebuildArguments)
        command.append(contentsOf: ["-destination", "id=this_is_a_udid,arch=x86_64"])
        commandRunner.succeedCommand(command, output: "output")

        // When
        try await subject.build(
            target,
            scheme: scheme,
            destination: .device("this_is_a_udid"),
            rosetta: true,
            derivedDataPath: nil,
            clean: true,
            arguments: [],
            passthroughXcodeBuildArguments: []
        )
    }

    @Test(.inTemporaryDirectory, .withMockedEnvironment())
    func when_device() async throws {
        // Given
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let environment = try #require(Environment.mocked)
        let xcworkspacePath = temporaryDirectory.appending(component: "Project.xcworkspace")
        let target = XcodeBuildTarget.workspace(xcworkspacePath)
        let scheme = "Scheme"
        let shouldOutputBeColoured = true
        environment.shouldOutputBeColoured = shouldOutputBeColoured

        var command = [
            "/usr/bin/xcrun",
            "xcodebuild",
            "clean",
            "test",
            "-scheme",
            scheme,
        ]
        command.append(contentsOf: target.xcodebuildArguments)
        command.append(contentsOf: ["-destination", "id=device-id"])
        commandRunner.succeedCommand(command, output: "output")

        // When
        try await subject.test(
            target,
            scheme: scheme,
            clean: true,
            destination: .device("device-id"),
            action: .test,
            rosetta: false,
            derivedDataPath: nil,
            resultBundlePath: nil,
            arguments: [],
            retryCount: 0,
            testTargets: [],
            skipTestTargets: [],
            testPlanConfiguration: nil,
            passthroughXcodeBuildArguments: []
        )
    }

    @Test(.inTemporaryDirectory, .withMockedEnvironment())
    func when_device_arch() async throws {
        // Given
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let environment = try #require(Environment.mocked)
        let xcworkspacePath = temporaryDirectory.appending(component: "Project.xcworkspace")
        let target = XcodeBuildTarget.workspace(xcworkspacePath)
        let scheme = "Scheme"
        let shouldOutputBeColoured = true
        environment.shouldOutputBeColoured = shouldOutputBeColoured

        var command = [
            "/usr/bin/xcrun",
            "xcodebuild",
            "clean",
            "test",
            "-scheme",
            scheme,
        ]
        command.append(contentsOf: target.xcodebuildArguments)
        command.append(contentsOf: ["-destination", "id=device-id,arch=x86_64"])
        commandRunner.succeedCommand(command, output: "output")

        // When
        try await subject.test(
            target,
            scheme: scheme,
            clean: true,
            destination: .device("device-id"),
            action: .test,
            rosetta: true,
            derivedDataPath: nil,
            resultBundlePath: nil,
            arguments: [],
            retryCount: 0,
            testTargets: [],
            skipTestTargets: [],
            testPlanConfiguration: nil,
            passthroughXcodeBuildArguments: []
        )
    }

    @Test(.inTemporaryDirectory, .withMockedEnvironment())
    func when_mac() async throws {
        // Given
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let environment = try #require(Environment.mocked)

        let xcworkspacePath = temporaryDirectory.appending(component: "Project.xcworkspace")
        let target = XcodeBuildTarget.workspace(xcworkspacePath)
        let scheme = "Scheme"
        let shouldOutputBeColoured = true
        environment.shouldOutputBeColoured = shouldOutputBeColoured

        var command = [
            "/usr/bin/xcrun",
            "xcodebuild",
            "clean",
            "test",
            "-scheme",
            scheme,
        ]
        command.append(contentsOf: target.xcodebuildArguments)
        command.append(contentsOf: ["-destination", "platform=macOS,arch=x86_64"])

        commandRunner.succeedCommand(command, output: "output")
        environment.stubbedArchitecture = .x8664

        // When
        try await subject.test(
            target,
            scheme: scheme,
            clean: true,
            destination: .mac,
            action: .test,
            rosetta: false,
            derivedDataPath: nil,
            resultBundlePath: nil,
            arguments: [],
            retryCount: 0,
            testTargets: [],
            skipTestTargets: [],
            testPlanConfiguration: nil,
            passthroughXcodeBuildArguments: []
        )
    }

    @Test(.inTemporaryDirectory, .withMockedEnvironment())
    func when_destination_is_specified_with_passthrough_arguments() async throws {
        // Given
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let environment = try #require(Environment.mocked)
        let xcworkspacePath = temporaryDirectory.appending(component: "Project.xcworkspace")
        let target = XcodeBuildTarget.workspace(xcworkspacePath)
        let scheme = "Scheme"
        let shouldOutputBeColoured = true
        environment.shouldOutputBeColoured = shouldOutputBeColoured

        var command = [
            "/usr/bin/xcrun",
            "xcodebuild",
            "clean",
            "test",
            "-scheme",
            scheme,
        ]
        command.append(contentsOf: target.xcodebuildArguments)
        command.append(contentsOf: ["-destination", "id=device-id"])

        commandRunner.succeedCommand(command, output: "output")

        // When
        try await subject.test(
            target,
            scheme: scheme,
            clean: true,
            destination: nil,
            action: .test,
            rosetta: false,
            derivedDataPath: nil,
            resultBundlePath: nil,
            arguments: [],
            retryCount: 0,
            testTargets: [],
            skipTestTargets: [],
            testPlanConfiguration: nil,
            passthroughXcodeBuildArguments: [
                "-destination", "id=device-id",
            ]
        )
    }

    @Test(.inTemporaryDirectory, .withMockedEnvironment())
    func with_derived_data() async throws {
        // Given
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let mockEnvironment = try #require(Environment.mocked)

        let xcworkspacePath = temporaryDirectory.appending(component: "Project.xcworkspace")
        let target = XcodeBuildTarget.workspace(xcworkspacePath)
        let scheme = "Scheme"
        let derivedDataPath = temporaryDirectory

        var command = [
            "/usr/bin/xcrun",
            "xcodebuild",
            "clean",
            "test",
            "-scheme",
            scheme,
        ]
        command.append(contentsOf: target.xcodebuildArguments)
        command.append(contentsOf: ["-destination", "platform=macOS,arch=x86_64"])
        command.append(contentsOf: ["-derivedDataPath", derivedDataPath.pathString])

        commandRunner.succeedCommand(command, output: "output")
        mockEnvironment.stubbedArchitecture = .x8664

        // When
        try await subject.test(
            target,
            scheme: scheme,
            clean: true,
            destination: .mac,
            action: .test,
            rosetta: false,
            derivedDataPath: derivedDataPath,
            resultBundlePath: nil,
            arguments: [],
            retryCount: 0,
            testTargets: [],
            skipTestTargets: [],
            testPlanConfiguration: nil,
            passthroughXcodeBuildArguments: []
        )
    }

    @Test(.inTemporaryDirectory, .withMockedEnvironment())
    func with_result_bundle_path() async throws {
        // Given
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let xcworkspacePath = temporaryDirectory.appending(component: "Project.xcworkspace")
        let mockEnvironment = try #require(Environment.mocked)

        let target = XcodeBuildTarget.workspace(xcworkspacePath)
        let scheme = "Scheme"
        let resultBundlePath = temporaryDirectory

        var command = [
            "/usr/bin/xcrun",
            "xcodebuild",
            "clean",
            "test",
            "-scheme",
            scheme,
        ]
        command.append(contentsOf: target.xcodebuildArguments)
        command.append(contentsOf: ["-destination", "platform=macOS,arch=x86_64"])
        command.append(contentsOf: ["-resultBundlePath", resultBundlePath.pathString])

        commandRunner.succeedCommand(command, output: "output")
        mockEnvironment.stubbedArchitecture = .x8664

        // When
        try await subject.test(
            target,
            scheme: scheme,
            clean: true,
            destination: .mac,
            action: .test,
            rosetta: false,
            derivedDataPath: nil,
            resultBundlePath: resultBundlePath,
            arguments: [],
            retryCount: 0,
            testTargets: [],
            skipTestTargets: [],
            testPlanConfiguration: nil,
            passthroughXcodeBuildArguments: []
        )
    }

    @Test(.inTemporaryDirectory, .withMockedEnvironment())
    func build_only() async throws {
        // Given
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let xcworkspacePath = temporaryDirectory.appending(component: "Project.xcworkspace")
        let target = XcodeBuildTarget.workspace(xcworkspacePath)
        let scheme = "Scheme"

        var command = [
            "/usr/bin/xcrun",
            "xcodebuild",
            "build-for-testing",
            "-scheme",
            scheme,
        ]

        command.append(contentsOf: target.xcodebuildArguments)

        commandRunner.succeedCommand(command, output: "output")

        // When
        try await subject.test(
            target,
            scheme: scheme,
            clean: false,
            destination: nil,
            action: .build,
            rosetta: false,
            derivedDataPath: nil,
            resultBundlePath: nil,
            arguments: [],
            retryCount: 0,
            testTargets: [],
            skipTestTargets: [],
            testPlanConfiguration: nil,
            passthroughXcodeBuildArguments: []
        )
    }

    @Test(.inTemporaryDirectory, .withMockedEnvironment())
    func only() async throws {
        // Given
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let xcworkspacePath = temporaryDirectory.appending(component: "Project.xcworkspace")
        let target = XcodeBuildTarget.workspace(xcworkspacePath)
        let scheme = "Scheme"

        var command = [
            "/usr/bin/xcrun",
            "xcodebuild",
            "test-without-building",
            "-scheme",
            scheme,
        ]

        command.append(contentsOf: target.xcodebuildArguments)

        commandRunner.succeedCommand(command, output: "output")

        // When
        try await subject.test(
            target,
            scheme: scheme,
            clean: false,
            destination: nil,
            action: .testWithoutBuilding,
            rosetta: false,
            derivedDataPath: nil,
            resultBundlePath: nil,
            arguments: [],
            retryCount: 0,
            testTargets: [],
            skipTestTargets: [],
            testPlanConfiguration: nil,
            passthroughXcodeBuildArguments: []
        )
    }

    @Test(.inTemporaryDirectory, .withMockedEnvironment())
    func without_building_with_xctestrun() async throws {
        // Given
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let xcworkspacePath = temporaryDirectory.appending(component: "Project.xcworkspace")
        let xctestrunPath = temporaryDirectory.appending(component: "Project.xctestrun")
        let target = XcodeBuildTarget.workspace(xcworkspacePath)

        let command = [
            "/usr/bin/xcrun",
            "xcodebuild",
            "test-without-building",
            "-configuration",
            "Debug",
            "-xctestrun",
            xctestrunPath.pathString,
            "-only-testing",
            "ProjectTests",
        ]
        commandRunner.succeedCommand(command, output: "output")

        // When
        try await subject.test(
            target,
            scheme: "Project",
            clean: false,
            destination: nil,
            action: .testWithoutBuilding,
            rosetta: false,
            derivedDataPath: nil,
            resultBundlePath: nil,
            arguments: [.configuration("Debug")],
            retryCount: 0,
            testTargets: [try TestIdentifier(target: "ProjectTests")],
            skipTestTargets: [],
            testPlanConfiguration: nil,
            passthroughXcodeBuildArguments: ["-xctestrun", xctestrunPath.pathString]
        )
    }
}

extension AsyncSequence {
    func toArray() async throws -> [Element] {
        var result = [Element]()
        for try await element in self {
            result.append(element)
        }
        return result
    }
}
