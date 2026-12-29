import Darwin
import Foundation

public struct XCResultToolOutput: Sendable {
    public let standardOutput: String
    public let standardError: String
    public let succeeded: Bool

    public init(standardOutput: String, standardError: String, succeeded: Bool) {
        self.standardOutput = standardOutput
        self.standardError = standardError
        self.succeeded = succeeded
    }
}

/// The parser invokes Xcode tools at this boundary so parser tests can provide fixture output.
public typealias XCResultToolExecuting = @Sendable ([String]) async throws -> XCResultToolOutput

/// Like `XCResultToolExecuting`, with standard output written to the given file instead of
/// returned, for output too large to hold in memory. The returned output's `standardOutput` is
/// empty.
public typealias XCResultToolFileExecuting = @Sendable ([String], URL) async throws -> XCResultToolOutput

public func executeXCResultTool(_ arguments: [String]) async throws -> XCResultToolOutput {
    let outputURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: outputURL) }
    let output = try await executeXCResultTool(arguments, standardOutputTo: outputURL)
    return XCResultToolOutput(
        standardOutput: try String(contentsOf: outputURL, encoding: .utf8),
        standardError: output.standardError,
        succeeded: output.succeeded
    )
}

public func executeXCResultTool(_ arguments: [String], standardOutputTo outputURL: URL) async throws -> XCResultToolOutput {
    guard let executableName = arguments.first else {
        throw XCResultToolError.missingExecutable
    }

    let errorURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: errorURL) }

    FileManager.default.createFile(atPath: outputURL.path, contents: nil)
    FileManager.default.createFile(atPath: errorURL.path, contents: nil)
    let outputHandle = try FileHandle(forWritingTo: outputURL)
    let errorHandle = try FileHandle(forWritingTo: errorURL)
    defer {
        try? outputHandle.close()
        try? errorHandle.close()
    }

    let process = XCResultToolProcess()
    if executableName.contains("/") {
        try await process.run(
            executableURL: URL(fileURLWithPath: executableName),
            arguments: Array(arguments.dropFirst()),
            standardOutput: outputHandle,
            standardError: errorHandle
        )
    } else {
        try await process.run(
            executableURL: URL(fileURLWithPath: "/usr/bin/env"),
            arguments: arguments,
            standardOutput: outputHandle,
            standardError: errorHandle
        )
    }

    return XCResultToolOutput(
        standardOutput: "",
        // Diagnostics only: never fail a command because its stderr is not valid UTF-8.
        standardError: String(decoding: try Data(contentsOf: errorURL), as: UTF8.self),
        succeeded: process.terminationStatus == 0
    )
}

private final class XCResultToolProcess: @unchecked Sendable {
    private let lock = NSLock()
    private var processIdentifier: pid_t?
    private var isCancelled = false

    private(set) var terminationStatus: Int32 = -1

    func run(
        executableURL: URL,
        arguments: [String],
        standardOutput: FileHandle,
        standardError: FileHandle
    ) async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                do {
                    let processIdentifier = try spawn(
                        executableURL: executableURL,
                        arguments: arguments,
                        standardOutput: standardOutput,
                        standardError: standardError
                    )
                    lock.withLock {
                        self.processIdentifier = processIdentifier
                        if isCancelled {
                            kill(processIdentifier, SIGKILL)
                        }
                    }
                    DispatchQueue.global().async {
                        do {
                            self.terminationStatus = try self.waitForExit(of: processIdentifier)
                            continuation.resume()
                        } catch {
                            continuation.resume(throwing: error)
                        }
                    }
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        } onCancel: {
            lock.withLock {
                isCancelled = true
                if let processIdentifier {
                    kill(processIdentifier, SIGKILL)
                }
            }
        }
    }

    private func spawn(
        executableURL: URL,
        arguments: [String],
        standardOutput: FileHandle,
        standardError: FileHandle
    ) throws -> pid_t {
        var attributes: posix_spawnattr_t?
        guard posix_spawnattr_init(&attributes) == 0 else {
            throw POSIXError(.EIO)
        }
        defer { posix_spawnattr_destroy(&attributes) }
        var defaultSignals = sigset_t()
        sigfillset(&defaultSignals)
        sigdelset(&defaultSignals, SIGKILL)
        sigdelset(&defaultSignals, SIGSTOP)
        var signalMask = sigset_t()
        sigemptyset(&signalMask)
        guard posix_spawnattr_setsigmask(&attributes, &signalMask) == 0,
              posix_spawnattr_setsigdefault(&attributes, &defaultSignals) == 0,
              posix_spawnattr_setflags(
                  &attributes,
                  Int16(POSIX_SPAWN_START_SUSPENDED | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK)
              ) == 0
        else {
            throw POSIXError(.EIO)
        }

        var actions: posix_spawn_file_actions_t?
        guard posix_spawn_file_actions_init(&actions) == 0 else {
            throw POSIXError(.EIO)
        }
        defer { posix_spawn_file_actions_destroy(&actions) }
        guard posix_spawn_file_actions_adddup2(&actions, standardOutput.fileDescriptor, STDOUT_FILENO) == 0,
              posix_spawn_file_actions_adddup2(&actions, standardError.fileDescriptor, STDERR_FILENO) == 0
        else {
            throw POSIXError(.EIO)
        }

        let command = [executableURL.path] + arguments
        let commandPointers = command.map { strdup($0) }
        defer { commandPointers.forEach { free($0) } }
        var argv = commandPointers + [nil]
        var processIdentifier: pid_t = 0
        let result = posix_spawn(
            &processIdentifier,
            executableURL.path,
            &actions,
            &attributes,
            &argv,
            environ
        )
        guard result == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: result) ?? .EIO)
        }

        let queue = kqueue()
        guard queue >= 0 else {
            kill(processIdentifier, SIGKILL)
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        lock.withLock {
            exitQueue = queue
        }

        var change = kevent()
        change.ident = UInt(processIdentifier)
        change.filter = Int16(EVFILT_PROC)
        change.flags = UInt16(EV_ADD | EV_ENABLE)
        change.fflags = NOTE_EXIT | UInt32(NOTE_EXITSTATUS)
        guard kevent(queue, &change, 1, nil, 0, nil) == 0 else {
            close(queue)
            kill(processIdentifier, SIGKILL)
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        kill(processIdentifier, SIGCONT)
        return processIdentifier
    }

    private var exitQueue: Int32?

    private func waitForExit(of processIdentifier: pid_t) throws -> Int32 {
        guard let queue = lock.withLock({ exitQueue }) else {
            throw POSIXError(.EIO)
        }
        defer {
            close(queue)
            lock.withLock {
                exitQueue = nil
                self.processIdentifier = nil
            }
        }

        var event = kevent()
        guard kevent(queue, nil, 0, &event, 1, nil) == 1 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        guard event.ident == UInt(processIdentifier), event.filter == Int16(EVFILT_PROC) else {
            throw POSIXError(.EIO)
        }
        // Cancellation runs under the same lock, so it must not be held while reaping.
        lock.withLock { self.processIdentifier = nil }
        try reapExitedChild(processIdentifier)
        return Int32(event.data)
    }
}

/// The event preserves the status even when the host auto-reaps children.
/// Ordinary hosts still need waitpid to release the exited process.
///
/// Never blocks: a host that ignores SIGCHLD, like the BEAM, gets `NOTE_EXIT` before the kernel
/// reaps the child, and a blocking `waitpid` that reaches the child in between sleeps until every
/// other child of the host has exited too.
func reapExitedChild(_ processIdentifier: pid_t) throws {
    let deadline = Date().addingTimeInterval(5)
    while true {
        let result = waitpid(processIdentifier, nil, WNOHANG)
        if result == processIdentifier { return }
        if result == -1 {
            if errno == EINTR { continue }
            if errno == ECHILD { return }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        if Date() >= deadline { return }
        usleep(1000)
    }
}

public enum XCResultToolError: Error, LocalizedError {
    case missingExecutable
    case missingObject(command: [String], standardError: String)
    case terminated(command: [String], standardError: String)

    public var errorDescription: String? {
        switch self {
        case .missingExecutable:
            return "The command is missing an executable name."
        case let .missingObject(command, standardError), let .terminated(command, standardError):
            let description = "The command '\(command.joined(separator: " "))' terminated unsuccessfully"
            let trimmedStandardError = standardError.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmedStandardError.isEmpty ? description : "\(description):\n\(trimmedStandardError)"
        }
    }
}

extension XCResultToolOutput {
    func requireSuccess(for command: [String]) throws {
        guard succeeded else {
            // xcresulttool only exposes these diagnostics on stderr. Interpret them here,
            // before callers turn typed failures into human-readable descriptions.
            // Both mean the bundle's object database cannot serve what the bundle
            // references, and neither changes on replay: an object is missing, or an
            // object's file is corrupted. Xcode reports the latter as
            // `XCResultKit_CASDB.FileBackedCASDatabase.Error error 1`, which a truncated
            // or garbled `Data/refs.0~*` file reproduces. Other codes of that error,
            // such as a file system failure, may be environmental and stay retryable.
            if command == ["xcresulttool", "get", "test-results", "tests"],
               standardError.split(whereSeparator: \.isNewline).contains(where: {
                   $0.hasPrefix("Error: item missing for id ") || $0.contains("FileBackedCASDatabase.Error error 1.)")
               })
            {
                throw XCResultToolError.missingObject(command: command, standardError: standardError)
            }
            throw XCResultToolError.terminated(command: command, standardError: standardError)
        }
    }
}
