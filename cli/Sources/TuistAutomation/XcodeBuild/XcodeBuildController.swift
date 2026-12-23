import TuistProcess
import Foundation
import Path
import TuistCore
import TuistEnvironment
import TuistLogging
import TuistSupport
import XcodeGraph

public struct XcodeBuildController: XcodeBuildControlling {
    // MARK: - Attributes

    /// Matches lines of the forms:
    ///
    /// Build settings for action build and target "Tuist Mac":
    /// Build settings for action test and target TuistTests:
    private static let targetSettingsRegex = try! NSRegularExpression( // swiftlint:disable:this force_try
        pattern: "^Build settings for action (?:\\S+) and target \\\"?([^\":]+)\\\"?:$",
        options: [.caseInsensitive, .anchorsMatchLines]
    )

    private let formatter: Formatting
    private let simulatorController: SimulatorController
    private let commandRunner: CommandRunning
    private let xcodebuildPath: AbsolutePath?
    private static let showBuildSettingsTimeout: Duration = .seconds(60)

    private var resolvedXcodebuildPath: AbsolutePath? {
        get throws {
            if let xcodebuildPath { return xcodebuildPath }
            guard let path = Environment.current.variables["TUIST_XCODEBUILD_PATH"], !path.isEmpty else { return nil }
            return try AbsolutePath(validating: path)
        }
    }

    private var xcodebuildCommand: [String] {
        get throws {
            try resolvedXcodebuildPath.map { [$0.pathString] } ?? ["/usr/bin/xcrun", "xcodebuild"]
        }
    }

    public init(xcodebuildPath: AbsolutePath? = nil) {
        self.init(
            formatter: Formatter(),
            commandRunner: CommandRunner(),
            xcodebuildPath: xcodebuildPath
        )
    }

    init(
        formatter: Formatting,
        commandRunner: CommandRunning,
        xcodebuildPath: AbsolutePath? = nil
    ) {
        self.formatter = formatter
        self.simulatorController = SimulatorController()
        self.commandRunner = commandRunner
        self.xcodebuildPath = xcodebuildPath
    }

    public func build(
        _ target: XcodeBuildTarget,
        scheme: String,
        destination: XcodeBuildDestination?,
        rosetta: Bool,
        derivedDataPath: AbsolutePath?,
        clean: Bool = false,
        arguments: [XcodeBuildArgument],
        passthroughXcodeBuildArguments: [String]
    ) async throws {
        let extraArguments = arguments.flatMap(\.arguments)
        var arguments: [String] = []

        // Action
        if clean {
            arguments.append("clean")
        }
        arguments.append("build")

        // Scheme
        arguments.append(contentsOf: ["-scheme", scheme])

        // Target
        arguments.append(contentsOf: target.xcodebuildArguments)

        // Arguments
        arguments.append(contentsOf: extraArguments)

        // Passthrough arguments
        arguments.append(contentsOf: passthroughXcodeBuildArguments)

        // Destination
        switch destination {
        case let .device(udid):
            var value = ["id=\(udid)"]
            if rosetta {
                value += ["arch=x86_64"]
            }
            arguments.append(contentsOf: ["-destination", value.joined(separator: ",")])
        case .mac:
            arguments.append(contentsOf: ["-destination", try await simulatorController.macOSDestination()])
        case .macCatalyst:
            arguments.append(contentsOf: ["-destination", try await simulatorController.macOSDestination(catalyst: true)])
        case nil:
            break
        }

        // Derived data path
        if let derivedDataPath {
            arguments.append(contentsOf: ["-derivedDataPath", derivedDataPath.pathString])
        }

        try await run(arguments: arguments)
    }

    public func test(
        _ target: XcodeBuildTarget,
        scheme: String,
        clean: Bool = false,
        destination: XcodeBuildDestination?,
        action: XcodeBuildTestAction,
        rosetta: Bool,
        derivedDataPath: AbsolutePath?,
        resultBundlePath: AbsolutePath?,
        arguments: [XcodeBuildArgument],
        retryCount: Int,
        testTargets: [TestIdentifier],
        skipTestTargets: [TestIdentifier],
        testPlanConfiguration: TestPlanConfiguration?,
        passthroughXcodeBuildArguments: [String]
    ) async throws {
        let extraArguments = arguments.flatMap(\.arguments)
        var arguments: [String] = []
        let usesXCTestRun = action == .testWithoutBuilding && passthroughXcodeBuildArguments.contains("-xctestrun")

        // Action
        if clean {
            arguments.append("clean")
        }
        
        switch action {
        case .test:
            arguments.append("test")
        case .build:
            arguments.append("build-for-testing")
        case .testWithoutBuilding:
            arguments.append("test-without-building")
        }

        if !usesXCTestRun {
            // Scheme
            arguments.append(contentsOf: ["-scheme", scheme])

            // Target
            arguments.append(contentsOf: target.xcodebuildArguments)
        }

        // Arguments
        arguments.append(contentsOf: extraArguments)

        // Passthrough arguments
        arguments.append(contentsOf: passthroughXcodeBuildArguments)
        
        // Retry On Failure
        if retryCount > 0 {
            arguments.append(contentsOf: XcodeBuildArgument.retryCount(retryCount).arguments)
        }

        // Destination
        switch destination {
        case let .device(udid):
            var value = ["id=\(udid)"]
            if rosetta {
                value += ["arch=x86_64"]
            }
            arguments.append(contentsOf: ["-destination", value.joined(separator: ",")])
        case .mac:
            arguments.append(contentsOf: ["-destination", try await simulatorController.macOSDestination()])
        case .macCatalyst:
            arguments.append(contentsOf: ["-destination", try await simulatorController.macOSDestination(catalyst: true)])
        case nil:
            break
        }

        // Derived data path
        if let derivedDataPath {
            arguments.append(contentsOf: ["-derivedDataPath", derivedDataPath.pathString])
        }

        // Result bundle path
        if let resultBundlePath {
            arguments.append(contentsOf: ["-resultBundlePath", resultBundlePath.pathString])
        }

        for test in testTargets {
            arguments.append(contentsOf: ["-only-testing", test.description])
        }

        for test in skipTestTargets {
            arguments.append(contentsOf: ["-skip-testing", test.description])
        }

        if let testPlanConfiguration, !usesXCTestRun {
            arguments.append(contentsOf: ["-testPlan", testPlanConfiguration.testPlan])
            for configuration in testPlanConfiguration.configurations {
                arguments.append(contentsOf: ["-only-test-configuration", configuration])
            }

            for configuration in testPlanConfiguration.skipConfigurations {
                arguments.append(contentsOf: ["-skip-test-configuration", configuration])
            }
        }

        try await run(arguments: arguments)
    }

    public func archive(
        _ target: XcodeBuildTarget,
        scheme: String,
        clean: Bool,
        archivePath: AbsolutePath,
        arguments: [XcodeBuildArgument],
        derivedDataPath: AbsolutePath?
    ) async throws {
        let extraArguments = arguments.flatMap(\.arguments)
        var arguments: [String] = []

        // Action
        if clean {
            arguments.append("clean")
        }
        arguments.append("archive")

        // Scheme
        arguments.append(contentsOf: ["-scheme", scheme])

        // Target
        arguments.append(contentsOf: target.xcodebuildArguments)

        // Archive path
        arguments.append(contentsOf: ["-archivePath", archivePath.pathString])

        // Derived data path
        if let derivedDataPath {
            arguments.append(contentsOf: ["-derivedDataPath", derivedDataPath.pathString])
        }

        // Arguments
        arguments.append(contentsOf: extraArguments)

        try await run(arguments: arguments)
    }

    public func createXCFramework(
        arguments: [String],
        output: AbsolutePath
    ) async throws {
        var arguments = ["-create-xcframework"] + arguments
        arguments.append(contentsOf: ["-output", output.pathString])
        arguments.append("-allow-internal-distribution")

        try await run(arguments: arguments)
    }

    enum ShowBuildSettingsError: Error {
        case timeout
    }

    public func showBuildSettings(
        _ target: XcodeBuildTarget,
        scheme: String,
        configuration: String,
        derivedDataPath: AbsolutePath?
    ) async throws -> [String: XcodeBuildSettings] {
        var command = try xcodebuildCommand + ["archive", "-showBuildSettings", "-skipUnavailableActions"]

        // Configuration
        command.append(contentsOf: ["-configuration", configuration])

        // Scheme
        command.append(contentsOf: ["-scheme", scheme])

        // Derived data path
        if let derivedDataPath {
            command.append(contentsOf: ["-derivedDataPath", derivedDataPath.pathString])
        }

        // Target
        command.append(contentsOf: target.xcodebuildArguments)
        
        let buildSettings = try await loadBuildSettings(command)
        
        var buildSettingsByTargetName = [String: XcodeBuildSettings]()
        var currentSettings: [String: String] = [:]
        var currentTarget: String?
        
        func flushTarget() {
            if let currentTarget {
                let buildSettings = XcodeBuildSettings(
                    currentSettings,
                    target: currentTarget,
                    configuration: configuration
                )
                buildSettingsByTargetName[buildSettings.target] = buildSettings
            }
            
            currentTarget = nil
            currentSettings = [:]
        }

        buildSettings.enumerateLines { line, _ in
            if let result = XcodeBuildController.targetSettingsRegex.firstMatch(
                in: line,
                range: NSRange(line.startIndex..., in: line)
            ) {
                let targetRange = Range(result.range(at: 1), in: line)!
                
                flushTarget()
                currentTarget = String(line[targetRange])
                return
            }
            
            let trimSet = CharacterSet.whitespacesAndNewlines
            let components = line
                .split(maxSplits: 1) { $0 == "=" }
                .map { $0.trimmingCharacters(in: trimSet) }
            
            if components.count == 2 {
                currentSettings[components[0]] = components[1]
            }
        }
        
        flushTarget()
        
        return buildSettingsByTargetName
    }

    public func run(arguments: [String]) async throws {
        let logger = Logger.current
        // The session log records these messages, and build settings can be secrets. xcodebuild prints them too.
        let redactor = CommandLineRedactor(["xcodebuild"] + arguments)
        
        func format(_ bytes: [UInt8]) -> String {
            let string = redactor.redact(buildOutput: String(decoding: bytes, as: Unicode.UTF8.self))
            if Environment.current.isVerbose == true {
                return string
            } else {
                return self.format(string)
            }
        }
        
        func log(_ bytes: [UInt8], isError: Bool = false) {
            let lines = format(bytes).split(separator: "\n")
            for line in lines where !line.isEmpty {
                if isError {
                    logger.error("\(line)")
                } else {
                    logger.info("\(line)")
                }
            }
        }
        
        let command = try xcodebuildCommand + arguments
        let loggedCommand = try xcodebuildCommand + redactor.arguments.dropFirst()

        logger.debug("Running xcodebuild command: \(loggedCommand.joined(separator: " "))")

        // With parallel testing enabled, xcodebuild checks isatty(stdout) and buffers all of its
        // output until the process exits when stdout is a pipe, which makes CI runners hit their
        // no-output timeout. NSUnbufferedIO makes it flush in real time.
        var environment = Environment.current.variables
        environment["NSUnbufferedIO"] = "YES"
        environment.merge(XcodeBuildEnvironment.additionalVariables) { _, new in new }

        // The output arrives in chunks that can end inside a line, and so inside a value to redact.
        var incompleteOutput: [UInt8] = []
        var incompleteError: [UInt8] = []
        func logLines(_ bytes: [UInt8], incomplete: inout [UInt8], isError: Bool = false) {
            incomplete += bytes
            guard let end = incomplete.lastIndex(of: UInt8(ascii: "\n")) else { return }
            log(Array(incomplete[...end]), isError: isError)
            incomplete.removeSubrange(...end)
        }
        defer {
            log(incompleteOutput)
            log(incompleteError, isError: true)
        }
        for try await event in commandRunner.run(arguments: command, environment: environment) {
            switch event {
            case let .standardOutput(bytes):
                logLines(bytes, incomplete: &incompleteOutput)
            case let .standardError(bytes):
                logLines(bytes, incomplete: &incompleteError, isError: true)
            }
        }
    }
    
    public func version() async throws -> Version? {
        let output = try await commandRunner
            .run(arguments: [resolvedXcodebuildPath?.pathString ?? "xcodebuild", "-version"])
            .concatenatedString()
       let components = output
            .components(separatedBy: .whitespacesAndNewlines)
        
        guard
            let xcodeIndex = components.firstIndex(of: "Xcode"),
            xcodeIndex + 1 < components.endIndex
        else { return nil }
        
        return Version(string: components[xcodeIndex + 1])
    }
    
    private func loadBuildSettings(_ command: [String]) async throws -> String {
        // xcodebuild has a bug where xcodebuild -showBuildSettings
        // can sometimes hang indefinitely on projects that don't
        // share any schemes, so automatically bail out if it looks
        // like that's happening.
        return try await Task.retrying(maxRetryCount: 5) {
            let commandTask = Task {
                return try await self.commandRunner.runAndCollectOutput(arguments: command).standardOutput
            }
            
            let timeoutTask = Task {
                try await Task.sleep(for: Self.showBuildSettingsTimeout)
                commandTask.cancel()
            }
            
            let result = try await commandTask.value
            timeoutTask.cancel()
            return result
        }.value
    }

    // MARK: - Helpers

    fileprivate func format(_ multiLineText: String) -> String {
        multiLineText.split(separator: "\n").map {
            let line = String($0)
            let formattedLine = formatter.format(line)

            return formattedLine ?? ""
        }
        .joined(separator: "\n")
    }
}
