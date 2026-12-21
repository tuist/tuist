import ArgumentParser
import Foundation

struct SandboxOptions: ParsableArguments {
    struct Values {
        let account: String?
        let path: String?
        let json: Bool
    }

    @Option(name: .long, help: "Account handle. Required unless the Tuist project has a configured full handle.")
    var account: String?
    @Option(name: .shortAndLong, help: "Project directory.", completion: .directory)
    var path: String?
    @Flag(help: "Return the response as JSON. Unknown optional values are omitted.")
    var json = false

    var values: Values { Values(account: account, path: path, json: json) }
}

/// The sandbox a command acts on.
struct SandboxID: ParsableArguments {
    @Argument(help: "Sandbox UUID.")
    var sandboxID: String

    func validate() throws {
        guard UUID(uuidString: sandboxID) != nil else { throw ValidationError("Sandbox ID must be a UUID.") }
    }
}

/// The repository a repository setup or prebuild is for: a github.com `owner/name`, a GitLab `<host>/<path>`,
/// or a clone URL of either. The server resolves it; the CLI only refuses what cannot name one.
struct SandboxRepository: ParsableArguments {
    @Argument(
        help: """
        The repository: a github.com owner/name connected to one of the account's projects, a GitLab project as \
        <host>/<path> (such as gitlab.com/group/app) read through the account's GitLab connection, or a clone URL of either.
        """
    )
    var repository: String

    func validate() throws {
        try Self.validate(repository)
    }

    static func validate(_ repository: String) throws {
        guard repository.count <= 500, repository.contains("/"),
              repository.range(of: #"^\S+$"#, options: .regularExpression) != nil
        else {
            throw ValidationError(
                "The repository must be a github.com owner/name (such as tuist/tuist), a GitLab <host>/<path> (such as gitlab.com/group/app), or a clone URL."
            )
        }
    }
}
