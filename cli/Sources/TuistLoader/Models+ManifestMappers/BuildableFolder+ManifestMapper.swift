import FileSystem
import Foundation
import Path
import ProjectDescription
import TuistAlert
import TuistLogging
import TuistSupport
import XcodeGraph

enum BuildableFolderManifestMapperError: FatalError, Equatable {
    case folderNotFound(targetName: String, path: AbsolutePath)

    var type: ErrorType { .abort }

    var description: String {
        switch self {
        case let .folderNotFound(targetName: targetName, path: path):
            return "The target \(targetName) has a buildableFolder at \(path.pathString) that does not exist."
        }
    }
}

extension XcodeGraph.BuildableFolder {
    static func from(
        manifest: ProjectDescription.BuildableFolder,
        generatorPaths: GeneratorPaths,
        targetName: String
    ) async throws -> XcodeGraph.BuildableFolder? {
        let path = try generatorPaths.resolve(path: manifest.path)
        let fileSystem = FileSystem()
        let contents = manifest.contents.map { Set($0.map(XcodeGraph.BuildableFolderContent.from(manifest:))) }

        let exists = try await fileSystem.exists(path)
        if !exists, contents == nil {
            if manifest.optional {
                AlertController.current.warning(
                    .alert(
                        "The target \(targetName) has an optional buildableFolder at \(path.pathString) that does not exist. It will be skipped."
                    )
                )
                return nil
            }
            throw BuildableFolderManifestMapperError.folderNotFound(targetName: targetName, path: path)
        }

        let exceptions = try await XcodeGraph.BuildableFolderExceptions.from(
            manifest: manifest.exceptions,
            buildableFolder: path,
            fileSystem: fileSystem
        )
        guard exists else {
            return XcodeGraph.BuildableFolder(path: path, exceptions: exceptions, resolvedFiles: [], contents: contents)
        }
        let exclusions = Set(exceptions.flatMap(\.excluded))
        let compilerFlagsByPath = Dictionary(uniqueKeysWithValues: exceptions.flatMap(\.compilerFlags))

        let allPaths = try await fileSystem
            .manifestGlob(directory: path, include: ["**/*"]).collect()
            .filter { !exclusions.contains($0) }
            // The glob yields paths in no stable order. Sort them so generated projects (membership exceptions,
            // companion-bundle partitions) are byte-identical across runs and don't invalidate Xcode's build plan.
            .sorted()
        let resolvedFiles = try await allPaths
            .concurrentCompactMap { filePath -> BuildableFolderFile? in
                if filePath.isInOpaqueDirectory { return nil }
                if filePath.isOpaqueDirectory {
                    return BuildableFolderFile(
                        path: filePath,
                        compilerFlags: compilerFlagsByPath[filePath]
                    )
                }
                if try await fileSystem.exists(filePath, isDirectory: true) { return nil }
                return BuildableFolderFile(
                    path: filePath,
                    compilerFlags: compilerFlagsByPath[filePath]
                )
            }

        return XcodeGraph.BuildableFolder(
            path: path,
            exceptions: exceptions,
            resolvedFiles: resolvedFiles,
            contents: contents
        )
    }
}

extension XcodeGraph.BuildableFolderContent {
    static func from(manifest: ProjectDescription.BuildableFolderContent) -> Self {
        switch manifest {
        case .sources: .sources
        case .resources: .resources
        }
    }
}
