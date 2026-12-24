import FileSystem
import Foundation
import Path
import TuistCore
import TuistLogging
import TuistSupport

/// Keeps the content hashes of precompiled frameworks and XCFrameworks between runs.
///
/// They can hold gigabytes and only change when dependencies are installed, so reading them on every generation is
/// waste. A hash is reused while the identity of every file in the binary (inode, size, and modification and status
/// change times) stays the same. The status change time can't be set by a process, so replacing a file and restoring
/// its modification time still reads the binary again.
struct PrecompiledBinaryHashStore {
    private struct Entry: Codable {
        let fingerprint: String
        let hash: String
    }

    /// Bump when `ContentHasher` hashes directories differently, or entries written before would keep the old hashes.
    private static let version = 1

    private let cacheDirectoriesProvider: CacheDirectoriesProviding
    private let fileSystem: FileSysteming

    init(
        cacheDirectoriesProvider: CacheDirectoriesProviding = CacheDirectoriesProvider(),
        fileSystem: FileSysteming = FileSystem()
    ) {
        self.cacheDirectoriesProvider = cacheDirectoriesProvider
        self.fileSystem = fileSystem
    }

    func hash(path: AbsolutePath, compute: () async throws -> String) async throws -> String {
        guard let fingerprint = Self.fingerprint(of: path),
              let entryPath = try? cacheDirectoriesProvider.cacheDirectory(for: .binaryHashes)
              .appending(component: "\(Self.version).\(path.pathString.md5)")
        else { return try await compute() }

        if let data = try? await fileSystem.readFile(at: entryPath),
           let entry = try? JSONDecoder().decode(Entry.self, from: data),
           entry.fingerprint == fingerprint
        {
            await fileSystem.markCacheEntryUsed(at: entryPath)
            return entry.hash
        }

        let hash = try await compute()
        // A binary that changed while it was read has a hash that matches neither state.
        guard Self.fingerprint(of: path) == fingerprint else { return hash }
        do {
            try await fileSystem.makeDirectory(at: entryPath.parentDirectory, options: [.createTargetParentDirectories])
            let entry = try JSONEncoder().encode(Entry(fingerprint: fingerprint, hash: hash))
            try await fileSystem.writeText(String(decoding: entry, as: UTF8.self), at: entryPath)
        } catch {
            Logger.current.debug("Unable to store the hash of \(path.pathString): \(error)")
        }
        return hash
    }

    /// Returns `nil` when the files that make up the binary can't be told from its directory alone: it isn't a
    /// readable directory, or a symbolic link in it is broken or leads outside.
    private static func fingerprint(of path: AbsolutePath) -> String? {
        guard let root = realPath(path.pathString),
              let subpaths = try? FileManager.default.subpathsOfDirectory(atPath: root)
        else { return nil }
        var identities: [String] = []
        identities.reserveCapacity(subpaths.count)
        for subpath in subpaths.sorted() {
            let file = "\(root)/\(subpath)"
            var status = stat()
            guard lstat(file, &status) == 0 else { return nil }
            if status.st_mode & S_IFMT == S_IFLNK {
                guard let target = realPath(file), target.hasPrefix("\(root)/") else { return nil }
            }
            #if os(Linux)
                let (modified, changed) = (status.st_mtim, status.st_ctim)
            #else
                let (modified, changed) = (status.st_mtimespec, status.st_ctimespec)
            #endif
            identities.append(
                "\(subpath)\0\(status.st_ino):\(status.st_mode):\(status.st_size):"
                    + "\(modified.tv_sec).\(modified.tv_nsec):\(changed.tv_sec).\(changed.tv_nsec)"
            )
        }
        return identities.joined(separator: "\0").md5
    }

    private static func realPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}
