import ArgumentParser
import Foundation
import TuistNooraExtension
import TuistServer

/// A Linux sandbox's egress policy: what it reaches over the network, and what it tried to.
public struct SandboxEgressCommand: AsyncParsableCommand {
    public init() {}

    public static let configuration = CommandConfiguration(
        commandName: "egress",
        abstract: "Change what a Linux sandbox reaches over the network, and read what it reached.",
        discussion: """
        Whatever the policy, a sandbox's commands reach Tuist and the account's cache, and its port URLs and SSH \
        keep working. A running sandbox gets a new policy at once and loses its connections to destinations it no \
        longer allows. Sandboxes created from its snapshots afterwards take the new policy. `policies` manages the \
        account's named policies, which sandboxes copy.
        """,
        subcommands: [
            SandboxEgressSetCommand.self,
            SandboxEgressOpenCommand.self,
            SandboxEgressLogCommand.self,
            SandboxEgressPoliciesCommand.self,
        ]
    )
}

struct SandboxEgressSetCommand: AsyncParsableCommand, NooraReadyCommand {
    static let configuration = CommandConfiguration(
        commandName: "set",
        abstract: "Replace a Linux sandbox's egress policy.",
        discussion: """
        For example, `--observe --no-internet` keeps the sandbox's internet and logs everything it reaches; \
        `tuist sandbox egress log` then prints the command that enforces it. `--policy ci-github` copies the rules of \
        one of the account's policies instead.
        """
    )

    @OptionGroup var sandbox: SandboxID
    @OptionGroup var options: SandboxOptions

    @Option(
        name: .long,
        help: """
        A destination the sandbox may reach: an IPv4 address or CIDR (203.0.113.0/24), a domain (api.github.com) or a \
        domain and its subdomains (*.githubusercontent.com). Repeat it for several.
        """
    )
    var allow: [String] = []

    @Flag(name: .customLong("no-internet"), help: "Allow nothing past Tuist and the --allow destinations.")
    var noInternet = false

    @Flag(name: .long, help: "Keep the sandbox's internet and only log what the policy would block.")
    var observe = false

    @Option(
        name: .long,
        help: "One of the account's egress policies (`tuist sandbox egress policies list`), by name or ID, whose rules it copies."
    )
    var policy: String?

    var jsonThroughNoora: Bool { true }

    func validate() throws {
        if policy != nil, noInternet || observe || !allow.isEmpty {
            throw ValidationError("Pass --policy or rules of the sandbox's own (--allow, --no-internet, --observe), not both.")
        }
        guard policy != nil || noInternet || observe || !allow.isEmpty else {
            throw ValidationError(
                "Pass --policy, --allow, --no-internet or --observe. To remove the policy, run `tuist sandbox egress open`."
            )
        }
    }

    func run() async throws {
        if let policy {
            try await SandboxCommandService().applyEgressPolicy(
                options: options.values,
                sandboxID: sandbox.sandboxID,
                policy: policy
            )
            return
        }
        try await SandboxCommandService().updateEgress(
            options: options.values,
            sandboxID: sandbox.sandboxID,
            egress: SandboxEgress.policy(allow: allow, noInternet: noInternet, observe: observe)
        )
    }
}

struct SandboxEgressOpenCommand: AsyncParsableCommand, NooraReadyCommand {
    static let configuration = CommandConfiguration(
        commandName: "open",
        abstract: "Remove a Linux sandbox's egress policy, so it reaches the internet."
    )

    @OptionGroup var sandbox: SandboxID
    @OptionGroup var options: SandboxOptions

    var jsonThroughNoora: Bool { true }

    func run() async throws {
        try await SandboxCommandService().updateEgress(options: options.values, sandboxID: sandbox.sandboxID, egress: nil)
    }
}

struct SandboxEgressLogCommand: AsyncParsableCommand, NooraReadyCommand {
    static let configuration = CommandConfiguration(
        commandName: "log",
        abstract: "Print what a sandbox with an egress policy looked up and connected to.",
        discussion: """
        Rows are summed by destination and verdict, the blocked first: `denied`, `would block` (observe mode let it \
        through) and `allowed`. `NEW` marks destinations no sandbox in the account reached before this one was created, \
        once the account's log goes back a week. Logs are kept for 30 days.
        """
    )

    @OptionGroup var sandbox: SandboxID
    @OptionGroup var options: SandboxOptions

    @Option(name: .customLong("since-hours"), help: "How far back to read: 1 to 720 hours. Defaults to 24.")
    var sinceHours: Int?

    @Flag(name: .customLong("new"), help: "Only print destinations no sandbox in the account reached before this one.")
    var onlyNew: Bool = false

    var jsonThroughNoora: Bool { true }

    func validate() throws {
        if let sinceHours, !(1 ... 720).contains(sinceHours) {
            throw ValidationError("--since-hours must be 1–720 (30 days).")
        }
    }

    func run() async throws {
        try await SandboxCommandService().egressLog(
            options: options.values,
            sandboxID: sandbox.sandboxID,
            since: sinceHours.map { Date().addingTimeInterval(-Double($0) * 3600) },
            onlyNew: onlyNew
        )
    }
}

/// The account's named egress policies: reusable allowlists that sandboxes copy when they get them.
struct SandboxEgressPoliciesCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "policies",
        abstract: "List and manage the account's named egress policies.",
        discussion: """
        A sandbox gets a policy with `tuist sandbox create --egress-policy <name>` or `tuist sandbox egress set \
        <sandbox-id> --policy <name>`, and the default policy when its create passes no egress option. It copies the \
        rules, so changing or deleting a policy leaves the sandboxes that already got it alone. Members list policies; \
        creating, changing and deleting them requires an account admin.
        """,
        subcommands: [
            SandboxEgressPoliciesListCommand.self,
            SandboxEgressPoliciesShowCommand.self,
            SandboxEgressPoliciesCreateCommand.self,
            SandboxEgressPoliciesUpdateCommand.self,
            SandboxEgressPoliciesDeleteCommand.self,
        ],
        defaultSubcommand: SandboxEgressPoliciesListCommand.self
    )
}

struct SandboxEgressPolicyName: ParsableArguments {
    @Argument(help: "The policy's name or ID.")
    var policy: String
}

/// The rules of a policy, as `sandbox egress set` takes them for one sandbox.
struct SandboxEgressRules: ParsableArguments {
    @Option(
        name: .long,
        help: """
        A destination the policy allows: an IPv4 address or CIDR (203.0.113.0/24), a domain (api.github.com) or a \
        domain and its subdomains (*.githubusercontent.com). Repeat it for several.
        """
    )
    var allow: [String] = []

    @Flag(name: .customLong("no-internet"), help: "Allow nothing past Tuist and the --allow destinations.")
    var noInternet = false

    @Flag(name: .long, help: "Keep the internet and only log what the policy would block.")
    var observe = false

    var egress: ServerSandboxEgress? {
        SandboxEgress.policy(allow: allow, noInternet: noInternet, observe: observe)
    }
}

struct SandboxEgressPoliciesListCommand: AsyncParsableCommand, NooraReadyCommand {
    static let configuration = CommandConfiguration(commandName: "list", abstract: "List the account's egress policies.")

    @OptionGroup var options: SandboxOptions

    var jsonThroughNoora: Bool { true }

    func run() async throws {
        try await SandboxCommandService().listEgressPolicies(options: options.values)
    }
}

struct SandboxEgressPoliciesShowCommand: AsyncParsableCommand, NooraReadyCommand {
    static let configuration = CommandConfiguration(commandName: "show", abstract: "Show an egress policy.")

    @OptionGroup var name: SandboxEgressPolicyName
    @OptionGroup var options: SandboxOptions

    var jsonThroughNoora: Bool { true }

    func run() async throws {
        try await SandboxCommandService().showEgressPolicy(options: options.values, policy: name.policy)
    }
}

struct SandboxEgressPoliciesCreateCommand: AsyncParsableCommand, NooraReadyCommand {
    static let configuration = CommandConfiguration(
        commandName: "create",
        abstract: "Create an egress policy. Requires an account admin.",
        discussion: """
        For example, `tuist sandbox egress policies create ci-github --allow api.github.com --allow \
        '*.githubusercontent.com' --default` makes every Linux sandbox created with the CLI, API or MCP reach only \
        GitHub, unless its create passes an egress option. Names are lowercase letters, digits and dashes.
        """
    )

    @Argument(help: "The policy's name, such as ci-github.")
    var name: String

    @OptionGroup var rules: SandboxEgressRules

    @Flag(name: .long, help: "Make it the policy Linux sandboxes created with the CLI, API or MCP get when they name none.")
    var `default` = false

    @OptionGroup var options: SandboxOptions

    var jsonThroughNoora: Bool { true }

    func validate() throws {
        guard rules.egress != nil else { throw ValidationError("Pass --allow, --no-internet or --observe.") }
    }

    func run() async throws {
        guard let egress = rules.egress else { return }
        try await SandboxCommandService().createEgressPolicy(
            options: options.values,
            name: name,
            egress: egress,
            isDefault: `default`
        )
    }
}

struct SandboxEgressPoliciesUpdateCommand: AsyncParsableCommand, NooraReadyCommand {
    static let configuration = CommandConfiguration(
        commandName: "update",
        abstract: "Change an egress policy. Requires an account admin.",
        discussion: """
        Only what's given changes, and the rules are replaced as a whole. Only sandboxes that get the policy \
        afterwards follow the change.
        """
    )

    @OptionGroup var name: SandboxEgressPolicyName
    @OptionGroup var rules: SandboxEgressRules

    @Option(name: .customLong("name"), help: "A new name for the policy.")
    var newName: String?

    @Flag(name: .long, inversion: .prefixedNo, help: "Make it the account's default policy, or stop it being the default.")
    var `default`: Bool?

    @OptionGroup var options: SandboxOptions

    var jsonThroughNoora: Bool { true }

    func validate() throws {
        guard rules.egress != nil || newName != nil || `default` != nil else {
            throw ValidationError("Pass new rules (--allow, --no-internet, --observe), --name, --default or --no-default.")
        }
    }

    func run() async throws {
        try await SandboxCommandService().updateEgressPolicy(
            options: options.values,
            policy: name.policy,
            name: newName,
            egress: rules.egress,
            isDefault: `default`
        )
    }
}

struct SandboxEgressPoliciesDeleteCommand: AsyncParsableCommand, NooraReadyCommand {
    static let configuration = CommandConfiguration(
        commandName: "delete",
        abstract: "Delete an egress policy. Requires an account admin. Sandboxes that used it keep their rules."
    )

    @OptionGroup var name: SandboxEgressPolicyName
    @OptionGroup var options: SandboxOptions

    var jsonThroughNoora: Bool { true }

    func run() async throws {
        try await SandboxCommandService().deleteEgressPolicy(options: options.values, policy: name.policy)
    }
}
