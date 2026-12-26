import Foundation
import Mockable
import Path
import Subprocess
import Synchronization
#if os(macOS)
    import Darwin
#endif
#if canImport(System)
    import System
#else
    import SystemPackage
#endif

public enum ProcessEvent: Sendable {
    public enum Pipeline: Hashable, Equatable {
        case standardOutput
        case standardError
    }

    case standardOutput([UInt8])
    case standardError([UInt8])

    public var pipeline: Pipeline {
        switch self {
        case .standardOutput: .standardOutput
        case .standardError: .standardError
        }
    }

    public func string(encoding: String.Encoding = .utf8) -> String? {
        switch self {
        case let .standardOutput(bytes), let .standardError(bytes):
            String(data: Data(bytes), encoding: encoding)
        }
    }

    public var isError: Bool {
        switch self {
        case .standardError: true
        case .standardOutput: false
        }
    }
}

public typealias CommandEvent = ProcessEvent

public enum CommandError: Error, Equatable, Sendable, CustomStringConvertible, LocalizedError {
    case executableNotFound(String)
    case terminated(Int32, stderr: String, command: [String])
    case signalled(Int32, command: [String])

    public var description: String {
        switch self {
        case let .executableNotFound(executable):
            return "Couldn't locate the executable '\(executable)' in the environment."
        case let .terminated(exitCode, stderr, command):
            let commandDescription = command.joined(separator: " ")
            let trimmedStandardError = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            let description = "The command '\(commandDescription)' terminated with the code \(exitCode)"
            return trimmedStandardError.isEmpty ? description : "\(description):\n\(trimmedStandardError)"
        case let .signalled(signal, command):
            return "The command '\(command.joined(separator: " "))' terminated after receiving a signal with code \(signal)"
        }
    }

    public var errorDescription: String? { description }
}

private actor StandardErrorCollector {
    private var value = ""

    func append(_ bytes: [UInt8]) {
        value.append(String(decoding: bytes, as: UTF8.self))
    }

    func collectedValue() -> String {
        value
    }
}

private final class ProcessOutputDrain: Sendable {
    private struct State {
        var exited = false
        var stopped = false
        var incomplete = false
        var activeHandlers = 0
        var bytesAfterExit: [ProcessEvent.Pipeline: Int] = [:]
        var lastActivity = ContinuousClock.now
        var exitedAt = ContinuousClock.now
        var forwardingTime: Duration = .zero
        var forwardingStarted: ContinuousClock.Instant?
    }

    private let state = Mutex(State())

    func shouldStop(hasBufferedData: Bool, pipeline: ProcessEvent.Pipeline) -> Bool {
        state.withLock { state in
            if state.stopped { return true }
            guard state.exited else { return false }
            let exhausted = state.bytesAfterExit[pipeline, default: 0] >= 8_000_000
            let now = ContinuousClock.now
            let waiting = state.exitedAt.duration(to: now) - state.forwardingTime
                - (state.forwardingStarted?.duration(to: now) ?? .zero)
            let idle = state.activeHandlers == 0 && !hasBufferedData
                && state.lastActivity.duration(to: now) >= .milliseconds(250)
            let deadline = !hasBufferedData && waiting >= .seconds(2)
            guard exhausted || idle || deadline else { return false }
            state.incomplete = true
            return true
        }
    }

    func forward(bytes: Int, pipeline: ProcessEvent.Pipeline, _ handler: () -> Void) {
        state.withLock { state in
            if state.exited, state.activeHandlers == 0 { state.forwardingStarted = .now }
            state.activeHandlers += 1
        }
        defer {
            state.withLock { state in
                state.activeHandlers -= 1
                state.lastActivity = .now
                if state.exited {
                    state.bytesAfterExit[pipeline, default: 0] += bytes
                    if state.activeHandlers == 0, let started = state.forwardingStarted {
                        state.forwardingTime += started.duration(to: state.lastActivity)
                        state.forwardingStarted = nil
                    }
                }
            }
        }
        handler()
    }

    func wait(
        stdout: AsyncThrowingStream<Never, Error>, stderr: AsyncThrowingStream<Never, Error>,
        onIncompleteOutput: @escaping @Sendable () -> Void
    ) async {
        state.withLock { state in
            state.exited = true
            state.lastActivity = .now
            state.exitedAt = state.lastActivity
            if state.activeHandlers > 0 { state.forwardingStarted = state.lastActivity }
        }
        do {
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask { for try await _ in stdout {} }
                group.addTask { for try await _ in stderr {} }
                try await group.waitForAll()
            }
        } catch { state.withLock { $0.incomplete = true } }
        let incomplete = state.withLock { state in
            state.stopped = true
            return state.incomplete || Task.isCancelled
        }
        if incomplete { onIncompleteOutput() }
    }
}

@Mockable
public protocol CommandRunning: Sendable {
    func run(
        arguments: [String],
        environment: [String: String],
        workingDirectory: Path.AbsolutePath?
    ) -> AsyncThrowingStream<ProcessEvent, any Error>

    /// Backpressured output with a bounded post-exit drain; incomplete output must not be parsed.
    func runWithOutputHandler(
        arguments: [String],
        environment: [String: String],
        workingDirectory: Path.AbsolutePath?,
        onIncompleteOutput: @escaping @Sendable () -> Void,
        onOutput: @escaping @Sendable (ProcessEvent) -> Void
    ) async throws

    /// Runs with inherited standard streams, preserving terminal detection and interactive behavior.
    func runInheritingOutput(
        arguments: [String],
        environment: [String: String],
        workingDirectory: Path.AbsolutePath?
    ) async throws

    /// Runs the command in a process group of its own, which cancellation terminates as a whole, so
    /// the processes the command starts go with it. The group is not the terminal's foreground one,
    /// so an interrupt at the terminal no longer reaches the command: use it only for commands that
    /// cancellation, such as a deadline, has to stop.
    func runInOwnProcessGroup(
        arguments: [String],
        environment: [String: String],
        workingDirectory: Path.AbsolutePath?
    ) -> AsyncThrowingStream<ProcessEvent, any Error>
}

extension CommandRunning {
    public func runWithOutputHandler(
        arguments: [String],
        environment: [String: String],
        workingDirectory: Path.AbsolutePath?,
        onIncompleteOutput _: @escaping @Sendable () -> Void = {},
        onOutput: @escaping @Sendable (ProcessEvent) -> Void
    ) async throws {
        for try await event in run(arguments: arguments, environment: environment, workingDirectory: workingDirectory) {
            onOutput(event)
        }
    }

    public func runInheritingOutput(
        arguments: [String],
        environment: [String: String],
        workingDirectory: Path.AbsolutePath?
    ) async throws {
        try await run(arguments: arguments, environment: environment, workingDirectory: workingDirectory)
            .pipedStream().awaitCompletion()
    }

    public func runInOwnProcessGroup(
        arguments: [String],
        environment: [String: String],
        workingDirectory: Path.AbsolutePath?
    ) -> AsyncThrowingStream<ProcessEvent, any Error> {
        run(arguments: arguments, environment: environment, workingDirectory: workingDirectory)
    }

    public func run(arguments: [String]) -> AsyncThrowingStream<ProcessEvent, any Error> {
        run(
            arguments: arguments,
            environment: ProcessInfo.processInfo.environment,
            workingDirectory: nil
        )
    }

    public func run(
        arguments: [String],
        environment: [String: String]
    ) -> AsyncThrowingStream<ProcessEvent, any Error> {
        run(arguments: arguments, environment: environment, workingDirectory: nil)
    }

    public func run(
        arguments: [String],
        workingDirectory: Path.AbsolutePath
    ) -> AsyncThrowingStream<ProcessEvent, any Error> {
        run(
            arguments: arguments,
            environment: ProcessInfo.processInfo.environment,
            workingDirectory: workingDirectory
        )
    }
}

extension AsyncThrowingStream where Element == ProcessEvent {
    public func concatenatedString(
        including: Set<ProcessEvent.Pipeline> = [.standardError, .standardOutput],
        encoding: String.Encoding = .utf8
    ) async throws -> String {
        // Decoded once at the end: a pipe chunk can end in the middle of a multi-byte character, and decoding chunks one by
        // one dropped every chunk that did.
        let bytes = try await reduce(into: [UInt8]()) { bytes, event in
            guard including.contains(event.pipeline) else { return }
            switch event {
            case let .standardOutput(chunk), let .standardError(chunk): bytes += chunk
            }
        }
        return String(data: Data(bytes), encoding: encoding) ?? ""
    }

    public func pipedStream() -> AsyncThrowingStream<Element, Error> {
        AsyncThrowingStream<Element, Error> { continuation in
            Task {
                do {
                    for try await event in self {
                        switch event {
                        case let .standardOutput(bytes): FileHandle.standardOutput.write(Data(bytes))
                        case let .standardError(bytes): FileHandle.standardError.write(Data(bytes))
                        }
                        continuation.yield(event)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
        }
    }

    public func awaitCompletion() async throws {
        for try await _ in self {}
    }
}

public struct CommandRunner: CommandRunning {
    private let processLimiter: AsyncResourceLimiter
    private let processStartedHook: (@Sendable () -> Void)?

    public init() {
        processLimiter = Self.sharedProcessLimiter
        processStartedHook = nil
    }

    init(maximumConcurrentProcesses: Int) {
        processLimiter = AsyncResourceLimiter(limit: maximumConcurrentProcesses)
        processStartedHook = nil
    }

    /// Lets tests hold the cooperative worker after spawning, before output consumption tasks can run.
    init(processStartedHook: @escaping @Sendable () -> Void) {
        processLimiter = Self.sharedProcessLimiter
        self.processStartedHook = processStartedHook
    }

    static let reservedFileDescriptors = 32
    static let fileDescriptorsPerProcess = 6
    static let maximumConcurrentProcesses = 256
    static let fallbackMaximumConcurrentProcesses = 16
    private static let gracefulShutdownDuration: Duration = .milliseconds(100)
    private static let sharedProcessLimiter = AsyncResourceLimiter(
        limitProvider: { systemMaximumConcurrentProcesses() }
    )

    private static func command(_ arguments: [String], environment: [String: String]) throws -> (Executable, Arguments) {
        var words = arguments[...]
        #if os(Windows)
            if words.first == "/usr/bin/env" { words = words.dropFirst() }
        #endif
        guard let name = words.first else { throw CommandError.executableNotFound("") }
        let parameters = Arguments(Array(words.dropFirst()))
        #if os(Windows)
            let path = try executablePath(name == "/usr/bin/swift" ? "swift" : name, environment: environment)
            return (.path(FilePath(path)), parameters)
        #else
            return (name.contains("/") ? .path(FilePath(name)) : .name(name), parameters)
        #endif
    }

    #if os(Windows)
        public static func executablePath(_ name: String, environment: [String: String]) throws -> String {
            let filename = (name as NSString).pathExtension.isEmpty ? name + ".exe" : name
            if name.contains("/") || name.contains("\\") { return filename }
            let path = environment.first { $0.key.uppercased() == "PATH" }?.value ?? ""
            for directory in path.split(separator: ";") {
                let folder = directory.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                let candidate = URL(fileURLWithPath: folder, isDirectory: true).appendingPathComponent(filename)
                if FileManager.default.fileExists(atPath: candidate.path) { return candidate.path }
            }
            throw CommandError.executableNotFound(name)
        }
    #endif

    public func run(
        arguments: [String],
        environment: [String: String],
        workingDirectory: Path.AbsolutePath?
    ) -> AsyncThrowingStream<ProcessEvent, any Error> {
        run(arguments: arguments, environment: environment, workingDirectory: workingDirectory, ownProcessGroup: false)
    }

    public func runWithOutputHandler(
        arguments: [String],
        environment: [String: String],
        workingDirectory: Path.AbsolutePath?,
        onIncompleteOutput: @escaping @Sendable () -> Void = {},
        onOutput: @escaping @Sendable (ProcessEvent) -> Void
    ) async throws {
        try await processLimiter.withPermit {
            let (executable, parameters) = try Self.command(arguments, environment: environment)
            var (options, subprocessEnvironment) = Self.spawnSettings(environment: environment)
            options.teardownSequence = [.gracefulShutDown(allowedDurationToNextStep: Self.gracefulShutdownDuration)]
            let configuration = Configuration(
                executable: executable,
                arguments: parameters,
                environment: subprocessEnvironment,
                workingDirectory: workingDirectory.map { FilePath($0.pathString) }, platformOptions: options
            )
            let stdout = try FileDescriptor.pipe()
            let stderr: (readEnd: FileDescriptor, writeEnd: FileDescriptor)
            do { stderr = try FileDescriptor.pipe() } catch {
                try? stdout.readEnd.close()
                try? stdout.writeEnd.close()
                throw error
            }
            let outputWriter = FileHandle(fileDescriptor: stdout.writeEnd.rawValue, closeOnDealloc: true)
            let errorWriter = FileHandle(fileDescriptor: stderr.writeEnd.rawValue, closeOnDealloc: true)
            defer {
                try? outputWriter.close()
                try? errorWriter.close()
            }
            let drain = ProcessOutputDrain()
            let output = FileHandle(fileDescriptor: stdout.readEnd.rawValue, closeOnDealloc: true)
                .consumeOutput(shouldStop: { drain.shouldStop(hasBufferedData: $0, pipeline: .standardOutput) }) { bytes in
                    drain.forward(bytes: bytes.count, pipeline: .standardOutput) { onOutput(.standardOutput(Array(bytes))) }
                }
            let errors = FileHandle(fileDescriptor: stderr.readEnd.rawValue, closeOnDealloc: true)
                .consumeOutput(shouldStop: { drain.shouldStop(hasBufferedData: $0, pipeline: .standardError) }) { bytes in
                    drain.forward(bytes: bytes.count, pipeline: .standardError) { onOutput(.standardError(Array(bytes))) }
                }
            var executionError: Error?
            do {
                let result = try await Subprocess.run(
                    configuration, input: .standardInput,
                    output: .fileDescriptor(stdout.writeEnd, closeAfterSpawningProcess: false),
                    error: .fileDescriptor(stderr.writeEnd, closeAfterSpawningProcess: false)
                ) { _ in
                    try? outputWriter.close()
                    try? errorWriter.close()
                    processStartedHook?()
                }
                if !result.terminationStatus.isSuccess {
                    switch result.terminationStatus {
                    case let .exited(code): throw CommandError.terminated(
                            Int32(truncatingIfNeeded: code),
                            stderr: "",
                            command: arguments
                        )
                    #if !os(Windows)
                        case let .signaled(signal): throw CommandError.signalled(signal, command: arguments)
                    #endif
                    }
                }
            } catch { executionError = error }
            try? outputWriter.close()
            try? errorWriter.close()
            await drain.wait(stdout: output, stderr: errors, onIncompleteOutput: onIncompleteOutput)
            if let executionError { throw executionError }
        }
    }

    public func runInheritingOutput(
        arguments: [String],
        environment: [String: String],
        workingDirectory: Path.AbsolutePath?
    ) async throws {
        try await processLimiter.withPermit {
            let (executable, parameters) = try Self.command(arguments, environment: environment)
            var (options, subprocessEnvironment) = Self.spawnSettings(environment: environment)
            options.teardownSequence = [.gracefulShutDown(allowedDurationToNextStep: Self.gracefulShutdownDuration)]
            let configuration = Configuration(
                executable: executable,
                arguments: parameters,
                environment: subprocessEnvironment,
                workingDirectory: workingDirectory.map { FilePath($0.pathString) },
                platformOptions: options
            )
            let result = try await Subprocess.run(
                configuration,
                input: .standardInput,
                output: .standardOutput,
                error: .standardError
            )
            guard result.terminationStatus.isSuccess else {
                switch result.terminationStatus {
                case let .exited(code): throw CommandError.terminated(
                        Int32(truncatingIfNeeded: code),
                        stderr: "",
                        command: arguments
                    )
                #if !os(Windows)
                    case let .signaled(signal): throw CommandError.signalled(signal, command: arguments)
                #endif
                }
            }
        }
    }

    public func runInOwnProcessGroup(
        arguments: [String],
        environment: [String: String],
        workingDirectory: Path.AbsolutePath?
    ) -> AsyncThrowingStream<ProcessEvent, any Error> {
        run(arguments: arguments, environment: environment, workingDirectory: workingDirectory, ownProcessGroup: true)
    }

    /// Inside a Cargo session, the jobserver pipes named by `CARGO_MAKEFLAGS` are passed to the child. Where they
    /// cannot be (Linux, where Subprocess closes every descriptor above standard error, or numbers that do not name a
    /// pipe in this process), the variable is dropped: rustc would warn that it cannot open them and run without
    /// Cargo's jobserver anyway.
    private static func spawnSettings(environment: [String: String]) -> (PlatformOptions, Environment) {
        var options = PlatformOptions()
        var environment = environment
        if environment["TUIST_CARGO_SESSION"] != nil,
           let authentication = environment["CARGO_MAKEFLAGS"]?.split(whereSeparator: \.isWhitespace).last(where: {
               $0.hasPrefix("--jobserver-auth=") || $0.hasPrefix("--jobserver-fds=")
           }),
           let value = authentication.split(separator: "=").last,
           case let descriptors = value.split(separator: ",").compactMap({ Int32($0) }),
           descriptors.count == 2
        {
            #if os(macOS)
                // A hook server runs probes with the hook's variables, and in that process the same numbers can be
                // any descriptor (a socket, a kqueue that cannot be inherited).
                if Set(descriptors).count == 2, descriptors.allSatisfy({ descriptor in
                    var info = stat()
                    return descriptor > 2 && fstat(descriptor, &info) == 0 && (info.st_mode & S_IFMT) == S_IFIFO
                }) {
                    options.preSpawnProcessConfigurator = { _, actions in
                        for descriptor in descriptors {
                            let result = posix_spawn_file_actions_addinherit_np(&actions, descriptor)
                            if result != 0 { throw POSIXError(POSIXErrorCode(rawValue: result) ?? .EINVAL) }
                        }
                    }
                } else {
                    environment["CARGO_MAKEFLAGS"] = nil
                }
            #else
                environment["CARGO_MAKEFLAGS"] = nil
            #endif
        }
        return (options, .custom(Dictionary(uniqueKeysWithValues: environment.map {
            (Environment.Key(rawValue: $0.key)!, $0.value)
        })))
    }

    private func run(
        arguments: [String],
        environment: [String: String],
        workingDirectory: Path.AbsolutePath?,
        ownProcessGroup: Bool
    ) -> AsyncThrowingStream<ProcessEvent, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await processLimiter.withPermit {
                        let (executable, parameters) = try Self.command(arguments, environment: environment)
                        var (platformOptions, subprocessEnvironment) = Self.spawnSettings(environment: environment)
                        platformOptions.teardownSequence = [
                            .gracefulShutDown(allowedDurationToNextStep: Self.gracefulShutdownDuration),
                        ]
                        #if !os(Windows)
                            if ownProcessGroup {
                                platformOptions.processGroupID = 0
                            }
                        #endif
                        let configuration = Configuration(
                            executable: executable,
                            arguments: parameters,
                            environment: subprocessEnvironment,
                            workingDirectory: workingDirectory.map { FilePath($0.pathString) },
                            platformOptions: platformOptions
                        )
                        let standardOutputPipe = try FileDescriptor.pipe()
                        let standardErrorPipe: (readEnd: FileDescriptor, writeEnd: FileDescriptor)
                        do {
                            standardErrorPipe = try FileDescriptor.pipe()
                        } catch {
                            try? standardOutputPipe.readEnd.close()
                            try? standardOutputPipe.writeEnd.close()
                            throw error
                        }
                        let standardOutput = FileHandle(fileDescriptor: standardOutputPipe.readEnd.rawValue, closeOnDealloc: true)
                        let standardError = FileHandle(fileDescriptor: standardErrorPipe.readEnd.rawValue, closeOnDealloc: true)
                        let standardErrorCollector = StandardErrorCollector()
                        // Arm both dedicated readers before spawning. Starting them inside the consumption tasks
                        // leaves the child blocked on a full pipe when the cooperative pool is congested.
                        let standardOutputStream = standardOutput.byteStream()
                        let standardErrorStream = standardError.byteStream()
                        let result = try await Subprocess.run(
                            configuration,
                            input: .standardInput,
                            output: .fileDescriptor(standardOutputPipe.writeEnd, closeAfterSpawningProcess: true),
                            error: .fileDescriptor(standardErrorPipe.writeEnd, closeAfterSpawningProcess: true)
                        ) { execution in
                            processStartedHook?()
                            try await withTaskCancellationHandler {
                                try await withThrowingTaskGroup(of: Void.self) { group in
                                    group.addTask {
                                        for try await data in standardOutputStream {
                                            continuation.yield(.standardOutput(Array(data)))
                                        }
                                    }
                                    group.addTask {
                                        for try await data in standardErrorStream {
                                            let bytes = Array(data)
                                            await standardErrorCollector.append(bytes)
                                            continuation.yield(.standardError(bytes))
                                        }
                                    }
                                    try await group.waitForAll()
                                }
                            } onCancel: {
                                #if !os(Windows)
                                    if ownProcessGroup {
                                        try? execution.send(signal: .terminate, toProcessGroup: true)
                                    }
                                #endif
                            }
                            #if !os(Windows)
                                // Subprocess's own teardown only signals the leader. This runs before
                                // Subprocess reaps the leader, so the group's id cannot have been reused.
                                if ownProcessGroup, Task.isCancelled {
                                    await Task.detached { try? await Task.sleep(for: Self.gracefulShutdownDuration) }.value
                                    try? execution.send(signal: .kill, toProcessGroup: true)
                                }
                            #endif
                        }

                        guard result.terminationStatus.isSuccess else {
                            switch result.terminationStatus {
                            case let .exited(exitCode):
                                throw CommandError.terminated(
                                    Int32(truncatingIfNeeded: exitCode),
                                    stderr: await standardErrorCollector.collectedValue(),
                                    command: arguments
                                )
                            #if !os(Windows)
                                case let .signaled(signal):
                                    throw CommandError.signalled(signal, command: arguments)
                            #endif
                            }
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
