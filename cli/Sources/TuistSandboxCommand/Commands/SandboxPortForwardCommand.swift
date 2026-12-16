import ArgumentParser
import TuistNooraExtension

public struct SandboxPortForwardCommand: AsyncParsableCommand, NooraReadyCommand {
    public init() {}

    public static let configuration = CommandConfiguration(
        commandName: "port-forward",
        abstract: "Forward a port on this machine to a port inside a macOS or Linux sandbox, such as serve-sim or a dev server.",
        discussion: """
        Listens on 127.0.0.1 and forwards each connection to the port on the sandbox's own loopback through the Tuist \
        server, resuming the sandbox first; it runs until you stop it. Pass the sandbox port, such as 3200, or \
        LOCAL:SANDBOX, such as 8080:3200; a local port of 0 picks a free one. While a connection is open the sandbox \
        is not paused for idleness, for at most an hour per connection. With --json, prints `local_port` and `port` \
        once forwarding starts.

        With -R it forwards the other way, like `ssh -R`: the sandbox listens on SANDBOX_PORT of its own loopback, \
        and each connection a process there makes, such as an app in the simulator, is connected from this machine \
        to HOST:PORT. Pass SANDBOX_PORT:HOST:PORT, such as 8443:test-env.internal:443, or SANDBOX_PORT:PORT for a \
        port on this machine's loopback; an IPv6 host goes in brackets. Everything travels over HTTPS to the Tuist \
        server, and the sandbox reaches nothing but the targets you name.

        A sandbox with a lifetime is paused when it ends, which stops the forwarded application. The command says \
        when that is; with --keep-alive it extends the sandbox shortly before each end instead, for as long as it \
        runs.
        """
    )

    @OptionGroup var sandbox: SandboxID

    @Argument(help: "The sandbox port, or LOCAL:SANDBOX; with -R, SANDBOX_PORT:HOST:PORT.")
    var ports: String

    @Flag(name: .customShort("R"), help: "Forward connections made in the sandbox to a host this machine reaches.")
    var reverse: Bool = false

    @Flag(help: "Extend the sandbox before its lifetime ends, for as long as this command runs.")
    var keepAlive: Bool = false

    @OptionGroup var options: SandboxOptions

    public var jsonThroughNoora: Bool { true }

    public func validate() throws {
        if reverse { _ = try SandboxPortForward.reverseTarget(ports) } else { _ = try SandboxPortForward.ports(ports) }
    }

    public func run() async throws {
        if reverse {
            try await SandboxCommandService().reversePortForward(
                options: options.values,
                sandboxID: sandbox.sandboxID,
                target: ports,
                keepAlive: keepAlive
            )
        } else {
            try await SandboxCommandService().portForward(
                options: options.values,
                sandboxID: sandbox.sandboxID,
                ports: ports,
                keepAlive: keepAlive
            )
        }
    }
}
