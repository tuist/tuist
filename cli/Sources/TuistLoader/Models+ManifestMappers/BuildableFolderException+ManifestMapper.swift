import FileSystem
import Foundation
import Glob
import Path
import ProjectDescription
import TuistCore
import TuistSupport
import XcodeGraph

extension XcodeGraph.BuildableFolderException {
    static func from(
        manifest: ProjectDescription.BuildableFolderException,
        buildableFolder: AbsolutePath,
        folderPaths: [AbsolutePath]? = nil,
        fileSystem: FileSysteming
    ) async throws -> Self {
        let excluded = try await paths(
            matching: manifest.excluded, in: buildableFolder, folderPaths: folderPaths, fileSystem: fileSystem
        )
        let included = try await paths(
            matching: manifest.included, in: buildableFolder, folderPaths: folderPaths, fileSystem: fileSystem
        )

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

    /// Expands the patterns against `folderPaths`, the result of globbing `**/*` in the folder, when given, so the
    /// exceptions add no walk of their own. Patterns the in-memory match can't treat like the glob (absolute ones, and
    /// ones with empty, `.` or `..` components or a trailing slash) are expanded by one glob instead, which walks a
    /// search root once for all of them. The paths are sorted and deduplicated, so generated projects don't depend on
    /// the glob's order or on how many patterns match a path.
    private static func paths(
        matching patterns: [String],
        in buildableFolder: AbsolutePath,
        folderPaths: [AbsolutePath]?,
        fileSystem: FileSysteming
    ) async throws -> [AbsolutePath] {
        guard !patterns.isEmpty else { return [] }
        if let folderPaths, let globPatterns = try matchablePatterns(patterns) {
            return Set(folderPaths.filter { path in
                let relativePath = path.relative(to: buildableFolder).pathString
                return globPatterns.contains { $0.match(relativePath) }
            }).sorted()
        }
        return Set(try await fileSystem.manifestGlob(directory: buildableFolder, include: patterns).collect()).sorted()
    }

    private static func matchablePatterns(_ patterns: [String]) throws -> [Pattern]? {
        var globPatterns: [Pattern] = []
        for pattern in patterns {
            let components = pattern.split(separator: "/", omittingEmptySubsequences: false)
            if pattern.hasPrefix("/") || pattern.hasSuffix("/") ||
                components.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." })
            {
                return nil
            }
            globPatterns.append(contentsOf: try expandingFirstBraceGroup(in: pattern).map { try Pattern($0) })
        }
        return globPatterns
    }

    /// Mirrors `FileSystem.glob`, which expands only the first `{…}` group of a pattern.
    private static func expandingFirstBraceGroup(in pattern: String) throws -> [String] {
        guard let match = pattern.firstMatch(of: try Regex(#"\{[^}]+\}"#)) else { return [pattern] }
        return pattern[match.range].dropFirst().dropLast().split(separator: ",")
            .map { pattern.replacingCharacters(in: match.range, with: $0) }
    }
}
