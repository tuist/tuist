import ArgumentParser
import Foundation
import TuistNooraExtension
import TuistServer

/// The builds that prepare a repository's ready snapshots, with their setup script's output.
public struct SandboxSnapshotBuildsCommand: AsyncParsableCommand {
    public init() {}

    public static let configuration = CommandConfiguration(
        commandName: "snapshot-builds",
        abstract: "Start and follow the builds of repositories' ready snapshots.",
        subcommands: [
            SandboxSnapshotBuildsListCommand.self,
            SandboxSnapshotBuildsShowCommand.self,
            SandboxSnapshotBuildsCreateCommand.self,
        ]
    )
}

struct SandboxSnapshotBuildsListCommand: AsyncParsableCommand, NooraReadyCommand {
    static let configuration = CommandConfiguration(commandName: "list", abstract: "List snapshot builds, newest first.")

    @OptionGroup var options: SandboxOptions

    @Option(name: .long, help: "Page number, starting at 1.")
    var page = 1

    @Option(name: .long, help: "Results per page (1–100).")
    var pageSize = 20

    var jsonThroughNoora: Bool { true }

    func validate() throws {
        guard (1 ... 100_000).contains(page), (1 ... 100).contains(pageSize) else {
            throw ValidationError("Page must be 1–100000 and page size must be 1–100.")
        }
    }

    func run() async throws {
        try await SandboxCommandService().listSnapshotBuilds(options: options.values, page: page, pageSize: pageSize)
    }
}

struct SandboxSnapshotBuildsShowCommand: AsyncParsableCommand, NooraReadyCommand {
    static let configuration = CommandConfiguration(
        commandName: "show",
        abstract: "Show a snapshot build with its setup script's output."
    )

    @Argument(help: "Snapshot build UUID.")
    var buildID: String

    @OptionGroup var options: SandboxOptions

    var jsonThroughNoora: Bool { true }

    func validate() throws {
        guard UUID(uuidString: buildID) != nil else { throw ValidationError("Build ID must be a UUID.") }
    }

    func run() async throws {
        try await SandboxCommandService().showSnapshotBuild(options: options.values, buildID: buildID)
    }
}

struct SandboxSnapshotBuildsCreateCommand: AsyncParsableCommand, NooraReadyCommand {
    static let configuration = CommandConfiguration(
        commandName: "create",
        abstract: "Build a repository's snapshot now, such as from a nightly CI job.",
        discussion: """
        Runs even when the snapshot is new or a build failed in the last hour, and fails with \
        snapshot_build_in_progress while a build of the same snapshot runs.
        """
    )

    @OptionGroup var repository: SandboxRepository
    @OptionGroup var options: SandboxOptions

    @Option(
        name: .long,
        help: "macos (default) builds the repository setup's Mac snapshot; linux the Claude Code environment's Linux one."
    )
    var platform: SandboxCreateCommand.Platform?

    @Option(name: .long, help: "macOS: the exact Xcode version whose snapshot to build. Defaults to the server's default Xcode.")
    var xcode: String?

    var jsonThroughNoora: Bool { true }

    var serverPlatform: ServerSnapshotBuildPlatform? {
        platform.map { $0 == .linux ? .linux : .darwin }
    }

    func validate() throws {
        if xcode != nil, platform == .linux {
            throw ValidationError("--xcode picks a macOS snapshot's Xcode; drop --platform linux.")
        }
    }

    func run() async throws {
        try await SandboxCommandService().createSnapshotBuild(
            options: options.values,
            repository: repository.repository,
            platform: serverPlatform,
            xcodeVersion: xcode
        )
    }
}
