import ArgumentParser
import Foundation

/// `tuist xcodebuild build|test --remote`: builds or tests a scheme on Tuist's macOS runners. On Linux it is the
/// whole `xcodebuild` command; on macOS `TuistCommand` routes a `--remote` invocation here.
public struct RemoteXcodeBuildCommand: AsyncParsableCommand {
    public init() {}

    public static let configuration = CommandConfiguration(
        commandName: "xcodebuild",
        abstract: "Builds or tests an Apple project on Tuist's macOS runners.",
        discussion: """
        Sends the checked-out commit and the worktree's changes, so nothing needs to be pushed, and runs \
        `tuist xcodebuild` on a macOS runner with the repository's CI caches. An app build is shared as a \
        private Preview, which `tuist simulator install <simulator> --preview <id>` installs on a cloud simulator.
        """
    )

    @Flag(name: .long, help: "Build remotely. The default on Linux.")
    var remote = false

    @Flag(name: .long, help: "Queue the job and return. Follow it with `tuist runner job logs <job> --follow`.")
    var detach = false

    @Flag(name: .long, help: "Don't share the app as a Preview.")
    var noPreview = false

    @Option(name: .long, help: "The directory with the project's tuist.toml or Tuist.swift. Defaults to the current one.")
    var path: String?

    @Argument(
        parsing: .captureForPassthrough,
        help: "`build` or `test`, then xcodebuild's -scheme, -configuration, -destination, -workspace, -project and -only-testing."
    )
    var xcodebuildArguments: [String] = []

    /// The arguments after `tuist` when they ask for a remote xcodebuild, else nil.
    public static func delegatedArguments(in arguments: [String]) -> [String]? {
        guard arguments.first == "xcodebuild", arguments.contains("--remote") else { return nil }
        return Array(arguments.dropFirst())
    }

    public func run() async throws {
        // Passthrough capture takes `--help` too, so it never reaches ArgumentParser's own help.
        if xcodebuildArguments.contains(where: { ["--help", "-h", "-help"].contains($0) }) {
            throw CleanExit.helpRequest(self)
        }
        let (arguments, options) = Self.split(
            xcodebuildArguments,
            options: .init(detach: detach, preview: !noPreview, path: path)
        )
        let request = try RemoteXcodeBuildService.request(from: arguments)
        try await RemoteXcodeBuildService().run(request, options: options)
    }

    /// Passthrough capture keeps Tuist's own flags written after `build`, as in `build -scheme App --remote`; takes
    /// them out of xcodebuild's arguments.
    static func split(
        _ captured: [String],
        options: RemoteXcodeBuildService.Options
    ) -> ([String], RemoteXcodeBuildService.Options) {
        var options = options
        var arguments: [String] = []
        var remaining = captured[...]
        while let argument = remaining.popFirst() {
            switch argument {
            case "--remote": continue
            case "--detach": options.detach = true
            case "--no-preview": options.preview = false
            case "--path": options.path = remaining.popFirst()
            default: arguments.append(argument)
            }
        }
        return (arguments, options)
    }
}
