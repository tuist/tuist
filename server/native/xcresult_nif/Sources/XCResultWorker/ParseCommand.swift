import Foundation
import os
import Path
import XCResultParser

/// Stable error codes for the Elixir consumer; descriptions are only for diagnostics.
struct ParseFailure: Encodable, Sendable {
    let code: String
    let error: String
    let command: [String]?
    let stderr: String?
}

extension ParseFailure {
    init(_ error: any Error) {
        let code: String
        switch error {
        case XCResultToolError.missingObject:
            code = "missing_object"
        case XCResultParserError.timedOut:
            code = "parse_timeout"
        case XCResultToolError.terminated:
            code = "command_failed"
        default:
            code = "parse_failed"
        }

        switch error {
        case let XCResultToolError.missingObject(command, stderr), let XCResultToolError.terminated(command, stderr):
            self.init(code: code, error: error.localizedDescription, command: command, stderr: stderr)
        default:
            self.init(code: code, error: error.localizedDescription, command: nil, stderr: nil)
        }
    }
}

/// Outcome of a parse, handed from its task to the thread that waits for it.
private enum ParseOutcome: Sendable {
    case parsed(TestSummary)
    case failed(ParseFailure)
}

/// Seconds a parse may run before it cancels itself.
private let timeoutSeconds = 600

/// Seconds reading the coverage may run after the tests are parsed. Its own budget, so a slow
/// archive costs the run its coverage rather than its test results.
private let coverageTimeoutSeconds = 300

/// Seconds a cancelled parse is given to unwind before the command gives up on it. Whatever it
/// leaves running, the supervisor kills.
private let cancellationGraceSeconds = 30

/// Parses the bundle and returns the test summary as JSON, or a `ParseFailure`. Attachments and
/// coverage are written into `rootDirectory`, the job's own.
func parseResultBundle(path: String, rootDirectory: String) -> (output: Data, succeeded: Bool) {
    let outcome = OSAllocatedUnfairLock<ParseOutcome?>(initialState: nil)
    let semaphore = DispatchSemaphore(value: 0)

    Task {
        let value: ParseOutcome
        do {
            let bundle = try AbsolutePath(validating: path)
            let root = try AbsolutePath(validating: rootDirectory)
            let coverageParser = XcodeCoverageParser(execute: runTool(_:), executeToFile: runTool(_:to:))
            let parser = XCResultParser(execute: runTool(_:), coverageParser: coverageParser)
            let summary = try await withDeadline(timeoutSeconds, bundle: bundle) {
                try await parser.parse(path: bundle, rootDirectory: root, attachmentsDirectory: root)
            }
            guard var parsed = summary else { throw XCResultParserError.failedToParseOutput(bundle) }
            do {
                // Streamed to a file rather than returned: a large bundle's per-line counts would
                // not fit the BEAM comfortably, and the processor reads the file back in chunks.
                let output = root.appending(component: "tuist_coverage.ndjson")
                let summary = try await withDeadline(coverageTimeoutSeconds, bundle: bundle) {
                    try await parser.parseCoverage(path: bundle, into: output)
                }
                if let summary {
                    parsed.coveragePath = output.pathString
                    parsed.coveragePartial = summary.partial
                    parsed.coverageFileCount = summary.fileCount
                }
            } catch {
                parsed.coverageError = error.localizedDescription
            }
            value = .parsed(parsed)
        } catch {
            value = .failed(ParseFailure(error))
        }
        outcome.withLock { $0 = value }
        semaphore.signal()
    }

    // The deadlines cancel the parse, and their task groups cannot return until that cancellation
    // has been awaited, so reaching this one means a child never honoured it.
    let deadline = DispatchTime.now() + .seconds(timeoutSeconds + coverageTimeoutSeconds + 2 * cancellationGraceSeconds)
    let result = semaphore.wait(timeout: deadline) == .success ? outcome.withLock { $0 } : nil

    let encoder = JSONEncoder()
    do {
        switch result {
        case let .parsed(summary):
            return try (encoder.encode(summary), true)
        case let .failed(failure):
            return try (encoder.encode(failure), false)
        case nil:
            let message = "xcresult parsing timed out after \(timeoutSeconds)s at \(path)"
            return try (encoder.encode(ParseFailure(code: "parse_timeout", error: message, command: nil, stderr: nil)), false)
        }
    } catch {
        return (Data(#"{"code":"parse_failed","error":"the result could not be encoded"}"#.utf8), false)
    }
}

/// Races `work` with a deadline. The group cannot return until every child has been awaited, so
/// work that ran out of time is torn down before the caller sees the error.
private func withDeadline<Value: Sendable>(
    _ seconds: Int,
    bundle: AbsolutePath,
    _ work: @escaping @Sendable () async throws -> Value
) async throws -> Value {
    try await withThrowingTaskGroup(of: Value.self) { group in
        group.addTask { try await work() }
        group.addTask {
            try await Task.sleep(for: .seconds(seconds))
            throw XCResultParserError.timedOut(bundle, seconds: seconds)
        }
        defer { group.cancelAll() }
        guard let value = try await group.next() else { throw XCResultParserError.failedToParseOutput(bundle) }
        return value
    }
}

/// `xcrun` hangs for an account that has never logged in, so the tools it would find are started
/// by their path in the Xcode that `Isolation` selected.
func directCommand(_ arguments: [String], developerDirectory: String?) -> [String] {
    guard let developerDirectory, arguments.count > 1, arguments[0] == "/usr/bin/xcrun" else { return arguments }
    return ["\(developerDirectory)/usr/bin/\(arguments[1])"] + arguments.dropFirst(2)
}

@Sendable private func runTool(_ arguments: [String]) async throws -> XCResultToolOutput {
    try await executeXCResultTool(directCommand(arguments, developerDirectory: ProcessInfo.processInfo.environment["DEVELOPER_DIR"]))
}

@Sendable private func runTool(_ arguments: [String], to output: URL) async throws -> XCResultToolOutput {
    try await executeXCResultTool(
        directCommand(arguments, developerDirectory: ProcessInfo.processInfo.environment["DEVELOPER_DIR"]),
        standardOutputTo: output
    )
}
