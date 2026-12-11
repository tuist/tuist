import AppleArchive
import Foundation
import System
import Testing
@testable import XCResultNIF

struct ArchiveDecompressorTests {
    enum Entry {
        case directory(String, mode: UInt64 = 0o755, flags: UInt64 = 0)
        case file(String, String, flags: UInt64 = 0)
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
            func set(_ type: ArchiveHeader.EntryType, path: String, flags: UInt64 = 0) {
                header.append(.string(key: ArchiveHeader.FieldKey("PAT"), value: path))
                header.append(.uint(key: ArchiveHeader.FieldKey("TYP"), value: UInt64(type.rawValue)))
                if flags != 0 { header.append(.uint(key: ArchiveHeader.FieldKey("FLG"), value: flags)) }
            }
            switch entry {
            case let .directory(path, mode, flags):
                set(.directory, path: path, flags: flags)
                header.append(.uint(key: ArchiveHeader.FieldKey("MOD"), value: mode))
                try encodeStream.writeHeader(header)
            case let .file(path, content, flags):
                let data = Data(content.utf8)
                set(.regularFile, path: path, flags: flags)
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

    /// The processor's limits: 16 GiB of file data and 500,000 entries.
    static let maxBytes: UInt64 = 16 * 1024 * 1024 * 1024
    static let maxEntries: UInt64 = 500_000

    private func decompress(
        _ archiveURL: URL, into destination: URL,
        maxBytes: UInt64 = maxBytes, maxEntries: UInt64 = maxEntries
    ) throws {
        try ArchiveDecompressor.decompress(
            archive: archiveURL.path, into: destination.path, maxBytes: maxBytes, maxEntries: maxEntries
        )
    }

    private func entryPointError(
        archive archiveURL: URL, into destination: URL,
        maxBytes: UInt64 = maxBytes, maxEntries: UInt64 = maxEntries
    ) throws -> [String: String] {
        var errorPointer: UnsafeMutablePointer<CChar>?
        var errorLength: Int32 = 0
        let status = archiveURL.path.withCString { source in
            destination.path.withCString { target in
                decompressArchiveNIF(source, target, maxBytes, maxEntries, &errorPointer, &errorLength)
            }
        }
        defer { errorPointer?.deallocate() }

        #expect(status == 1)
        let bytes = try #require(errorPointer).withMemoryRebound(to: UInt8.self, capacity: Int(errorLength)) {
            Data(UnsafeBufferPointer(start: $0, count: Int(errorLength)))
        }
        return try #require(try JSONSerialization.jsonObject(with: bytes) as? [String: String])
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

            try decompress(archiveURL, into: destination)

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
                try decompress(archiveURL, into: destination)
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
                try decompress(archiveURL, into: destination)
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

            let json = try entryPointError(archive: archiveURL, into: destination)
            #expect(json["code"] == "unsupported_entry")
            #expect(json["path"] == linkPath)
            #expect(json["error"]?.contains("not a file or directory") == true)
        }
    }

    /// The processor deletes the extraction once the run ends. An immutable flag or a mode that
    /// locks the owner out would keep it on the host, so an uploader could fill its disk.
    @Test(arguments: [
        [.directory("b.xcresult", flags: 0x2), .file("b.xcresult/Info.plist", "plist")],
        [.directory("b.xcresult"), .file("b.xcresult/Info.plist", "plist", flags: 0x2)],
        [.directory("b.xcresult"), .directory("b.xcresult/Data", mode: 0), .file("b.xcresult/Data/x", "x")],
        [.directory("b.xcresult", mode: 0), .file("b.xcresult/Info.plist", "plist")],
    ] as [[Entry]])
    func extractionCanAlwaysBeRemoved(entries: [Entry]) throws {
        try withTemporaryDirectory { directory in
            let archiveURL = directory.appendingPathComponent("bundle.aar")
            let destination = directory.appendingPathComponent("out")
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
            try archive(entries, at: archiveURL)

            try decompress(archiveURL, into: destination)

            for case let .file(path, content, _) in entries {
                #expect(try String(contentsOf: destination.appendingPathComponent(path), encoding: .utf8) == content)
            }
            try FileManager.default.removeItem(at: destination)
            #expect(!FileManager.default.fileExists(atPath: destination.path))
        }
    }

    /// An ACL that denies deleting an entry would keep it on the host the same way.
    @Test
    func extractionDropsACLs() throws {
        try withTemporaryDirectory { directory in
            let bundle = directory.appendingPathComponent("source/b.xcresult")
            try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
            let plist = bundle.appendingPathComponent("Info.plist")
            try Data("plist".utf8).write(to: plist)
            func chmod(_ arguments: String...) throws {
                let process = try Process.run(URL(fileURLWithPath: "/bin/chmod"), arguments: arguments)
                process.waitUntilExit()
                #expect(process.terminationStatus == 0)
            }
            try chmod("+a", "everyone deny delete", plist.path)
            try chmod("+a", "everyone deny delete,delete_child", bundle.path)
            let archiveURL = directory.appendingPathComponent("bundle.aar")
            let fileStream = try #require(ArchiveByteStream.fileStream(
                path: FilePath(archiveURL.path), mode: .writeOnly, options: [.create, .truncate],
                permissions: FilePermissions(rawValue: 0o644)
            ))
            let compressionStream = try #require(ArchiveByteStream.compressionStream(using: .lzfse, writingTo: fileStream))
            let encodeStream = try #require(ArchiveStream.encodeStream(writingTo: compressionStream))
            try encodeStream.writeDirectoryContents(
                archiveFrom: FilePath(bundle.deletingLastPathComponent().path),
                keySet: try #require(ArchiveHeader.FieldKeySet("TYP,PAT,DAT,MOD,ACL"))
            )
            try encodeStream.close()
            try compressionStream.close()
            try fileStream.close()
            try chmod("-N", plist.path)
            try chmod("-N", bundle.path)
            let destination = directory.appendingPathComponent("out")
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)

            try decompress(archiveURL, into: destination)

            #expect(try String(contentsOf: destination.appendingPathComponent("b.xcresult/Info.plist"), encoding: .utf8) == "plist")
            try FileManager.default.removeItem(at: destination)
            #expect(!FileManager.default.fileExists(atPath: destination.path))
        }
    }

    /// AppleArchive would skip or merge a second entry at a path the archive already holds, so the
    /// bundle would be read incomplete. The CLI never archives one, so the run fails without a retry.
    @Test(arguments: [
        [.directory("b.xcresult"), .directory("b.xcresult/x"), .file("b.xcresult/x", "clash")],
        [.directory("b.xcresult"), .file("b.xcresult/x", "clash"), .directory("b.xcresult/x")],
        [.directory("b.xcresult"), .file("b.xcresult/x", "first"), .file("b.xcresult/x", "second")],
    ] as [[Entry]])
    func refusesAPathThatAppearsTwice(entries: [Entry]) throws {
        try withTemporaryDirectory { directory in
            let archiveURL = directory.appendingPathComponent("bundle.aar")
            let destination = directory.appendingPathComponent("out")
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
            try archive(entries, at: archiveURL)

            let json = try entryPointError(archive: archiveURL, into: destination)
            #expect(json["code"] == "duplicate_entry")
            #expect(json["path"] == "b.xcresult/x")
        }
    }

    /// Any other entry AppleArchive cannot create fails the extraction instead of leaving it out,
    /// but without a code: the cause may be the host, such as a full disk, so the run is retried.
    @Test
    func failsWithoutACodeOnAnyOtherEntryItCannotCreate() throws {
        try withTemporaryDirectory { directory in
            let archiveURL = directory.appendingPathComponent("bundle.aar")
            let destination = directory.appendingPathComponent("out")
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
            try archive([
                .directory("b.xcresult"),
                .file("b.xcresult/f", "file"),
                .file("b.xcresult/f/x", "under a file"),
            ], at: archiveURL)

            let json = try entryPointError(archive: archiveURL, into: destination)
            #expect(json["code"] == nil)
            // AppleArchive reports the failure on the file or on the entry below it, depending on
            // which of its threads gets there first.
            #expect(json["error"]?.contains("b.xcresult/f") == true)
        }
    }

    /// The processor's volume treats paths that differ only in case or Unicode normalization as
    /// one file, so AppleArchive would merge or fail them the same way as an exact repeat.
    @Test(arguments: [
        [.directory("b.xcresult"), .directory("b.xcresult/Data"), .file("b.xcresult/DATA", "clash")],
        [.directory("b.xcresult"), .file("b.xcresult/caf\u{E9}", "nfc"), .file("b.xcresult/cafe\u{301}", "nfd")],
    ] as [[Entry]])
    func refusesAPathThatDiffersOnlyInCaseOrNormalization(entries: [Entry]) throws {
        try withTemporaryDirectory { directory in
            let archiveURL = directory.appendingPathComponent("bundle.aar")
            let destination = directory.appendingPathComponent("out")
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
            try archive(entries, at: archiveURL)

            let json = try entryPointError(archive: archiveURL, into: destination)
            #expect(json["code"] == "duplicate_entry")
        }
    }

    /// The limits are checked before each entry is written, so an archive built to fill the disk
    /// stops at the limit instead of after it.
    @Test(arguments: [
        (maxBytes: 9, maxEntries: 100, written: ["a"]),
        (maxBytes: 100, maxEntries: 2, written: ["a"]),
    ] as [(maxBytes: UInt64, maxEntries: UInt64, written: [String])])
    func stopsBeforeAnEntryPastTheLimits(maxBytes: UInt64, maxEntries: UInt64, written: [String]) throws {
        try withTemporaryDirectory { directory in
            let archiveURL = directory.appendingPathComponent("bundle.aar")
            let destination = directory.appendingPathComponent("out")
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
            try archive([
                .directory("b.xcresult"),
                .file("b.xcresult/a", "12345"),
                .file("b.xcresult/b", "67890"),
                .file("b.xcresult/c", "x"),
            ], at: archiveURL)

            let json = try entryPointError(archive: archiveURL, into: destination, maxBytes: maxBytes, maxEntries: maxEntries)
            #expect(json["code"] == "archive_too_large")
            let extracted = try FileManager.default.contentsOfDirectory(atPath: destination.appendingPathComponent("b.xcresult").path)
            #expect(extracted.sorted() == written)
        }
    }

    /// An archive exactly at the limits still extracts.
    @Test
    func extractsAnArchiveExactlyAtTheLimits() throws {
        try withTemporaryDirectory { directory in
            let archiveURL = directory.appendingPathComponent("bundle.aar")
            let destination = directory.appendingPathComponent("out")
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
            try archive([.directory("b.xcresult"), .file("b.xcresult/a", "12345"), .file("b.xcresult/b", "67890")], at: archiveURL)

            try decompress(archiveURL, into: destination, maxBytes: 10, maxEntries: 3)

            #expect(try String(contentsOf: destination.appendingPathComponent("b.xcresult/b"), encoding: .utf8) == "67890")
        }
    }
}
