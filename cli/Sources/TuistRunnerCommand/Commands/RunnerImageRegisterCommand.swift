import ArgumentParser
import Foundation
import TuistNooraExtension

public struct RunnerImageRegisterCommand: AsyncParsableCommand, NooraReadyCommand {
    public init() {}

    public static let configuration = CommandConfiguration(
        commandName: "register",
        abstract: "Register an OCI image, or a Dockerfile for Tuist to build. Registering doesn't pull or build it; run 'tuist runner image build' next."
    )

    @Argument(help: "A name for the image, unique in the account, up to 32 characters.")
    var name: String

    @Option(
        name: .long,
        help: "A docker.io or ghcr.io reference by tag or SHA-256 digest, for example ghcr.io/acme/ci:2026-12. It must be pullable without credentials, linux/amd64, and include git, sudo, e2fsprogs and a user with ID 1000."
    )
    var source: String?

    @Option(
        name: .long,
        help: "A Dockerfile for Tuist to build instead of a source, up to 64 KiB. It builds without a context, so it cannot COPY local files."
    )
    var dockerfile: String?

    public func validate() throws {
        guard (source == nil) != (dockerfile == nil) else {
            throw ValidationError("Pass either --source or --dockerfile.")
        }
    }

    @OptionGroup var options: RunnerProfileOptions

    public var jsonThroughNoora: Bool { true }

    public func run() async throws {
        try await RunnerImageRegisterCommandService().run(
            name: name,
            source: source,
            dockerfile: try dockerfile.map { try String(contentsOfFile: $0, encoding: .utf8) },
            account: options.account,
            path: options.path,
            json: options.json
        )
    }
}
