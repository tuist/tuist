import ArgumentParser
import TuistNooraExtension

public struct SandboxPortForwardCommand: AsyncParsableCommand, NooraReadyCommand {
    public init() {}

    public static let configuration = CommandConfiguration(
        commandName: "port-forward",
        abstract: "Forward a port on this machine to a port inside a macOS sandbox, such as serve-sim or a dev server.",
        discussion: """
        Listens on 127.0.0.1 and forwards each connection to the port on the sandbox's own loopback through the Tuist \
        server, resuming the sandbox first; it runs until you stop it. Pass the sandbox port, such as 3200, or \
        LOCAL:SANDBOX, such as 8080:3200; a local port of 0 picks a free one. While a connection is open the sandbox \
        is not paused for idleness, for at most an hour per connection. With --json, prints `local_port` and `port` \
        once forwarding starts.
        """
    )

    @OptionGroup var sandbox: SandboxID

    @Argument(help: "The sandbox port, or LOCAL:SANDBOX.")
    var ports: String

    @OptionGroup var options: SandboxOptions

    public var jsonThroughNoora: Bool { true }

    public func validate() throws {
        _ = try SandboxPortForward.ports(ports)
    }

    public func run() async throws {
        try await SandboxCommandService().portForward(options: options.values, sandboxID: sandbox.sandboxID, ports: ports)
    }
}
