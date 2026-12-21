import ArgumentParser
import Foundation
import TuistNooraExtension

/// The account's agent environments: Claude and Gemini cloud environments whose sessions run in Tuist sandboxes.
public struct SandboxEnvironmentCommand: AsyncParsableCommand {
    public init() {}

    public static let configuration = CommandConfiguration(
        commandName: "environment",
        abstract: "List the account's agent environments and choose the image their sessions boot.",
        subcommands: [SandboxEnvironmentListCommand.self, SandboxEnvironmentUpdateCommand.self],
        defaultSubcommand: SandboxEnvironmentListCommand.self
    )
}

struct SandboxEnvironmentListCommand: AsyncParsableCommand, NooraReadyCommand {
    static let configuration = CommandConfiguration(
        commandName: "list",
        abstract: "List the account's agent environments and the image each boots."
    )

    @OptionGroup var options: SandboxOptions

    var jsonThroughNoora: Bool { true }

    func run() async throws {
        try await SandboxCommandService().listEnvironments(options: options.values)
    }
}

struct SandboxEnvironmentUpdateCommand: AsyncParsableCommand, NooraReadyCommand {
    static let configuration = CommandConfiguration(
        commandName: "update",
        abstract: "Choose the image a Linux agent environment's sessions boot. Requires an account admin.",
        discussion: """
        New sessions boot the image; sessions that already have a sandbox keep theirs. \
        Run 'tuist runner image list' for image IDs.
        """
    )

    @Argument(help: "The agent environment's ID, from 'tuist sandbox environment list'.")
    var environmentID: Int

    @Option(name: .customLong("image"), help: "ID of a converted account image for the environment's sessions.")
    var imageID: String?

    @Flag(name: .customLong("clear-image"), help: "Boot the Tuist image again instead of an account image.")
    var clearImage = false

    @OptionGroup var options: SandboxOptions

    var jsonThroughNoora: Bool { true }

    func validate() throws {
        if (imageID == nil) == !clearImage {
            throw ValidationError("Pass either --image or --clear-image.")
        }
    }

    func run() async throws {
        try await SandboxCommandService().setEnvironmentImage(
            options: options.values,
            environmentID: environmentID,
            imageID: imageID
        )
    }
}
