import Foundation

enum RunnerVNCError: LocalizedError, Equatable {
    case closed
    case invalidVersion
    case unsupportedSecurity
    case authenticationFailed
    case relayUnavailable
    case listenFailed(Int, String)

    var errorDescription: String? {
        switch self {
        case .closed:
            return "The connection closed during the VNC handshake."
        case .invalidVersion:
            return "The other side does not speak VNC."
        case .unsupportedSecurity:
            return "The VNC viewer and the runner could not agree on authentication."
        case .authenticationFailed:
            return "The VNC viewer sent the wrong password."
        case .relayUnavailable:
            return "The runner's screen did not become available. Make sure the job is still running, then retry."
        case let .listenFailed(port, reason):
            return "Could not listen on 127.0.0.1:\(port): \(reason)"
        }
    }
}

protocol RunnerVNCByteStream: Sendable {
    /// Exactly `count` bytes, or `RunnerVNCError.closed` when the stream ends first.
    func read(_ count: Int) async throws -> Data
    func write(_ data: Data) async throws
}

/// Joins a local VNC viewer to the runner's relay. The relay has already answered the VM's VNC password and offers the
/// viewer no authentication (`vnc_forwarder.go` in tart-kubelet), which macOS Screen Sharing refuses to connect to. So
/// the bridge completes that no-authentication handshake with the relay and offers the viewer VNC Authentication with
/// a password of its own, then leaves the rest of the protocol to pass through unchanged.
enum RunnerVNCHandshake {
    static let securityNone: UInt8 = 1
    static let securityVNCAuthentication: UInt8 = 2

    /// Runs the handshake.
    static func bridge(
        viewer: some RunnerVNCByteStream,
        relay: some RunnerVNCByteStream,
        password: String,
        challenge: () -> Data = { Data((0 ..< 16).map { _ in UInt8.random(in: .min ... .max) }) }
    ) async throws {
        let relayVersion = try await relay.read(12)
        guard relayVersion.starts(with: Data("RFB ".utf8)) else { throw RunnerVNCError.invalidVersion }
        try await viewer.write(relayVersion)
        let viewerVersion = try await viewer.read(12)
        guard viewerVersion.starts(with: Data("RFB ".utf8)) else { throw RunnerVNCError.invalidVersion }
        try await relay.write(viewerVersion)

        // The relay decides between the RFB 3.3 and 3.7+ security handshakes from the viewer's version, and sends a
        // security result after choosing no authentication even in 3.7, where the protocol has none.
        let minorDigits = viewerVersion[viewerVersion.startIndex + 8 ..< viewerVersion.startIndex + 11]
        let minor = String(bytes: minorDigits, encoding: .ascii).flatMap { Int($0) } ?? 3
        if minor < 7 {
            guard try await uint32(relay.read(4)) == UInt32(securityNone) else { throw RunnerVNCError.unsupportedSecurity }
        } else {
            let count = Int(try await relay.read(1)[0])
            guard count > 0, try await relay.read(count).contains(securityNone) else {
                throw RunnerVNCError.unsupportedSecurity
            }
            try await relay.write(Data([securityNone]))
            guard try await uint32(relay.read(4)) == 0 else { throw RunnerVNCError.unsupportedSecurity }
        }

        if minor < 7 {
            try await viewer.write(bigEndian(UInt32(securityVNCAuthentication)))
        } else {
            try await viewer.write(Data([1, securityVNCAuthentication]))
            guard try await viewer.read(1)[0] == securityVNCAuthentication else {
                throw RunnerVNCError.unsupportedSecurity
            }
        }

        let challenge = challenge()
        try await viewer.write(challenge)
        let response = try await viewer.read(16)
        guard response == authenticationResponse(password: password, challenge: challenge) else {
            try await viewer.write(bigEndian(1))
            if minor >= 8 {
                let reason = Data("Authentication failed".utf8)
                try await viewer.write(bigEndian(UInt32(reason.count)) + reason)
            }
            throw RunnerVNCError.authenticationFailed
        }
        try await viewer.write(bigEndian(0))
    }

    /// The VNC Authentication response: the challenge encrypted with DES, keyed by the password's first eight bytes
    /// with each byte's bits reversed, as the protocol specifies.
    static func authenticationResponse(password: String, challenge: Data) -> Data {
        let bytes = [UInt8](password.utf8)
        var key: UInt64 = 0
        for index in 0 ..< 8 {
            key = key << 8 | UInt64(reversedBits(index < bytes.count ? bytes[index] : 0))
        }
        var response = Data()
        for offset in stride(from: 0, to: challenge.count, by: 8) {
            let block = challenge.dropFirst(offset).prefix(8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
            response.append(withUnsafeBytes(of: RunnerVNCDES.encrypt(block: block, key: key).bigEndian) { Data($0) })
        }
        return response
    }

    private static func reversedBits(_ byte: UInt8) -> UInt8 {
        var input = byte
        var output: UInt8 = 0
        for _ in 0 ..< 8 {
            output = (output << 1) | (input & 1)
            input >>= 1
        }
        return output
    }

    private static func uint32(_ data: Data) -> UInt32 {
        data.reduce(0) { ($0 << 8) | UInt32($1) }
    }

    private static func bigEndian(_ value: UInt32) -> Data {
        withUnsafeBytes(of: value.bigEndian) { Data($0) }
    }
}
