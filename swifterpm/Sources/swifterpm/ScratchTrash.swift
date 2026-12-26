import Foundation

/// Directory trees a restore replaces, such as the private copies `NativeWorkspace` made.
/// Deleting a tree costs a metadata operation per file, which on large graphs dominates the
/// install that follows a native run. Renaming it into the scratch directory's trash is a single
/// operation, and a detached process deletes the trash after the restore.
struct ScratchTrash: Sendable {
    static let directoryName = ".swifterpm-trash"

    let directory: URL

    init(scratchDir: URL) {
        directory = scratchDir.appendingPathComponent(Self.directoryName)
    }

    /// Removes the item at `url`. Symlinks and files are removed in place; directories move into
    /// the trash, or are deleted in place when they live on another volume.
    func discard(_ url: URL) async throws {
        guard fileSystem.existsIncludingSymlinks(url) else { return }
        guard fileSystem.isDirectoryAndNotSymlink(url) else {
            try await fileSystem.removePath(url)
            return
        }
        try await fileSystem.makeDirectory(at: directory.absolutePath, options: [.createTargetParentDirectories])
        let destination = directory.appendingPathComponent(UUID().uuidString)
        do {
            try fileSystem.renameItem(from: url, to: destination)
        } catch {
            try await fileSystem.removePath(url)
        }
    }

    /// Starts deleting everything in the trash, including entries an interrupted purge left
    /// behind, and returns without waiting for it to finish unless `waiting`, for a caller that
    /// needs the space back.
    func purge(waiting: Bool = false) async {
        guard fileSystem.isDirectoryAndNotSymlink(directory),
              let entries = try? await fileSystem.contentsOfDirectory(at: directory),
              !entries.isEmpty
        else { return }
        #if os(Windows)
            /// Only pass our own UUID names to the command interpreter, never a user-supplied path.
            let names = entries.compactMap { UUID(uuidString: $0.lastPathComponent)?.uuidString }
            let executable = "cmd"
            /// cmd.exe limits a command line to 8191 characters.
            let batches = stride(from: 0, to: names.count, by: 200).map { start in
                ["/d", "/c", "rd", "/s", "/q"] + names[start ..< min(start + 200, names.count)]
            }
            let workingDirectory: URL? = directory
        #else
            let executable = "/bin/rm"
            let batches = [["-rf", "--"] + entries.map(\.path)]
            let workingDirectory: URL? = nil
        #endif
        for arguments in batches {
            if waiting {
                _ = try? await SystemProcess.run(executable, arguments, workingDirectory: workingDirectory)
            } else {
                await SystemProcess.spawnDetached(executable, arguments, workingDirectory: workingDirectory)
            }
        }
    }
}
