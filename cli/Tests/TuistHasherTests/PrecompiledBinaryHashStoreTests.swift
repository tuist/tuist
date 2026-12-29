import FileSystem
import FileSystemTesting
import Foundation
import Mockable
import Path
import Testing
import TuistCore
import TuistTesting

@testable import TuistHasher

struct PrecompiledBinaryHashStoreTests {
    private let fileSystem = FileSystem()

    @Test(.inTemporaryDirectory)
    func hash_readsAnUnchangedBinaryOnce() async throws {
        let (binary, store) = try await makeBinary()

        #expect(try await store.hash(path: binary) { "first" } == "first")
        #expect(try await store.hash(path: binary) { "second" } == "first")
    }

    @Test(.inTemporaryDirectory)
    func hash_readsABinaryAgain_whenAFileIsReplacedKeepingItsSizeAndModificationTime() async throws {
        let (binary, store) = try await makeBinary()
        let library = binary.appending(components: "ios-arm64", "libA.a")
        let modificationDate = try #require(
            try FileManager.default.attributesOfItem(atPath: library.pathString)[.modificationDate] as? Date
        )
        _ = try await store.hash(path: binary) { "first" }

        let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: library.pathString))
        try handle.write(contentsOf: Data("two".utf8))
        try handle.close()
        try FileManager.default.setAttributes([.modificationDate: modificationDate], ofItemAtPath: library.pathString)

        #expect(try await store.hash(path: binary) { "second" } == "second")
    }

    @Test(.inTemporaryDirectory)
    func hash_readsABinaryAgain_whenAFileIsAdded() async throws {
        let (binary, store) = try await makeBinary()
        _ = try await store.hash(path: binary) { "first" }

        try await fileSystem.writeText("new", at: binary.appending(components: "ios-arm64", "module.modulemap"))

        #expect(try await store.hash(path: binary) { "second" } == "second")
    }

    @Test(.inTemporaryDirectory)
    func hash_alwaysReadsABinaryThatLinksToFilesOutsideIt() async throws {
        let (binary, store) = try await makeBinary()
        let outside = binary.parentDirectory.appending(component: "Shared.h")
        try await fileSystem.writeText("shared", at: outside)
        try await fileSystem.createSymbolicLink(from: binary.appending(component: "Shared.h"), to: outside)
        _ = try await store.hash(path: binary) { "first" }

        #expect(try await store.hash(path: binary) { "second" } == "second")
    }

    private func makeBinary() async throws -> (AbsolutePath, PrecompiledBinaryHashStore) {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let binary = directory.appending(component: "A.xcframework")
        try await fileSystem.makeDirectory(at: binary.appending(component: "ios-arm64"))
        try await fileSystem.writeText("one", at: binary.appending(components: "ios-arm64", "libA.a"))
        let cacheDirectoriesProvider = MockCacheDirectoriesProviding()
        given(cacheDirectoriesProvider)
            .cacheDirectory(for: .value(.binaryHashes))
            .willReturn(directory.appending(component: "BinaryHashes"))
        return (binary, PrecompiledBinaryHashStore(cacheDirectoriesProvider: cacheDirectoriesProvider))
    }
}
