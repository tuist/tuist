import ArgumentParser
import Foundation
import TuistEnvKey
import TuistServer

public struct ProjectCreateCommand: AsyncParsableCommand {
    public init() {}
    public static var configuration: CommandConfiguration {
        CommandConfiguration(
            commandName: "create",
            _superCommandName: "project",
            abstract: "Create a new project."
        )
    }

    @Argument(
        help: "The project to create. The full handle must be in the format of account-handle/project-handle.",
        envKey: .projectCreateFullHandle
    )
    var fullHandle: String

    @Option(
        name: .shortAndLong,
        help: "The path to the directory or a subdirectory of the project.",
        completion: .directory,
        envKey: .projectCreatePath
    )
    var path: String?

    @Option(
        name: .long,
        help: "The build system used by the project (\(ServerProjectBuildSystem.allCases.filter { $0 != .once }.map(\.rawValue).joined(separator: ", "))). Required in non-interactive environments.",
        envKey: .projectCreateBuildSystem
    )
    var buildSystem: ServerProjectBuildSystem?

    @Flag(
        help: "The output in JSON format."
    )
    var json: Bool = false

    public func run() async throws {
        try await ProjectCreateService().run(
            fullHandle: fullHandle,
            directory: path,
            buildSystem: buildSystem,
            json: json
        )
    }
}

extension ServerProjectBuildSystem: @retroactive ExpressibleByArgument {}
extension ServerProjectBuildSystem: @retroactive CustomStringConvertible {
    public var description: String {
        rawValue.capitalized
    }
}
