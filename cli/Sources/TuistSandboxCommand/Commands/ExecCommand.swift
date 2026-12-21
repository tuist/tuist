import ArgumentParser
import Foundation
import Path
import TuistNooraExtension

/// `tuist exec -- <command>`: runs a command against the local checkout in a sandbox, like `tuist xcodebuild --remote`
/// does for Xcode, but for any command.
public struct ExecCommand: AsyncParsableCommand, NooraReadyCommand {
    public init() {}

    public static let configuration = CommandConfiguration(
        commandName: "exec",
        abstract: "Run a command against your checkout in a Tuist sandbox, created for the run unless you name one.",
        discussion: """
        Creates a sandbox, mirrors the Git worktree into it, uncommitted and untracked files included, and runs the \
        command after `--` with `bash -l` in the same directory there that you run it from here. Its stdout and stderr \
        stream back, and tuist exits with its status, 124 when it times out and 130 when it is cancelled. Then the \
        sandbox is deleted, also when the command fails or you interrupt it. Progress notes go to stderr. Several \
        arguments run as you typed them, quoting included; a single one runs as a shell line, such as \
        `tuist exec -- 'npm ci && npm test'`.

        Repeated runs are faster in one sandbox: pass --keep to keep the sandbox it creates, then --sandbox with its \
        ID or name. Each run then sends only the files changed since the last, and build products the command left \
        there stay, so builds and test runners pick up where they stopped. A sandbox passed with --sandbox is kept.

        --copy-back brings a file or directory the command wrote, such as a test report, back to the same path here, \
        also when the command failed.
        """
    )

    @OptionGroup var options: SandboxOptions

    @Option(name: .long, help: "Run in this existing sandbox, by ID or name, instead of creating one. It is kept.")
    var sandbox: String?

    @Flag(name: .long, help: "Keep the sandbox this run creates, to run again in it with --sandbox.")
    var keep = false

    @Option(name: .long, help: "linux or macos. Defaults to linux.")
    var platform: SandboxCreateCommand.Platform?

    @Option(
        name: .long,
        help: "A snapshot ID (`tuist sandbox snapshots list`) to boot from, such as one with the dependencies installed."
    )
    var snapshot: String?

    @Option(
        name: .customLong("lifetime-minutes"),
        help: "How long the sandbox may run if this process can't delete it: 5 to 1440 minutes, 120 by default."
    )
    var lifetimeMinutes: Int?

    @Option(
        name: .customLong("wait-timeout"),
        help: "How long to wait for a host when every one is busy, such as 5m or 90s, up to 60m. Without it, 25 seconds."
    )
    var waitTimeout: String?

    @Option(name: .long, parsing: .singleValue, help: "An environment variable as NAME=VALUE. Repeatable. Never stored.")
    var env: [String] = []

    @Option(name: .long, help: "Kill the command after this many seconds (1–21600). Defaults to one hour.")
    var timeout: Int?

    @Option(
        name: .customLong("copy-back"),
        parsing: .singleValue,
        help: "A file or directory, relative to the working directory, to copy back after the command. Repeatable."
    )
    var copyBack: [String] = []

    @Argument(parsing: .postTerminator, help: "The command to run, after `--`.")
    var command: [String] = []

    public var jsonThroughNoora: Bool { true }

    public func validate() throws {
        guard !command.isEmpty
        else { throw ValidationError("Pass the command to run after `--`, such as `tuist exec -- npm test`.") }
        if sandbox != nil {
            let creating = [
                ("--keep", keep), ("--platform", platform != nil), ("--snapshot", snapshot != nil),
                ("--lifetime-minutes", lifetimeMinutes != nil), ("--wait-timeout", waitTimeout != nil),
            ].filter(\.1).map(\.0)
            if let flag = creating.first {
                throw ValidationError("\(flag) applies to a sandbox tuist exec creates; drop it with --sandbox.")
            }
        }
        if let snapshot {
            guard UUID(uuidString: snapshot) != nil else { throw ValidationError("--snapshot must be a snapshot UUID.") }
            if platform != nil { throw ValidationError("The snapshot fixes the platform; drop --platform.") }
        }
        try SandboxExtendCommand.validate(lifetimeMinutes: lifetimeMinutes)
        _ = try SandboxCreateCommand.seconds(waitTimeout: waitTimeout)
        try SandboxExecCommand.validate(env: env, timeout: timeout)
        for path in copyBack {
            guard let relative = try? RelativePath(validating: path),
                  !relative.pathString.isEmpty, relative.pathString != ".",
                  !relative.components.contains("..")
            else {
                throw ValidationError(
                    "--copy-back takes a path inside the working directory, such as reports/junit.xml, not \(path)."
                )
            }
        }
    }

    /// The `bash -l` line for the arguments after `--`. One argument is a shell line already, such as
    /// `'npm test && npm run lint'`; several are words the local shell has split, so each keeps its boundaries, as in
    /// `npm test -- --grep "login flow"`.
    static func shellLine(_ arguments: [String]) -> String {
        guard arguments.count > 1 else { return arguments.first ?? "" }
        let plain = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "@%+=:,./_-"))
        return arguments.map { argument in
            if !argument.isEmpty, argument.unicodeScalars.allSatisfy(plain.contains) { return argument }
            return "'" + argument.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }.joined(separator: " ")
    }

    public func run() async throws {
        try await SandboxCommandService().run(
            options: options.values,
            sandbox: sandbox,
            keep: keep,
            platform: snapshot == nil ? (platform ?? .linux).server : nil,
            snapshotID: snapshot,
            lifetimeMinutes: lifetimeMinutes,
            waitTimeout: try SandboxCreateCommand.seconds(waitTimeout: waitTimeout),
            command: Self.shellLine(command),
            environment: SandboxExecCommand.environment(env),
            timeoutMs: timeout.map { $0 * 1000 },
            copyBack: copyBack
        )
    }
}
