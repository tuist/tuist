import Foundation
import Testing

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif

import TestCoverageAttribution
@testable import TuistRunnerCommand

@Suite(.coverageAttribution)
struct RunnerVNCStreamTests {
    @Test(.timeLimit(.minutes(1))) func socketReadCombinesBufferedBytesWithTheNextPacket() async throws {
        var sockets: [Int32] = [-1, -1]
        #if canImport(Darwin) || canImport(Musl)
            let result = socketpair(AF_UNIX, SOCK_STREAM, 0, &sockets)
        #else
            let result = socketpair(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0, &sockets)
        #endif
        try #require(result == 0)
        defer {
            close(sockets[0])
            close(sockets[1])
        }
        let reader = RunnerVNCSocketStream(fd: sockets[0])
        let writer = RunnerVNCSocketStream(fd: sockets[1])

        try await writer.write(Data([10, 20, 30]))
        #expect(try await reader.read(1) == Data([10]))
        try await writer.write(Data([40, 50, 60]))

        #expect(try await reader.read(4) == Data([20, 30, 40, 50]))
        #expect(await reader.nextChunk() == Data([60]))
    }

    @Test(.timeLimit(.minutes(1))) func webSocketReadReportsFailureWhenBufferedBytesAreInsufficient() async throws {
        let task = URLSession.shared.webSocketTask(with: try #require(URL(string: "ws://127.0.0.1:1")))
        task.cancel(with: .goingAway, reason: nil)
        let reader = RunnerVNCWebSocketStream(task: task, received: Data([10, 20]))

        await #expect(throws: (any Error).self) {
            try await reader.read(4)
        }
    }
}
