import Crypto
import Foundation
import GRPCCore
import SwiftProtobuf
import TuistConstants

public enum REAPI {
    public typealias Digest = Build_Bazel_Remote_Execution_V2_Digest
    public typealias Action = Build_Bazel_Remote_Execution_V2_Action
    public typealias Command = Build_Bazel_Remote_Execution_V2_Command
    public typealias ActionResult = Build_Bazel_Remote_Execution_V2_ActionResult
    public typealias Directory = Build_Bazel_Remote_Execution_V2_Directory
    public typealias Tree = Build_Bazel_Remote_Execution_V2_Tree

    /// gRPC sets no User-Agent of its own, and CDN and WAF managed rules commonly block requests without one.
    static var userAgent: String { "tuist/\(Constants.version ?? "x.y.z")" }

    public static func digest(_ data: Data) -> Digest {
        Digest.with {
            $0.hash = hashString(SHA256.hash(data: data))
            $0.sizeBytes = Int64(data.count)
        }
    }

    /// Servers report the empty blob present whether or not it was ever uploaded, and need not serve it, so
    /// clients synthesize it instead of reading it.
    public static let emptyBlob = digest(Data())

    public static func digest(file: URL) throws -> Digest {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hasher = SHA256()
        var size: Int64 = 0
        while let data = try handle.read(upToCount: 1024 * 1024), !data.isEmpty {
            hasher.update(data: data)
            size += Int64(data.count)
        }
        return Digest.with {
            $0.hash = hashString(hasher.finalize())
            $0.sizeBytes = size
        }
    }

    /// Copies `source` to a new file at `destination` and returns the digest of the bytes written, in one read of the
    /// source instead of a copy followed by a read of the copy.
    public static func digest(copying source: URL, to destination: URL) throws -> Digest {
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        guard FileManager.default.createFile(atPath: destination.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let output = try FileHandle(forWritingTo: destination)
        var hasher = SHA256()
        var size: Int64 = 0
        do {
            while let data = try input.read(upToCount: 4 * 1024 * 1024), !data.isEmpty {
                hasher.update(data: data)
                try output.write(contentsOf: data)
                size += Int64(data.count)
            }
        } catch {
            try? output.close()
            throw error
        }
        // The digest describes the bytes handed to `write`, so a write error reported only at close (a full quota,
        // NFS) must fail the copy rather than leave a damaged file under that digest.
        try output.close()
        return Digest.with {
            $0.hash = hashString(hasher.finalize())
            $0.sizeBytes = size
        }
    }

    private static let hexadecimal = Array("0123456789abcdef".utf8)

    static func hashString(_ digest: SHA256.Digest) -> String {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(64)
        for byte in digest {
            bytes.append(hexadecimal[Int(byte >> 4)])
            bytes.append(hexadecimal[Int(byte & 15)])
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    public static func validate(_ digest: Digest) throws {
        let bytes = digest.hash.utf8
        guard digest.sizeBytes >= 0, bytes.count == 64,
              bytes.allSatisfy({ (48 ... 57).contains($0) || (97 ... 102).contains($0) })
        else { throw REAPICacheError.invalidDigest }
    }
}

public enum REAPICacheError: Error, LocalizedError, Equatable {
    case unsupportedEndpoint
    case unsupportedProxy
    case proxyConnectionFailed
    case invalidDigest
    case corruptBlob
    case invalidTree
    case insufficientSpace
    case transferStalled
    case uploadFailed(reason: String)
    case invalidTransferGuards(reason: String)
    public var errorDescription: String? {
        switch self {
        case let .uploadFailed(reason): "The cache did not accept every blob: \(reason)"
        case let .invalidTransferGuards(reason): "The REAPI cache client was configured with invalid transfer guards: \(reason)"
        case .invalidDigest: "The cache returned an invalid content digest."
        case .corruptBlob: "The cache content failed its integrity check."
        case .invalidTree: "The cache artifact has an unsupported layout or an unsafe path or symlink."
        case .insufficientSpace: "The cache artifact exceeds the available local cache budget."
        case .transferStalled: "The cache transfer stopped delivering data."
        case .unsupportedEndpoint: "The cache endpoint does not advertise REAPI caching with SHA-256. Configure a REAPI-capable endpoint."
        case .unsupportedProxy: "REAPI requires a CONNECT proxy URL using the http or https scheme."
        case .proxyConnectionFailed: "The proxy could not establish a connection to the REAPI cache."
        }
    }
}

/// A REAPI call, named by its gRPC path: the route a proxy or ingress in front of the cache has to forward.
public enum REAPICall: String, Sendable {
    case getCapabilities = "/build.bazel.remote.execution.v2.Capabilities/GetCapabilities"
    case updateActionResult = "/build.bazel.remote.execution.v2.ActionCache/UpdateActionResult"
    case findMissingBlobs = "/build.bazel.remote.execution.v2.ContentAddressableStorage/FindMissingBlobs"
    case batchUpdateBlobs = "/build.bazel.remote.execution.v2.ContentAddressableStorage/BatchUpdateBlobs"
    case spliceBlob = "/build.bazel.remote.execution.v2.ContentAddressableStorage/SpliceBlob"
    case byteStreamWrite = "/google.bytestream.ByteStream/Write"

    var service: String {
        String(rawValue[..<rawValue.lastIndex(of: "/")!])
    }

    /// An `unimplemented` answer comes from something that speaks HTTP but does not route the service to
    /// the cache's gRPC API, such as an ingress that forwards only some REAPI services.
    public func describeFailure(_ error: any Error) -> String {
        guard let error = error as? RPCError else { return "\(rawValue) failed: \(REAPI.describe(error))" }
        if error.code == .unimplemented {
            return "\(rawValue) is not served by the cache endpoint (\(error.message)), "
                + "so if a proxy or ingress sits in front of the cache, it must route \(service) to the cache's gRPC API"
        }
        let cause = error.cause.map { " (\(REAPI.describe($0)))" } ?? ""
        return "\(rawValue) failed with \(error.code): \(error.message)\(cause)"
    }
}

extension REAPI {
    public static func describe(_ error: any Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? String(describing: error)
    }
}

/// The outcome of publishing blobs, where a blob that failed does not fail the others.
public struct REAPIBlobUpload: Sendable {
    /// Blobs the cache holds now, whether this upload sent them or they were already present.
    public var available: Set<REAPI.Digest>
    /// Blobs transferred by this operation, or nil when the implementation cannot distinguish presence from transfer.
    public var uploaded: Set<REAPI.Digest>?
    /// Why each blob outside `available` is missing from the cache.
    public var failures: [REAPI.Digest: String]

    public init(
        available: Set<REAPI.Digest>, failures: [REAPI.Digest: String] = [:], uploaded: Set<REAPI.Digest>? = nil
    ) {
        self.available = available
        self.uploaded = uploaded
        self.failures = failures
    }
}

/// Verified downloads and blobs lost to endpoint failures, distinct from absent or corrupt entries.
public struct REAPIBlobDownload: Sendable {
    public var available: Set<REAPI.Digest>
    public var remoteFailures: Set<REAPI.Digest>

    public init(available: Set<REAPI.Digest>, remoteFailures: Set<REAPI.Digest> = []) {
        self.available = available
        self.remoteFailures = remoteFailures
    }
}

public protocol REAPICacheStoring: Sendable {
    func actionResult(for digest: REAPI.Digest) async throws -> REAPI.ActionResult?
    /// Whether the cache still stores the action. Sends `x-tuist-lookup: presence`, which asks Kura not to extend
    /// the lifetime of the entry or of the blobs it references; a server that does not recognize the header treats
    /// it as a regular `GetActionResult`.
    func containsActionResult(for digest: REAPI.Digest) async throws -> Bool
    func storeActionResult(_ result: REAPI.ActionResult, for digest: REAPI.Digest) async throws
    func uploadAvailableBlobs(_ blobs: [REAPI.Digest: URL]) async throws -> REAPIBlobUpload
    func downloadBlobs(_ blobs: [REAPI.Digest: URL]) async throws -> REAPIBlobDownload
    func downloadAvailableBlobs(_ blobs: [REAPI.Digest: URL]) async throws -> Set<REAPI.Digest>
    /// Accepts verified blobs as they become available; implementations may report batches. The callback
    /// may move the file into its final cache location. Publication failures exclude that blob
    /// from the returned set; cancellation stops the operation. `orderedDigests` prioritizes
    /// inputs needed by early consumers without imposing a completion order.
    func downloadAvailableBlobs(
        _ blobs: [REAPI.Digest: URL],
        orderedDigests: [REAPI.Digest],
        onDownloaded: @escaping @Sendable (REAPI.Digest) async throws -> Void
    ) async throws -> Set<REAPI.Digest>
    func uploadBlobs(_ blobs: [REAPI.Digest: URL]) async throws
    func downloadBlob(_ digest: REAPI.Digest, to path: URL) async throws
}

extension REAPICacheStoring {
    public func downloadBlobs(_ blobs: [REAPI.Digest: URL]) async throws -> REAPIBlobDownload {
        try await REAPIBlobDownload(available: downloadAvailableBlobs(blobs))
    }

    public func uploadAvailableBlobs(_ blobs: [REAPI.Digest: URL]) async throws -> REAPIBlobUpload {
        try await uploadBlobs(blobs)
        return REAPIBlobUpload(available: Set(blobs.keys))
    }

    public func downloadAvailableBlobs(
        _ blobs: [REAPI.Digest: URL],
        orderedDigests _: [REAPI.Digest] = [],
        onDownloaded: @escaping @Sendable (REAPI.Digest) async throws -> Void
    ) async throws -> Set<REAPI.Digest> {
        var published = Set<REAPI.Digest>()
        for digest in try await downloadAvailableBlobs(blobs) {
            do {
                try await onDownloaded(digest)
                published.insert(digest)
            } catch {
                if error is CancellationError || Task.isCancelled { throw error }
            }
        }
        return published
    }

    public func downloadAvailableBlobs(_ blobs: [REAPI.Digest: URL]) async throws -> Set<REAPI.Digest> {
        var successful = Set<REAPI.Digest>()
        for (digest, path) in blobs {
            do {
                try await downloadBlob(digest, to: path)
                guard try REAPI.digest(file: path) == digest else { throw REAPICacheError.corruptBlob }
                successful.insert(digest)
            } catch {
                if error is CancellationError { throw error }
            }
        }
        return successful
    }
}
