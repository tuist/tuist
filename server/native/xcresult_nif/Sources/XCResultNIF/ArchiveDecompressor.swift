import AppleArchive
import Foundation
import System

/// Decompresses an AppleArchive (.aar) file into `destinationDirectory`.
///
/// Exposed to the Erlang NIF layer via `@_cdecl("decompress_archive")`. The
/// Elixir side is responsible for sniffing the magic bytes and only routing
/// AppleArchive payloads here; ZIP payloads continue to use Erlang's `:zip`.
@_cdecl("decompress_archive")
public func decompressArchiveNIF(
    _ sourcePathPtr: UnsafePointer<CChar>,
    _ destinationDirPtr: UnsafePointer<CChar>,
    _ maxBytes: UInt64,
    _ maxEntries: UInt64,
    _ errorPtr: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>,
    _ errorLen: UnsafeMutablePointer<Int32>
) -> Int32 {
    let sourcePath = String(cString: sourcePathPtr)
    let destinationDir = String(cString: destinationDirPtr)

    do {
        try ArchiveDecompressor.decompress(
            archive: sourcePath,
            into: destinationDir,
            maxBytes: maxBytes,
            maxEntries: maxEntries
        )
        return 0
    } catch {
        var failure = ["error": error.localizedDescription]
        switch error {
        case let ArchiveDecompressorError.unsupportedEntry(path, _):
            failure["code"] = "unsupported_entry"
            failure["path"] = path
        case let ArchiveDecompressorError.duplicateEntry(path):
            failure["code"] = "duplicate_entry"
            failure["path"] = path
        case ArchiveDecompressorError.archiveTooLarge:
            failure["code"] = "archive_too_large"
        default:
            break
        }
        let json = (try? JSONSerialization.data(withJSONObject: failure, options: [.sortedKeys]))
            .map { String(decoding: $0, as: UTF8.self) } ?? "{\"error\": \"archive decompression failed\"}"
        writeCString(json, outputPtr: errorPtr, outputLen: errorLen)
        return 1
    }
}

enum ArchiveDecompressorError: LocalizedError {
    case openStreamFailed(String)
    case decompressionFailed(String)
    case unsupportedEntry(path: String, type: String)
    case duplicateEntry(path: String)
    case archiveTooLarge
    case entryFailed(path: String)

    var errorDescription: String? {
        switch self {
        case let .openStreamFailed(detail): return "could not open archive stream: \(detail)"
        case let .decompressionFailed(detail): return "archive decompression failed: \(detail)"
        case let .unsupportedEntry(path, type): return "archive entry \(path) is a \(type), not a file or directory"
        case let .duplicateEntry(path): return "archive entry \(path) appears more than once"
        case .archiveTooLarge: return "archive extracts past the size or entry limit"
        case let .entryFailed(path): return "archive entry \(path) could not be extracted"
        }
    }
}

/// What the extract filter saw: the paths and total size of the entries so far, and the first
/// entry it refused or AppleArchive failed to extract, kept for the error the extraction then throws.
private final class ExtractionRecord: @unchecked Sendable {
    private let lock = NSLock()
    private let maxBytes: UInt64
    private let maxEntries: UInt64
    private var paths = Set<String>()
    private var bytes: UInt64 = 0
    private var error: ArchiveDecompressorError?

    init(maxBytes: UInt64, maxEntries: UInt64) {
        self.maxBytes = maxBytes
        self.maxEntries = maxEntries
    }

    /// Counts an entry of `size` bytes against the limits; false once either is exceeded.
    func admit(size: UInt64) -> Bool {
        lock.withLock {
            guard UInt64(paths.count) < maxEntries, size <= maxBytes - bytes else { return false }
            bytes += size
            return true
        }
    }

    /// Adds the path as the volume would compare it: APFS, which the processor extracts onto,
    /// treats paths that differ only in case or Unicode normalization as the same file. Swift
    /// strings already compare equal across normalization forms; folding covers case.
    func insert(_ path: FilePath) -> Bool {
        let key = path.lexicallyNormalized().string.folding(options: [.caseInsensitive], locale: nil)
        return lock.withLock { paths.insert(key).inserted }
    }

    func record(_ error: ArchiveDecompressorError) {
        lock.withLock { if self.error == nil { self.error = error } }
    }

    var failure: ArchiveDecompressorError? {
        lock.withLock { error }
    }
}

enum ArchiveDecompressor {
    /// Extracts the entries of an AppleArchive file into `destination`.
    /// Mirrors `AppleArchiver.decompress` in the CLI so both ends agree on
    /// the stream pipeline (byte stream → decompression → decode → extract).
    /// Fails with `archiveTooLarge` before creating an entry that would take the extraction past
    /// `maxEntries` entries or `maxBytes` bytes of file data.
    static func decompress(
        archive archivePath: String,
        into destination: String,
        maxBytes: UInt64,
        maxEntries: UInt64
    ) throws {
        let source = FilePath(archivePath)
        let target = FilePath(destination)

        guard let readStream = ArchiveByteStream.fileStream(
            path: source,
            mode: .readOnly,
            options: [],
            permissions: []
        ) else {
            throw ArchiveDecompressorError.openStreamFailed("file stream")
        }
        defer { try? readStream.close() }

        guard let decompressStream = ArchiveByteStream.decompressionStream(
            readingFrom: readStream
        ) else {
            throw ArchiveDecompressorError.openStreamFailed("decompression stream")
        }
        defer { try? decompressStream.close() }

        // Uploads are tenant-controlled. Xcode result bundles hold only
        // directories and regular files, so any other entry (a symbolic link
        // above all, which later reads by the parser, xcresulttool or the
        // processor would follow out of the destination) fails the whole
        // extraction. So does a path that appears twice, which the CLI never
        // archives and which AppleArchive would otherwise skip or merge, and
        // an archive that extracts past the limits, checked before each entry
        // is written so a hostile one cannot fill the disk first.
        // AppleArchive itself refuses `..` and absolute paths. Any other
        // entry it fails to create also fails the extraction, as a host
        // error the processor may retry, such as a full disk.
        let record = ExtractionRecord(maxBytes: maxBytes, maxEntries: maxEntries)
        let dataKey = ArchiveHeader.FieldKey("DAT")
        // The extract stream hands the filter each entry's header before it
        // creates the entry; the decode stream's filter gets no header. It
        // reports some failures only while it closes.
        let filter: ArchiveHeader.EntryFilter = { message, path, data in
            switch message {
            case .extractBegin:
                guard case let .header(header) = data else { return .ok }
                let type = header.entryType
                guard type == .regularFile || type == .directory else {
                    record.record(.unsupportedEntry(path: path.string, type: type.map { "\($0)" } ?? "entry of unknown type"))
                    return .cancel
                }
                var size: UInt64 = 0
                if case let .blob(_, blobSize, _) = header.field(forKey: dataKey) { size = blobSize }
                guard record.admit(size: size) else {
                    record.record(.archiveTooLarge)
                    return .cancel
                }
                guard record.insert(path) else {
                    record.record(.duplicateEntry(path: path.string))
                    return .cancel
                }
                return .ok
            case .extractFail:
                record.record(.entryFailed(path: path.string))
                return .cancel
            default:
                return .ok
            }
        }
        // Flags (an immutable entry), modes that deny the owner access, ACLs
        // and extended attributes would keep the processor from deleting the
        // extraction, so entries get default modes and none of those.
        guard let removedKeys = ArchiveHeader.FieldKeySet("FLG,MOD,ACL,XAT") else {
            throw ArchiveDecompressorError.openStreamFailed("field key set")
        }

        guard let decodeStream = ArchiveStream.decodeStream(readingFrom: decompressStream) else {
            throw ArchiveDecompressorError.openStreamFailed("decode stream")
        }
        defer { try? decodeStream.close() }

        do {
            try ArchiveStream.withExtractStream(
                extractingTo: target,
                selectUsing: filter,
                flags: [.ignoreOperationNotPermitted]
            ) { extractStream in
                try ArchiveStream.withConvertStream(
                    writingTo: extractStream,
                    insertKeySet: ArchiveHeader.FieldKeySet(),
                    removeKeySet: removedKeys
                ) { convertStream in
                    _ = try ArchiveStream.process(readingFrom: decodeStream, writingTo: convertStream)
                }
            }
        } catch {
            throw record.failure ?? ArchiveDecompressorError.decompressionFailed(error.localizedDescription)
        }
        if let error = record.failure { throw error }
    }
}

private func writeCString(
    _ string: String,
    outputPtr: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>,
    outputLen: UnsafeMutablePointer<Int32>
) {
    let data = Array(string.utf8)
    let buffer = UnsafeMutablePointer<CChar>.allocate(capacity: data.count)
    for (i, byte) in data.enumerated() {
        buffer[i] = CChar(bitPattern: byte)
    }
    outputPtr.pointee = buffer
    outputLen.pointee = Int32(data.count)
}
