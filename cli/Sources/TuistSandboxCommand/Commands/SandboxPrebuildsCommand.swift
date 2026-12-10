import ArgumentParser
import Foundation
import TuistNooraExtension
import TuistServer

/// The prebuilds that prepare a repository's ready Macs, with their prebuild script's output.
public struct SandboxPrebuildsCommand: AsyncParsableCommand {
    public init() {}

    public static let configuration = CommandConfiguration(
        commandName: "prebuilds",
        abstract: "Start and follow prebuilds, the snapshots repositories' Macs boot from.",
        subcommands: [
            SandboxPrebuildsListCommand.self,
            SandboxPrebuildsShowCommand.self,
            SandboxPrebuildsCreateCommand.self,
        ]
    )
}

struct SandboxPrebuildsListCommand: AsyncParsableCommand, NooraReadyCommand {
    static let configuration = CommandConfiguration(commandName: "list", abstract: "List prebuilds, newest first.")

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
        try await SandboxCommandService().listPrebuilds(options: options.values, page: page, pageSize: pageSize)
    }
}

struct SandboxPrebuildsShowCommand: AsyncParsableCommand, NooraReadyCommand {
    static let configuration = CommandConfiguration(
        commandName: "show",
        abstract: "Show a prebuild with its script's output."
    )

    @Argument(help: "Prebuild UUID.")
    var buildID: String

    @OptionGroup var options: SandboxOptions

    var jsonThroughNoora: Bool { true }

    func validate() throws {
        guard UUID(uuidString: buildID) != nil else { throw ValidationError("Prebuild ID must be a UUID.") }
    }

    func run() async throws {
        try await SandboxCommandService().showPrebuild(options: options.values, buildID: buildID)
    }
}

struct SandboxPrebuildsCreateCommand: AsyncParsableCommand, NooraReadyCommand {
    static let configuration = CommandConfiguration(
        commandName: "create",
        abstract: "Start a repository's prebuild now, such as from a CI job on the default branch.",
        discussion: """
        Runs even when the latest prebuild is new or one failed in the last hour, and fails with \
        prebuild_in_progress while a prebuild for the same script and image runs. With --wait, prints the \
        prebuild script's output and exits non-zero when the prebuild fails.
        """
    )

    @OptionGroup var repository: SandboxRepository
    @OptionGroup var options: SandboxOptions

    @Option(
        name: .long,
        help: "macos (default) runs the repository's Mac prebuild; linux the Claude Code environment's Linux one."
    )
    var platform: SandboxCreateCommand.Platform?

    @Option(
        name: .long,
        help: """
        macOS: the exact Xcode version to prebuild for. Without --xcode and --os, the Xcode and macOS the repository's \
        tuist.toml pins ([sandbox.macos] xcode and os), else the server's default Xcode.
        """
    )
    var xcode: String?

    @Option(
        name: .long,
        help: "macOS: the macOS release to prebuild for, such as macos-26. Defaults to the default release when it serves the Xcode, else macos-26."
    )
    var os: String?

    @Flag(name: .long, help: "Wait for the prebuild to finish, printing its output, and fail when it fails.")
    var wait = false

    var jsonThroughNoora: Bool { true }

    var serverPlatform: ServerPrebuildPlatform? {
        platform.map { $0 == .linux ? .linux : .darwin }
    }

    func validate() throws {
        if xcode != nil, platform == .linux {
            throw ValidationError("--xcode picks a macOS prebuild's Xcode; drop --platform linux.")
        }
        if os != nil, platform == .linux {
            throw ValidationError("--os picks a macOS prebuild's macOS release; drop --platform linux.")
        }
    }

    func run() async throws {
        try await SandboxCommandService().createPrebuild(
            options: options.values,
            repository: repository.repository,
            platform: serverPlatform,
            xcodeVersion: xcode,
            osVersion: os,
            wait: wait
        )
    }
}
