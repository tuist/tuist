import ArgumentParser
import Foundation
import TuistCore
import TuistSupport

public struct CleanCommand: AsyncParsableCommand, ProjectPathProviding {
    public init() {}

    public static var configuration: CommandConfiguration {
        CommandConfiguration(
            commandName: "clean",
            abstract: "Clean local Tuist caches and artifacts (and optionally the remote cache with --remote)."
        )
    }

    @Argument(
        help: "The cache and artifact categories to clean (\(TuistCleanCategory.allValueStrings.joined(separator: ", "))). If omitted, all categories are cleaned.",
        envKey: .cleanCleanCategories
    )
    var cleanCategories: [TuistCleanCategory] = TuistCleanCategory.allCases.map { $0 }

    @Flag(
        help: "Also clean the remote cache for the project.",
        envKey: .cleanRemote
    )
    var remote: Bool = false

    @Option(
        name: .shortAndLong,
        help: "The path to the directory that contains the project that should be cleaned.",
        completion: .directory,
        envKey: .cleanPath
    )
    public var path: String?

    public func run() async throws {
        try await CleanService().run(
            categories: cleanCategories,
            remote: remote,
            path: path
        )
    }
}
