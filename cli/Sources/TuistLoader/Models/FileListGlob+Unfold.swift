import FileSystem
import Foundation
import Path
import ProjectDescription
import TuistSupport

extension FileListGlob {
    func unfold(
        generatorPaths: GeneratorPaths,
        fileSystem: FileSysteming,
        filter: ((AbsolutePath) -> Bool)? = nil
    ) async throws -> [AbsolutePath] {
        if glob.pathString.contains("$") {
            return [try generatorPaths.resolve(path: glob)]
        }

        let resolvedPath = try generatorPaths.resolve(path: glob)
        // Excluded directories (`dir/**`) are pruned from the walk; other excluded paths are expanded and subtracted.
        let excludes = try excluding.map { String(try generatorPaths.resolve(path: $0).pathString.dropFirst()) }
        let (prunedExcludes, otherExcludes) = ManifestLookupExcludes.walkPrunable(excludes)
        let resolvedExcluding = try await resolvedExcluding(otherExcludes, fileSystem: fileSystem)
        let pattern = String(resolvedPath.pathString.dropFirst())

        let paths = try await fileSystem.manifestGlob(directory: AbsolutePath.root, include: [pattern], exclude: prunedExcludes)
            .collect()
        return paths.filter { path in
            guard !resolvedExcluding.contains(path) else {
                return false
            }
            if let filter {
                return filter(path)
            }
            return true
        }
    }

    private func resolvedExcluding(
        _ excludes: [String],
        fileSystem: FileSysteming
    ) async throws -> Set<AbsolutePath> {
        var result: Set<AbsolutePath> = []
        for exclude in excludes {
            result.formUnion(try await fileSystem.manifestGlob(directory: .root, include: [exclude]).collect())
        }
        return result
    }
}
