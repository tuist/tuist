import Foundation
import TOMLDecoder
#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#elseif os(Windows)
    import ucrt
#endif

/// Tuist's runner for libtest binaries under `tuist cargo test`, installed as Cargo's target runner
/// (`CARGO_TARGET_<TRIPLE>_RUNNER`), so Cargo still builds, orders and starts every binary, sets its environment and
/// working directory, honors `--no-fail-fast` and turns the runner's exit status into its own. Like nextest, the
/// runner lists a binary's tests (`--list --format terse`, and again with `--ignored`) and runs each test in a
/// process of its own (`<binary> --exact <name>`), as many at once as libtest would run threads, so each process's
/// coverage profile belongs to one test. It prints libtest's own pretty output and exits as libtest does (0, or 101
/// when a test failed), so Cargo's output, its report parsing and muting read the same.
///
/// The tests it leaves out come from a plan file (`TUIST_CARGO_TEST_PLAN`), never the command line, which a large
/// skip list would outgrow: quarantined tests are reported as ignored, tests coverage-based selection skips as
/// filtered out. A binary it can't attribute to a workspace target, a custom harness, the merged doctest binary
/// rustdoc starts and harness options it doesn't take run unchanged.
enum CargoTestRunner { // swiftlint:disable:this type_body_length
    static let planVariable = "TUIST_CARGO_TEST_PLAN"
    static let nextVariable = "TUIST_CARGO_TEST_NEXT"
    static let runnerVariable = "TUIST_CARGO_TEST_RUNNER_VARIABLE"
    static let originalRunnerVariable = "TUIST_CARGO_TEST_RUNNER_ORIGINAL"
    /// The session's directory for running Cargo twice: `binaries` and `results`.
    static let sessionVariable = "TUIST_CARGO_TEST_SESSION"
    /// Which of the two passes the runner is in: `register` or `replay`.
    static let passVariable = "TUIST_CARGO_TEST_PASS"

    struct Plan: Codable, Equatable {
        struct Target: Codable, Equatable {
            /// The binary ID test runs report its tests under: `<package>`, `<package>::<target>`, `<package>::<kind>/<target>`.
            var module: String
            /// The package's directory, which Cargo passes the binary as `CARGO_MANIFEST_DIR`.
            var directory: String
            /// The crate name the binary's file is named after.
            var crate: String
            var source: String
            var harness: Bool
        }

        struct Entry: Codable, Equatable {
            var module: String
            var suite: String?
            var name: String?
        }

        /// The directory Cargo compiles workspace members in, which dep-info paths are relative to.
        var workspaceRoot: String
        var targets: [Target]
        /// Tests quarantine skips: reported as ignored.
        var quarantined: [Entry] = []
        /// Tests coverage-based selection skips: a whole binary (no suite or name), a suite (no name) or a test,
        /// reported as filtered out.
        var skipped: [Entry] = []
    }

    struct Options: Equatable {
        enum Ignored { case no, only, include }
        var filters: [String] = []
        var skips: [String] = []
        var exact = false
        var ignored = Ignored.no
        var threads: Int?
        var color: String?
    }

    /// The libtest options of a harness command line, or nil when it holds one the runner doesn't take, such as
    /// `--list`, `--nocapture`, `--quiet`, another `--format` or anything nightly.
    static func options(_ arguments: [String]) -> Options? {
        var options = Options()
        var index = 0
        while index < arguments.count {
            let argument = arguments[index]
            let parts = argument.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            let inline = argument.hasPrefix("--") && parts.count == 2
            func value() -> String? {
                if inline { return parts[1] }
                index += 1
                return index < arguments.count ? arguments[index] : nil
            }
            switch argument.hasPrefix("--") ? parts[0] : argument {
            case "--exact": options.exact = true
            case "--test": break
            case "--ignored":
                guard options.ignored != .include else { return nil }
                options.ignored = .only
            case "--include-ignored":
                guard options.ignored != .only else { return nil }
                options.ignored = .include
            case "--skip":
                guard let value = value() else { return nil }
                options.skips.append(value)
            case "--test-threads":
                guard let value = value(), let threads = Int(value, radix: 10), threads > 0 else { return nil }
                options.threads = threads
            case "--color":
                guard let value = value(), ["auto", "always", "never"].contains(value) else { return nil }
                options.color = value
            case "--format":
                guard value() == "pretty" else { return nil }
            default:
                guard !argument.hasPrefix("-") else { return nil }
                options.filters.append(argument)
            }
            index += 1
        }
        return options
    }

    /// Whether `tuist cargo test` with these Cargo arguments can run its libtest binaries through the runner.
    static func supports(_ arguments: [String], environment: [String: String]) -> Bool {
        guard let separator = arguments.firstIndex(of: "--") else { return validThreads(environment) }
        return options(Array(arguments[(separator + 1)...])) != nil && validThreads(environment)
    }

    private static func validThreads(_ environment: [String: String]) -> Bool {
        environment["RUST_TEST_THREADS"].map { Int($0, radix: 10).map { $0 > 0 } ?? false } ?? true
    }

    // MARK: - Selection

    struct Selection: Equatable {
        /// The tests to run, in order, each with whether it's ignored and has to be run with `--ignored`.
        var run: [(name: String, ignored: Bool)]
        /// Ignored tests the run doesn't include, which libtest reports with their reason.
        var ignored: [String]
        /// Quarantined tests, reported as ignored without running.
        var quarantined: [String] = []
        var filteredOut: Int

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.run.map(\.name) == rhs.run.map(\.name) && lhs.run.map(\.ignored) == rhs.run.map(\.ignored)
                && lhs.ignored == rhs.ignored && lhs.quarantined == rhs.quarantined && lhs.filteredOut == rhs.filteredOut
        }
    }

    /// libtest's own filtering (`filter_tests`: filters, `--skip`, `--exact`, `--ignored`, `--include-ignored`),
    /// then the plan's: what selection skipped is filtered out, what quarantine skipped is ignored.
    static func select(
        tests: [String], ignored: Set<String>, options: Options, module: String?, plan: Plan?
    ) -> Selection {
        func matches(_ name: String, _ pattern: String) -> Bool { options.exact ? name == pattern : name.contains(pattern) }
        var kept = tests.filter { name in options.filters.isEmpty || options.filters.contains { matches(name, $0) } }
        kept = kept.filter { name in !options.skips.contains { matches(name, $0) } }
        if options.ignored == .only { kept = kept.filter(ignored.contains) }
        if let module, let plan {
            kept = kept.filter { !skips(plan.skipped, module: module, test: $0) }
        }
        var run: [(name: String, ignored: Bool)] = []
        var reported: [String] = []
        var quarantined: [String] = []
        for name in kept {
            let isIgnored = ignored.contains(name)
            if let module, let plan, plan.quarantined.contains(where: { matchesTest($0, module: module, test: name) }) {
                quarantined.append(name)
            } else if isIgnored, options.ignored == .no {
                reported.append(name)
            } else {
                run.append((name, isIgnored))
            }
        }
        return Selection(run: run, ignored: reported, quarantined: quarantined, filteredOut: tests.count - kept.count)
    }

    private static func skips(_ entries: [Plan.Entry], module: String, test: String) -> Bool {
        let identity = NextestReport.identity(test)
        return entries.contains { entry in
            guard entry.module == module else { return false }
            guard let name = entry.name else {
                let suite = entry.suite ?? ""
                return suite.isEmpty || identity.suite == suite || identity.suite.hasPrefix(suite + "::")
            }
            return (entry.suite ?? "") == identity.suite && name == identity.name
        }
    }

    private static func matchesTest(_ entry: Plan.Entry, module: String, test: String) -> Bool {
        let identity = NextestReport.identity(test)
        return entry.module == module && (entry.suite ?? "") == identity.suite && entry.name == identity.name
    }

    // MARK: - Attribution

    /// The workspace target a test binary was built from: the targets of the package Cargo runs it for whose crate
    /// the binary is named after, told apart, when several are (a library and a binary named like the package), by
    /// the root source in the binary's dep-info.
    static func target(binary: String, plan: Plan, manifestDirectory: String?) -> Plan.Target? {
        guard let manifestDirectory else { return nil }
        let directory = canonical(manifestDirectory)
        var stem = URL(fileURLWithPath: binary).lastPathComponent
        if stem.hasSuffix(".exe") { stem = String(stem.dropLast(4)) }
        if let dash = stem.lastIndex(of: "-"), stem.distance(from: dash, to: stem.endIndex) == 17,
           stem[stem.index(after: dash)...].allSatisfy(\.isHexDigit)
        {
            stem = String(stem[..<dash])
        }
        let candidates = plan.targets.filter { $0.crate == stem && canonical($0.directory) == directory }
        guard candidates.count > 1 else { return candidates.first }
        let sources = Set(dependencies(of: binary).map {
            canonical(($0 as NSString).isAbsolutePath ? $0 : (plan.workspaceRoot as NSString).appendingPathComponent($0))
        })
        let matching = candidates.filter { sources.contains(canonical($0.source)) }
        return matching.count == 1 ? matching[0] : nil
    }

    /// The prerequisites of the first rule in the dep-info rustc writes beside a binary.
    static func dependencies(of binary: String) -> [String] {
        let path = (binary.hasSuffix(".exe") ? String(binary.dropLast(4)) : binary) + ".d"
        guard let text = try? String(contentsOfFile: path, encoding: .utf8),
              let line = text.split(separator: "\n").first,
              let colon = line.range(of: ": ")
        else { return [] }
        #if os(Windows)
            return (try? CargoCacheInvocation.dependencies(String(line))) ?? []
        #else
            var result: [String] = []
            var current = ""
            var escaped = false
            for character in line[colon.upperBound...] {
                if escaped {
                    current.append(character); escaped = false
                } else if character == "\\" {
                    escaped = true
                } else if character == " " {
                    if !current.isEmpty { result.append(current) }
                    current = ""
                } else {
                    current.append(character)
                }
            }
            if !current.isEmpty { result.append(current) }
            return result
        #endif
    }

    private static func canonical(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
    }

    /// The merged doctest binary rustdoc builds for an edition-2024 crate. Started by rustdoc itself, it runs each
    /// doctest in a process of its own (`RUSTDOC_DOCTEST_BIN_PATH`); started through a target runner, rustdoc leaves
    /// the variable out and the binary runs every doctest in its own process, so the runner sets it back.
    static func isMergedDoctest(_ binary: String) -> Bool {
        let url = URL(fileURLWithPath: binary)
        return url.lastPathComponent == "rust_out" + CargoProcess.suffix && url.deletingLastPathComponent().lastPathComponent
            .hasPrefix("rustdoctest")
    }

    // MARK: - Output

    struct Outcome {
        var display: String
        var passed: Bool
        var captured: String
        /// Output the test wrote around libtest's capture (child processes, raw descriptors), which libtest would
        /// have let through.
        var stdout: String
        var stderr: String
    }

    /// What one test process printed: libtest's line for the test (with suffixes such as ` - should panic`), the
    /// output libtest captured, printed in its failures section, and whatever else reached stdout.
    static func parse(stdout: String, name: String) -> (display: String?, captured: String?, raw: String) {
        let parsed = parseLine(stdout: stdout, name: name)
        return (parsed.display, parsed.captured, parsed.raw)
    }

    /// What `parse` reads, and the result libtest printed for the test, such as `ok` or `ignored, <reason>`.
    static func parseLine(stdout: String, name: String) -> (display: String?, captured: String?, raw: String, result: String?) {
        // swiftlint:disable:previous large_tuple
        guard let running = stdout.range(of: "\nrunning 1 test\n") ?? (stdout.hasPrefix("running 1 test\n")
            ? stdout.range(of: "running 1 test\n") : nil)
        else { return (nil, nil, stdout, nil) }
        var raw = String(stdout[..<running.lowerBound])
        let body = stdout[running.upperBound...]
        guard let line = body.range(of: "test \(name)") else { return (nil, nil, stdout, nil) }
        raw += body[..<line.lowerBound]
        let afterName = body[line.upperBound...]
        guard let dots = afterName.range(of: " ... ") else { return (nil, nil, stdout, nil) }
        let display = name + afterName[..<dots.lowerBound]
        let rest = afterName[dots.upperBound...]
        // The output libtest captured can hold a libtest run of its own, from a test that runs its binary again as a
        // child, so the process's summary is the last one, and its captured output ends at the last failures list.
        let failures = rest.range(of: "\n\nfailures:\n")
        let summary = rest.range(of: "\n\ntest result: ", options: .backwards)
        guard let end = [failures, summary].compactMap({ $0 }).min(by: { $0.lowerBound < $1.lowerBound }) else {
            return (display, nil, stdout, nil)
        }
        // The result word is the last line before the summary; anything before it in the line is raw output.
        let result = rest[..<end.lowerBound]
        var word = result
        if let newline = result.lastIndex(of: "\n") {
            raw += result[...newline]
            word = result[result.index(after: newline)...]
        }
        var captured: String?
        if let failures, failures.lowerBound == end.lowerBound {
            let section = rest[failures.upperBound...]
            let header = "---- \(display) stdout ----\n"
            if let start = section.range(of: header),
               case let limit = summary.map({ max($0.lowerBound, start.upperBound) }) ?? section.endIndex,
               let stop = section[start.upperBound ..< limit].range(of: "\n\nfailures:\n", options: .backwards)
            {
                captured = String(section[start.upperBound ..< stop.lowerBound])
            }
        }
        if let summary, let finish = rest[summary.upperBound...].range(of: "\n\n") {
            raw += rest[finish.upperBound...]
        }
        return (display, captured, raw, word.replacingOccurrences(of: "\u{1B}\\[[0-9;]*m", with: "", options: .regularExpression))
    }

    struct Printer {
        let color: Bool
        func word(_ text: String, _ code: Int) -> String { color ? "\u{1B}[\(code)m\(text)\u{1B}[0m" : text }
    }

    static func summary(passed: Int, failed: Int, ignored: Int, filteredOut: Int, seconds: Double, printer: Printer) -> String {
        "\ntest result: \(failed == 0 ? printer.word("ok", 32) : printer.word("FAILED", 31)). \(passed) passed; \(failed) failed; "
            + "\(ignored) ignored; 0 measured; \(filteredOut) filtered out; finished in \(String(format: "%.2f", seconds))s\n\n"
    }

    static func failures(_ outcomes: [Outcome]) -> String {
        let failed = outcomes.filter { !$0.passed }
        guard !failed.isEmpty else { return "" }
        var text = "\nfailures:\n"
        let blocks = failed.filter { !$0.captured.isEmpty }
        if !blocks.isEmpty {
            text += "\n" + blocks.map { "---- \($0.display) stdout ----\n\($0.captured)\n" }.joined()
        }
        text += "\nfailures:\n" + failed.map(\.display).sorted().map { "    \($0)\n" }.joined()
        return text
    }

    // MARK: - Running

    /// `tuist cargo __test <binary> [libtest arguments]`: what Cargo runs for every test binary.
    ///
    /// A `tuist cargo test` session runs Cargo twice (`CargoTestService`). In the first pass (`register`) the runner
    /// only records each binary it can run, with the environment and directory Cargo gives it, and returns at once,
    /// so Cargo goes on to the next binary while the session's scheduler (`CargoTestScheduler`) runs them all at
    /// once. In the second (`replay`), Cargo starts every binary again, and the runner prints the result the
    /// scheduler recorded and exits as the binary did, so Cargo still prints, stops on failure and exits as it
    /// would. Without a session, or for a binary the first pass didn't record, the runner runs the binary itself.
    static func run(
        _ arguments: [String],
        environment inherited: [String: String] = ProcessInfo.processInfo.environment
    ) -> Int32 {
        guard let binary = arguments.first else {
            FileHandle.standardError.write(Data("error: tuist cargo __test needs a binary to run.\n".utf8))
            return 1
        }
        let harness = Array(arguments.dropFirst())
        let next = (inherited[nextVariable] ?? "").split(separator: " ").map(String.init)
        var environment = inherited
        for key in [planVariable, nextVariable, runnerVariable, originalRunnerVariable, sessionVariable, passVariable] {
            environment[key] = nil
        }
        if let variable = inherited[runnerVariable] { environment[variable] = inherited[originalRunnerVariable] }
        if isMergedDoctest(binary) {
            if environment["RUSTDOC_DOCTEST_BIN_PATH"] == nil { environment["RUSTDOC_DOCTEST_BIN_PATH"] = binary }
            execute(next + arguments, environment: environment)
        }
        let plan = inherited[planVariable].flatMap { FileManager.default.contents(atPath: $0) }
            .flatMap { try? JSONDecoder().decode(Plan.self, from: $0) }
        let directory = FileManager.default.currentDirectoryPath
        var spec: CargoTestScheduler.Spec?
        if options(harness) != nil, let plan,
           let target = target(binary: binary, plan: plan, manifestDirectory: inherited["CARGO_MANIFEST_DIR"]),
           target.harness
        {
            spec = CargoTestScheduler.Spec(
                key: CargoTestScheduler.Spec.key(binary: binary, arguments: harness, directory: directory),
                sequence: DispatchTime.now().uptimeNanoseconds, binary: binary, arguments: harness,
                environment: environment, directory: directory, module: target.module, next: next
            )
        }
        let session = inherited[sessionVariable].map { URL(fileURLWithPath: $0) }
        switch (inherited[passVariable], session) {
        case let ("register", session?):
            // What the first pass can't record runs in the second, as Cargo starts it; the marker asks for that pass.
            if let spec { register(spec, session: session) }
            FileManager.default.createFile(atPath: session.appendingPathComponent("reached").path, contents: nil)
            return 0
        case let ("replay", session?):
            if let spec, let status = replay(spec, session: session) { return status }
        default:
            break
        }
        guard let spec,
              CargoTestScheduler.runsPerTest(spec, plan: plan) else { execute(next + arguments, environment: environment) }
        var result = CargoTestScheduler.Result(status: .fallback)
        let scheduler = CargoTestScheduler(plan: plan, failFast: false) { result = $1 }
        var registered = false
        scheduler.run(intake: {
            defer { registered = true }
            return registered ? [] : [spec]
        }, done: { registered })
        if let code = emit(result) { return code }
        execute(next + arguments, environment: environment)
    }

    /// `<rustdoc> [arguments]`: what the session's rustdoc (`rustdoc(_:environment:)`) runs for a crate's
    /// doctests (`rustdoc --test`). Like a test binary, the first pass registers it, so the scheduler runs it with the
    /// binaries, tracks its process and kills it when the session ends, and the second prints its result.
    private static func runRustdoc(_ arguments: [String], environment inherited: [String: String]) -> Int32 {
        guard let rustdoc = arguments.first else {
            FileHandle.standardError.write(Data("error: Tuist's rustdoc needs rustdoc to run.\n".utf8))
            return 1
        }
        let options = Array(arguments.dropFirst())
        var environment = inherited
        environment[sessionVariable] = nil
        environment[passVariable] = nil
        let directory = FileManager.default.currentDirectoryPath
        let spec = CargoTestScheduler.Spec(
            key: CargoTestScheduler.Spec.key(binary: rustdoc, arguments: options, directory: directory),
            sequence: DispatchTime.now().uptimeNanoseconds, binary: rustdoc, arguments: options,
            environment: environment, directory: directory, module: "", next: [], doctests: true
        )
        let session = inherited[sessionVariable].map { URL(fileURLWithPath: $0) }
        switch (inherited[passVariable], session) {
        case let ("register", session?):
            register(spec, session: session)
            FileManager.default.createFile(atPath: session.appendingPathComponent("reached").path, contents: nil)
            return 0
        case let ("replay", session?):
            if let status = replay(spec, session: session) { return status }
        default:
            break
        }
        execute(arguments, environment: environment)
    }

    private static func register(_ spec: CargoTestScheduler.Spec, session: URL) {
        let binaries = session.appendingPathComponent("binaries")
        let staging = binaries.appendingPathComponent(".\(spec.key)-\(ProcessInfo.processInfo.processIdentifier)")
        guard let data = try? JSONEncoder().encode(spec), (try? data.write(to: staging)) != nil else { return }
        _ = CargoBlobStore.replace(staging.path, binaries.appendingPathComponent("\(spec.key).json").path)
    }

    /// Prints what the scheduler recorded for the binary once it has, and returns its exit status; nil when the
    /// first pass didn't record it or the scheduler left it to the runner.
    private static func replay(_ spec: CargoTestScheduler.Spec, session: URL) -> Int32? {
        guard FileManager.default.fileExists(atPath: session.appendingPathComponent("binaries/\(spec.key).json").path)
        else { return nil }
        let results = session.appendingPathComponent("results")
        let status = results.appendingPathComponent("\(spec.key).status")
        var text: String?
        while true {
            text = try? String(contentsOf: status, encoding: .utf8)
            if text != nil { break }
            Thread.sleep(forTimeInterval: 0.002)
        }
        let parts = (text ?? "").split(separator: " ").map(String.init)
        let resolved: CargoTestScheduler.Status = switch (parts.first, parts.count > 1 ? Int32(parts[1]) : nil) {
        case let ("exited", code?): .exited(code)
        case let ("signalled", signal?): .signalled(signal)
        default: .fallback
        }
        return emit(CargoTestScheduler.Result(
            stdout: FileManager.default.contents(atPath: results.appendingPathComponent("\(spec.key).stdout").path) ?? Data(),
            stderr: FileManager.default.contents(atPath: results.appendingPathComponent("\(spec.key).stderr").path) ?? Data(),
            status: resolved
        ))
    }

    /// Prints a binary's result and returns its exit status, or ends the runner with its signal, as Cargo would have
    /// seen the binary end; nil for a result the runner has to produce itself.
    private static func emit(_ result: CargoTestScheduler.Result) -> Int32? {
        switch result.status {
        case .fallback:
            return nil
        case let .exited(code):
            FileHandle.standardOutput.write(result.stdout)
            FileHandle.standardError.write(result.stderr)
            return code
        case let .signalled(number):
            FileHandle.standardOutput.write(result.stdout)
            FileHandle.standardError.write(result.stderr)
            #if !os(Windows)
                _ = signal(number, SIG_DFL)
                var unblocked = sigset_t()
                sigemptyset(&unblocked)
                pthread_sigmask(SIG_SETMASK, &unblocked, nil)
                raise(number)
            #endif
            return 128 + number
        }
    }

    enum Termination: Equatable {
        case exited(Int32)
        case signalled(Int32)
    }

    static func termination(_ status: Int32) -> Termination {
        #if os(Windows)
            return .exited(status)
        #else
            /// `WIFEXITED`/`WEXITSTATUS` are macros Swift doesn't import.
            let signal = status & 0x7F
            return signal == 0 ? .exited((status >> 8) & 0xFF) : .signalled(signal)
        #endif
    }

    /// One test process's outcome: passed when it exited with 0; libtest exits with 101 when its test failed, and
    /// any other exit or a signal fails the test with a note, as a crash would have taken down the whole binary.
    static func outcome(test: String, termination: Termination?, stdout: String, stderr: String) -> Outcome {
        let parsed = parse(stdout: stdout, name: test)
        var passed = false
        var note = ""
        switch termination {
        case .exited(0): passed = true
        case .exited(101): break
        case let .exited(code): note = "\nprocess exited with status \(code)\n"
        case let .signalled(signal): note = "\nprocess terminated by signal \(signal)\n"
        case nil: note = "\nthe test process could not be started\n"
        }
        // Unparsed output is libtest's own framing too, which only a failure shows, in its captured output.
        let raw = parsed.display == nil ? "" : parsed.raw
        let captured = parsed.captured ?? (passed ? "" : (parsed.display == nil ? stdout : ""))
        return Outcome(
            display: parsed.display ?? test, passed: passed, captured: captured + note, stdout: raw, stderr: stderr
        )
    }

    static func resolve(_ program: String, environment: [String: String]) -> String {
        #if os(Windows)
            return CargoWindows.executables(program, environment: environment)
                .first { FileManager.default.fileExists(atPath: $0.path) }?.path ?? program
        #else
            guard !program.contains("/") else { return program }
            for directory in (environment["PATH"] ?? "/usr/bin:/bin").split(separator: ":") {
                let candidate = "\(directory)/\(program)"
                if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
            }
            return program
        #endif
    }

    /// Replaces the runner with the command, as Cargo would have started it.
    static func execute(_ command: [String], environment: [String: String]) -> Never {
        let program = resolve(command[0], environment: environment)
        #if os(Windows)
            let child = Process()
            child.executableURL = URL(fileURLWithPath: program)
            child.arguments = Array(command.dropFirst())
            child.environment = environment
            do {
                try child.run()
                child.waitUntilExit()
                exit(child.terminationStatus)
            } catch {
                FileHandle.standardError.write(Data("error: could not run \(program): \(error)\n".utf8))
            }
        #else
            var arguments = command.map { strdup($0) } + [nil]
            var variables = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
            // A program keeps the signals its parent ignores and blocks across exec, which Cargo's child doesn't have.
            for number: Int32 in 1 ..< 32 where number != SIGKILL && number != SIGSTOP {
                _ = signal(number, SIG_DFL)
            }
            var unblocked = sigset_t()
            sigemptyset(&unblocked)
            pthread_sigmask(SIG_SETMASK, &unblocked, nil)
            execve(program, &arguments, &variables)
            FileHandle.standardError.write(Data("error: could not run \(program): \(String(cString: strerror(errno)))\n".utf8))
        #endif
        exit(126)
    }
}

// MARK: - Session

extension CargoTestRunner {
    /// Whether a `tuist cargo test` session runs its tests through the runner: it runs tests, its output is the
    /// captured libtest output reports read, it passes the harness only options the runner takes, and the caller
    /// sets no target runner: a configuration file's would take the place of the environment's, and one the
    /// environment sets would start every test instead of every binary, which changes what it does.
    static func applies(_ context: CargoExecutionContext) -> Bool {
        let invocation = CargoInvocation(context.arguments)
        let callerRunner = !(context.environment[CargoCoverage.nextRunnerVariable] ?? "").isEmpty
            || context.environment.contains { key, value in
                key.hasPrefix("CARGO_TARGET_") && key.hasSuffix("_RUNNER") && !value.isEmpty
                    && URL(fileURLWithPath: value).lastPathComponent != CargoCoverage.runnerName + CargoProcess.suffix
            }
        return !callerRunner && invocation.executesTests
            && CargoTestService.observes(invocation, environment: context.environment)
            && supports(context.arguments, environment: context.environment)
            && !CargoConfiguration.definesRunner(
                directory: URL(fileURLWithPath: context.directory.pathString), arguments: context.arguments,
                environment: context.environment
            )
    }

    /// Every libtest-capable target of the workspace's packages, with whether its harness is libtest's.
    static func targets(_ metadata: [String: Any]) -> [Plan.Target] {
        struct Setting: Decodable {
            let name: String?
            let harness: Bool?
        }
        struct Manifest: Decodable {
            let lib: Setting?
            let bin: [Setting]?
            let test: [Setting]?
            let bench: [Setting]?
            let example: [Setting]?
        }
        var manifests: [String: Manifest?] = [:]
        let packages = metadata["packages"] as? [[String: Any]] ?? []
        for package in packages {
            guard let path = package["manifest_path"] as? String else { continue }
            manifests[(path as NSString).deletingLastPathComponent] = (try? String(contentsOfFile: path, encoding: .utf8))
                .flatMap { try? TOMLDecoder().decode(Manifest.self, from: $0) }
        }
        return CargoTestTarget.read(metadata).map { target in
            let manifest = manifests[target.packageDirectory] ?? nil
            let kind = target.isLibrary ? "lib" : target.module.contains("::bin/") ? "bin"
                : target.module.contains("::example/") ? "example" : target.module.contains("::bench/") ? "bench" : "test"
            let settings: [Setting] = switch kind {
            case "lib": manifest?.lib.map { [$0] } ?? []
            case "bin": manifest?.bin ?? []
            case "example": manifest?.example ?? []
            case "bench": manifest?.bench ?? []
            default: manifest?.test ?? []
            }
            let setting = settings.first { kind == "lib" || $0.name == target.name }
            return Plan.Target(
                module: target.module, directory: target.packageDirectory,
                crate: target.name.replacingOccurrences(of: "-", with: "_"), source: target.source,
                harness: setting?.harness ?? true
            )
        }
    }

    /// Writes the session's plan and installs the runner as the target runner of the triples the run can build
    /// for (`--target`, `build.target`, the host), chaining the runner the environment already sets, such as code
    /// coverage's recorder, which then starts every test process. The environment the run's Cargo gets back.
    static func install(_ context: CargoExecutionContext, root: URL, plan: Plan) async throws -> [String: String] {
        var environment = context.environment
        let planFile = root.appendingPathComponent("test-plan.json")
        try JSONEncoder().encode(plan).write(to: planFile)
        let script = try CargoProcess.installLink(at: root.appendingPathComponent("tuist-cargo-test-runner"))
        #if os(Windows)
            let runner = try CargoWindows.runner(script)
        #else
            let runner = script
        #endif
        let host = try? await context.reporting.process.capture(
            environment["RUSTC"] ?? "rustc", arguments: ["-vV"], environment: environment, directory: context.directory
        ).split(separator: "\n").first { $0.hasPrefix("host: ") }.map { String($0.dropFirst(6)) }
        let triples = [
            CargoCoverage.target(context.arguments), environment["CARGO_BUILD_TARGET"],
            CargoConfiguration.buildTarget(
                directory: URL(fileURLWithPath: context.directory.pathString), environment: environment
            ),
            host,
        ].compactMap { $0 }
        var variables: [String] = []
        for triple in triples {
            let variable = "CARGO_TARGET_\(triple.uppercased().map { $0.isLetter || $0.isNumber ? $0 : "_" }.map(String.init).joined())_RUNNER"
            if !variables.contains(variable) { variables.append(variable) }
        }
        guard let first = variables.first else { throw CargoTestSelectionError(message: "The Rust host triple is unknown.") }
        // One chained runner for every triple: the one the environment set for the first.
        if let next = environment[first], !next.isEmpty { environment[nextVariable] = next }
        environment[runnerVariable] = first
        environment[originalRunnerVariable] = environment[first]
        for variable in variables {
            environment[variable] = runner.path
        }
        environment[planVariable] = planFile.path
        // Running Cargo twice needs Tuist to wrap the rustdoc Cargo runs doctests with, which a configuration file's
        // `build.rustdoc` would replace.
        let directory = URL(fileURLWithPath: context.directory.pathString)
        if !CargoConfiguration.definesRustdoc(directory: directory, arguments: context.arguments, environment: environment) {
            let session = root.appendingPathComponent("tests")
            for child in ["binaries", "results"] {
                try FileManager.default.createDirectory(
                    at: session.appendingPathComponent(child), withIntermediateDirectories: true
                )
            }
            let rustdoc = try CargoProcess.installLink(at: root.appendingPathComponent(rustdocLinkName))
            environment[rustdocVariable] = environment["RUSTDOC"] ?? environment["CARGO_BUILD_RUSTDOC"] ?? "rustdoc"
            environment["RUSTDOC"] = rustdoc.path
            environment["CARGO_BUILD_RUSTDOC"] = nil
            environment[sessionVariable] = session.path
        }
        return environment
    }

    static let rustdocVariable = "TUIST_CARGO_RUSTDOC"
    static let rustdocLinkName = "tuist-cargo-rustdoc"
    static let rustdocHook = "__rustdoc"

    /// The rustdoc Cargo runs in a session that runs it twice (`rustdocLinkName`). A crate's doctests
    /// (`rustdoc --test`) go through Tuist's runner (`runRustdoc`): the scheduler runs them in the first pass,
    /// alongside the test binaries, and the second prints what they printed and exits with their status, so Cargo
    /// stops on a failed doctest where it would have. The first pass always succeeds, so Cargo goes on to every
    /// crate's doctests. Everything else runs the real rustdoc.
    static func rustdoc(
        _ arguments: [String], environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Never {
        let real = environment[rustdocVariable].flatMap { $0.isEmpty ? nil : $0 } ?? "rustdoc"
        if arguments.contains("--test"), !(environment[sessionVariable] ?? "").isEmpty,
           !(environment[passVariable] ?? "").isEmpty
        {
            exit(runRustdoc([real] + arguments, environment: environment))
        }
        execute([real] + arguments, environment: environment)
    }
}
