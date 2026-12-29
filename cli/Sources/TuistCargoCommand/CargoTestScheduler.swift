import Foundation
import Synchronization
#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif

/// Runs the libtest binaries and doctests of `tuist cargo test` for its runner (`CargoTestRunner`), all at once like nextest
/// rather than one after another like Cargo, on one thread that starts processes and reads their output through
/// pipes. A test whose standard output is a regular file can behave differently from one writing to Cargo's pipe:
/// ripgrep's integration tests run three times slower.
///
/// A binary runs one of two ways. Whole, it runs as Cargo would have started it, one process running its tests on
/// libtest's threads, which is all a run needs when nothing has to be told apart per test. Per test, when the run
/// collects coverage or leaves some of its tests out (`CargoTestRunner.Plan`), it lists the binary's tests and runs
/// each in a process of its own (`<binary> --exact <name>`), as nextest does, and its output is libtest's as the
/// runner composes it. Either way its result is the standard output, standard error and exit status Cargo would
/// have seen.
///
/// Processes take slots from one pool of the CPU count, earlier binaries first. A binary or `RUST_TEST_THREADS`
/// that sets the number of test threads caps the pool at it, so `--test-threads=1` still runs one test at a time
/// across the run.
final class CargoTestScheduler { // swiftlint:disable:this type_body_length
    /// A binary the runner registered: what Cargo started it with.
    struct Spec: Codable, Equatable {
        var key: String
        /// Cargo's order: when its runner started.
        var sequence: UInt64
        var binary: String
        var arguments: [String]
        var environment: [String: String]
        var directory: String
        var module: String
        /// The runner chained before the binary, such as code coverage's recorder.
        var next: [String]
        /// A crate's doctests: `binary` is rustdoc, which always runs whole.
        var doctests = false

        /// The key of a binary started with these arguments in this directory.
        static func key(binary: String, arguments: [String], directory: String) -> String {
            var hash: UInt64 = 0xCBF2_9CE4_8422_2325
            for byte in ([binary] + arguments + [directory]).joined(separator: "\u{0}").utf8 {
                hash = (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01B3
            }
            return String(hash, radix: 16)
        }

        var collectsCoverage: Bool { !(environment[CargoCoverage.directoryVariable] ?? "").isEmpty }

        /// Coverage's recorder, which the scheduler does itself instead of starting a shell for every test.
        var recordsInline: Bool {
            collectsCoverage && next.count == 1 && URL(fileURLWithPath: next[0]).lastPathComponent == CargoCoverage
                .runnerName + CargoProcess.suffix
        }
    }

    enum Status: Equatable {
        case exited(Int32)
        case signalled(Int32)
        /// The scheduler couldn't run it, or a failure before it stopped the run: the runner runs it itself.
        case fallback
    }

    struct Result {
        var stdout = Data()
        var stderr = Data()
        var status: Status
    }

    private enum Kind {
        case whole
        case list(ignored: Bool)
        case probe(String)
        case test(String, ignored: Bool)
        /// Tests that run one after another in one process the test recorder watches (`CargoTestRecorder`).
        case batch([(name: String, ignored: Bool)], ignored: Bool)
    }

    private final class Job {
        let spec: Spec
        let options: CargoTestRunner.Options
        let whole: Bool
        let limit: Int
        let started = Date()
        var running = 0
        var all: [String]?
        var ignored: [String]?
        var selection: CargoTestRunner.Selection?
        var probes: [String: String] = [:]
        var outstanding = 0
        var outcomes: [CargoTestRunner.Outcome] = []
        var stdout = ""
        var stderr = Data()
        var finished = false

        init(spec: Spec, options: CargoTestRunner.Options, whole: Bool, limit: Int) {
            self.spec = spec
            self.options = options
            self.whole = whole
            self.limit = limit
        }

        var printer: CargoTestRunner.Printer {
            CargoTestRunner.Printer(color: options.color == "always")
        }
    }

    private struct Unit {
        let job: Job
        let kind: Kind
    }

    private final class Child {
        #if os(Windows)
            let process: Process
            final class Capture: Sendable {
                let state = Mutex((stdout: Data(), stderr: Data(), open: 2))
            }

            let capture = Capture()

            init(process: Process, unit: Unit, output: Pipe, error: Pipe, started: Date, record: String?) {
                self.process = process
                self.unit = unit
                self.record = record
                self.started = started
                for (pipe, standardOutput) in [(output, true), (error, false)] {
                    let handle = pipe.fileHandleForReading
                    let buffer = capture
                    Thread.detachNewThread {
                        defer { buffer.state.withLock { $0.open -= 1 } }
                        while let bytes = try? handle.read(upToCount: 65536), !bytes.isEmpty {
                            let reading = buffer.state.withLock {
                                guard $0.open > 0 else { return false }
                                if standardOutput { $0.stdout.append(bytes) } else { $0.stderr.append(bytes) }
                                return true
                            }
                            if !reading { break }
                        }
                    }
                }
            }
        #else
            let pid: pid_t
            /// The read end of its standard output pipe; the other descriptor is standard error's.
            let output: Int32
            var descriptors: [Int32]
        #endif
        let unit: Unit
        var stdout = Data()
        var stderr = Data()
        let started: Date
        var status: Int32?
        var exited: Date?
        var discarded = false
        /// The test recorder's record of a batch, without its extension.
        let record: String?

        #if !os(Windows)
            init(pid: pid_t, unit: Unit, output: Int32, error: Int32, started: Date, record: String?) {
                self.pid = pid
                self.unit = unit
                self.record = record
                self.started = started
                self.output = output
                descriptors = [output, error]
            }
        #endif

        func terminate() {
            #if os(Windows)
                if process.isRunning { process.terminate() }
            #else
                kill(pid, SIGKILL)
            #endif
        }
    }

    /// How long a test's output pipes may stay open after it exited, held by a process it left behind, as nextest's
    /// leak timeout.
    static let leakTimeout = 0.1

    private let currentDirectory = FileManager.default.currentDirectoryPath
    private let plan: CargoTestRunner.Plan?
    private let failFast: Bool
    private let deliver: (Spec, Result) -> Void
    private var capacity = ProcessInfo.processInfo.activeProcessorCount
    private var queue: [Unit] = []
    private var children: [Child] = []
    private var jobs: [Job] = []
    /// Under fail-fast, the first binary that failed: Cargo runs none after it.
    private var stoppedAfter: UInt64?
    /// When the first test process started. Binaries run at once, so the time since then is the run's duration,
    /// which the sum of their own times overstates.
    private(set) var firstLaunch: Date?

    init(plan: CargoTestRunner.Plan?, failFast: Bool, deliver: @escaping (Spec, Result) -> Void) {
        self.plan = plan
        self.failFast = failFast
        self.deliver = deliver
    }

    /// Whether the binary runs per test: the run collects coverage, or the plan leaves some of its tests out.
    static func runsPerTest(_ spec: Spec, plan: CargoTestRunner.Plan?) -> Bool {
        guard !spec.doctests else { return false }
        return spec.collectsCoverage || plan.map { plan in
            (plan.quarantined + plan.skipped).contains { $0.module == spec.module }
        } ?? false
    }

    var isIdle: Bool { jobs.allSatisfy(\.finished) && children.isEmpty }

    func add(_ spec: Spec) {
        guard let options = spec.doctests ? CargoTestRunner.Options() : CargoTestRunner.options(spec.arguments) else {
            return deliver(spec, Result(status: .fallback))
        }
        if let stoppedAfter, spec.sequence > stoppedAfter { return deliver(spec, Result(status: .fallback)) }
        let explicit = options.threads ?? spec.environment["RUST_TEST_THREADS"].flatMap { Int($0, radix: 10) }
        if let explicit { capacity = max(1, min(capacity, explicit)) }
        let whole = !Self.runsPerTest(spec, plan: plan)
        let job = Job(
            spec: spec, options: options, whole: whole,
            limit: whole ? 1 : max(1, explicit ?? ProcessInfo.processInfo.activeProcessorCount)
        )
        jobs.append(job)
        if whole {
            enqueue([Unit(job: job, kind: .whole)])
        } else {
            enqueue([Unit(job: job, kind: .list(ignored: false)), Unit(job: job, kind: .list(ignored: true))])
        }
    }

    /// Runs what `intake` hands it, read on every turn, until `done` says no more comes and everything ran, or
    /// `abort` says to stop.
    func run(intake: () -> [Spec] = { [] }, done: () -> Bool, abort: () -> Bool = { false }) {
        while !abort() {
            for spec in intake() {
                add(spec)
            }
            if done() {
                // What arrived before `done` turned true.
                for spec in intake() {
                    add(spec)
                }
                if isIdle { return }
            }
            start()
            wait(timeout: children.isEmpty ? 2 : 5)
        }
    }

    /// Kills every process still running; their binaries get no result.
    func stop() {
        for child in children {
            child.terminate()
        }
        for child in children {
            #if os(Windows)
                child.process.waitUntilExit()
            #else
                var status: Int32 = 0
                _ = waitpid(child.pid, &status, 0)
                child.descriptors.forEach { _ = close($0) }
            #endif
        }
        children = []
        queue = []
    }

    // MARK: - Scheduling

    private func enqueue(_ units: [Unit]) {
        guard let first = units.first else { return }
        let index = queue.firstIndex { $0.job.spec.sequence > first.job.spec.sequence } ?? queue.endIndex
        queue.insert(contentsOf: units, at: index)
    }

    private func start() {
        while children.count < capacity,
              let index = queue.firstIndex(where: { $0.job.running < $0.job.limit })
        {
            let unit = queue.remove(at: index)
            launch(unit)
        }
    }

    private func launch(_ unit: Unit) {
        let spec = unit.job.spec
        var environment = spec.environment
        var command: [String]
        var record: String?
        switch unit.kind {
        case .whole:
            command = spec.next + [spec.binary] + spec.arguments
        case let .list(ignored):
            command = [spec.binary, "--list", "--format", "terse"] + (ignored ? ["--ignored"] : [])
        case let .probe(name):
            command = [spec.binary, "--exact", name]
        case let .test(name, ignored):
            command = [spec.binary, "--exact", name] + (ignored ? ["--ignored"] : [])
            if spec.recordsInline {
                if let record = Self.record(command, directory: environment[CargoCoverage.directoryVariable] ?? "") {
                    environment["LLVM_PROFILE_FILE"] = record + "-%p-%m.profraw"
                }
            } else {
                command = spec.next + command
            }
        case let .batch(tests, ignored):
            command = [spec.binary, "--exact", "--test-threads=1"] + (ignored ? ["--ignored"] : []) + tests.map(\.name)
            if let library = spec.environment[CargoTestRecorder.libraryVariable],
               let path = Self.record(command, directory: environment[CargoCoverage.directoryVariable] ?? "")
            {
                record = path
                environment = CargoTestRecorder.environment(environment, library: library, record: path)
            }
        }
        #if os(Windows)
            let started = Date()
            let process = Process()
            let output = Pipe()
            let errors = Pipe()
            process.executableURL = URL(
                fileURLWithPath: CargoTestRunner.resolve(command[0], environment: environment),
                relativeTo: URL(fileURLWithPath: spec.directory, isDirectory: true)
            )
            process.currentDirectoryURL = URL(fileURLWithPath: spec.directory, isDirectory: true)
            process.environment = environment
            process.arguments = Array(command.dropFirst())
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = output
            process.standardError = errors
            do { try process.run() } catch { return complete(unit, stdout: Data(), stderr: Data(), termination: nil) }
            children.append(Child(process: process, unit: unit, output: output, error: errors, started: started, record: record))
        #else
            var output: [Int32] = [-1, -1]
            var errors: [Int32] = [-1, -1]
            guard Self.pipe(&output), Self.pipe(&errors) else {
                (output + errors).filter { $0 >= 0 }.forEach { _ = close($0) }
                return complete(unit, stdout: Data(), stderr: Data(), termination: nil)
            }
            let started = Date()
            let pid = Self.spawn(
                command, environment: environment, directory: spec.directory == currentDirectory ? nil : spec.directory,
                stdout: output[1], stderr: errors[1]
            )
            _ = close(output[1])
            _ = close(errors[1])
            guard let pid else {
                _ = close(output[0])
                _ = close(errors[0])
                return complete(unit, stdout: Data(), stderr: Data(), termination: nil)
            }
            children.append(Child(pid: pid, unit: unit, output: output[0], error: errors[0], started: started, record: record))
        #endif
        if firstLaunch == nil { firstLaunch = started }
        unit.job.running += 1
    }

    /// Reads whatever the processes wrote, reaps those that exited and finishes those done with their output.
    private func wait(timeout milliseconds: Int32) {
        #if os(Windows)
            Thread.sleep(forTimeInterval: Double(milliseconds) / 1000)
            let now = Date()
            let done = children.filter { child in
                guard !child.process.isRunning else { return false }
                if child.exited == nil { child.exited = now }
                child.status = child.process.terminationStatus
                return child.capture.state.withLock { capture in
                    guard capture.open == 0 || now.timeIntervalSince(child.exited ?? now) > Self.leakTimeout else { return false }
                    capture.open = 0
                    child.stdout = capture.stdout
                    child.stderr = capture.stderr
                    return true
                }
            }
        #else
            var descriptors: [pollfd] = []
            for child in children {
                for descriptor in child.descriptors {
                    descriptors.append(pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0))
                }
            }
            /// A child whose pipes are closed may not be reapable yet; look again soon.
            let pending = children.contains { $0.descriptors.isEmpty || $0.exited != nil }
            _ = poll(&descriptors, nfds_t(descriptors.count), pending ? 1 : milliseconds)
            var buffer = [UInt8](repeating: 0, count: 65536)
            for entry in descriptors where entry.revents != 0 {
                guard let child = children.first(where: { $0.descriptors.contains(entry.fd) }) else { continue }
                let count = read(entry.fd, &buffer, buffer.count)
                if count > 0 {
                    if entry.fd == child.output {
                        child.stdout.append(contentsOf: buffer[0 ..< count])
                    } else {
                        child.stderr.append(contentsOf: buffer[0 ..< count])
                    }
                } else if count == 0 || (errno != EINTR && errno != EAGAIN) {
                    _ = close(entry.fd)
                    child.descriptors.removeAll { $0 == entry.fd }
                }
            }
            let now = Date()
            for child in children where child.status == nil {
                var status: Int32 = 0
                if waitpid(child.pid, &status, WNOHANG) == child.pid {
                    child.status = status
                    child.exited = now
                }
            }
            let done = children.filter { child in
                child.status != nil
                    && (child.descriptors.isEmpty || now.timeIntervalSince(child.exited ?? now) > Self.leakTimeout)
            }
        #endif
        guard !done.isEmpty else { return }
        children.removeAll { child in done.contains { $0 === child } }
        for child in done {
            #if !os(Windows)
                child.descriptors.forEach { _ = close($0) }
            #endif
            child.unit.job.running -= 1
            guard !child.discarded else { continue }
            complete(
                child.unit, stdout: child.stdout, stderr: child.stderr,
                termination: child.status.map(CargoTestRunner.termination),
                seconds: (child.exited ?? now).timeIntervalSince(child.started), record: child.record
            )
        }
    }

    // MARK: - Results

    private func complete(
        _ unit: Unit, stdout: Data, stderr: Data, termination: CargoTestRunner.Termination?, seconds: Double? = nil,
        record: String? = nil
    ) {
        let job = unit.job
        guard !job.finished else { return }
        switch unit.kind {
        case .whole:
            let status: Status = switch termination {
            case let .exited(code)?: .exited(code)
            case let .signalled(signal)?: .signalled(signal)
            case nil: .fallback
            }
            finish(job, Result(stdout: stdout, stderr: stderr, status: status))
        case let .list(ignored):
            guard termination == .exited(0), let names = Self.names(stdout) else {
                return finish(job, Result(status: .fallback))
            }
            if ignored { job.ignored = names } else { job.all = names }
            guard let all = job.all, let ignoredNames = job.ignored else { return }
            let selection = CargoTestRunner.select(
                tests: all, ignored: Set(ignoredNames), options: job.options, module: job.spec.module, plan: plan
            )
            job.selection = selection
            var units = selection.ignored.map { Unit(job: job, kind: .probe($0)) }
            if job.spec.recordsInline, !(job.spec.environment[CargoTestRecorder.libraryVariable] ?? "").isEmpty,
               CargoTestRecorder.loads(into: job.spec.binary)
            {
                // As many processes as the binary may run at once, each running its share one after another.
                for ignored in [false, true] {
                    let group = selection.run.filter { $0.ignored == ignored }
                    guard !group.isEmpty else { continue }
                    var shares = Array(repeating: [(name: String, ignored: Bool)](), count: min(job.limit, group.count))
                    for (index, test) in group.enumerated() {
                        shares[index % shares.count].append(test)
                    }
                    units += shares.map { Unit(job: job, kind: .batch($0, ignored: ignored)) }
                }
            } else {
                units += selection.run.map { Unit(job: job, kind: .test($0.name, ignored: $0.ignored)) }
            }
            job.outstanding = units.count
            if units.isEmpty { return finishTests(job) }
            enqueue(units)
        case let .probe(name):
            if termination == .exited(0),
               let result = CargoTestRunner.parseLine(stdout: String(decoding: stdout, as: UTF8.self), name: name).result,
               result.hasPrefix("ignored, ")
            {
                job.probes[name] = String(result.dropFirst(9))
            }
            job.outstanding -= 1
            if job.outstanding == 0 { finishTests(job) }
        case let .test(name, _):
            let outcome = CargoTestRunner.outcome(
                test: name, termination: termination, stdout: String(decoding: stdout, as: UTF8.self),
                stderr: String(decoding: stderr, as: UTF8.self)
            )
            job.outcomes.append(outcome)
            job.stderr.append(Data(outcome.stderr.utf8))
            let printer = job.printer
            // The test's own process time, as libtest's `--report-time` prints it, so its report has a duration.
            job.stdout += outcome.stdout + "test \(outcome.display) ... "
                + (outcome.passed ? printer.word("ok", 32) : printer.word("FAILED", 31))
                + (seconds.map { " <\(String(format: "%.3f", $0))s>" } ?? "") + "\n"
            job.outstanding -= 1
            if job.outstanding == 0 { finishTests(job) }
        case let .batch(tests, _):
            let recordFile = record.map { URL(fileURLWithPath: "\($0).\(CargoTestRecorder.recordExtension)") }
            // A process a signal ended wrote no profile, so the counters of the tests it already ran are lost: they
            // all run again a process each, and coverage leaves the batch out (`CargoCoverage.processes`).
            let lost = switch termination {
            case .exited?: false
            case .signalled?, nil: true
            }
            if lost, let recordFile { try? FileManager.default.removeItem(at: recordFile) }
            let recorded = lost ? [] : recordFile
                .flatMap { try? Data(contentsOf: $0) }
                .map(CargoTestRecorder.parse) ?? []
            let text = String(decoding: stdout, as: UTF8.self)
            var pending = tests
            var results: [(display: String, passed: Bool, seconds: Double)] = []
            for test in recorded where test.result != "?" {
                guard let index = pending.firstIndex(where: { test.name == $0.name || test.name.hasPrefix($0.name + " - ") })
                else { continue }
                pending.remove(at: index)
                results.append((test.name, test.result == "ok", Double(test.nanoseconds) / 1_000_000_000))
            }
            let failed = results.filter { !$0.passed }.map(\.display)
            let printer = job.printer
            // A lost batch's tests print their output again when they run on their own.
            if !lost {
                job.stdout += Self.rawOutput(text)
                job.stderr.append(stderr)
            }
            for result in results {
                job.outcomes.append(CargoTestRunner.Outcome(
                    display: result.display, passed: result.passed,
                    captured: result.passed ? "" : Self.captured(text, display: result.display, failed: failed),
                    stdout: "", stderr: ""
                ))
                job.stdout += "test \(result.display) ... "
                    + (result.passed ? printer.word("ok", 32) : printer.word("FAILED", 31))
                    + " <\(String(format: "%.3f", result.seconds))s>\n"
            }
            // What the recorder didn't see finish, as when a test ended the process, runs in a process of its own.
            if !pending.isEmpty {
                job.outstanding += pending.count
                enqueue(pending.map { Unit(job: job, kind: .test($0.name, ignored: $0.ignored)) })
            }
            job.outstanding -= 1
            if job.outstanding == 0 { finishTests(job) }
        }
    }

    /// What a batch's tests wrote around libtest's lines, which libtest would have let through.
    static func rawOutput(_ text: String) -> String {
        var body = Substring(text)
        if let running = body.range(of: "running "), let newline = body[running.upperBound...].firstIndex(of: "\n") {
            body = body[body.index(after: newline)...]
        }
        let end = [body.range(of: "\nfailures:\n"), body.range(of: "\ntest result: ", options: .backwards)]
            .compactMap { $0?.lowerBound }.min() ?? body.endIndex
        return body[..<end].split(separator: "\n").filter { line in
            let plain = line.replacingOccurrences(of: "\u{1B}\\[[0-9;]*m", with: "", options: .regularExpression)
            return !(plain.hasPrefix("test ") && plain.contains(" ... "))
        }.map { $0 + "\n" }.joined()
    }

    /// The output libtest captured for a failed test of a batch: its block of the failures section, which ends where
    /// another failed test's begins or where the list of failures does.
    static func captured(_ text: String, display: String, failed: [String]) -> String {
        guard let start = text.range(of: "---- \(display) stdout ----\n") else { return "" }
        let rest = text[start.upperBound...]
        var end = rest.range(of: "\nfailures:\n", options: .backwards)?.lowerBound ?? rest.endIndex
        for other in failed where other != display {
            if let next = rest.range(of: "---- \(other) stdout ----\n"), next.lowerBound < end { end = next.lowerBound }
        }
        var block = String(rest[..<end])
        if block.hasSuffix("\n") { block.removeLast() }
        return block
    }

    /// The binary's libtest output, as the runner composes it from its tests' processes.
    private func finishTests(_ job: Job) {
        guard let selection = job.selection else { return }
        let printer = job.printer
        let total = selection.run.count + selection.ignored.count + selection.quarantined.count
        var text = "\nrunning \(total) test\(total == 1 ? "" : "s")\n"
        for name in selection.ignored {
            text += "test \(name) ... \(printer.word("ignored", 33))\(job.probes[name].map { ", \($0)" } ?? "")\n"
        }
        for name in selection.quarantined {
            text += "test \(name) ... \(printer.word("ignored", 33))\n"
        }
        text += job.stdout
        let failed = job.outcomes.filter { !$0.passed }.count
        text += CargoTestRunner.failures(job.outcomes)
        text += CargoTestRunner.summary(
            passed: job.outcomes.count - failed, failed: failed,
            ignored: selection.ignored.count + selection.quarantined.count, filteredOut: selection.filteredOut,
            seconds: Date().timeIntervalSince(job.started), printer: printer
        )
        finish(job, Result(stdout: Data(text.utf8), stderr: job.stderr, status: .exited(failed == 0 ? 0 : 101)))
    }

    private func finish(_ job: Job, _ result: Result) {
        guard !job.finished else { return }
        job.finished = true
        deliver(job.spec, result)
        guard failFast, result.status != .exited(0), result.status != .fallback else { return }
        // Cargo stops after this binary: what it would have run after it stops too.
        let sequence = job.spec.sequence
        stoppedAfter = min(stoppedAfter ?? sequence, sequence)
        queue.removeAll { $0.job.spec.sequence > sequence }
        for child in children where child.unit.job.spec.sequence > sequence && !child.discarded {
            child.discarded = true
            child.terminate()
        }
        for later in jobs where later.spec.sequence > sequence && !later.finished {
            later.finished = true
            deliver(later.spec, Result(status: .fallback))
        }
    }

    /// The tests a listing names, or nil when it isn't a libtest harness's.
    static func names(_ stdout: Data) -> [String]? {
        var names: [String] = []
        for line in String(decoding: stdout, as: UTF8.self).split(separator: "\n") {
            if line.hasSuffix(": test") {
                names.append(String(line.dropLast(6)))
            } else if !line.hasSuffix(": benchmark") {
                return nil
            }
        }
        return names
    }

    // MARK: - Processes

    /// Records a test process for code coverage as coverage's runner script would: its arguments in
    /// `<directory>/processes/<id>`, beside which its profile goes.
    static func record(_ command: [String], directory: String) -> String? {
        #if os(Windows)
            let id = UUID().uuidString.replacingOccurrences(of: "-", with: "")
            let file = URL(fileURLWithPath: directory).appendingPathComponent("processes/" + id)
            let data = Data(command.map { $0 + "\u{0}" }.joined().utf8)
            guard (try? data.write(to: file, options: .withoutOverwriting)) != nil else { return nil }
            return file.path
        #else
            var template = Array("\(directory)/processes/XXXXXXXX".utf8CString)
            let descriptor = mkstemp(&template)
            guard descriptor >= 0 else { return nil }
            defer { _ = close(descriptor) }
            var bytes: [UInt8] = []
            for argument in command {
                bytes += Array(argument.utf8) + [0]
            }
            let written = bytes.withUnsafeBytes { buffer in
                #if canImport(Darwin)
                    Darwin.write(descriptor, buffer.baseAddress, buffer.count)
                #elseif canImport(Glibc)
                    Glibc.write(descriptor, buffer.baseAddress, buffer.count)
                #else
                    Musl.write(descriptor, buffer.baseAddress, buffer.count)
                #endif
            }
            guard written == bytes.count else { return nil }
            return String(cString: template)
        #endif
    }

    #if !os(Windows)
        /// A pipe whose ends aren't inherited by other processes.
        static func pipe(_ ends: inout [Int32]) -> Bool {
            var descriptors: [Int32] = [-1, -1]
            #if canImport(Darwin)
                guard Darwin.pipe(&descriptors) == 0 else { return false }
            #elseif canImport(Glibc)
                guard Glibc.pipe(&descriptors) == 0 else { return false }
            #else
                guard Musl.pipe(&descriptors) == 0 else { return false }
            #endif
            for descriptor in descriptors {
                _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC)
            }
            ends = descriptors
            return true
        }

        /// Starts a test process as Cargo would: default signal handling and no signal blocked, input from `/dev/null`
        /// as nextest gives it, and its output to the pipes.
        static func spawn(
            _ command: [String], environment: [String: String], directory: String?, stdout: Int32, stderr: Int32
        ) -> pid_t? {
            #if canImport(Darwin)
                var attributes: posix_spawnattr_t?
                var actions: posix_spawn_file_actions_t?
            #else
                var attributes = posix_spawnattr_t()
                var actions = posix_spawn_file_actions_t()
            #endif
            posix_spawnattr_init(&attributes)
            defer { posix_spawnattr_destroy(&attributes) }
            var unblocked = sigset_t()
            sigemptyset(&unblocked)
            posix_spawnattr_setsigmask(&attributes, &unblocked)
            var defaulted = sigset_t()
            sigfillset(&defaulted)
            sigdelset(&defaulted, SIGKILL)
            sigdelset(&defaulted, SIGSTOP)
            posix_spawnattr_setsigdefault(&attributes, &defaulted)
            var flags = POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF
            #if canImport(Darwin)
                // Only the descriptors the actions set up: not another test's pipes.
                flags |= POSIX_SPAWN_CLOEXEC_DEFAULT
            #endif
            posix_spawnattr_setflags(&attributes, Int16(flags))
            posix_spawn_file_actions_init(&actions)
            defer { posix_spawn_file_actions_destroy(&actions) }
            posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
            posix_spawn_file_actions_adddup2(&actions, stdout, 1)
            posix_spawn_file_actions_adddup2(&actions, stderr, 2)
            if let directory {
                // musl and glibc 2.29 or later have it too; a static musl binary's `dlsym` can't find it.
                posix_spawn_file_actions_addchdir_np(&actions, directory)
            }
            let program = CargoTestRunner.resolve(command[0], environment: environment)
            let arguments = command.map { strdup($0) }
            let variables = environment.map { strdup("\($0.key)=\($0.value)") }
            defer { (arguments + variables).forEach { free($0) } }
            var identifier: pid_t = 0
            let result = posix_spawn(&identifier, program, &actions, &attributes, arguments + [nil], variables + [nil])
            return result == 0 ? identifier : nil
        }
    #endif
}

// MARK: - Session

extension CargoTestScheduler {
    /// The scheduler of a `tuist cargo test` session, on a thread of its own: it runs the binaries the runner
    /// registers in `<session>/binaries` and writes each one's result to `<session>/results`.
    final class Server: @unchecked Sendable {
        private let lock = NSLock()
        private var intakeOpen = true
        private var stopped = false
        private var thread: Thread?
        private let finished = DispatchSemaphore(value: 0)
        private var firstLaunch: Date?

        /// When the scheduler started its first test process, once it stopped; nil when it started none.
        var testsStarted: Date? {
            lock.lock()
            defer { lock.unlock() }
            return firstLaunch
        }

        /// Starts a server for one Cargo run. A session can hold several, one after another, such as one per target
        /// of a shard, so it starts from an empty session: what an earlier run registered is not this run's.
        init(session: URL, plan: CargoTestRunner.Plan?, failFast: Bool) {
            let binaries = session.appendingPathComponent("binaries")
            let results = session.appendingPathComponent("results")
            for directory in [binaries, results] {
                for name in (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [] {
                    try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
                }
            }
            try? FileManager.default.removeItem(at: session.appendingPathComponent("reached"))
            thread = Thread { [self] in
                let scheduler = CargoTestScheduler(plan: plan, failFast: failFast) { spec, result in
                    Self.write(result, key: spec.key, to: results)
                }
                var seen = Set<String>()
                scheduler.run(intake: {
                    let names = ((try? FileManager.default.contentsOfDirectory(atPath: binaries.path)) ?? [])
                        .filter { $0.hasSuffix(".json") && !seen.contains($0) }
                    let specs = names.compactMap { name -> Spec? in
                        seen.insert(name)
                        return FileManager.default.contents(atPath: binaries.appendingPathComponent(name).path)
                            .flatMap { try? JSONDecoder().decode(Spec.self, from: $0) }
                    }
                    return specs.sorted { $0.sequence < $1.sequence }
                }, done: { [self] in
                    lock.lock()
                    defer { lock.unlock() }
                    return !intakeOpen
                }, abort: { [self] in
                    lock.lock()
                    defer { lock.unlock() }
                    return stopped
                })
                scheduler.stop()
                lock.lock()
                firstLaunch = scheduler.firstLaunch
                lock.unlock()
                finished.signal()
            }
            thread?.start()
        }

        /// Every binary is registered: the scheduler ends once it ran them.
        func closeIntake() {
            lock.lock()
            intakeOpen = false
            lock.unlock()
        }

        /// Waits until the scheduler ran every registered binary; call it after `closeIntake`.
        func waitUntilFinished() {
            finished.wait()
            finished.signal()
        }

        /// Stops the scheduler, killing what still runs, and waits for its thread.
        func stop() {
            lock.lock()
            stopped = true
            intakeOpen = false
            lock.unlock()
            finished.wait()
        }

        private static func write(_ result: Result, key: String, to results: URL) {
            try? result.stdout.write(to: results.appendingPathComponent("\(key).stdout"))
            try? result.stderr.write(to: results.appendingPathComponent("\(key).stderr"))
            let status = switch result.status {
            case let .exited(code): "exited \(code)"
            case let .signalled(signal): "signalled \(signal)"
            case .fallback: "fallback"
            }
            let staging = results.appendingPathComponent(".\(key).status")
            try? status.write(to: staging, atomically: false, encoding: .utf8)
            _ = CargoBlobStore.replace(staging.path, results.appendingPathComponent("\(key).status").path)
        }
    }
}
