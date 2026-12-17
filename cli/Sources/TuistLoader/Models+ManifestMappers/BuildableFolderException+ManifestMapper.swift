import FileSystem
import Foundation
import Path
import ProjectDescription
import TuistCore
import TuistSupport
import XcodeGraph

extension XcodeGraph.BuildableFolderException {
    static func from(
        manifest: ProjectDescription.BuildableFolderException,
        buildableFolder: AbsolutePath,
        fileSystem: FileSysteming
    ) async throws -> Self {
        let excluded = try await paths(matching: manifest.excluded, in: buildableFolder, fileSystem: fileSystem)
        let included = try await paths(matching: manifest.included, in: buildableFolder, fileSystem: fileSystem)

        let compilerFlags = Dictionary(uniqueKeysWithValues: try manifest.compilerFlags.map {
            (buildableFolder.appending(try RelativePath(validating: $0.0)), $0.1)
        })
        let publicHeaders = try manifest.publicHeaders.map { buildableFolder.appending(try RelativePath(validating: $0)) }
        let privateHeaders = try manifest.privateHeaders.map { buildableFolder.appending(try RelativePath(validating: $0)) }
        let platformFilters = Dictionary(uniqueKeysWithValues: try manifest.platformFilters.compactMap {
            key, filters -> (AbsolutePath, XcodeGraph.PlatformCondition)? in
            guard let condition = XcodeGraph.PlatformCondition.when(filters.asGraphFilters) else { return nil }
            return (buildableFolder.appending(try RelativePath(validating: key)), condition)
        })
        return Self(
            excluded: excluded,
            compilerFlags: compilerFlags,
            publicHeaders: publicHeaders,
            privateHeaders: privateHeaders,
            platformFilters: platformFilters,
            target: manifest.target,
            included: included
        )
    }

    /// Expands the patterns in one glob, so patterns that start from the same directory (such as several `**/…` ones)
    /// share a single walk of the folder. The paths are sorted and deduplicated, so generated projects don't depend on
    /// the glob's order or on how many patterns match a path.
    private static func paths(
        matching patterns: [String],
        in buildableFolder: AbsolutePath,
        fileSystem: FileSysteming
    ) async throws -> [AbsolutePath] {
        guard !patterns.isEmpty else { return [] }
        return Set(try await fileSystem.manifestGlob(directory: buildableFolder, include: patterns).collect()).sorted()
    }
}
