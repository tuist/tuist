import ArgumentParser
import Foundation
import TuistEnvKey
import TuistSupport

/// `tuist dump` on Linux. macOS keeps its own command in TuistKit, which builds on TuistLoader.
public struct DumpCommand: AsyncParsableCommand, ProjectPathProviding {
    public init() {}

    public static var configuration: CommandConfiguration {
        CommandConfiguration(
            commandName: "dump",
            abstract: "Outputs the manifest as a JSON"
        )
    }

    @Option(
        name: .shortAndLong,
        help: "The path to the folder where the manifest is",
        completion: .directory,
        envKey: .dumpPath
    )
    public var path: String?

    @Argument(help: "The manifest to be dumped", envKey: .dumpManifest)
    var manifest: DumpableManifest = .project

    public func run() async throws {
        try await DumpService().run(path: path, manifest: manifest)
    }
}
