import Foundation
import Synchronization
import TuistProcess

struct CargoTestBuildProgress {
    private var pending = Data()
    private var stopped = false
    private var candidate: Date?
    private(set) var finished: Date?
    var canReportFailure: Bool { !stopped }

    func completion(succeeded: Bool) -> Date? {
        if let finished { return finished }
        return succeeded && !stopped ? candidate : nil
    }

    mutating func receive(_ bytes: [UInt8], at date: Date) {
        guard !stopped else { return }
        for byte in bytes {
            if byte == 10 {
                guard let decoded = String(data: pending, encoding: .utf8) else { stopped = true; return }
                let line = decoded
                    .replacingOccurrences(of: "\u{1B}\\[[0-9;]*m", with: "", options: .regularExpression)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                pending.removeAll(keepingCapacity: true)
                if line == "--- stdout" || line == "--- stderr" {
                    stopped = true
                    return
                }
                if line.hasPrefix("Running ") || line.hasPrefix("Doc-tests ") {
                    finished = candidate
                    stopped = true
                    return
                }
                if line.range(
                    of: #"^Finished (?:`[^`]+` profile|[a-zA-Z0-9_-]+) \[[^\]]+\] target\(s\) in (?:[0-9]+h )?(?:[0-9]+m )?[0-9]+(?:\.[0-9]+)?s$"#,
                    options: .regularExpression
                ) != nil {
                    candidate = date
                }
            } else {
                guard pending.count < 4096 else { stopped = true; return }
                pending.append(byte)
            }
        }
    }
}

struct CargoTestResult {
    var report: CargoTestReport?
    let buildFinished: Date?
    let finished: Date
    let canReportBuildFailure: Bool
    var ordinaryTestFailure = false
    var shardID: String?
    var shardIndex: Int?
    /// The coverage-based selection the run applied, whose impact run its report names.
    var selection = CargoTestImpact.Decision.none
}

final class CargoTestOutput: Sendable {
    struct State {
        var stdout = Data()
        var stderr = Data()
        var bounded = true
        var build = CargoTestBuildProgress()
    }

    let state = Mutex(State())
    let printsStdout: Bool

    init(printsStdout: Bool = true) { self.printsStdout = printsStdout }

    func discard() {
        state.withLock { state in
            state.bounded = false
            state.stdout.removeAll()
            state.stderr.removeAll()
        }
    }

    func receive(_ event: ProcessEvent) {
        let received = Date()
        let bytes: [UInt8]
        switch event {
        case let .standardOutput(value):
            bytes = value
            if printsStdout { FileHandle.standardOutput.write(Data(value)) }
        case let .standardError(value):
            bytes = value
            FileHandle.standardError.write(Data(value))
        }
        state.withLock { state in
            if case .standardError = event { state.build.receive(bytes, at: received) }
            guard state.bounded else { return }
            guard state.stdout.count + state.stderr.count + bytes.count <= 50_000_000 else {
                state.bounded = false
                state.stdout.removeAll()
                state.stderr.removeAll()
                return
            }
            switch event {
            case .standardOutput: state.stdout.append(contentsOf: bytes)
            case .standardError: state.stderr.append(contentsOf: bytes)
            }
        }
    }
}

/// One of the two Cargo runs of `CargoTestService.executeInPasses`, between Cargo and what the user and the report
/// read: the first pass shows the build, up to the first test binary's heading, and the second everything from it on.
final class CargoTestPass: Sendable {
    let first: Bool
    let output: CargoTestOutput
    private let state = Mutex((pending: Data(), held: Data(), reachedTests: false))

    init(first: Bool, output: CargoTestOutput) {
        self.first = first
        self.output = output
    }

    var reachedTests: Bool { state.withLock { $0.reachedTests } }

    func receive(_ event: ProcessEvent) {
        switch event {
        case .standardOutput:
            // The first pass runs no test; anything it prints before the tests comes from the build.
            if !first || !reachedTests { output.receive(event) }
        case let .standardError(bytes):
            let lines: [Data] = state.withLock { state in
                state.pending.append(contentsOf: bytes)
                var lines: [Data] = []
                while let newline = state.pending.firstIndex(of: 10) {
                    lines.append(Data(state.pending[state.pending.startIndex ... newline]))
                    state.pending.removeSubrange(state.pending.startIndex ... newline)
                }
                return lines
            }
            lines.forEach(line)
        }
    }

    /// The end of the pass: a line Cargo left unterminated, and what the second pass held back when it never reached
    /// a test, such as an error.
    func finish() {
        let (pending, held) = state.withLock { state in
            defer { state.pending = Data(); state.held = Data() }
            return (state.pending, state.reachedTests ? Data() : state.held)
        }
        if !pending.isEmpty { line(pending) }
        if !first, !held.isEmpty, !reachedTests { output.receive(.standardError(Array(held))) }
    }

    private func line(_ data: Data) {
        let text = String(decoding: data, as: UTF8.self)
            .replacingOccurrences(of: "\u{1B}\\[[0-9;]*m", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let heading = text.hasPrefix("Running ") || text.hasPrefix("Doc-tests ")
        let forward: Bool = state.withLock { state in
            if heading { state.reachedTests = true }
            if first { return !state.reachedTests }
            if !state.reachedTests { state.held.append(data) }
            return state.reachedTests
        }
        if forward { output.receive(.standardError(Array(data))) }
    }
}

struct CargoTestService {
    let runner: CommandRunning

    /// Runs Cargo twice through Tuist's test runner (`CargoTestRunner`). The first pass builds and registers every
    /// test binary and every crate's doctests, which the scheduler runs at once; the
    /// second prints the results as Cargo would, in its order, stopping where it would stop and exiting as it would.
    /// A build failure ends the first pass, and with it the run. Also returns when the scheduler started its first
    /// test process.
    func executeInPasses(
        _ context: CargoExecutionContext, session: URL, output: CargoTestOutput
    ) async -> (error: Error?, testsStarted: Date?) {
        let plan = context.environment[CargoTestRunner.planVariable].flatMap { FileManager.default.contents(atPath: $0) }
            .flatMap { try? JSONDecoder().decode(CargoTestRunner.Plan.self, from: $0) }
        let failFast = !context.arguments.prefix(while: { $0 != "--" }).contains("--no-fail-fast")
        let server = CargoTestScheduler.Server(session: session, plan: plan, failFast: failFast)
        let error = await executePasses(context, session: session, output: output, server: server)
        server.stop()
        return (error, server.testsStarted)
    }

    private func executePasses(
        _ context: CargoExecutionContext, session: URL, output: CargoTestOutput, server: CargoTestScheduler.Server
    ) async -> Error? {
        func pass(_ name: String, _ gate: CargoTestPass) async -> Error? {
            var environment = context.environment
            environment[CargoTestRunner.passVariable] = name
            defer { gate.finish() }
            do {
                try await runner.runWithOutputHandler(
                    arguments: CargoProcess.command(context.executable, environment: context.environment) + context.arguments,
                    environment: environment, workingDirectory: context.directory,
                    onIncompleteOutput: { output.discard() },
                    onOutput: { gate.receive($0) }
                )
                return nil
            } catch let CommandError.terminated(code, _, command) {
                return CommandError.terminated(code, stderr: "", command: command)
            } catch {
                return error
            }
        }
        let first = CargoTestPass(first: true, output: output)
        let error = await pass("register", first)
        server.closeIntake()
        #if canImport(Musl)
            // musl's posix_spawn holds its abort lock while it clones, and swift-subprocess (`CommandRunner`) forks
            // with a raw clone that doesn't wait for it: a child forked meanwhile inherits the lock held and hangs
            // in `signal`, which takes it. So the second pass starts once the scheduler has spawned its last test.
            server.waitUntilFinished()
        #endif
        // A quiet Cargo prints no heading before the tests, so the first pass's runner leaves word too.
        let registered = FileManager.default.fileExists(atPath: session.appendingPathComponent("reached").path)
        guard first.reachedTests || (error == nil && registered), !Task.isCancelled else { return error }
        return await pass("replay", CargoTestPass(first: false, output: output))
    }

    static func observes(_ invocation: CargoInvocation, environment: [String: String]) -> Bool {
        guard ["test", "t"].contains(invocation.command ?? ""), invocation.observesBuild,
              environment["RUST_TEST_NOCAPTURE"].map({ $0 == "0" }) ?? true else { return false }
        if ["CARGO_TERM_VERBOSE", "CARGO_TERM_QUIET"].contains(where: {
            environment[$0].map { !["false", "0"].contains($0.lowercased()) } ?? false
        }) { return false }
        let unsupported: Set<String> = [
            "--no-run", "--list", "--nocapture", "--no-capture", "--show-output", "--quiet", "-q", "--verbose", "-v", "--bench",
            "--report-time",
        ]
        let arguments = invocation.arguments
        for (index, argument) in arguments.enumerated() {
            if unsupported
                .contains(argument) ||
                (argument.hasPrefix("-v") && argument.dropFirst().allSatisfy { $0 == "v" }) { return false }
            if argument.hasPrefix("--format="), argument != "--format=pretty" { return false }
            if argument == "--format", arguments.indices.contains(index + 1), arguments[index + 1] != "pretty" { return false }
            if argument.hasPrefix("--message-format") { return false }
        }
        return true
    }

    func execute(_ context: CargoExecutionContext, completed: (CargoTestResult) -> Void) async throws {
        let output = CargoTestOutput()
        var executionError: Error?
        var testsStarted: Date?
        if let session = context.environment[CargoTestRunner.sessionVariable] {
            (executionError, testsStarted) = await executeInPasses(
                context, session: URL(fileURLWithPath: session), output: output
            )
        } else {
            do {
                try await runner.runWithOutputHandler(
                    arguments: CargoProcess.command(context.executable, environment: context.environment) + context.arguments,
                    environment: context.environment, workingDirectory: context.directory,
                    onIncompleteOutput: { output.discard() },
                    onOutput: { output.receive($0) }
                )
            } catch let CommandError.terminated(code, _, command) {
                executionError = CommandError.terminated(code, stderr: "", command: command)
            } catch { executionError = error }
        }
        let finished = Date()
        let captured = output.state.withLock { $0 }
        var report: CargoTestReport?
        if captured.bounded, !Task.isCancelled {
            let metadata = await context.reporting.process.packageMetadata(
                executable: context.executable, arguments: context.arguments,
                directory: context.directory, environment: context.environment
            )
            report = CargoTestReport.read(
                stdout: captured.stdout, stderr: captured.stderr, targets: metadata.map { CargoTestTarget.read(
                    $0,
                    arguments: context.arguments
                ) } ?? [],
                directory: context.directory.pathString
            )
            if let testsStarted {
                report = report?.ran(for: finished.timeIntervalSince(testsStarted))
            }
        }
        let buildFinished = captured.build.completion(
            succeeded: executionError == nil && captured.bounded && captured.stdout.isEmpty
        )
        let diagnostics = captured.bounded ? String(data: captured.stderr, encoding: .utf8) : nil
        let testOutput = captured.bounded ? String(data: captured.stdout, encoding: .utf8) : nil
        let ordinaryTestFailure = diagnostics.map {
            let errors = $0.replacingOccurrences(of: "\u{1B}\\[[0-9;]*m", with: "", options: .regularExpression)
            return errors.components(separatedBy: .newlines).contains {
                $0.hasPrefix("error: test failed, to rerun pass ") || $0.hasPrefix("error: doctest failed, to rerun pass ")
            } && !errors.contains("process didn't exit successfully:")
                && testOutput.map {
                    !$0.contains("Test executable failed (terminated by signal)")
                        && !$0.contains("Test executable failed (signal:")
                } == true
        } ?? false
        completed(CargoTestResult(
            report: report, buildFinished: buildFinished, finished: finished,
            canReportBuildFailure: executionError != nil && !Task.isCancelled && captured.bounded && captured.stdout.isEmpty
                && captured.build.canReportFailure,
            ordinaryTestFailure: ordinaryTestFailure
        ))
        if report == nil, context.environment["TUIST_DEBUG"] == "1" {
            FileHandle.standardError
                .write(Data("Tuist Cargo reporting: no unambiguous, complete libtest report was found.\n".utf8))
        }
        if let executionError { throw executionError }
    }
}
