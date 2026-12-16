import ArgumentParser
import TuistNooraExtension

public struct RunnerImageRegisterCommand: AsyncParsableCommand, NooraReadyCommand {
    public init() {}

    public static let configuration = CommandConfiguration(
        commandName: "register",
        abstract: "Register a digest-pinned OCI image. Registering doesn't pull it; run 'tuist runner image build' next."
    )

    @Argument(help: "A name for the image, unique in the account, up to 32 characters.")
    var name: String

    @Option(
        name: .long,
        help: "A fully qualified docker.io or ghcr.io reference with a SHA-256 digest, for example docker.io/library/ubuntu@sha256:…. It must be pullable without credentials and linux/amd64."
    )
    var source: String

    @OptionGroup var options: RunnerProfileOptions

    public var jsonThroughNoora: Bool { true }

    public func run() async throws {
        try await RunnerImageRegisterCommandService().run(
            name: name,
            source: source,
            account: options.account,
            path: options.path,
            json: options.json
        )
    }
}
