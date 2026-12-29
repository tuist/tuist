import ArgumentParser
import TuistNooraExtension

public struct RunnerImageDeleteCommand: AsyncParsableCommand, NooraReadyCommand {
    public init() {}

    public static let configuration = CommandConfiguration(
        commandName: "delete",
        abstract: "Delete an image. Refused while it builds or a runner profile or agent environment uses it."
    )

    @Argument(help: "Image ID, from 'tuist runner image list'.")
    var id: String

    @Flag(name: .long, help: "Confirm deleting the image.")
    var yes = false

    @OptionGroup var options: RunnerProfileOptions

    public var jsonThroughNoora: Bool { true }

    public func validate() throws {
        guard yes else { throw ValidationError("Pass --yes to confirm deleting the image.") }
    }

    public func run() async throws {
        try await RunnerImageDeleteCommandService().run(
            imageID: id,
            account: options.account,
            path: options.path,
            json: options.json
        )
    }
}
