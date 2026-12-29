import FileSystem
import Foundation
import os
import Path
import Testing
@testable import XCResultParser

/// Stands in for `xcresulttool`. `loadTestOutput` reads the tool's standard
/// output, so the stub returns the canned test-results JSON there — the real
/// decoding and node classification then run unchanged through the public
/// parsing API.
private struct XCResultToolStub {
    let testResultsJSON: String

    func callAsFunction(_ arguments: [String]) async throws -> XCResultToolOutput {
        let payload = arguments.contains("test-results") ? testResultsJSON : ""
        return XCResultToolOutput(standardOutput: payload, standardError: "", succeeded: true)
    }
}

/// Routes the two xcresulttool reads `parse` performs (`get test-results
/// tests` and `get log --type action`) to separate canned payloads, so tests
/// can exercise an empty/absent action log independently of the test results.
private struct RoutingXCResultToolStub {
    let testResultsJSON: String
    let actionLogJSON: String

    func callAsFunction(_ arguments: [String]) async throws -> XCResultToolOutput {
        let payload =
            if arguments.contains("log") {
                actionLogJSON
            } else if arguments.contains("test-results") {
                testResultsJSON
            } else {
                ""
            }
        return XCResultToolOutput(standardOutput: payload, standardError: "", succeeded: true)
    }
}

/// Records the arguments of every command the parser issues.
private struct RecordingXCResultToolStub {
    let testResultsJSON: String
    let commands = OSAllocatedUnfairLock<[[String]]>(initialState: [])

    func callAsFunction(_ arguments: [String]) async throws -> XCResultToolOutput {
        commands.withLock { $0.append(arguments) }
        let payload = arguments.contains("test-results") ? testResultsJSON : ""
        return XCResultToolOutput(standardOutput: payload, standardError: "", succeeded: true)
    }
}

struct XCResultParserTests {
    let fileSystem = FileSystem()
    let parser = XCResultParser()

    /// Path to a zipped xcresult fixture. Bundles are stored zipped in the
    /// test fixtures so that individual files don't bloat PR diffs.
    private func fixtureZipPath(_ name: String) throws -> AbsolutePath {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures")
            .appendingPathComponent("\(name).zip")
        return try AbsolutePath(validating: url.path)
    }

    private func exportedManifests(in directory: AbsolutePath) throws -> [String] {
        try FileManager.default.subpathsOfDirectory(atPath: directory.pathString).filter { $0.hasSuffix("/manifest.json") }
    }

    @Test
    func parse_populatesRunDestinationsFromTheXcresultDevicesArray() async throws {
        let zipPath = try fixtureZipPath("test-with-arguments.xcresult")

        let destinations = try await fileSystem.runInTemporaryDirectory(prefix: "xcresult-parser-tests") { workDir in
            try await fileSystem.unzip(zipPath, to: workDir)
            let xcresult = workDir.appending(component: "test-with-arguments.xcresult")
            let summary = try await parser.parse(path: xcresult, rootDirectory: nil)
            return try #require(summary?.runDestinations)
        }

        #expect(destinations.count == 1)
        #expect(destinations[0].name == "iPhone Air")
        #expect(destinations[0].platform == "iOS Simulator")
        #expect(destinations[0].osVersion == "26.4")
    }

    /// The bundle's directory name comes from an uploaded archive, so it can
    /// hold quotes and command substitutions. Xcode tools must receive it as a
    /// plain argument: nothing in the name may run, and the bundle must still
    /// parse.
    @Test
    func parse_doesNotRunCommandsFromTheBundleName() async throws {
        let zipPath = try fixtureZipPath("test-with-arguments.xcresult")
        let marker = "xcresult-bundle-name-\(UUID().uuidString)"
        let markerPath = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(marker).path
        defer { try? FileManager.default.removeItem(atPath: markerPath) }

        let summary = try await fileSystem.runInTemporaryDirectory(prefix: "xcresult-parser-tests") { workDir in
            try await fileSystem.unzip(zipPath, to: workDir)
            let xcresult = workDir.appending(component: "x'$(touch \(marker))'`touch \(marker)`.xcresult")
            try await fileSystem.move(from: workDir.appending(component: "test-with-arguments.xcresult"), to: xcresult)
            let attachmentsDirectory = workDir.appending(component: "attachments")
            try await fileSystem.makeDirectory(at: attachmentsDirectory)

            let summary: Result<TestSummary?, any Error>
            do {
                summary = .success(
                    try await parser.parse(path: xcresult, rootDirectory: workDir, attachmentsDirectory: attachmentsDirectory)
                )
            } catch {
                summary = .failure(error)
            }
            #expect(!FileManager.default.fileExists(atPath: markerPath), "the bundle name ran as a shell command")
            #expect(
                try exportedManifests(in: attachmentsDirectory).count == 1,
                "attachments were not exported"
            )
            return try #require(try summary.get())
        }

        #expect(!summary.testCases.isEmpty)
        #expect(summary.runDestinations.count == 1)
    }

    @Test
    func parse_extractsAttachmentsUnderTheAttachmentsDirectory() async throws {
        let zipPath = try fixtureZipPath("test-with-arguments.xcresult")

        try await fileSystem.runInTemporaryDirectory(prefix: "xcresult-parser-tests") { workDir in
            try await fileSystem.unzip(zipPath, to: workDir)
            let xcresult = workDir.appending(component: "test-with-arguments.xcresult")
            let attachmentsDirectory = workDir.appending(component: "attachments")
            try await fileSystem.makeDirectory(at: attachmentsDirectory)

            _ = try await parser.parse(path: xcresult, rootDirectory: workDir, attachmentsDirectory: attachmentsDirectory)

            // Exported attachments must live under the caller-owned
            // attachments dir so its wholesale cleanup reclaims them.
            #expect(try exportedManifests(in: attachmentsDirectory).count == 1)
        }
    }

    /// An uploaded archive can hold an `xcresult-attachments` directory beside the bundle, with a
    /// manifest of its own. `xcresulttool` refuses to replace an existing `manifest.json`, so
    /// exporting there would leave the uploader naming the files the server reads and stores.
    @Test
    func parse_ignoresAnAttachmentManifestPlantedBesideTheBundle() async throws {
        let zipPath = try fixtureZipPath("test-with-arguments.xcresult")

        try await fileSystem.runInTemporaryDirectory(prefix: "xcresult-parser-tests") { workDir in
            try await fileSystem.writeText("secret", at: workDir.appending(component: "outside.txt"))
            let jobDirectory = workDir.appending(component: "job")
            let planted = jobDirectory.appending(component: "xcresult-attachments")
            try await fileSystem.makeDirectory(at: planted)
            try await fileSystem.unzip(zipPath, to: jobDirectory)
            try await fileSystem.writeText("planted", at: planted.appending(component: "inside.txt"))
            try await fileSystem.writeText(
                """
                [{"testIdentifier": "AppTests/example()", "attachments": [
                  {"exportedFileName": "../../outside.txt", "suggestedHumanReadableName": "a.txt"},
                  {"exportedFileName": "inside.txt", "suggestedHumanReadableName": "b.txt"}
                ]}]
                """,
                at: planted.appending(component: "manifest.json")
            )

            let summary = try #require(try await parser.parse(
                path: jobDirectory.appending(component: "test-with-arguments.xcresult"),
                rootDirectory: jobDirectory,
                attachmentsDirectory: jobDirectory
            ))

            #expect(summary.testCases.contains { $0.testSuite == "AppTests" && $0.name == "example()" })
            #expect(summary.testCases.flatMap(\.attachments).map(\.filePath.pathString) == [])
        }
    }

    /// The names in the manifest derive from the uploaded bundle, so only a regular file directly
    /// inside the export directory is an attachment, whatever the manifest says.
    @Test
    func parse_keepsOnlyAttachmentsInsideTheExportDirectory() async throws {
        let testResults = """
        {"devices": [], "testPlanConfigurations": [], "testNodes": [
          {"nodeType": "Unit test bundle", "name": "AppTests", "children": [
            {"nodeType": "Test Suite", "name": "Suite", "children": [
              {"nodeType": "Test Case", "name": "example()", "nodeIdentifier": "Suite/example()", "result": "Failed"}
            ]}
          ]}
        ]}
        """

        try await fileSystem.runInTemporaryDirectory(prefix: "xcresult-parser-tests") { workDir in
            let outside = workDir.appending(component: "outside.ips")
            let crashReport = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Fixtures/crash-report.ips")
            try FileManager.default.copyItem(at: crashReport, to: URL(fileURLWithPath: outside.pathString))
            let jobDirectory = workDir.appending(component: "job")
            try await fileSystem.makeDirectory(at: jobDirectory)
            let sipsPaths = OSAllocatedUnfairLock<[String]>(initialState: [])

            let parser = XCResultParser(execute: { arguments in
                if arguments.first == "/usr/bin/sips" {
                    sipsPaths.withLock { $0.append(arguments.last ?? "") }
                } else if arguments.contains("export"), let output = arguments.last {
                    let directory = URL(fileURLWithPath: output)
                    try Data("log".utf8).write(to: directory.appendingPathComponent("kept.txt"))
                    try Data("png".utf8).write(to: directory.appendingPathComponent("kept (1).PNG"))
                    try FileManager.default.copyItem(at: crashReport, to: directory.appendingPathComponent("kept.ips"))
                    try FileManager.default.createDirectory(
                        at: directory.appendingPathComponent("folder"), withIntermediateDirectories: false
                    )
                    for nested in ["folder/nested.txt", "folder/\u{301}nested.txt"] {
                        #expect(FileManager.default.createFile(atPath: "\(output)/\(nested)", contents: Data("nested".utf8)))
                    }
                    try FileManager.default.createSymbolicLink(
                        atPath: directory.appendingPathComponent("link.ips").path, withDestinationPath: outside.pathString
                    )
                    let names = [
                        "../../outside.ips", outside.pathString, "link.ips", "folder", "folder/nested.txt",
                        "folder/\u{301}nested.txt",
                        "..", ".", "", "../../outside.png", "kept.txt", "kept (1).PNG", "kept.ips",
                    ]
                    let attachments = names.map { ["exportedFileName": $0, "isAssociatedWithFailure": true] as [String: Any] }
                    let manifest: [[String: Any]] = [["testIdentifier": "Suite/example()", "attachments": attachments]]
                    try JSONSerialization.data(withJSONObject: manifest)
                        .write(to: directory.appendingPathComponent("manifest.json"))
                }
                return XCResultToolOutput(
                    standardOutput: arguments.contains("test-results") ? testResults : "", standardError: "", succeeded: true
                )
            })
            // Present so that a parser following the name would convert it in place.
            try await fileSystem.writeText("png", at: workDir.appending(component: "outside.png"))

            let summary = try #require(try await parser.parse(
                path: jobDirectory.appending(component: "App.xcresult"),
                rootDirectory: jobDirectory,
                attachmentsDirectory: jobDirectory
            ))

            let testCase = try #require(summary.testCases.first)
            #expect(testCase.attachments.map(\.fileName) == ["kept.txt", "kept (1).PNG", "kept.ips"])
            #expect(testCase.crashReport?.filePath == testCase.attachments.last?.filePath)
            #expect(sipsPaths.withLock { $0 } == [testCase.attachments[1].filePath.pathString])
        }
    }

    @Test
    func parse_treatsAnAbsentActionLogAsEmptyInsteadOfFailing() async throws {
        // An aborted or test-less run uploads an xcresult with zero test nodes
        // and no action log: `xcresulttool get log --type action` prints "No
        // action log available" and writes nothing. Decoding that empty output
        // used to throw the opaque "The data couldn't be read because it isn't
        // in the correct format.", failing processing for the whole run. The
        // action log is auxiliary, so its absence must not abort the parse.
        let emptyTestResults = """
        {"devices": [], "testNodes": [], "testPlanConfigurations": []}
        """
        let parser = XCResultParser(
            execute: RoutingXCResultToolStub(testResultsJSON: emptyTestResults, actionLogJSON: "").callAsFunction
        )

        let summary = try await parser.parse(path: try AbsolutePath(validating: "/tmp/empty.xcresult"), rootDirectory: nil)

        let resolved = try #require(summary)
        #expect(resolved.testModules.isEmpty)
    }

    @Test
    func parseTestStatuses_derivesModuleNameForUITestBundlesNotJustUnitTestBundles() async throws {
        // xcresulttool reports unit test bundles as "Unit test bundle" and UI
        // test bundles as "UI test bundle". When the module isn't derived, the
        // server stores it as "Unknown", which breaks quarantine `-skip-testing`
        // matching so the test keeps running. Both bundle kinds must resolve to
        // their bundle name.
        let json = """
        {
          "testNodes": [
            {
              "nodeType": "Test Plan",
              "name": "AppTests",
              "children": [
                {
                  "nodeType": "Unit test bundle",
                  "name": "AppUnitTests",
                  "children": [
                    {
                      "nodeType": "Test Suite",
                      "name": "CalculatorTests",
                      "children": [
                        {
                          "nodeType": "Test Case",
                          "name": "testUnitExample()",
                          "nodeIdentifier": "CalculatorTests/testUnitExample()",
                          "result": "Passed"
                        }
                      ]
                    }
                  ]
                },
                {
                  "nodeType": "UI test bundle",
                  "name": "AppUITests",
                  "children": [
                    {
                      "nodeType": "Test Suite",
                      "name": "OnboardingFlowTests",
                      "children": [
                        {
                          "nodeType": "Test Case",
                          "name": "testUIExample()",
                          "nodeIdentifier": "OnboardingFlowTests/testUIExample()",
                          "result": "Passed"
                        }
                      ]
                    }
                  ]
                }
              ]
            }
          ]
        }
        """
        let parser = XCResultParser(execute: XCResultToolStub(testResultsJSON: json).callAsFunction)

        let statuses = try await parser.parseTestStatuses(path: try AbsolutePath(validating: "/tmp/app.xcresult"))

        let uiTest = try #require(statuses.testCases.first { $0.name == "testUIExample()" })
        #expect(uiTest.module == "AppUITests")
        let unitTest = try #require(statuses.testCases.first { $0.name == "testUnitExample()" })
        #expect(unitTest.module == "AppUnitTests")
    }

    /// The node identifiers xcodebuild writes for Swift Testing suites nested in a type, in an
    /// extension of one and in an enum namespace.
    private static let nestedSwiftTestingSuitesJSON = """
    {
      "testNodes": [
        {
          "nodeType": "Test Plan",
          "name": "LibTests",
          "children": [
            {
              "nodeType": "Unit test bundle",
              "name": "LibTests",
              "result": "Passed",
              "children": [
                {
                  "nodeType": "Test Suite",
                  "name": "Outer",
                  "result": "Passed",
                  "children": [
                    {
                      "nodeType": "Test Suite",
                      "name": "Inner",
                      "result": "Passed",
                      "durationInSeconds": 0.5,
                      "children": [
                        {"nodeType": "Test Case", "name": "b()", "nodeIdentifier": "Outer/Inner/b()", "result": "Passed"}
                      ]
                    },
                    {
                      "nodeType": "Test Suite",
                      "name": "Ext",
                      "result": "Passed",
                      "children": [
                        {"nodeType": "Test Case", "name": "k()", "nodeIdentifier": "Outer/Ext/k()", "result": "Passed"}
                      ]
                    }
                  ]
                },
                {
                  "nodeType": "Test Suite",
                  "name": "Namespace",
                  "result": "Passed",
                  "children": [
                    {
                      "nodeType": "Test Suite",
                      "name": "Spaced",
                      "result": "Passed",
                      "children": [
                        {"nodeType": "Test Case", "name": "j()", "nodeIdentifier": "Namespace/Spaced/j()", "result": "Passed"}
                      ]
                    }
                  ]
                },
                {
                  "nodeType": "Test Suite",
                  "name": "Top",
                  "result": "Passed",
                  "children": [
                    {"nodeType": "Test Case", "name": "a()", "nodeIdentifier": "Top/a()", "result": "Passed"}
                  ]
                }
              ]
            }
          ]
        }
      ]
    }
    """

    @Test
    func parse_keepsTheWholeSuitePathOfNestedSwiftTestingSuites() async throws {
        // xcodebuild only honors `-skip-testing:LibTests/Outer/Inner/b()` for a nested suite;
        // `LibTests/Inner/b()` matches nothing, so a quarantined test recorded under `Inner` kept running.
        let parser = XCResultParser(
            execute: RoutingXCResultToolStub(
                testResultsJSON: Self.nestedSwiftTestingSuitesJSON,
                actionLogJSON: ""
            ).callAsFunction
        )

        let summary = try #require(
            try await parser.parse(path: try AbsolutePath(validating: "/tmp/nested.xcresult"), rootDirectory: nil)
        )

        let module = try #require(summary.testModules.first)
        let suitesByTest = Dictionary(uniqueKeysWithValues: module.testCases.map { ($0.name, $0.testSuite) })
        #expect(suitesByTest == ["b()": "Outer/Inner", "k()": "Outer/Ext", "j()": "Namespace/Spaced", "a()": "Top"])
        let inner = try #require(module.testSuites.first { $0.name == "Outer/Inner" })
        #expect(inner.duration == 500)
    }

    @Test
    func parseTestStatuses_keepsTheWholeSuitePathOfNestedSwiftTestingSuites() async throws {
        let parser = XCResultParser(
            execute: XCResultToolStub(testResultsJSON: Self.nestedSwiftTestingSuitesJSON).callAsFunction
        )

        let statuses = try await parser.parseTestStatuses(path: try AbsolutePath(validating: "/tmp/nested.xcresult"))

        let suitesByTest = Dictionary(uniqueKeysWithValues: statuses.testCases.map { ($0.name, $0.testSuite) })
        #expect(suitesByTest == ["b()": "Outer/Inner", "k()": "Outer/Ext", "j()": "Namespace/Spaced", "a()": "Top"])
    }

    @Test
    func parse_doesNotExportAttachmentsIntoRootDirectoryWhenNoAttachmentsDirectoryGiven() async throws {
        // rootDirectory is the caller's *source* root (the user's project
        // for CLI callers) and is read-only. Without an explicit
        // attachments directory, attachments must NOT be dropped into it —
        // they go to a temp dir instead.
        let zipPath = try fixtureZipPath("test-with-arguments.xcresult")

        try await fileSystem.runInTemporaryDirectory(prefix: "xcresult-parser-tests") { workDir in
            try await fileSystem.unzip(zipPath, to: workDir)
            let xcresult = workDir.appending(component: "test-with-arguments.xcresult")
            let projectRoot = workDir.appending(component: "project")
            try await fileSystem.makeDirectory(at: projectRoot)

            _ = try await parser.parse(path: xcresult, rootDirectory: projectRoot)

            #expect(try FileManager.default.contentsOfDirectory(atPath: projectRoot.pathString) == [])
        }
    }

    @Test
    func parse_liftsXctestRunnerErrorsOutOfTestCasesIntoErrors() async throws {
        // xctest emits a synthetic "xctest (<pid>) encountered an error" case
        // when a whole target fails to load/launch. These must not become test
        // cases (they'd inflate counts, create unbounded per-pid rows, and fire
        // webhooks). They're lifted into `errors`, keyed by target and deduped,
        // the run is marked failed, and real test cases are untouched.
        let json = """
        {
          "testNodes": [
            {
              "nodeType": "Test Plan",
              "name": "AppTests",
              "children": [
                {
                  "nodeType": "Unit test bundle",
                  "name": "AboutUserTests",
                  "children": [
                    {
                      "nodeType": "Test Case",
                      "name": "xctest (67445) encountered an error",
                      "nodeIdentifier": "xctest (67445) encountered an error",
                      "result": "Failed",
                      "children": [
                        {
                          "nodeType": "Failure Message",
                          "name": "Failed to create a bundle instance representing '.../AboutUserTests.xctest'. Check that the bundle exists on disk."
                        }
                      ]
                    },
                    {
                      "nodeType": "Test Case",
                      "name": "xctest (99999) encountered an error",
                      "nodeIdentifier": "xctest (99999) encountered an error",
                      "result": "Failed",
                      "children": [
                        {
                          "nodeType": "Failure Message",
                          "name": "Failed to create a bundle instance representing '.../AboutUserTests.xctest'. Check that the bundle exists on disk."
                        }
                      ]
                    }
                  ]
                },
                {
                  "nodeType": "Unit test bundle",
                  "name": "CalculatorTests",
                  "children": [
                    {
                      "nodeType": "Test Case",
                      "name": "testRealExample()",
                      "nodeIdentifier": "CalculatorTests/testRealExample()",
                      "result": "Passed"
                    }
                  ]
                }
              ]
            }
          ]
        }
        """
        let parser = XCResultParser(
            execute: RoutingXCResultToolStub(testResultsJSON: json, actionLogJSON: "").callAsFunction
        )

        let summary = try #require(
            try await parser.parse(path: try AbsolutePath(validating: "/tmp/app.xcresult"), rootDirectory: nil)
        )

        // The two per-pid runner errors dedup to one, keyed by target.
        #expect(summary.errors.count == 1)
        #expect(summary.errors.first?.target == "AboutUserTests")
        #expect(summary.errors.first?.message.contains("Failed to create a bundle instance") == true)

        // They are not test cases; only the real test survives.
        let names = summary.testCases.map(\.name)
        #expect(names == ["testRealExample()"])
        #expect(!names.contains { $0.contains("encountered an error") })

        // Errors mark the run failed even though no real test failed.
        #expect(summary.status == .failed)
    }

    @Test
    func parse_liftsRunnerErrorsRegardlessOfPrefix_andKeepsRealTestsNamedSimilarly() async throws {
        // The runner-process name is only "xctest" for unit tests. For UI tests
        // it's the app/UI-runner target (varies per project), it sometimes has no
        // pid, and Xcode also emits a generic "The test runner encountered an
        // error". All are lifted structurally (nodeIdentifier == name plus a
        // Failure Message child), regardless of the prefix. A real test whose
        // display name merely ends this way, but which carries a real
        // "Suite/method" identifier, must survive as a test case.
        let json = """
        {
          "testNodes": [
            {
              "nodeType": "Test Plan",
              "name": "AppTests",
              "children": [
                {
                  "nodeType": "UI test bundle",
                  "name": "AppUITests",
                  "children": [
                    {
                      "nodeType": "Test Case",
                      "name": "UITestTarget (4242) encountered an error",
                      "nodeIdentifier": "UITestTarget (4242) encountered an error",
                      "result": "Failed",
                      "children": [
                        { "nodeType": "Failure Message", "name": "AppUITests-Runner failed to launch." }
                      ]
                    },
                    {
                      "nodeType": "Test Case",
                      "name": "EMAUITests-Runner (99) encountered an error",
                      "nodeIdentifier": "EMAUITests-Runner (99) encountered an error",
                      "result": "Failed",
                      "children": [
                        { "nodeType": "Failure Message", "name": "The UI test runner failed to launch." }
                      ]
                    }
                  ]
                },
                {
                  "nodeType": "Unit test bundle",
                  "name": "SnapshotTests",
                  "children": [
                    {
                      "nodeType": "Test Case",
                      "name": "SnapshotTestHost encountered an error",
                      "nodeIdentifier": "SnapshotTestHost encountered an error",
                      "result": "Failed",
                      "children": [
                        { "nodeType": "Failure Message", "name": "Failed to create a bundle instance." }
                      ]
                    },
                    {
                      "nodeType": "Test Case",
                      "name": "The test runner encountered an error",
                      "nodeIdentifier": "The test runner encountered an error",
                      "result": "Failed",
                      "children": [
                        { "nodeType": "Failure Message", "name": "The test runner encountered an error." }
                      ]
                    }
                  ]
                },
                {
                  "nodeType": "Unit test bundle",
                  "name": "RealTests",
                  "children": [
                    {
                      "nodeType": "Test Case",
                      "name": "the server encountered an error",
                      "nodeIdentifier": "RealTests/theServerErrorIsSurfaced()",
                      "result": "Passed"
                    }
                  ]
                }
              ]
            }
          ]
        }
        """
        let parser = XCResultParser(
            execute: RoutingXCResultToolStub(testResultsJSON: json, actionLogJSON: "").callAsFunction
        )

        let summary = try #require(
            try await parser.parse(path: try AbsolutePath(validating: "/tmp/app.xcresult"), rootDirectory: nil)
        )

        // All four runner errors are lifted — an app/UI-runner target, an exotic
        // single-token prefix, a no-pid form, and Xcode's generic string — keyed
        // by their bundle target.
        let lifted = Set(summary.errors.map { "\($0.target ?? "")|\($0.message)" })
        #expect(lifted == [
            "AppUITests|AppUITests-Runner failed to launch.",
            "AppUITests|The UI test runner failed to launch.",
            "SnapshotTests|Failed to create a bundle instance.",
            "SnapshotTests|The test runner encountered an error.",
        ])

        // The real test whose display name ends the same way, but which has a
        // real "Suite/method" identifier, is kept and no runner error leaked in.
        #expect(summary.testCases.map(\.name) == ["the server encountered an error"])

        #expect(summary.status == .failed)
    }

    @Test
    func parse_liftsUnattributedSwiftTestingIssuesIntoErrorsWithoutFailingTheRun() async throws {
        // Swift Testing issues recorded when no test is running (a leaked task,
        // a callback that outlives its test) land in a synthetic
        // "Issues recorded without an associated test or suite" case. xcodebuild
        // gates on tests and this belongs to none, so it exits 0; the node must
        // not become a test case nor drag the run red, or the dashboard shows a
        // failed run for a green CI job. The issues are kept as target-keyed
        // errors, deduped across the repetitions that re-record them.
        let json = """
        {
          "testNodes": [
            {
              "nodeType": "Test Plan",
              "name": "UnitTestSuite",
              "children": [
                {
                  "nodeType": "Unit test bundle",
                  "name": "ChatTests",
                  "children": [
                    {
                      "nodeType": "Test Case",
                      "name": "Issues recorded without an associated test or suite",
                      "result": "Failed",
                      "children": [
                        {
                          "nodeType": "Failure Message",
                          "name": "ChatTests.swift:107: response.0.contains { $0.numberOfNewMessages == 0 }"
                        },
                        {
                          "nodeType": "Failure Message",
                          "name": "ChatTests.swift:107: response.0.contains { $0.numberOfNewMessages == 0 }"
                        },
                        {
                          "nodeType": "Failure Message",
                          "name": "ChatTests.swift:153: response.0.contains { $0.numberOfNewMessages == 1 }"
                        }
                      ]
                    },
                    {
                      "nodeType": "Test Case",
                      "name": "sendsMessage()",
                      "nodeIdentifier": "ChatTests/sendsMessage()",
                      "result": "Passed"
                    }
                  ]
                }
              ]
            }
          ]
        }
        """
        let parser = XCResultParser(
            execute: RoutingXCResultToolStub(testResultsJSON: json, actionLogJSON: "").callAsFunction
        )

        let summary = try #require(
            try await parser.parse(path: try AbsolutePath(validating: "/tmp/app.xcresult"), rootDirectory: nil)
        )

        let lifted = Set(summary.errors.map { "\($0.target ?? "")|\($0.message)" })
        #expect(lifted == [
            "ChatTests|Issue recorded without an associated test: ChatTests.swift:107: response.0.contains { $0.numberOfNewMessages == 0 }",
            "ChatTests|Issue recorded without an associated test: ChatTests.swift:153: response.0.contains { $0.numberOfNewMessages == 1 }",
        ])

        #expect(summary.testCases.map(\.name) == ["sendsMessage()"])

        // Unlike a runner error, these do not fail the run: xcodebuild exited 0.
        #expect(summary.status == .passed)
    }

    @Test
    func parse_keepsRealTestNamedLikeTheUnattributedIssuesNode() async throws {
        // A real Swift Testing case can be displayed with that exact name; it
        // carries a "Suite/method" identifier, so it stays a test case and still
        // fails the run.
        let json = """
        {
          "testNodes": [
            {
              "nodeType": "Test Plan",
              "name": "UnitTestSuite",
              "children": [
                {
                  "nodeType": "Unit test bundle",
                  "name": "ReporterTests",
                  "children": [
                    {
                      "nodeType": "Test Case",
                      "name": "Issues recorded without an associated test or suite",
                      "nodeIdentifier": "ReporterTests/issuesRecordedWithoutATest()",
                      "result": "Failed",
                      "children": [
                        { "nodeType": "Failure Message", "name": "Reporter.swift:12: Expectation failed" }
                      ]
                    }
                  ]
                }
              ]
            }
          ]
        }
        """
        let parser = XCResultParser(
            execute: RoutingXCResultToolStub(testResultsJSON: json, actionLogJSON: "").callAsFunction
        )

        let summary = try #require(
            try await parser.parse(path: try AbsolutePath(validating: "/tmp/app.xcresult"), rootDirectory: nil)
        )

        #expect(summary.errors.isEmpty)
        #expect(summary.testCases.map(\.name) == ["Issues recorded without an associated test or suite"])
        #expect(summary.status == .failed)
    }

    /// The shape Xcode 27 writes for a parameterized Swift Testing test whose arguments failed once
    /// and passed on retry under `-retry-tests-on-failure`: xcodebuild exits 0, but the argument and
    /// test case nodes still say "Failed".
    private func parameterizedTestJSON(
        firstAttemptName: String,
        secondAttemptName: String,
        argumentDetails: String
    ) -> String {
        """
        {
          "testNodes": [
            {
              "nodeType": "Test Plan",
              "name": "UnitTestSuite",
              "children": [
                {
                  "nodeType": "Unit test bundle",
                  "name": "ListingTests",
                  "children": [
                    {
                      "nodeType": "Test Case",
                      "name": "measurements(asset:)",
                      "nodeIdentifier": "MeasurementsTests/measurements(asset:)",
                      "result": "Failed",
                      "children": [
                        {
                          "nodeType": "Arguments",
                          "name": ".shirts",
                          "result": "Failed",
                          "details": "\(argumentDetails)",
                          "children": [
                            {
                              "nodeType": "Repetition",
                              "name": "\(firstAttemptName)",
                              "nodeIdentifier": "1",
                              "result": "Failed",
                              "children": [
                                { "nodeType": "Failure Message", "name": "Snapshot does not match reference." }
                              ]
                            },
                            {
                              "nodeType": "Repetition",
                              "name": "\(secondAttemptName)",
                              "nodeIdentifier": "2",
                              "result": "Passed"
                            }
                          ]
                        },
                        {
                          "nodeType": "Arguments",
                          "name": ".dresses",
                          "result": "Passed",
                          "children": [
                            { "nodeType": "Repetition", "name": "\(firstAttemptName)", "nodeIdentifier": "1", "result": "Passed" }
                          ]
                        }
                      ]
                    }
                  ]
                }
              ]
            }
          ]
        }
        """
    }

    @Test
    func parse_passesParameterizedTestWhoseFailedArgumentPassedOnRetry() async throws {
        let json = parameterizedTestJSON(
            firstAttemptName: "First Run",
            secondAttemptName: "Retry 1",
            argumentDetails: "Failed after 2 retry"
        )
        let parser = XCResultParser(
            execute: RoutingXCResultToolStub(testResultsJSON: json, actionLogJSON: "").callAsFunction
        )

        let summary = try #require(
            try await parser.parse(path: try AbsolutePath(validating: "/tmp/app.xcresult"), rootDirectory: nil)
        )

        let testCase = try #require(summary.testCases.first)
        #expect(testCase.status == .passed)
        #expect(testCase.arguments.map(\.status) == [.passed, .passed])
        #expect(testCase.arguments.first?.failures.map(\.message) == ["Snapshot does not match reference."])
        #expect(testCase.repetitions.map(\.status) == [.failed, .passed])
        #expect(summary.status == .passed)
    }

    @Test
    func parse_failsParameterizedTestWithAFailedIteration() async throws {
        let json = parameterizedTestJSON(
            firstAttemptName: "Repetition 1",
            secondAttemptName: "Repetition 2",
            argumentDetails: "1/2 (50%) passed, 1/2 (50%) failed"
        )
        let parser = XCResultParser(
            execute: RoutingXCResultToolStub(testResultsJSON: json, actionLogJSON: "").callAsFunction
        )

        let summary = try #require(
            try await parser.parse(path: try AbsolutePath(validating: "/tmp/app.xcresult"), rootDirectory: nil)
        )

        let testCase = try #require(summary.testCases.first)
        #expect(testCase.status == .failed)
        #expect(testCase.arguments.map(\.status) == [.failed, .passed])
        #expect(summary.status == .failed)
    }

    @Test
    func parseTestStatuses_passesParameterizedTestWhoseFailedArgumentPassedOnRetry() async throws {
        let json = parameterizedTestJSON(
            firstAttemptName: "First Run",
            secondAttemptName: "Retry 1",
            argumentDetails: "Failed after 2 retry"
        )
        let parser = XCResultParser(execute: XCResultToolStub(testResultsJSON: json).callAsFunction)

        let statuses = try await parser.parseTestStatuses(path: try AbsolutePath(validating: "/tmp/app.xcresult"))

        #expect(statuses.testCases.map(\.status) == [.passed])
        #expect(statuses.passingModuleNames() == ["ListingTests"])
    }

    /// The shape Xcode 27 writes when TestCoverageAttribution's skip list cancels a parameterized
    /// Swift Testing test: the test case and every argument are "Skipped".
    @Test
    func parse_skipsParameterizedTestOnlyWhenEveryArgumentWasSkipped() async throws {
        let json = """
        {
          "testNodes": [
            {
              "nodeType": "Unit test bundle",
              "name": "ListingTests",
              "children": [
                {
                  "nodeType": "Test Case",
                  "name": "listed(value:)",
                  "nodeIdentifier": "ListingTests/listed(value:)",
                  "result": "Skipped",
                  "children": [
                    { "nodeType": "Arguments", "name": "1", "result": "Skipped" },
                    { "nodeType": "Arguments", "name": "2", "result": "Skipped" }
                  ]
                },
                {
                  "nodeType": "Test Case",
                  "name": "partly(value:)",
                  "nodeIdentifier": "ListingTests/partly(value:)",
                  "result": "Passed",
                  "children": [
                    { "nodeType": "Arguments", "name": "1", "result": "Skipped" },
                    { "nodeType": "Arguments", "name": "2", "result": "Passed" }
                  ]
                }
              ]
            }
          ]
        }
        """
        let parser = XCResultParser(
            execute: RoutingXCResultToolStub(testResultsJSON: json, actionLogJSON: "").callAsFunction
        )

        let summary = try #require(
            try await parser.parse(path: try AbsolutePath(validating: "/tmp/app.xcresult"), rootDirectory: nil)
        )
        let statuses = try await parser.parseTestStatuses(path: try AbsolutePath(validating: "/tmp/app.xcresult"))

        #expect(summary.testCases.map(\.status) == [.skipped, .passed])
        #expect(statuses.testCases.map(\.status) == [.skipped, .passed])
    }

    /// Cancellation signals only the direct child, so the parser must start
    /// Xcode tools directly: through a shell it would signal the shell and
    /// leave the tool running. The bundle path must also reach the tool as its
    /// own argument, never inside a command string.
    @Test
    func toolsRunWithoutAShellAndGetTheBundlePathAsAnArgument() async throws {
        let runner = RecordingXCResultToolStub(testResultsJSON: #"{"testNodes": []}"#)
        let parser = XCResultParser(execute: runner.callAsFunction)
        let path = try AbsolutePath(validating: "/tmp/a 'b' $(c).xcresult")

        _ = try? await parser.parse(path: path, rootDirectory: nil)

        let commands = runner.commands.withLock { $0 }.filter { $0.contains("xcresulttool") }
        // test results, action log and attachments export
        #expect(commands.count == 3)
        for command in commands {
            #expect(command.first == "/usr/bin/xcrun", "not started directly: \(command)")
            let pathIndex = try #require(command.firstIndex(of: "--path"), "no --path in \(command)")
            #expect(command[command.index(after: pathIndex)] == path.pathString)
        }
    }

    /// Guards the mechanism itself rather than the spelling: cancelling the
    /// task must leave no descendant behind.
    @Test
    func cancellingACommandTerminatesItsRealChildProcess() async throws {
        // Unique enough to identify this test's process in the table.
        let marker = "774411"
        defer { _ = runToCompletion("/usr/bin/pkill", ["-f", "sleep \(marker)"]) }

        let task = Task {
            _ = try await executeXCResultTool(["/bin/sh", "-c", "exec /bin/sleep \(marker)"])
        }

        try await waitFor("the child to start") { processExists(marker) }
        task.cancel()
        try await waitFor("the child to be terminated") { !processExists(marker) }
    }

    @Test
    func executeXCResultToolCapturesOutputLargerThanTenMegabytes() async throws {
        let output = try await executeXCResultTool([
            "/bin/sh", "-c", "yes x | head -c 10485761",
        ])

        #expect(output.succeeded)
        let expectedOutputSize = 10 * 1024 * 1024 + 1
        #expect(output.standardOutput.utf8.count == expectedOutputSize)
    }

    @Test
    func failedXCResultToolOutputThrowsWhenSuccessIsRequired() {
        let output = XCResultToolOutput(standardOutput: "", standardError: "tool failed", succeeded: false)

        do {
            try output.requireSuccess(for: ["xcresulttool", "get", "log"])
            Issue.record("Expected the command to fail.")
        } catch let error as XCResultToolError {
            #expect(error.localizedDescription.contains("tool failed"))
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }
}

private func runToCompletion(_ executable: String, _ arguments: [String]) -> Int32 {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    do {
        try process.run()
    } catch {
        return -1
    }
    process.waitUntilExit()
    return process.terminationStatus
}

private func processExists(_ marker: String) -> Bool {
    runToCompletion("/usr/bin/pgrep", ["-f", "sleep \(marker)"]) == 0
}

/// Polls rather than sleeping a fixed interval, so the test is neither slow
/// when the transition is fast nor flaky when the machine is loaded.
private func waitFor(_ description: String, _ condition: @Sendable () -> Bool) async throws {
    for _ in 0 ..< 100 {
        if condition() { return }
        try await Task.sleep(for: .milliseconds(100))
    }
    Issue.record("Timed out waiting for \(description)")
}
