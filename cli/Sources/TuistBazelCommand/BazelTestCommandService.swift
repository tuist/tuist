import FileSystem
import Foundation
import Noora
import Path
import TuistAlert
import TuistConfigLoader
import TuistEnvironment
import TuistProcess
import TuistServer
import TuistSupport

public struct BazelTestCommandService {
    private let configLoader: ConfigLoading
    private let serverEnvironmentService: ServerEnvironmentServicing
    private let listTestCasesService: ListTestCasesServicing
    private let commandRunner: CommandRunning

    public init(
        configLoader: ConfigLoading = ConfigLoader(),
        serverEnvironmentService: ServerEnvironmentServicing = ServerEnvironmentService(),
        listTestCasesService: ListTestCasesServicing = ListTestCasesService(),
        commandRunner: CommandRunning = CommandRunner()
    ) {
        self.configLoader = configLoader
        self.serverEnvironmentService = serverEnvironmentService
        self.listTestCasesService = listTestCasesService
        self.commandRunner = commandRunner
    }

    public func run(
        directory: String?,
        bazel: String,
        arguments: [String],
        quarantine: Bool
    ) async throws {
        let directoryPath = try await Environment.current.pathRelativeToWorkingDirectory(directory)
        var muted = Set<BazelTestCaseIdentity>()
        var skipped: [String] = []
        var reporting: (handle: String, server: URL)?
        if quarantine {
            let policies = try await quarantinePolicies(directory: directoryPath)
            if Self.usesSignedBES(directory: directoryPath, fullHandle: policies.handle, arguments: arguments) {
                reporting = (policies.handle, policies.server)
            }
            muted = policies.muted
            skipped = policies.skipped
            _ = try Self.excluding(skipped, from: arguments)
            if !skipped.isEmpty {
                Noora.current.passthrough(
                    "Skipping \(skipped.count) Bazel target(s) containing skipped tests. All cases in those targets are excluded."
                )
                for target in skipped {
                    Noora.current.passthrough("  \(target)")
                }
            }
        }

        let id: String?
        if muted.isEmpty, skipped.isEmpty {
            id = reporting == nil ? nil : UUID().uuidString.lowercased()
            let options = id.map { ["--invocation_id=\($0)"] } ?? []
            try await runBazel(bazel, arguments: options + arguments, directory: directoryPath)
        } else {
            id = try await runWithQuarantine(
                bazel, arguments: arguments, directory: directoryPath, skipped: skipped, muted: muted, readID: reporting != nil
            )
        }
        if let reporting, let id {
            let lock = URL(fileURLWithPath: directoryPath.pathString).appendingPathComponent("MODULE.bazel.lock")
            await BuildDependencyInventory.bzlmod(lockfile: lock).upload(
                fullHandle: reporting.handle, serverURL: reporting.server, buildID: id
            )
        }
    }

    static func usesSignedBES(directory: AbsolutePath, fullHandle: String, arguments: [String]) -> Bool {
        let root = URL(fileURLWithPath: directory.pathString)
        let handles = fullHandle.components(separatedBy: "/")
        guard handles.count == 2, FileManager.default.fileExists(atPath: root.appendingPathComponent("MODULE.bazel").path),
              !arguments.prefix(while: { $0 != "--" }).contains(where: {
                  $0.hasPrefix("--invocation_id") || $0.hasPrefix("--bes_") || $0.hasPrefix("--credential_helper")
              }),
              let data = BuildDependencyInventory.readLockfile(root.appendingPathComponent(BazelrcFile.name)),
              let config = String(data: data, encoding: .utf8) else { return false }
        let lines = config.components(separatedBy: .newlines)
        return lines.contains(where: { $0.hasPrefix("build --credential_helper=") })
            && lines.contains(where: { $0.hasPrefix("build --bes_backend=") })
            && lines.contains("build --bes_header=x-tuist-account-handle=\(handles[0])")
            && lines.contains("build --bes_header=x-tuist-project-handle=\(handles[1])")
            && !config.contains("x-tuist-network-trusted-publishing")
    }

    private func runWithQuarantine(
        _ bazel: String,
        arguments: [String],
        directory: AbsolutePath,
        skipped: [String],
        muted: Set<BazelTestCaseIdentity>,
        readID: Bool
    ) async throws -> String? {
        let separator = arguments.firstIndex(of: "--") ?? arguments.endIndex
        guard !arguments[..<separator].contains(where: {
            $0 == "--build_event_json_file" || $0.hasPrefix("--build_event_json_file=")
        }) else { throw BazelTestCommandServiceError.buildEventFile }
        let commandRunner = commandRunner
        return try await FileSystem().runInTemporaryDirectory(prefix: "bazel-quarantine") { temporaryDirectory in
            var skipped = skipped
            var retries = 0
            while true {
                let eventsURL = URL(fileURLWithPath: temporaryDirectory.appending(component: "events-\(retries).json").pathString)
                var recordedArguments = try Self.excluding(skipped, from: arguments)
                let separator = recordedArguments.firstIndex(of: "--") ?? recordedArguments.endIndex
                recordedArguments.insert(contentsOf: [
                    "--build_event_json_file=\(eventsURL.path)",
                    "--nobuild_event_json_file_path_conversion",
                ], at: separator)
                do {
                    try await commandRunner.runAndPrint(
                        arguments: ["/usr/bin/env", bazel, "test"] + recordedArguments,
                        workingDirectory: directory
                    )
                } catch let error as CommandError {
                    if case .terminated(1, _, _) = error, retries < 5 {
                        let missing = BazelTestFailureReader().missingSkippedTargets(eventsURL: eventsURL, skipped: Set(skipped))
                        if !missing.isEmpty {
                            AlertController.current.warning(.alert(
                                """
                                Ignoring skipped targets that Bazel could not find: \(missing.sorted().joined(separator: ", ")). \
                                Retrying the original test selection with the remaining quarantine policy.
                                """
                            ))
                            skipped.removeAll { missing.contains($0) }
                            retries += 1
                            continue
                        }
                    }
                    guard case .terminated(3, _, _) = error,
                          BazelTestFailureReader().onlyMutedTestsFailed(
                              eventsURL: eventsURL,
                              muted: muted,
                              onLegacyMute: { old, new in
                                  AlertController.current.warning(.alert(
                                      """
                                      The mute for '\(old.target) / \(old.suite) / \(old.name)' uses the older suite identity. \
                                      Reapply it to '\(new.suite) / \(new.name)' in Tuist. This failure remains blocking.
                                      """
                                  ))
                              }
                          )
                    else { throw error }
                    Noora.current.passthrough("Only muted test cases failed. Bazel's test reports retain their failures.")
                }
                guard readID, let file = try? FileHandle(forReadingFrom: eventsURL) else { return nil }
                defer { try? file.close() }
                guard let data = try? file.read(upToCount: 1024 * 1024),
                      let line = data.split(separator: 0x0A, maxSplits: 1).first,
                      let event = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                      let started = event["started"] as? [String: Any], let uuid = started["uuid"] as? String,
                      UUID(uuidString: uuid) != nil else { return nil }
                return uuid
            }
        }
    }

    private func runBazel(_ bazel: String, arguments: [String], directory: AbsolutePath) async throws {
        try await commandRunner.runAndPrint(arguments: ["/usr/bin/env", bazel, "test"] + arguments, workingDirectory: directory)
    }

    private func quarantinePolicies(directory: AbsolutePath) async throws
        // swiftlint:disable:next large_tuple
        -> (skipped: [String], muted: Set<BazelTestCaseIdentity>, handle: String, server: URL)
    {
        let config = try await configLoader.loadConfig(path: directory)
        guard let fullHandle = config.fullHandle else {
            throw BazelSetupCommandServiceError.missingFullHandle
        }
        let serverURL = try serverEnvironmentService.url(configServerURL: config.url)
        var targets = Set<String>()
        var muted = Set<BazelTestCaseIdentity>()
        var page = 1
        var count = 0

        while true {
            let response = try await listTestCasesService.listTestCases(
                fullHandle: fullHandle,
                serverURL: serverURL,
                flaky: nil,
                quarantined: true,
                state: nil,
                page: page,
                pageSize: 500
            )
            count += response.test_cases.count
            guard count <= 20000, page <= 40 else { throw BazelTestCommandServiceError.tooManyTests }
            for testCase in response.test_cases {
                if testCase.state == "skipped" {
                    targets.insert(testCase.module.name)
                } else if testCase.state == "muted" {
                    muted.insert(BazelTestCaseIdentity(
                        target: testCase.module.name,
                        suite: testCase.suite?.name ?? "",
                        name: testCase.name
                    ))
                }
            }
            guard page < (response.pagination_metadata.total_pages ?? page) else { break }
            page += 1
        }

        return (targets.sorted(), muted, fullHandle, serverURL)
    }

    static func excluding(_ targets: [String], from arguments: [String]) throws -> [String] {
        guard !targets.isEmpty else { return arguments }
        guard targets.reduce(0, { $0 + $1.utf8.count + 4 }) < 100_000 else {
            throw BazelTestCommandServiceError.tooManyTests
        }
        let separator = arguments.firstIndex(of: "--") ?? arguments.endIndex
        let options = arguments[..<separator]
        guard !options.contains(where: { $0 == "--target_pattern_file" || $0.hasPrefix("--target_pattern_file=") }) else {
            throw BazelTestCommandServiceError.targetPatternFile
        }
        for target in targets {
            guard target.range(of: #"^(?:@@?[^/\s]*)?//[^:\s]*:[^:\s]+\z"#, options: .regularExpression) != nil,
                  !target.contains("..."),
                  !target.hasSuffix(":all"),
                  !target.hasSuffix(":*"),
                  !target.hasSuffix(":all-targets")
            else {
                throw BazelTestCommandServiceError.invalidTarget(target)
            }
        }
        let patterns = separator < arguments.endIndex ? Array(arguments[(separator + 1)...]) : []
        return Array(options) + ["--expand_test_suites", "--target_pattern_file=", "--"] + patterns + targets.map { "-\($0)" }
    }
}

enum BazelTestCommandServiceError: LocalizedError, Equatable {
    case targetPatternFile
    case invalidTarget(String)
    case buildEventFile
    case tooManyTests

    var errorDescription: String? {
        switch self {
        case .targetPatternFile:
            return "Pass target patterns directly when skipping quarantined Bazel tests. --target_pattern_file overrides exclusions."
        case let .invalidTarget(target):
            return "The skipped test target '\(target)' is not an explicit Bazel target label."
        case .buildEventFile:
            return "Tuist needs its own build event file to apply quarantine safely. Remove --build_event_json_file or use --no-quarantine."
        case .tooManyTests:
            return "The Bazel quarantine policy is too large to apply completely. Use --no-quarantine to run all requested tests."
        }
    }
}
