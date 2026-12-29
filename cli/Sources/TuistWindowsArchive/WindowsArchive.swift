import CLibZip
import Foundation

public final class WindowsArchive: Sequence {
    public struct Entry {
        public enum Kind { case file, directory }

        public let path: String
        public let type: Kind
        public let compressedSize: Int
        fileprivate let index: UInt64
        fileprivate let size: UInt64
    }

    private enum ArchiveError: Error {
        case open(String, Int32)
        case invalidArchive(String)
        case unsafePath(String)
        case write(String)
    }

    private let handle: OpaquePointer
    private let entries: [Entry]

    public init(path: String) throws {
        var error: Int32 = 0
        guard let handle = zip_open(path, ZIP_RDONLY, &error) else { throw ArchiveError.open(path, error) }
        do {
            let count = zip_get_num_entries(handle, 0)
            guard count >= 0 else { throw ArchiveError.invalidArchive(path) }
            entries = try (0 ..< UInt64(count)).map { index in
                var stat = zip_stat_t()
                var attributes: UInt32 = 0
                guard zip_stat_index(handle, index, 0, &stat) == 0,
                      let name = stat.name, let entryPath = String(validatingCString: name),
                      let compressedSize = Int(exactly: stat.comp_size),
                      zip_file_get_external_attributes(handle, index, 0, nil, &attributes) == 0
                else { throw ArchiveError.invalidArchive(path) }

                // Reject Unix links and special files as well as Windows reparse points.
                let mode = (attributes >> 16) & 0o170000
                guard mode == 0 || mode == 0o100000 || mode == 0o040000, attributes & 0x400 == 0 else {
                    throw ArchiveError.unsafePath(entryPath)
                }
                let directory = entryPath.hasSuffix("/") || mode == 0o040000 || attributes & 0x10 != 0
                guard !directory || (stat.size == 0 && stat.crc == 0) else { throw ArchiveError.invalidArchive(entryPath) }
                return Entry(
                    path: entryPath,
                    type: directory ? .directory : .file,
                    compressedSize: compressedSize,
                    index: index,
                    size: stat.size
                )
            }
            self.handle = handle
        } catch {
            zip_discard(handle)
            throw error
        }
    }

    deinit {
        zip_discard(handle)
    }

    public func makeIterator() -> Array<Entry>.Iterator {
        entries.makeIterator()
    }

    public subscript(path: String) -> Entry? {
        entries.first { $0.path == path && $0.type == .file }
    }

    public func stream(_ entry: Entry, bufferSize: Int, consumer: (Data) throws -> Void) throws {
        guard bufferSize > 0, let file = zip_fopen_index(handle, entry.index, 0) else {
            throw ArchiveError.invalidArchive(entry.path)
        }
        defer { zip_fclose(file) }
        var buffer = Data(count: Swift.max(1, Swift.min(bufferSize, Int(clamping: entry.size))))
        var remaining = entry.size
        // Read through EOF, even for empty files: libzip validates the CRC on the final read.
        while true {
            try Task.checkCancellation()
            let count = buffer.withUnsafeMutableBytes { bytes in
                zip_fread(file, bytes.baseAddress!, UInt64(bytes.count))
            }
            guard count >= 0, UInt64(count) <= remaining, count > 0 || remaining == 0 else {
                throw ArchiveError.invalidArchive(entry.path)
            }
            if count == 0 { return }
            remaining -= UInt64(count)
            try consumer(buffer.prefix(Int(count)))
        }
    }

    /// Only extract into a private, empty directory. No pre-existing links can redirect writes.
    public func extractAll(to root: URL) throws {
        let manager = FileManager.default
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        guard try manager.attributesOfItem(atPath: root.path)[.type] as? FileAttributeType == .typeDirectory,
              try manager.contentsOfDirectory(atPath: root.path).isEmpty
        else { throw ArchiveError.unsafePath(root.path) }
        for entry in entries {
            try Task.checkCancellation()
            let path = entry.path.hasSuffix("/") ? String(entry.path.dropLast()) : entry.path
            let components = path.unicodeScalars.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            guard components.allSatisfy(Self.safeComponent) else { throw ArchiveError.unsafePath(path) }
            let destination = root.appendingPathComponent(path, isDirectory: entry.type == .directory)
            let parent = entry.type == .directory ? destination : destination.deletingLastPathComponent()
            try manager.createDirectory(at: parent, withIntermediateDirectories: true)
            if entry.type == .file {
                try Data().write(to: destination, options: .withoutOverwriting)
                do {
                    let output = try FileHandle(forWritingTo: destination)
                    defer { try? output.close() }
                    try stream(entry, bufferSize: 1024 * 1024) { try output.write(contentsOf: $0) }
                } catch {
                    try? manager.removeItem(at: destination)
                    throw error
                }
            }
        }
    }

    private static func safeComponent(_ name: String) -> Bool {
        // Windows strips trailing dots/spaces and treats device names specially even with extensions.
        guard !name.isEmpty, !name.hasSuffix("."), !name.hasSuffix(" "),
              name.rangeOfCharacter(from: CharacterSet(charactersIn: "\\:<>\"|?*").union(.controlCharacters)) == nil
        else { return false }
        let stem = name.prefix { $0 != "." }.trimmingCharacters(in: .whitespaces).uppercased()
        if ["CON", "PRN", "AUX", "NUL", "CONIN$", "CONOUT$"].contains(stem) { return false }
        return !(stem.count == 4 && (stem.hasPrefix("COM") || stem.hasPrefix("LPT")) && "0123456789¹²³".contains(stem.last!))
    }

    public static func create(contentsOf root: URL, at destination: URL, compressed: Bool) throws {
        var error: Int32 = 0
        guard let handle = zip_open(destination.path, ZIP_CREATE | ZIP_EXCL, &error) else {
            throw ArchiveError.open(destination.path, error)
        }
        do {
            guard zip_set_archive_flag(handle, ZIP_AFL_CREATE_OR_KEEP_FILE_FOR_EMPTY_ARCHIVE, 1) == 0 else {
                throw ArchiveError.write(destination.path)
            }
            try addDirectory(root, prefix: "", to: handle, compressed: compressed)
            guard zip_close(handle) == 0 else { throw ArchiveError.write(destination.path) }
        } catch {
            zip_discard(handle)
            throw error
        }
    }

    private static func addDirectory(_ directory: URL, prefix: String, to handle: OpaquePointer, compressed: Bool) throws {
        let manager = FileManager.default
        for name in try manager.contentsOfDirectory(atPath: directory.path) {
            try Task.checkCancellation()
            let url = directory.appendingPathComponent(name)
            let path = prefix + name
            switch try manager.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType {
            case .typeDirectory:
                guard zip_dir_add(handle, path, ZIP_FL_ENC_UTF_8) >= 0 else { throw ArchiveError.write(path) }
                try addDirectory(url, prefix: path + "/", to: handle, compressed: compressed)
            case .typeRegular:
                guard let source = zip_source_file(handle, url.path, 0, -1) else { throw ArchiveError.write(path) }
                let index = zip_file_add(handle, path, source, ZIP_FL_ENC_UTF_8)
                guard index >= 0 else {
                    zip_source_free(source)
                    throw ArchiveError.write(path)
                }
                let method = compressed ? ZIP_CM_DEFLATE : ZIP_CM_STORE
                guard zip_set_file_compression(handle, UInt64(index), method, 0) == 0 else { throw ArchiveError.write(path) }
            default:
                throw ArchiveError.unsafePath(path)
            }
        }
    }
}
