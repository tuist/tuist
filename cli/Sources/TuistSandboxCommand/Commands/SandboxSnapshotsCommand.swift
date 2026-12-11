import ArgumentParser
import Foundation
import TuistNooraExtension

/// Snapshots of sandboxes' disks, which `tuist sandbox create --snapshot` boots new sandboxes from.
public struct SandboxSnapshotsCommand: AsyncParsableCommand {
    public init() {}

    public static let configuration = CommandConfiguration(
        commandName: "snapshots",
        abstract: "Save a sandbox's disks as a snapshot to create sandboxes from, until it expires.",
        subcommands: [
            SandboxSnapshotsListCommand.self,
            SandboxSnapshotsShowCommand.self,
            SandboxSnapshotsCreateCommand.self,
            SandboxSnapshotsDeleteCommand.self,
        ]
    )
}

struct SandboxSnapshotID: ParsableArguments {
    @Argument(help: "Snapshot UUID.")
    var snapshotID: String

    func validate() throws {
        guard UUID(uuidString: snapshotID) != nil else { throw ValidationError("Snapshot ID must be a UUID.") }
    }
}

struct SandboxSnapshotsListCommand: AsyncParsableCommand, NooraReadyCommand {
    static let configuration = CommandConfiguration(commandName: "list", abstract: "List the account's snapshots, newest first.")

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
        try await SandboxCommandService().listSnapshots(options: options.values, page: page, pageSize: pageSize)
    }
}

struct SandboxSnapshotsShowCommand: AsyncParsableCommand, NooraReadyCommand {
    static let configuration = CommandConfiguration(commandName: "show", abstract: "Show a snapshot.")

    @OptionGroup var snapshot: SandboxSnapshotID
    @OptionGroup var options: SandboxOptions

    var jsonThroughNoora: Bool { true }

    func run() async throws {
        try await SandboxCommandService().showSnapshot(options: options.values, snapshotID: snapshot.snapshotID)
    }
}

struct SandboxSnapshotsCreateCommand: AsyncParsableCommand, NooraReadyCommand {
    static let configuration = CommandConfiguration(
        commandName: "create",
        abstract: "Save a sandbox's disks as a snapshot.",
        discussion: """
        A paused sandbox is saved as it is; a running one is paused, saved and resumed, and a macOS one restarts. \
        Snapshots hold disks, not memory, so sandboxes created from one start their processes afresh. \
        An account holds up to 20.
        """
    )

    @OptionGroup var sandbox: SandboxID
    @OptionGroup var options: SandboxOptions

    @Option(name: .long, help: "A label for the snapshot, up to 255 characters.")
    var name: String?

    @Option(
        name: .customLong("expires-in-hours"),
        help: "How long to keep the snapshot: 1 to 720 hours (30 days), a week by default."
    )
    var expiresInHours: Int?

    var jsonThroughNoora: Bool { true }

    func validate() throws {
        if let expiresInHours, !(1 ... 720).contains(expiresInHours) {
            throw ValidationError("--expires-in-hours must be 1–720.")
        }
        if let name, name.isEmpty || name.count > 255 {
            throw ValidationError("--name must be 1–255 characters.")
        }
    }

    func run() async throws {
        try await SandboxCommandService().createSnapshot(
            options: options.values,
            sandboxID: sandbox.sandboxID,
            name: name,
            expiresInSeconds: expiresInHours.map { $0 * 3600 }
        )
    }
}

struct SandboxSnapshotsDeleteCommand: AsyncParsableCommand, NooraReadyCommand {
    static let configuration = CommandConfiguration(
        commandName: "delete",
        abstract: "Delete a snapshot. This cannot be undone."
    )

    @OptionGroup var snapshot: SandboxSnapshotID
    @OptionGroup var options: SandboxOptions

    @Flag(name: .long, help: "Confirm deleting the snapshot.")
    var yes = false

    var jsonThroughNoora: Bool { true }

    func validate() throws {
        guard yes else { throw ValidationError("Pass --yes to confirm deleting the snapshot.") }
    }

    func run() async throws {
        try await SandboxCommandService().deleteSnapshot(options: options.values, snapshotID: snapshot.snapshotID)
    }
}
