import AppleArchive
import Foundation
import System
import Testing
@testable import XCResultNIF

struct ArchiveDecompressorTests {
    private enum Entry {
        case directory(String)
        case file(String, String)
        case link(String, target: String)
    }

    /// Writes an archive the way a client could, entry by entry, so tests can include entries
    /// no Xcode result bundle holds.
    private func archive(_ entries: [Entry], at url: URL) throws {
        let fileStream = try #require(ArchiveByteStream.fileStream(
            path: FilePath(url.path), mode: .writeOnly, options: [.create, .truncate],
            permissions: FilePermissions(rawValue: 0o644)
        ))
        let compressionStream = try #require(ArchiveByteStream.compressionStream(using: .lzfse, writingTo: fileStream))
        let encodeStream = try #require(ArchiveStream.encodeStream(writingTo: compressionStream))
        for entry in entries {
            let header = ArchiveHeader()
            func set(_ type: ArchiveHeader.EntryType, path: String) {
                header.append(.string(key: ArchiveHeader.FieldKey("PAT"), value: path))
                header.append(.uint(key: ArchiveHeader.FieldKey("TYP"), value: UInt64(type.rawValue)))
            }
            switch entry {
            case let .directory(path):
                set(.directory, path: path)
                header.append(.uint(key: ArchiveHeader.FieldKey("MOD"), value: 0o755))
                try encodeStream.writeHeader(header)
            case let .file(path, content):
                let data = Data(content.utf8)
                set(.regularFile, path: path)
                header.append(.uint(key: ArchiveHeader.FieldKey("MOD"), value: 0o644))
                header.append(.blob(key: ArchiveHeader.FieldKey("DAT"), size: UInt64(data.count)))
                try encodeStream.writeHeader(header)
                try data.withUnsafeBytes { try encodeStream.writeBlob(key: ArchiveHeader.FieldKey("DAT"), from: $0) }
            case let .link(path, target):
                set(.link, path: path)
                header.append(.string(key: ArchiveHeader.FieldKey("LNK"), value: target))
                try encodeStream.writeHeader(header)
            }
        }
        try encodeStream.close()
        try compressionStream.close()
        try fileStream.close()
    }

    private func withTemporaryDirectory<T>(_ body: (URL) throws -> T) throws -> T {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        return try body(directory)
    }

    private func symbolicLinks(under directory: URL) -> [String] {
        let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.isSymbolicLinkKey])
        return (enumerator?.allObjects as? [URL] ?? []).filter {
            (try? $0.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true
        }.map(\.lastPathComponent)
    }

    @Test
    func extractsDirectoriesAndRegularFiles() throws {
        try withTemporaryDirectory { directory in
            let archiveURL = directory.appendingPathComponent("bundle.aar")
            let destination = directory.appendingPathComponent("out")
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
            try archive([
                .directory("b.xcresult"),
                .file("b.xcresult/Info.plist", "plist"),
                .directory("b.xcresult/Data"),
                .file("b.xcresult/Data/data.0~abc", "object"),
            ], at: archiveURL)

            try ArchiveDecompressor.decompress(archive: archiveURL.path, into: destination.path)

            #expect(try String(contentsOf: destination.appendingPathComponent("b.xcresult/Data/data.0~abc"), encoding: .utf8) == "object")
        }
    }

    /// A link inside the bundle would let the parser, xcresulttool or the processor read a file
    /// outside the extraction directory, such as another tenant's bundle, so none is created.
    @Test(arguments: ["/etc/hosts", "../../outside", "Info.plist"])
    func refusesSymbolicLinksWhereverTheyPoint(target: String) throws {
        try withTemporaryDirectory { directory in
            let archiveURL = directory.appendingPathComponent("bundle.aar")
            let destination = directory.appendingPathComponent("out")
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
            try archive([
                .directory("b.xcresult"),
                .file("b.xcresult/Info.plist", "plist"),
                .link("b.xcresult/link", target: target),
                .file("b.xcresult/after", "x"),
            ], at: archiveURL)

            #expect {
                try ArchiveDecompressor.decompress(archive: archiveURL.path, into: destination.path)
            } throws: { error in
                guard case let ArchiveDecompressorError.unsupportedEntry(path, _) = error else { return false }
                return path == "b.xcresult/link"
            }
            #expect(symbolicLinks(under: destination).isEmpty)
            #expect(!FileManager.default.fileExists(atPath: destination.appendingPathComponent("b.xcresult/after").path))
        }
    }

    /// The bundle directory itself as a link would point the processor at another directory
    /// on the host, such as another job's extracted bundle.
    @Test
    func refusesABundleDirectoryThatIsALink() throws {
        try withTemporaryDirectory { directory in
            let archiveURL = directory.appendingPathComponent("bundle.aar")
            let destination = directory.appendingPathComponent("out")
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
            try archive([.link("b.xcresult", target: directory.path)], at: archiveURL)

            #expect {
                try ArchiveDecompressor.decompress(archive: archiveURL.path, into: destination.path)
            } throws: { error in
                guard case let ArchiveDecompressorError.unsupportedEntry(path, _) = error else { return false }
                return path == "b.xcresult"
            }
            #expect(symbolicLinks(under: destination).isEmpty)
        }
    }

    /// The processor fails the run once on this code instead of retrying it, so the entry point
    /// must report it, with the refused path, as JSON whatever characters the path holds.
    @Test
    func entryPointReportsARefusedEntryAsStructuredJSON() throws {
        try withTemporaryDirectory { directory in
            let archiveURL = directory.appendingPathComponent("bundle.aar")
            let destination = directory.appendingPathComponent("out")
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
            let linkPath = "b.xcresult/a \"quoted\" \\ link"
            try archive([.directory("b.xcresult"), .link(linkPath, target: "/etc/hosts")], at: archiveURL)

            var errorPointer: UnsafeMutablePointer<CChar>?
            var errorLength: Int32 = 0
            let status = archiveURL.path.withCString { source in
                destination.path.withCString { target in
                    decompressArchiveNIF(source, target, &errorPointer, &errorLength)
                }
            }
            defer { errorPointer?.deallocate() }

            #expect(status == 1)
            let bytes = try #require(errorPointer).withMemoryRebound(to: UInt8.self, capacity: Int(errorLength)) {
                Data(UnsafeBufferPointer(start: $0, count: Int(errorLength)))
            }
            let json = try #require(try JSONSerialization.jsonObject(with: bytes) as? [String: String])
            #expect(json["code"] == "unsupported_entry")
            #expect(json["path"] == linkPath)
            #expect(json["error"]?.contains("not a file or directory") == true)
        }
    }
}
