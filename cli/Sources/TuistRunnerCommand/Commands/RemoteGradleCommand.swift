import ArgumentParser
import Foundation

/// `tuist gradle <tasks> --remote`: runs the project's Gradle wrapper on Tuist's Linux runners.
public struct RemoteGradleCommand: AsyncParsableCommand {
    public init() {}

    public static let configuration = CommandConfiguration(
        commandName: "gradle",
        abstract: "Runs Gradle tasks on Tuist's Linux runners.",
        discussion: """
        Sends the checked-out commit and the worktree's changes, so nothing needs to be pushed, and runs the nearest \
        Gradle wrapper with the given tasks on a Linux runner with the Android SDK and the repository's CI caches. \
        When the build writes one APK, it is shared as a private Preview.
        """
    )

    @Flag(name: .long, help: "Build remotely. Required: locally, run ./gradlew.")
    var remote = false

    @Flag(name: .long, help: "Queue the job and return. Follow it with `tuist runner job logs <job> --follow`.")
    var detach = false

    @Flag(name: .long, help: "Don't share the APK as a Preview.")
    var noPreview = false

    @Option(name: .long, help: "The directory with the project's tuist.toml and Gradle wrapper. Defaults to the current one.")
    var path: String?

    @Argument(
        parsing: .captureForPassthrough,
        help: "The tasks and options to pass to the Gradle wrapper, such as :app:assembleDebug."
    )
    var gradleArguments: [String] = []

    public func run() async throws {
        let (arguments, options) = RemoteXcodeBuildCommand.split(
            gradleArguments,
            options: .init(detach: detach, preview: !noPreview, path: path)
        )
        // Passthrough capture takes --help too; without --remote it is ours, with it Gradle's.
        guard remote || gradleArguments.contains("--remote") else {
            if gradleArguments.contains(where: { ["--help", "-h"].contains($0) }) { throw CleanExit.helpRequest(self) }
            throw ValidationError("Pass --remote to run Gradle on Tuist's runners. Locally, run ./gradlew.")
        }
        try await RemoteXcodeBuildService().runGradle(arguments, options: options)
    }
}
