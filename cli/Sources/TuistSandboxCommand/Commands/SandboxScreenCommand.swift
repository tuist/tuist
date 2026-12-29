import ArgumentParser
import TuistNooraExtension

public struct SandboxScreenCommand: AsyncParsableCommand, NooraReadyCommand {
    public init() {}

    public static let configuration = CommandConfiguration(
        commandName: "screen",
        abstract: "Show a macOS sandbox's whole screen live in a window you can click, scroll and type into (macOS).",
        discussion: """
        Opening it resumes a paused sandbox. Keys and shortcuts go to the sandbox, Cmd+V pastes this Mac's clipboard, \
        and Cmd+W, Cmd+Q, Cmd+M and Cmd+H stay with the window. Closing the window leaves the sandbox running; its \
        stream stops five minutes later. With --json, prints the view's `websocket_url`, `access_token`, \
        `stream_token` and `dashboard_url`, the sandbox page's Screen tab, instead of opening a window.
        """
    )

    @OptionGroup var sandbox: SandboxID
    @OptionGroup var options: SandboxOptions

    public var jsonThroughNoora: Bool { true }

    public func run() async throws {
        try await SandboxCommandService().openScreen(options: options.values, sandboxID: sandbox.sandboxID)
    }
}
