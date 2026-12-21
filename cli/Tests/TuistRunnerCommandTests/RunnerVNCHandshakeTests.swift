import Foundation
import Testing
#if canImport(CommonCrypto)
    import CommonCrypto
#endif

import TestCoverageAttribution
@testable import TuistRunnerCommand

/// Replays fixed input and records what the handshake wrote.
private actor ScriptedStream: RunnerVNCByteStream {
    private var input: Data
    private(set) var output = Data()

    init(_ input: Data) {
        self.input = input
    }

    func read(_ count: Int) async throws -> Data {
        guard input.count >= count else { throw RunnerVNCError.closed }
        let result = Data(input.prefix(count))
        input = Data(input.dropFirst(count))
        return result
    }

    func write(_ data: Data) async throws {
        output.append(data)
    }
}

@Suite(.coverageAttribution)
struct RunnerVNCHandshakeTests {
    private let version = Data("RFB 003.008\n".utf8)
    private let challenge = Data((0 ..< 16).map { UInt8($0) })
    /// DES of bytes 0...15 keyed by bit-reversed "tuistvnc", computed independently with Go's crypto/des, the same
    /// algorithm tart-kubelet's relay uses against Tart's VNC server.
    private let expectedResponse = Data([
        0xDD, 0x6B, 0x94, 0x32, 0xB8, 0xD9, 0x57, 0x01, 0xCB, 0x18, 0x89, 0x22, 0xD9, 0x7F, 0x27, 0x26,
    ])

    /// What the relay sends: its version, a list offering only no authentication, then a successful result.
    private var relayInput: Data { version + Data([1, 1]) + Data([0, 0, 0, 0]) }

    @Test func authenticationResponseMatchesReferenceDES() {
        #expect(RunnerVNCHandshake.authenticationResponse(password: "tuistvnc", challenge: challenge) == expectedResponse)
    }

    #if canImport(CommonCrypto)
        /// The CLI's own DES runs on Linux too, where no system DES exists, so compare it with the system's here on
        /// enough random keys and blocks to look up every substitution box entry.
        @Test func desMatchesCommonCrypto() {
            for _ in 0 ..< 1000 {
                let key = UInt64.random(in: .min ... .max)
                let block = UInt64.random(in: .min ... .max)
                let keyBytes = withUnsafeBytes(of: key.bigEndian) { [UInt8]($0) }
                let blockBytes = withUnsafeBytes(of: block.bigEndian) { [UInt8]($0) }
                var output = [UInt8](repeating: 0, count: 8)
                var written = 0
                let status = CCCrypt(
                    CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmDES), CCOptions(kCCOptionECBMode),
                    keyBytes, kCCKeySizeDES, nil, blockBytes, 8, &output, 8, &written
                )
                #expect(status == kCCSuccess)
                let expected = output.reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
                #expect(RunnerVNCDES.encrypt(block: block, key: key) == expected, "key \(key), block \(block)")
            }
        }
    #endif

    @Test func offersTheViewerAPasswordWhileTheRelayGetsNoAuthentication() async throws {
        let relay = ScriptedStream(relayInput)
        let viewer = ScriptedStream(version + Data([2]) + expectedResponse)

        try await RunnerVNCHandshake.bridge(viewer: viewer, relay: relay, password: "tuistvnc", challenge: { challenge })

        #expect(await relay.output == version + Data([1]))
        #expect(await viewer.output == version + Data([1, 2]) + challenge + Data([0, 0, 0, 0]))
    }

    /// macOS Screen Sharing answers Apple's RFB 3.889. Passed on unchanged, Tart's VNC server would expect Apple's
    /// authentication and the relay would drop the connection.
    @Test func speaksStandardRFB38ToBothSidesWhenTheViewerAnswersApplesVersion() async throws {
        let apple = Data("RFB 003.889\n".utf8)
        let relay = ScriptedStream(apple + Data([1, 1]) + Data([0, 0, 0, 0]))
        let viewer = ScriptedStream(apple + Data([2]) + expectedResponse)

        try await RunnerVNCHandshake.bridge(viewer: viewer, relay: relay, password: "tuistvnc", challenge: { challenge })

        #expect(await relay.output == version + Data([1]))
        #expect(await viewer.output == version + Data([1, 2]) + challenge + Data([0, 0, 0, 0]))
    }

    @Test func rejectsAWrongPassword() async throws {
        let relay = ScriptedStream(relayInput)
        let viewer = ScriptedStream(version + Data([2]) + Data(repeating: 0, count: 16))

        await #expect(throws: RunnerVNCError.authenticationFailed) {
            try await RunnerVNCHandshake.bridge(viewer: viewer, relay: relay, password: "tuistvnc", challenge: { challenge })
        }
        let output = await viewer.output
        #expect(output.dropFirst(version.count + 2 + 16).prefix(4) == Data([0, 0, 0, 1]))
    }

    @Test func usesTheRFB33HandshakeForOldViewers() async throws {
        let old = Data("RFB 003.003\n".utf8)
        // A 3.3 relay names the security type itself and sends no result for no authentication.
        let relay = ScriptedStream(old + Data([0, 0, 0, 1]))
        let viewer = ScriptedStream(old + expectedResponse)

        try await RunnerVNCHandshake.bridge(viewer: viewer, relay: relay, password: "tuistvnc", challenge: { challenge })

        #expect(await viewer.output == old + Data([0, 0, 0, 2]) + challenge + Data([0, 0, 0, 0]))
    }
}
