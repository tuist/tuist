import ArgumentParser
import Foundation
import Path
import ProjectDescription
import TuistEncodable

enum DumpableManifest: String, CaseIterable, ExpressibleByArgument, Sendable {
    case project
    case workspace
    case config
    case template
    case plugin

    /// The file names the manifest can have in the given directory, in order of preference.
    func fileNames(in directory: AbsolutePath) -> [String] {
        switch self {
        case .project: ["Project.swift"]
        case .workspace: ["Workspace.swift"]
        case .config: ["Config.swift", "Tuist.swift"]
        case .template: ["\(directory.basenameWithoutExt).swift"]
        case .plugin: ["Plugin.swift"]
        }
    }

    /// Whether manifests of this kind can import ProjectDescriptionHelpers.
    var importsHelpers: Bool {
        switch self {
        case .project, .workspace, .template: true
        case .config, .plugin: false
        }
    }

    /// Decodes the manifest's output into its ProjectDescription type and encodes it again, so
    /// the JSON matches what `tuist dump` prints on macOS.
    func json(from data: Data, manifestPath: AbsolutePath) throws -> String {
        let decoder = JSONDecoder()
        let manifest: Encodable
        do {
            switch self {
            case .project: manifest = try decoder.decode(Project.self, from: data)
            case .workspace: manifest = try decoder.decode(Workspace.self, from: data)
            case .config: manifest = try decoder.decode(Config.self, from: data)
            case .template: manifest = try decoder.decode(Template.self, from: data)
            case .plugin: manifest = try decoder.decode(Plugin.self, from: data)
            }
        } catch {
            throw DumpServiceError.manifestDecodingFailed(manifestPath, error)
        }
        return try manifest.toJSON().toString(prettyPrint: true)
    }
}

/// What a `Tuist.swift` configures about manifest evaluation.
struct ManifestEvaluationOptions: Equatable {
    var manifestEnvironment: [String] = []
    var localPluginPaths: [AbsolutePath] = []
    /// Git plugins, which Linux can't fetch. Only manifests that import helpers reject them.
    var gitPluginURLs: [String] = []

    init() {}

    init(configData: Data, configPath: AbsolutePath, rootDirectory: AbsolutePath) throws {
        let config: Config
        do {
            config = try JSONDecoder().decode(Config.self, from: configData)
        } catch {
            throw DumpServiceError.manifestDecodingFailed(configPath, error)
        }
        guard case let .tuist(_, plugins, generationOptions, _, _) = config.project else { return }
        manifestEnvironment = generationOptions.manifestEnvironment
        for plugin in plugins {
            switch plugin.type {
            case let .local(path):
                localPluginPaths.append(try Self.resolve(path, configPath: configPath, rootDirectory: rootDirectory))
            case let .gitWithTag(url, _, _, _), let .gitWithSha(url, _, _):
                gitPluginURLs.append(url)
            }
        }
    }

    /// Resolves paths like the macOS configuration loader, whose manifest directory is the
    /// configuration file itself: `"../Plugin"` in `<root>/Tuist.swift` is `<root>/Plugin`.
    private static func resolve(
        _ path: ProjectDescription.Path,
        configPath: AbsolutePath,
        rootDirectory: AbsolutePath
    ) throws -> AbsolutePath {
        switch path.type {
        case .relativeToCurrentFile:
            let callerPath = try path.callerPath.map { try AbsolutePath(validating: $0) } ?? configPath
            return try AbsolutePath(validating: path.pathString, relativeTo: callerPath.parentDirectory)
        case .relativeToManifest:
            return try AbsolutePath(validating: path.pathString, relativeTo: configPath)
        case .relativeToRoot:
            return try AbsolutePath(validating: path.pathString, relativeTo: rootDirectory)
        }
    }
}

/// Reads a plugin's name from its evaluated `Plugin.swift`.
func pluginName(from data: Data, manifestPath: AbsolutePath) throws -> String {
    do {
        return try JSONDecoder().decode(Plugin.self, from: data).name
    } catch {
        throw DumpServiceError.manifestDecodingFailed(manifestPath, error)
    }
}
