import ArgumentParser
import TuistNooraExtension

public struct RunnerImageUsageCommand: AsyncParsableCommand, NooraReadyCommand {
    public init() {}

    public static let configuration = CommandConfiguration(
        commandName: "usage",
        abstract: "Show how many runner jobs and sandboxes started from an image per day, across all its versions."
    )

    @Argument(help: "Image ID, from 'tuist runner image list'.")
    var id: String

    @Option(name: .long, help: "Days to report, including today, from 1 to 90.")
    var days: Int = 14

    @OptionGroup var options: RunnerProfileOptions

    public var jsonThroughNoora: Bool { true }

    public func validate() throws {
        guard (1 ... 90).contains(days) else { throw ValidationError("--days must be between 1 and 90.") }
    }

    public func run() async throws {
        try await RunnerImageUsageCommandService().run(
            imageID: id,
            days: days,
            account: options.account,
            path: options.path,
            json: options.json
        )
    }
}
