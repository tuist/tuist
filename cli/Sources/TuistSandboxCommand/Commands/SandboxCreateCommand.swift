import ArgumentParser
import Foundation
import TuistNooraExtension
import TuistServer

public struct SandboxCreateCommand: AsyncParsableCommand, NooraReadyCommand {
    public init() {}

    public static let configuration = CommandConfiguration(
        commandName: "create",
        abstract: "Boot a bare sandbox from a template. Useful to try a template before connecting an environment."
    )

    enum Platform: String, ExpressibleByArgument, CaseIterable {
        case linux, macos

        var server: ServerSandboxPlatform {
            switch self {
            case .linux: .linux
            case .macos: .darwin
            }
        }

        /// The vCPUs each offered memory size in GB comes with.
        var shapes: [Int: Int] {
            switch self {
            case .linux: [4: 2, 8: 4, 16: 8]
            case .macos: [8: 8, 16: 8, 24: 8]
            }
        }
    }

    @OptionGroup var options: SandboxOptions

    @Option(name: .long, help: "linux or macos. Defaults to linux, or macos with --xcode, --os or --repository.")
    var platform: Platform?

    @Option(
        name: .long,
        help: """
        macOS: the exact Xcode version to boot, such as 26.1.1, from those the server's macOS sandboxes serve. \
        Implies --platform macos. Defaults to the server's default Xcode. A sandbox keeps its Xcode.
        """
    )
    var xcode: String?

    @Option(
        name: .long,
        help: """
        macOS: the macOS release to run, such as macos-26, next to --xcode: an Xcode can be served on more than one. \
        Implies --platform macos. Defaults to the default release, as runner profiles do, when it serves the Xcode, else macos-26. \
        A sandbox keeps its macOS.
        """
    )
    var os: String?

    @Option(
        name: .long,
        help: """
        macOS: the repository the sandbox is for: a github.com owner/name connected to one of the account's projects, \
        a GitLab project as <host>/<path> read through the account's GitLab connection, or a clone URL of either. \
        When its tuist.toml names a [sandbox.macos] prebuild script, the sandbox boots from its ready snapshot: the \
        default branch cloned to ~/work/<name>, the script run there and its build products in place. \
        Without --xcode and --os, it boots the Xcode and macOS that table pins. Implies --platform macos.
        """
    )
    var repository: String?

    @Option(
        name: .long,
        help: """
        A name to find the sandbox by, such as with `tuist sandbox list --name` or `ssh <org>+<name>@tuist.run`: letters, \
        digits, ., _ and -, starting with a letter or digit, at most 128 characters. No other sandbox of the account \
        may hold it until that one is deleted. Defaults to a generated name such as brisk-otter.
        """
    )
    var name: String?

    @Option(
        name: .customLong("label"),
        help: "A label to filter sandboxes by, as key=value, such as --label thread=42. Repeat it for several (up to 32)."
    )
    var labels: [String] = []

    @Option(
        name: .long,
        help: """
        A snapshot ID (`tuist sandbox snapshots list`) to boot from instead of a template: the sandbox runs the \
        snapshot's platform, image, workspace and egress policy with the files it holds, and its processes \
        start afresh. Leave out --platform, --xcode, --os, --repository, --template, --workspace-gb and the egress \
        flags.
        """
    )
    var snapshot: String?

    @Option(
        name: .customLong("egress-allow"),
        help: """
        Linux: limits what the sandbox reaches over the network to these destinations: an IPv4 address or CIDR \
        (203.0.113.0/24), a domain (api.github.com) or a domain and its subdomains (*.githubusercontent.com). Repeat it for \
        several. Tuist, its cache, port URLs and SSH keep working. Without an egress option, the sandbox takes the account's \
        default policy, if it has one. Change it later with `tuist sandbox egress set`; sandboxes created from its \
        snapshots take it.
        """
    )
    var egressAllow: [String] = []

    @Flag(
        name: .customLong("no-internet"),
        help: "Linux: the sandbox reaches no internet, only Tuist, its cache and the --egress-allow destinations."
    )
    var noInternet = false

    @Flag(
        name: .customLong("egress-observe"),
        help: "Linux: keep the sandbox's internet and only log what the policy would block (`tuist sandbox egress log`)."
    )
    var egressObserve = false

    @Option(
        name: .customLong("egress-policy"),
        help: """
        Linux: one of the account's egress policies (`tuist sandbox egress policies list`), by name or ID, whose rules \
        the sandbox copies instead of --egress-allow.
        """
    )
    var egressPolicy: String?

    @Option(name: .long, help: "Template name. Defaults to the server's default template for the platform.")
    var template: String?

    @Option(name: .long, help: "vCPUs: 2, 4 or 8 on Linux, 8 on macOS. Pass it with --memory-gb.")
    var vcpus: Int?

    @Option(
        name: .customLong("memory-gb"),
        help: "Memory in GB: 4, 8 or 16 on Linux (with 2, 4 or 8 vCPUs), 8, 16 or 24 on macOS. Pass it with --vcpus."
    )
    var memoryGB: Int?

    @Option(name: .long, help: "Workspace disk size in GB (1–100).")
    var workspaceGb: Int?

    /// The guarantees the server offers, in vCPUs.
    static let guarantees: [Double] = [1, 2, 4, 8]

    @Option(
        name: .customLong("guaranteed-vcpus"),
        help: """
        Linux: the vCPUs the sandbox is guaranteed while it runs, whatever the rest of its node does: 1, 2, 4 or 8. \
        Without it, a quarter vCPU per GB of memory; with it, the larger of the two. The sandbox bursts into idle cores \
        past its guarantee, and is billed for at least it. A sandbox keeps its guarantee.
        """
    )
    var guaranteedVCPUs: Double?

    @Option(
        name: .customLong("lifetime-minutes"),
        help: """
        How long the sandbox may run, from creation and again after each resume: 5 to 1440 minutes, 120 by default. \
        Then its running commands are cancelled and it is paused and archived, keeping its files. \
        Extend it with `tuist sandbox extend`.
        """
    )
    var lifetimeMinutes: Int?

    @Flag(
        help: """
        Linux: keep the sandbox instead of giving it a lifetime. It sleeps when idle, moving to object storage after a \
        few hours paused, wakes on the next command, and is never deleted for inactivity. Its stored files are billed \
        while it sleeps. Not with --lifetime-minutes.
        """
    )
    var persistent: Bool = false

    @Option(
        name: .customLong("retention-days"),
        help: """
        With --persistent: delete the sandbox once it has slept this many days (1-3650) without waking. \
        Without it, the sandbox is kept until you delete it.
        """
    )
    var retentionDays: Int?

    @Option(
        name: .customLong("wait-timeout"),
        help: """
        How long to wait for a host when every one is busy, such as 5m or 90s, up to 60m. Without it, the create fails \
        with fleet_busy after the server's 25-second wait. With it, it tries again every 30 seconds or so until then, \
        and fails with fleet_busy when no host freed up.
        """
    )
    var waitTimeout: String?

    var waitTimeoutSeconds: TimeInterval? {
        get throws { try Self.seconds(waitTimeout: waitTimeout) }
    }

    /// `--wait-timeout` in seconds: a whole number followed by `s`, `m` or `h`, or by nothing for seconds.
    static func seconds(waitTimeout: String?) throws -> TimeInterval? {
        guard let waitTimeout else { return nil }
        let units: [Character: Int] = ["s": 1, "m": 60, "h": 3600]
        let text = waitTimeout.trimmingCharacters(in: .whitespaces).lowercased()
        let unit = text.last.flatMap { units[$0] }
        guard let count = Int(unit == nil ? text : String(text.dropLast())), (1 ... 3600).contains(count),
              case let seconds = count * (unit ?? 1), seconds <= 3600
        else {
            throw ValidationError("--wait-timeout must be a duration from 1s to 60m, such as 5m or 90s.")
        }
        return TimeInterval(seconds)
    }

    public var jsonThroughNoora: Bool { true }

    /// The platform the sandbox boots: --platform, else macOS when an Xcode, a macOS or a repository is named, else Linux.
    var resolvedPlatform: Platform {
        platform ?? (xcode == nil && os == nil && repository == nil ? .linux : .macos)
    }

    /// The platform to send: none for a snapshot, which fixes its own.
    var serverPlatform: ServerSandboxPlatform? {
        snapshot == nil ? resolvedPlatform.server : nil
    }

    /// The flags a snapshot fixes, which the server refuses next to `snapshot_id`.
    var snapshotFixedFlags: [String] {
        [
            ("--platform", platform != nil), ("--xcode", xcode != nil), ("--os", os != nil),
            ("--repository", repository != nil), ("--template", template != nil), ("--workspace-gb", workspaceGb != nil),
            ("--egress-allow", !egressAllow.isEmpty), ("--no-internet", noInternet),
            ("--egress-observe", egressObserve), ("--egress-policy", egressPolicy != nil),
        ].filter(\.1).map(\.0)
    }

    /// The egress policy to send: none leaves the sandbox to the account's default policy, or open without one.
    var egress: ServerSandboxEgress? {
        SandboxEgress.policy(allow: egressAllow, noInternet: noInternet, observe: egressObserve)
    }

    public func validate() throws {
        if let snapshot {
            guard UUID(uuidString: snapshot) != nil else { throw ValidationError("--snapshot must be a snapshot UUID.") }
            if let flag = snapshotFixedFlags.first {
                throw ValidationError("The snapshot fixes the platform, image, workspace and egress policy; drop \(flag).")
            }
            try SandboxExtendCommand.validate(lifetimeMinutes: lifetimeMinutes)
            _ = try SandboxLabels.parse(labels)
            _ = try waitTimeoutSeconds
            return
        }
        if xcode != nil, platform == .linux {
            throw ValidationError("--xcode picks a macOS sandbox's Xcode; drop --platform linux.")
        }
        if os != nil, platform == .linux {
            throw ValidationError("--os picks a macOS sandbox's macOS release; drop --platform linux.")
        }
        if let repository {
            if platform == .linux {
                throw ValidationError("--repository prepares a macOS sandbox; drop --platform linux.")
            }
            try SandboxRepository.validate(repository)
        }
        let platform = resolvedPlatform
        switch (vcpus, memoryGB) {
        case (nil, nil): break
        case let (vcpus?, memory?) where platform.shapes[memory] == vcpus: break
        default:
            let offered = platform.shapes.sorted { $0.key < $1.key }.map { "\($0.value) vCPUs with \($0.key) GB" }
            throw ValidationError(
                "Pass --vcpus and --memory-gb together as one of \(offered.joined(separator: ", ")) for \(platform.rawValue)."
            )
        }
        if egress != nil || egressPolicy != nil, platform != .linux {
            throw ValidationError("--egress-allow, --no-internet, --egress-observe and --egress-policy are for Linux sandboxes.")
        }
        if egress != nil, egressPolicy != nil {
            throw ValidationError("Pass --egress-policy or --egress-allow, --no-internet and --egress-observe, not both.")
        }
        if let workspaceGb, !(1 ... 100).contains(workspaceGb) {
            throw ValidationError("Workspace size must be 1–100 GB.")
        }
        try SandboxExtendCommand.validate(lifetimeMinutes: lifetimeMinutes)
        _ = try SandboxLabels.parse(labels)
        _ = try waitTimeoutSeconds
        try validatePersistent(platform: platform)
        if let guaranteedVCPUs {
            if platform != .linux {
                throw ValidationError("--guaranteed-vcpus is for Linux sandboxes; a macOS sandbox holds every vCPU.")
            }
            if !Self.guarantees.contains(guaranteedVCPUs) {
                throw ValidationError("--guaranteed-vcpus must be one of 1, 2, 4 or 8.")
            }
        }
    }

    private func validatePersistent(platform: Platform) throws {
        if let retentionDays {
            if !persistent { throw ValidationError("--retention-days is for persistent sandboxes; add --persistent.") }
            if !(1 ... 3650).contains(retentionDays) {
                throw ValidationError("--retention-days takes 1 to 3650 days.")
            }
        }
        guard persistent else { return }
        if platform != .linux {
            throw ValidationError("--persistent is for Linux sandboxes; a Mac's memory restores only on its host.")
        }
        if lifetimeMinutes != nil {
            throw ValidationError("A persistent sandbox has no lifetime; drop --lifetime-minutes.")
        }
    }

    public func run() async throws {
        try await SandboxCommandService().create(
            options: options.values,
            platform: serverPlatform,
            template: template,
            xcodeVersion: xcode,
            osVersion: os,
            vcpus: vcpus,
            memoryGB: memoryGB,
            workspaceGB: workspaceGb,
            guaranteedVCPUs: guaranteedVCPUs,
            lifetimeMinutes: lifetimeMinutes,
            persistent: persistent,
            retentionDays: retentionDays,
            repository: repository,
            name: name,
            labels: try SandboxLabels.parse(labels),
            egress: egress,
            egressPolicy: egressPolicy,
            snapshotID: snapshot,
            waitTimeout: try waitTimeoutSeconds
        )
    }
}
