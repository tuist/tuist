import Foundation
import Mockable
import TestCoverageAttribution
import Testing
import TuistServer
@testable import TuistSandboxCommand

@Suite(.coverageAttribution)
struct SandboxRemoteTests {
    private static let serverURL = URL(string: "https://sandbox-tests.tuist.dev")!
    private static let sandboxID = "a57a427c-1ffc-476f-9282-558ff3f61585"
    private static let commandID = "6a1c0d2e-3b4f-4a5b-9c6d-7e8f90a1b2c3"

    private let sandboxesService = MockSandboxesServicing()

    private var remote: SandboxRemote {
        var remote = SandboxRemote(
            accountHandle: "account",
            serverURL: Self.serverURL,
            sandboxID: Self.sandboxID,
            sandboxesService: sandboxesService
        )
        remote.sleep = { _ in }
        return remote
    }

    private static func lines(_ json: String...) throws -> AsyncThrowingStream<ServerSandboxCommandLogLine, any Error> {
        let decoded = try json.map { try JSONDecoder().decode(ServerSandboxCommandLogLine.self, from: Data($0.utf8)) }
        return AsyncThrowingStream { continuation in
            decoded.forEach { continuation.yield($0) }
            continuation.finish()
        }
    }

    @Test
    func followResumesFromTheLastOffsetsAfterAFailedReadAndAnUnavailableHost() async throws {
        // The first stream ends with an `error` line, which the server sends when a read fails mid-stream.
        given(sandboxesService).streamSandboxCommandLogs(
            accountHandle: .any, serverURL: .any, sandboxID: .any, commandID: .any,
            stdoutOffset: .value(0), stderrOffset: .value(0)
        ).willReturn(try Self.lines(
            #"{"type":"stdout","data":"abc","offset":3}"#,
            #"{"type":"error","message":"No sandbox node has memory or disk left for this sandbox."}"#
        ))
        let calls = Counter()
        let resumed = try Self.lines(
            #"{"type":"stdout","data":"def","offset":6}"#,
            #"{"type":"stderr","data":"warning","offset":7}"#,
            #"{"type":"exit","status":"exited","exit_code":65}"#
        )
        given(sandboxesService).streamSandboxCommandLogs(
            accountHandle: .any, serverURL: .any, sandboxID: .any, commandID: .any,
            stdoutOffset: .value(3), stderrOffset: .value(0)
        ).willProduce { _, _, _, _, _, _ in
            if calls.increment() == 1 { throw SandboxesServiceError.unavailable("No sandbox node") }
            return resumed
        }

        var stdout = ""
        var stderr = ""
        let exit = try await remote.follow(Self.commandID) { isStandardError, data in
            if isStandardError { stderr += data } else { stdout += data }
        }

        #expect(exit == SandboxRemote.Exit(status: "exited", exitCode: 65))
        #expect(stdout == "abcdef")
        #expect(stderr == "warning")
        #expect(calls.value == 2)
    }

    @Test
    func followReturnsAtTheDeadlineWithTheOffsetsItReachedWhileTheCommandRuns() async throws {
        // The stream sends one line and then nothing, as while a build runs quietly; following must not hang on it.
        let open = OpenStreams()
        given(sandboxesService).streamSandboxCommandLogs(
            accountHandle: .any, serverURL: .any, sandboxID: .any, commandID: .value(Self.commandID),
            stdoutOffset: .value(5), stderrOffset: .value(2)
        ).willReturn(open.stream(try Self.lines(#"{"type":"stdout","data":"abc","offset":8}"#)))

        var offsets = SandboxRemote.Offsets(stdout: 5, stderr: 2)
        var stdout = ""
        let started = Date()
        let deadline = Date().addingTimeInterval(0.5)
        let exit = try await remote.follow(Self.commandID, offsets: &offsets, until: deadline) { _, data in stdout += data }

        #expect(exit == nil)
        #expect(offsets == SandboxRemote.Offsets(stdout: 8, stderr: 2))
        #expect(stdout == "abc")
        #expect(Date().timeIntervalSince(started) < 5)
    }

    @Test
    func followStopsAtOnceWhenTheCommandIsGone() async throws {
        given(sandboxesService).streamSandboxCommandLogs(
            accountHandle: .any, serverURL: .any, sandboxID: .any, commandID: .any, stdoutOffset: .any, stderrOffset: .any
        ).willThrow(SandboxesServiceError.notFound("Command not found."))

        await #expect(throws: SandboxesServiceError.notFound("Command not found.")) {
            _ = try await remote.follow(Self.commandID) { _, _ in }
        }
        verify(sandboxesService).streamSandboxCommandLogs(
            accountHandle: .any, serverURL: .any, sandboxID: .any, commandID: .any, stdoutOffset: .any, stderrOffset: .any
        ).called(1)
    }

    @Test(arguments: ["host_replaced", "archived_image_downloading"])
    func startDoesNotWaitForAnUnavailableAnswerThatWaitingDoesNotClear(code: String) async throws {
        let unavailable = SandboxesServiceError.unavailable(.init(message: "Not now.", code: code))
        given(sandboxesService).startSandboxCommand(
            accountHandle: .any, serverURL: .any, sandboxID: .any, id: .any, command: .any, cwd: .any,
            environment: .any, stdin: .any, timeoutMs: .any, background: .any, waitSeconds: .any
        ).willThrow(unavailable)

        await #expect(throws: unavailable) { _ = try await remote.start("make") }
        verify(sandboxesService).startSandboxCommand(
            accountHandle: .any, serverURL: .any, sandboxID: .any, id: .any, command: .any, cwd: .any,
            environment: .any, stdin: .any, timeoutMs: .any, background: .any, waitSeconds: .any
        ).called(1)
    }

    @Test
    func startWaitsForTheHostWhileTheServerHasNoNodeAndRepeatsTheNoticeEveryMinute() async throws {
        let calls = Counter()
        let command: ServerSandboxCommand = try JSONDecoder.iso8601.decode(
            ServerSandboxCommand.self,
            from: Data(#"""
            {"id":"\#(Self.commandID)","command":"make","stdin":false,"status":"running",
             "started_at":"2026-11-08T10:00:00Z","deadline_at":"2026-11-08T11:00:00Z"}
            """#.utf8)
        )
        given(sandboxesService).startSandboxCommand(
            accountHandle: .any, serverURL: .any, sandboxID: .any, id: .any, command: .value("make"), cwd: .any,
            environment: .any, stdin: .any, timeoutMs: .any, background: .any, waitSeconds: .any
        ).willProduce { _, _, _, _, _, _, _, _, _, _, _ in
            // Retries back off 2, 4 and then 5 seconds, so the fourteenth refusal comes a minute in.
            if calls.increment() <= 14 { throw SandboxesServiceError.unavailable("The Mac is busy with CI jobs.") }
            return command
        }
        let notices = Notices()
        var remote = remote
        remote.onWait = { notices.append($0) }

        let started = try await remote.start("make")

        #expect(started.id == Self.commandID)
        #expect(calls.value == 15)
        #expect(notices.values == [
            "Waiting for a sandbox host: The Mac is busy with CI jobs.",
            "Still waiting for a sandbox host after 1 min: The Mac is busy with CI jobs.",
        ])
    }

    @Test
    func uploadSplitsStdinAtTheServersLimitAndClosesItWithTheLastPiece() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("sandbox-upload-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: file) }
        let size = SandboxRemote.stdinChunkBytes + 10
        try Data((0 ..< size).map { UInt8($0 % 251) }).write(to: file)
        let command: ServerSandboxCommand = try JSONDecoder.iso8601.decode(
            ServerSandboxCommand.self,
            from: Data(#"""
            {"id":"\#(Self.commandID)","command":"cat","stdin":true,"status":"running",
             "started_at":"2026-11-08T10:00:00Z","deadline_at":"2026-11-08T11:00:00Z"}
            """#.utf8)
        )
        given(sandboxesService).startSandboxCommand(
            accountHandle: .any, serverURL: .any, sandboxID: .any, id: .any, command: .any, cwd: .any,
            environment: .value(["TUIST_UPLOAD": "/remote/upload"]), stdin: .value(true), timeoutMs: .any,
            background: .any, waitSeconds: .any
        ).willReturn(command)
        let writes = Recorder()
        given(sandboxesService).writeSandboxCommandStdin(
            accountHandle: .any, serverURL: .any, sandboxID: .any, commandID: .value(Self.commandID), data: .any,
            offset: .any, close: .any
        ).willProduce { _, _, _, _, data, offset, close in writes.append(data, offset, close) }
        given(sandboxesService).streamSandboxCommandLogs(
            accountHandle: .any, serverURL: .any, sandboxID: .any, commandID: .any, stdoutOffset: .any, stderrOffset: .any
        ).willReturn(try Self.lines(#"{"type":"exit","status":"exited","exit_code":0}"#))

        try await remote.upload(file, to: "/remote/upload")

        #expect(writes.entries.map(\.data.count) == [SandboxRemote.stdinChunkBytes, 10])
        #expect(writes.entries.map(\.offset) == [0, SandboxRemote.stdinChunkBytes])
        #expect(writes.entries.map(\.close) == [false, true])
        #expect(Data(writes.entries.flatMap(\.data)) == (try Data(contentsOf: file)))
    }

    @Test
    func startSendsTheSameIDAgainAfterAGatewayError() async throws {
        let command: ServerSandboxCommand = try JSONDecoder.iso8601.decode(
            ServerSandboxCommand.self,
            from: Data(#"""
            {"id":"\#(Self.commandID)","command":"make","stdin":false,"status":"running",
             "started_at":"2026-11-08T10:00:00Z","deadline_at":"2026-11-08T11:00:00Z"}
            """#.utf8)
        )
        let ids = Recorder()
        given(sandboxesService).startSandboxCommand(
            accountHandle: .any, serverURL: .any, sandboxID: .any, id: .any, command: .any, cwd: .any,
            environment: .any, stdin: .any, timeoutMs: .any, background: .any, waitSeconds: .any
        ).willProduce { _, _, _, id, _, _, _, _, _, _, _ in
            ids.append(Data(id.utf8), 0, false)
            if ids.entries.count == 1 { throw SandboxesServiceError.unknownError(502) }
            return command
        }

        let started = try await remote.start("make")

        #expect(started.id == Self.commandID)
        #expect(ids.entries.count == 2)
        #expect(Set(ids.entries.map(\.data)).count == 1)
        #expect(UUID(uuidString: String(decoding: ids.entries[0].data, as: UTF8.self)) != nil)
    }

    @Test
    func stdinWritesAreSentAgainAtTheSameOffsetAfterAGatewayErrorButNotAfterARefusal() async throws {
        let writes = Recorder()
        given(sandboxesService).writeSandboxCommandStdin(
            accountHandle: .any, serverURL: .any, sandboxID: .any, commandID: .any, data: .any, offset: .any, close: .any
        ).willProduce { _, _, _, _, data, offset, close in
            writes.append(data, offset, close)
            if writes.entries.count == 1 { throw SandboxesServiceError.unknownError(502) }
            if String(decoding: data, as: UTF8.self) == "refused" {
                throw SandboxesServiceError.refused("The command's stdin is closed.")
            }
        }

        let after = try await remote.writeStdin(Self.commandID, at: 7, Data("abc".utf8), close: false)
        await #expect(throws: SandboxesServiceError.refused("The command's stdin is closed.")) {
            try await remote.writeStdin(Self.commandID, at: after, Data("refused".utf8))
        }

        #expect(after == 10)
        #expect(writes.entries.map(\.offset) == [7, 7, 10])
        #expect(writes.entries.map(\.close) == [false, false, true])
    }

    @Test
    func base64DecodingIsIndependentOfWhereTheStreamSplitsIt() throws {
        let encoded = Data((0 ..< 1000).map { UInt8($0 % 256) }).base64EncodedString(options: .lineLength76Characters)
        var decoder = Base64StreamDecoder()
        var decoded = Data()
        var rest = Substring(encoded)
        for size in [1, 2, 3, 5, 7, 77, 300] where !rest.isEmpty {
            decoded += try decoder.decode(String(rest.prefix(size)))
            rest = rest.dropFirst(size)
        }
        decoded += try decoder.decode(String(rest))
        decoded += try decoder.finish()

        #expect(decoded == Data((0 ..< 1000).map { UInt8($0 % 256) }))
    }
}

/// Streams that send their lines and then stay open, like a log stream of a command that prints nothing for a while.
final class OpenStreams: @unchecked Sendable {
    private let lock = NSLock()
    private var continuations: [AsyncThrowingStream<ServerSandboxCommandLogLine, any Error>.Continuation] = []

    func stream(
        _ lines: AsyncThrowingStream<ServerSandboxCommandLogLine, any Error>
    ) -> AsyncThrowingStream<ServerSandboxCommandLogLine, any Error> {
        AsyncThrowingStream { continuation in
            lock.withLock { continuations.append(continuation) }
            Task {
                for try await line in lines {
                    continuation.yield(line)
                }
            }
        }
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var value: Int { lock.withLock { count } }

    @discardableResult func increment() -> Int {
        lock.withLock {
            count += 1
            return count
        }
    }
}

private final class Notices: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [String] = []

    var values: [String] { lock.withLock { recorded } }

    func append(_ notice: String) {
        lock.withLock { recorded.append(notice) }
    }
}

private final class Recorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [(data: Data, offset: Int, close: Bool)] = []

    var entries: [(data: Data, offset: Int, close: Bool)] { lock.withLock { recorded } }

    func append(_ data: Data, _ offset: Int, _ close: Bool) {
        lock.withLock { recorded.append((data, offset, close)) }
    }
}

extension JSONDecoder {
    fileprivate static var iso8601: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
