import FileSystem
import FileSystemTesting
import Foundation
import TestCoverageAttribution
import Testing
import TuistSupport

@Suite(.coverageAttribution)
struct FileUnarchiverTests {
    @Test(.inTemporaryDirectory, arguments: [false, true])
    func preserves_optional_resource_links_in_app_archives(compressed: Bool) async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let app = directory.appending(component: "App.app")
        let fileSystem = FileSystem()
        try await fileSystem.makeDirectory(at: app)
        try await fileSystem.writeText("app resource", at: app.appending(component: "resource.txt"))
        try FileManager.default.createSymbolicLink(
            atPath: app.appending(component: "optional").pathString, withDestinationPath: "missing.txt"
        )
        let archiver = try FileArchivingFactory().makeFileArchiver(for: [app])
        let archive = try await archiver.zip(name: "preview", compressed: compressed)
        let unarchiver = try FileUnarchiver(path: archive)

        let unpacked = try await unarchiver.unzip()

        #expect(try await fileSystem
            .readTextFile(at: unpacked.appending(components: "App.app", "resource.txt")) == "app resource")
        #expect(try FileManager.default.destinationOfSymbolicLink(
            atPath: unpacked.appending(components: "App.app", "optional").pathString
        ) == "missing.txt")
        try await unarchiver.delete()
        try await archiver.delete()
    }

    @Test(.inTemporaryDirectory)
    func compressed_archives_are_smaller() async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let file = directory.appending(component: "App")
        let fileSystem = FileSystem()
        try await fileSystem.writeText(String(repeating: "tuist", count: 20000), at: file)
        let archiver = try FileArchivingFactory().makeFileArchiver(for: [file])

        let stored = try await archiver.zip(name: "stored")
        let compressed = try await archiver.zip(name: "compressed", compressed: true)

        let storedSize = try #require(try await fileSystem.fileMetadata(at: stored)).size
        let compressedSize = try #require(try await fileSystem.fileMetadata(at: compressed)).size
        #expect(storedSize >= 100_000)
        #expect(compressedSize < 10000)
        try await archiver.delete()
    }

    @Test(.inTemporaryDirectory, arguments: ["absolute", "relative", "symlink-parent"])
    func rejects_symlinks_outside_the_archive(kind: String) async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let source = directory.appending(component: "distribution")
        let outside = directory.appending(component: "outside.txt")
        let fileSystem = FileSystem()
        try await fileSystem.makeDirectory(at: source)
        try await fileSystem.writeText("untouched", at: outside)
        let target: String
        switch kind {
        case "absolute": target = outside.pathString
        case "symlink-parent":
            try await fileSystem.makeDirectory(at: source.appending(component: "dir"))
            try FileManager.default.createSymbolicLink(
                atPath: source.appending(components: "dir", "up").pathString, withDestinationPath: "../.."
            )
            target = "dir/up/../outside.txt"
        default: target = "../../outside.txt"
        }
        try FileManager.default.createSymbolicLink(
            atPath: source.appending(component: "escape").pathString,
            withDestinationPath: target
        )
        let archiver = try FileArchivingFactory().makeFileArchiver(for: [source])
        let archive = try await archiver.zip(name: "preview")
        let unarchiver = try FileUnarchiver(path: archive)
        await #expect(throws: (any Error).self) { try await unarchiver.unzipSelfContained() }
        #expect(try await fileSystem.readTextFile(at: outside) == "untouched")
        try await unarchiver.delete()
        try await archiver.delete()
    }
}
