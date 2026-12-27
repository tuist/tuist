import FileSystem
import Foundation
import Path

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#elseif os(Windows)
    import WinSDK
#endif

let fileSystem = FileSystem()

extension String {
    var isAbsoluteFilePath: Bool {
        #if os(Windows)
            let path = slashSeparatedPath
            return path.hasPrefix("/") || (path.first?.isLetter == true && path.dropFirst().hasPrefix(":/"))
        #else
            hasPrefix("/")
        #endif
    }

    var slashSeparatedPath: String {
        #if os(Windows)
            replacingOccurrences(of: "\\", with: "/")
        #else
            self
        #endif
    }
}

extension URL {
    func isDescendant(of directory: URL) -> Bool {
        path.slashSeparatedPath.hasPrefix(directory.path.slashSeparatedPath + "/")
    }

    var absolutePath: AbsolutePath {
        get throws {
            try AbsolutePath(validating: path)
        }
    }

    /// The URL with its path normalized syntactically, like SwiftPM's `AbsolutePath`: `.`, `..` and empty components
    /// collapse, and symlinks stay as spelled. Foundation's `standardizedFileURL` also drops a leading `/private`
    /// whenever the shorter path exists, so a directory and a child that doesn't exist yet, or SwifterPM and its
    /// embedder, end up spelling the same directory differently.
    var syntacticallyStandardizedFileURL: URL {
        #if os(Windows)
            standardizedFileURL
        #else
            guard isFileURL, let path = try? AbsolutePath(validating: path) else { return standardizedFileURL }
            return URL(fileURLWithPath: path.pathString, isDirectory: hasDirectoryPath)
        #endif
    }
}

extension AbsolutePath {
    var fileURL: URL {
        URL(fileURLWithPath: pathString)
    }
}

extension FileSystem {
    /// Write `data` atomically by writing to a temp sibling and then replacing the destination.
    /// Creates parent directories if missing.
    func write(_ data: Data, to url: URL) async throws {
        try await write(data, to: url.absolutePath)
    }

    func write(_ data: Data, to path: AbsolutePath) async throws {
        let parent = path.parentDirectory
        if !(try await exists(parent, isDirectory: true)) {
            try await makeDirectory(at: parent, options: [.createTargetParentDirectories])
        }
        // `Data.write(options: .atomic)` is synchronous, so offload it to a detached task to
        // avoid blocking the cooperative executor while the temp file is renamed into place.
        let url = path.fileURL
        try await Task.detached {
            try data.write(to: url, options: .atomic)
        }.value
    }

    /// Atomically write text to `url`, overwriting any existing file.
    func atomicWrite(_ string: String, to url: URL) async throws {
        try await atomicWrite(Data(string.utf8), to: url)
    }

    func atomicWrite(_ data: Data, to url: URL) async throws {
        try await write(data, to: url)
    }

    /// Remove the item at `url`. No-op if absent.
    func removePath(_ url: URL) async throws {
        if isSymlink(url) {
            try unlinkPath(url)
            return
        }
        try await remove(url.absolutePath)
    }

    /// List the contents of `url` as URLs.
    func contentsOfDirectory(at url: URL) async throws -> [URL] {
        try await contentsOfDirectory(url.absolutePath).map(\.fileURL)
    }

    #if os(Windows)
        /// Treat junctions and other reparse points as links: never walk into a shared checkout.
        private func attributes(_ url: URL) -> DWORD? {
            let flags = url.path.withCString(encodedAs: UTF16.self) { GetFileAttributesW($0) }
            return flags == INVALID_FILE_ATTRIBUTES ? nil : flags
        }

        func isDirectoryAndNotSymlink(_ url: URL) -> Bool {
            guard let flags = attributes(url) else { return false }
            return flags & DWORD(FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_REPARSE_POINT) == DWORD(FILE_ATTRIBUTE_DIRECTORY)
        }

        private func windowsFileInfo(_ url: URL, followLinks: Bool) -> BY_HANDLE_FILE_INFORMATION? {
            let flags = FILE_FLAG_BACKUP_SEMANTICS | (followLinks ? 0 : FILE_FLAG_OPEN_REPARSE_POINT)
            let handle = url.path.withCString(encodedAs: UTF16.self) {
                CreateFileW(
                    $0, 0, DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE),
                    nil, DWORD(OPEN_EXISTING), DWORD(flags), nil
                )
            }
            guard handle != INVALID_HANDLE_VALUE else { return nil }
            defer { CloseHandle(handle) }
            var info = BY_HANDLE_FILE_INFORMATION()
            return GetFileInformationByHandle(handle, &info) ? info : nil
        }

        func sizeAndIdentity(_ url: URL) -> (size: Int, inode: UInt64)? {
            guard let info = windowsFileInfo(url, followLinks: false) else { return nil }
            let size = Int(info.nFileSizeHigh) << 32 | Int(info.nFileSizeLow)
            let index = UInt64(info.nFileIndexHigh) << 32 | UInt64(info.nFileIndexLow)
            return (size, index)
        }

        func directorySize(_ url: URL) async throws -> Int {
            var pending = [url]
            var bytes = 0
            while let directory = pending.popLast() {
                try Task.checkCancellation()
                for child in try await contentsOfDirectory(at: directory) {
                    if isDirectoryAndNotSymlink(child) {
                        pending.append(child)
                    } else if let info = sizeAndIdentity(child) {
                        bytes += info.size
                    }
                }
            }
            return bytes
        }

        func isDirectoryFollowingSymlinks(_ url: URL) -> Bool {
            guard let info = windowsFileInfo(url, followLinks: true) else { return false }
            return info.dwFileAttributes & DWORD(FILE_ATTRIBUTE_DIRECTORY) != 0
        }

        func existsIncludingSymlinks(_ url: URL) -> Bool {
            attributes(url) != nil
        }

        func isSymlink(_ url: URL) -> Bool {
            (attributes(url) ?? 0) & DWORD(FILE_ATTRIBUTE_REPARSE_POINT) != 0
        }

        private func unlinkPath(_ url: URL) throws {
            guard let flags = attributes(url) else { return }
            let removed = url.path.withCString(encodedAs: UTF16.self) {
                flags & DWORD(FILE_ATTRIBUTE_DIRECTORY) != 0 ? RemoveDirectoryW($0) : DeleteFileW($0)
            }
            guard removed else { throw ToolError.message("failed to remove \(url.path): Windows error \(GetLastError())") }
        }
    #else
        func sizeAndIdentity(_ url: URL) -> (size: Int, inode: UInt64)? {
            var status = stat()
            guard lstat(url.path, &status) == 0 else { return nil }
            return (Int(status.st_size), UInt64(status.st_ino))
        }

        /// True if a path is a directory and not a symbolic link.
        /// `FileSystem.exists(_:, isDirectory: true)` follows symlinks, so we need to use lstat here.
        /// Synchronous because `lstat` is a single non-blocking metadata call.
        func isDirectoryAndNotSymlink(_ url: URL) -> Bool {
            var stats = stat()
            let result = url.path.withCString { lstat($0, &stats) }
            guard result == 0 else { return false }
            return (stats.st_mode & S_IFMT) == S_IFDIR
        }

        /// True if a path resolves to a directory, following symbolic links.
        /// Use this to classify a path a manifest named explicitly; use
        /// `isDirectoryAndNotSymlink(_:)` when walking a tree, where following links
        /// risks escaping the tree or cycling.
        /// Synchronous because `stat` is a single non-blocking metadata call.
        func isDirectoryFollowingSymlinks(_ url: URL) -> Bool {
            var stats = stat()
            let result = url.path.withCString { stat($0, &stats) }
            guard result == 0 else { return false }
            return (stats.st_mode & S_IFMT) == S_IFDIR
        }

        /// True if a path exists or is a (potentially broken) symlink.
        /// Synchronous because `lstat` is a single non-blocking metadata call.
        func existsIncludingSymlinks(_ url: URL) -> Bool {
            var stats = stat()
            return url.path.withCString { lstat($0, &stats) } == 0
        }

        func isSymlink(_ url: URL) -> Bool {
            var stats = stat()
            let result = url.path.withCString { lstat($0, &stats) }
            guard result == 0 else { return false }
            return (stats.st_mode & S_IFMT) == S_IFLNK
        }

        private func unlinkPath(_ url: URL) throws {
            let result = url.path.withCString { unlink($0) }
            guard result != -1 || errno == ENOENT else {
                let message: String
                if let cString = strerror(errno) {
                    message = String(cString: cString)
                } else {
                    message = "unknown error"
                }
                throw ToolError.message("failed to remove \(url.path): \(message)")
            }
        }
    #endif

    /// Create a temporary directory underneath `parent` and return its URL.
    func temporaryDirectory(in parent: URL) async throws -> URL {
        let parentPath = try parent.absolutePath
        try await makeDirectory(at: parentPath, options: [.createTargetParentDirectories])
        let url = parent.appendingPathComponent(".tmp-\(UUID().uuidString)")
        try await makeDirectory(at: url.absolutePath, options: [.createTargetParentDirectories])
        return url
    }

    /// If `directory` contains exactly one subdirectory, move that subdirectory's contents up one level.
    func flattenSingleDirectory(_ url: URL) async throws {
        let subdirectories = try await contentsOfDirectory(at: url)
            .filter { isDirectoryAndNotSymlink($0) }
        guard subdirectories.count == 1, let nested = subdirectories.first else { return }
        if try await exists(url.appendingPathComponent("Package.swift").absolutePath),
           ["Plugins", "Sources", "Tests"].contains(nested.lastPathComponent)
        {
            return
        }

        let temp = url.deletingLastPathComponent().appendingPathComponent(
            "\(url.lastPathComponent).flattening")
        if try await exists(temp.absolutePath) {
            try await remove(temp.absolutePath)
        }
        try await move(from: nested.absolutePath, to: temp.absolutePath, options: [])
        for entry in try await contentsOfDirectory(at: temp) {
            let destination = url.appendingPathComponent(entry.lastPathComponent)
            if isSymlink(entry) {
                try renameItem(from: entry, to: destination)
            } else {
                try await move(from: entry.absolutePath, to: destination.absolutePath, options: [])
            }
        }
        try await remove(temp.absolutePath)
    }

    func renameItem(from source: URL, to destination: URL) throws {
        #if os(Windows)
            let moved = source.path.withCString(encodedAs: UTF16.self) { sourcePath in
                destination.path.withCString(encodedAs: UTF16.self) { MoveFileW(sourcePath, $0) }
            }
            guard moved else {
                throw ToolError.message("failed to move \(source.path) to \(destination.path): Windows error \(GetLastError())")
            }
        #else
            let result = source.path.withCString { sourcePath in
                destination.path.withCString { destinationPath in
                    rename(sourcePath, destinationPath)
                }
            }
            guard result == 0 else {
                let errorCode = errno
                let message = String(cString: strerror(errorCode))
                throw ToolError.message("failed to move symbolic link from \(source.path) to \(destination.path): \(message)")
            }
        #endif
    }

    private func movePreservingSymbolicLink(from source: URL, to destination: URL) async throws {
        try Task.checkCancellation()
        if isSymlink(source) {
            try renameItem(from: source, to: destination)
        } else {
            try await move(from: source.absolutePath, to: destination.absolutePath)
        }
    }

    /// Keep the previous directory entry recoverable until its staged replacement is installed.
    /// Rollback must run independently of cancellation of a sibling package's restoration.
    func replaceWithStagedItem(
        source: URL, destination: URL,
        install: (@Sendable (URL, URL) async throws -> Void)? = nil
    ) async throws {
        try Task.checkCancellation()
        guard existsIncludingSymlinks(destination) else {
            try await movePreservingSymbolicLink(from: source, to: destination)
            return
        }
        let backupDirectory = try await temporaryDirectory(in: destination.deletingLastPathComponent())
        let backup = backupDirectory.appendingPathComponent("previous")
        do {
            try await movePreservingSymbolicLink(from: destination, to: backup)
        } catch {
            try? await removePath(backupDirectory)
            throw error
        }
        do {
            if let install {
                try await install(source, destination)
            } else {
                try await movePreservingSymbolicLink(from: source, to: destination)
            }
        } catch {
            let replacementError = error
            do {
                try await Task.detached {
                    try await fileSystem.movePreservingSymbolicLink(from: backup, to: destination)
                    try? await fileSystem.removePath(backupDirectory)
                }.value
            } catch {
                throw ToolError
                    .message(
                        "could not restore checkout at \(destination.path); previous data is preserved at \(backup.path): \(error)"
                    )
            }
            throw replacementError
        }
        await Task.detached { try? await fileSystem.removePath(backupDirectory) }.value
    }

    /// A private directory with independent inodes. APFS shares data blocks until written;
    /// other filesystems safely fall back to a copy, never hard links or source-cache aliases.
    func copyPrivately(source: URL, destination: URL, preferClone: Bool = true) async throws {
        #if canImport(Darwin)
            if preferClone {
                let result = source.path.withCString { sourcePath in
                    destination.path.withCString { destinationPath in
                        clonefile(sourcePath, destinationPath, UInt32(CLONE_NOFOLLOW | CLONE_NOOWNERCOPY))
                    }
                }
                if result == 0 { return }
                if existsIncludingSymlinks(destination) {
                    try await removePath(destination)
                }
            }
        #endif
        try await copy(source.absolutePath, to: destination.absolutePath)
    }

    /// Materialise `source` at `destination`, removing any existing item first, through `trash`
    /// when given. By default, continuous integration runners copy cached directories; other
    /// environments symlink so the cached payload stays shared.
    func replaceWithCachedDirectory(source: URL, destination: URL, trash: ScratchTrash? = nil) async throws {
        if Environment.cachedDirectoryMaterializationMode().shouldCopyCachedDirectories {
            try await replaceWithCopiedDirectory(source: source, destination: destination, trash: trash)
            return
        }
        try await replaceWithSymlink(source: source, destination: destination, trash: trash)
    }

    /// Registry downloads keep a real workspace-local package root in symlink mode. Xcode treats
    /// symlinked registry roots differently during dependency scanning, but symlinked contents keep
    /// the root stable while avoiding a full copy.
    func replaceWithRegistryDownloadDirectory(
        source: URL, destination: URL, trash: ScratchTrash? = nil
    ) async throws {
        if Environment.cachedDirectoryMaterializationMode().shouldCopyCachedDirectories {
            try await replaceWithCopiedDirectory(source: source, destination: destination, trash: trash)
            return
        }
        try await replaceWithDirectoryOfSymlinks(source: source, destination: destination, trash: trash)
    }

    private func removeExistingItem(at destination: URL, trash: ScratchTrash?) async throws {
        guard existsIncludingSymlinks(destination) else { return }
        if let trash {
            try await trash.discard(destination)
        } else {
            try await remove(destination.absolutePath)
        }
    }

    private func replaceWithCopiedDirectory(source: URL, destination: URL, trash: ScratchTrash?) async throws {
        let destinationPath = try destination.absolutePath
        try await removeExistingItem(at: destination, trash: trash)
        try await makeDirectory(
            at: destinationPath.parentDirectory, options: [.createTargetParentDirectories]
        )
        try await copy(source.absolutePath, to: destinationPath)
    }

    private func replaceWithSymlink(source: URL, destination: URL, trash: ScratchTrash?) async throws {
        let destinationPath = try destination.absolutePath
        try await removeExistingItem(at: destination, trash: trash)
        try await makeDirectory(
            at: destinationPath.parentDirectory, options: [.createTargetParentDirectories]
        )
        try await createSymbolicLink(from: destinationPath, to: source.absolutePath)
    }

    private func replaceWithDirectoryOfSymlinks(
        source: URL, destination: URL, trash: ScratchTrash?
    ) async throws {
        let destinationPath = try destination.absolutePath
        let parent = destination.deletingLastPathComponent()
        try await makeDirectory(
            at: destinationPath.parentDirectory, options: [.createTargetParentDirectories]
        )
        let temp = try await temporaryDirectory(in: parent)
        do {
            let sourceEntries = try await contentsOfDirectory(at: source)
            for sourceEntry in sourceEntries {
                try await createSymbolicLink(
                    from: temp.appendingPathComponent(sourceEntry.lastPathComponent).absolutePath,
                    to: sourceEntry.absolutePath
                )
            }
            try await removeExistingItem(at: destination, trash: trash)
            try await move(from: temp.absolutePath, to: destinationPath, options: [])
        } catch {
            try? await remove(temp.absolutePath)
            throw error
        }
    }

    func replaceWithSymlinkedDirectory(source: URL, destination: URL, trash: ScratchTrash? = nil) async throws {
        try await replaceWithCachedDirectory(source: source, destination: destination, trash: trash)
    }
}
