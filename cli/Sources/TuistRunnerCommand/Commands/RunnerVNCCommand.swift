import ArgumentParser
import Foundation
import TuistEnvKey
import TuistNooraExtension

public struct RunnerVNCCommand: AsyncParsableCommand, NooraReadyCommand {
    public var jsonThroughNoora: Bool { false }

    public init() {}

    public static var configuration: CommandConfiguration {
        CommandConfiguration(
            commandName: "vnc",
            _superCommandName: "runner",
            abstract: "Show the screen of a running macOS job in a VNC viewer.",
            discussion: """
            Serves the job's screen on 127.0.0.1 through the Tuist server and, on macOS, opens it in Screen Sharing. \
            Pass a Tuist runner job URL, GitHub Actions job URL, or GitHub Actions workflow job ID. The job must be \
            running on a macOS Tuist runner; the screen goes away when the job ends. It runs until you stop it.

            Examples:
              tuist runner vnc 87303732349
              tuist runner vnc https://github.com/tuist/tuist/actions/runs/29385019740/job/87256360989
              tuist runner vnc 87303732349 --port 5901 --no-open
            """
        )
    }

    @Argument(
        help: "A Tuist runner job URL, GitHub Actions job URL, or job ID.",
        envKey: .runnerVNCJobRef
    )
    var jobRef: String

    @Option(
        name: .shortAndLong,
        help: "The path to the directory or a subdirectory of the project.",
        completion: .directory,
        envKey: .runnerVNCPath
    )
    var path: String?

    @Option(help: "The local port to serve the screen on. 0 picks a free one.")
    var port: Int = 0

    @Flag(inversion: .prefixedNo, help: "Open the screen in Screen Sharing on macOS.")
    var open: Bool = true

    public func validate() throws {
        guard (0 ... 65535).contains(port) else { throw ValidationError("--port must be between 0 and 65535.") }
    }

    public func run() async throws {
        try await RunnerVNCCommandService().run(jobRef: jobRef, path: path, port: port, open: open)
    }
}
