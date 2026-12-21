import ArgumentParser
import TuistNooraExtension

public struct SandboxExposeCommand: AsyncParsableCommand, NooraReadyCommand {
    public init() {}

    public static let configuration = CommandConfiguration(
        commandName: "expose",
        abstract: "Get a members-only HTTPS URL for a macOS sandbox's HTTP/WebSocket port.",
        discussion: "Viewers sign in to Tuist with guest access to the sandbox. This command exits after printing the URL; "
            + "it does not start the application or resume the sandbox, unless a persistent sandbox's port has --wake. "
            + "Use unexpose to revoke the URL."
    )

    @OptionGroup var sandbox: SandboxID
    @Argument(help: "The HTTP port inside the sandbox (1–65535).") var port: Int
    @Flag(
        inversion: .prefixedNo,
        help: "Persistent sandboxes only: wake the sandbox when a request reaches the URL while it sleeps. Without either flag, the current setting stays."
    )
    var wake: Bool?
    @OptionGroup var options: SandboxOptions

    public var jsonThroughNoora: Bool { true }

    public func run() async throws {
        try await SandboxCommandService().expose(
            options: options.values, sandboxID: sandbox.sandboxID, port: port, wake: wake
        )
    }
}

public struct SandboxPortsCommand: AsyncParsableCommand, NooraReadyCommand {
    public init() {}

    public static let configuration = CommandConfiguration(
        commandName: "ports", abstract: "List a sandbox's exposed HTTPS ports."
    )

    @OptionGroup var sandbox: SandboxID
    @OptionGroup var options: SandboxOptions

    public var jsonThroughNoora: Bool { true }

    public func run() async throws {
        try await SandboxCommandService().ports(options: options.values, sandboxID: sandbox.sandboxID)
    }
}

public struct SandboxUnexposeCommand: AsyncParsableCommand, NooraReadyCommand {
    public init() {}

    public static let configuration = CommandConfiguration(
        commandName: "unexpose",
        abstract: "Revoke a sandbox port's HTTPS URL, leaving the application running."
    )

    @OptionGroup var sandbox: SandboxID
    @Argument(help: "The sandbox port whose URL to revoke.") var port: Int
    @OptionGroup var options: SandboxOptions

    public var jsonThroughNoora: Bool { true }

    public func run() async throws {
        try await SandboxCommandService().unexpose(options: options.values, sandboxID: sandbox.sandboxID, port: port)
    }
}
