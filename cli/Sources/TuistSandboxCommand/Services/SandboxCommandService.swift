import ArgumentParser
import Foundation
import Noora
import Path
import TuistConfigLoader
import TuistEnvironment
import TuistHTTP
import TuistNooraExtension
import TuistProcess
import TuistServer
#if os(Windows)
    import WinSDK
#endif

enum SandboxCommandError: LocalizedError, Equatable {
    case missingAccount
    case commandKilled
    case lostTrack(String)
    case commandEnded(String)
    case stepFailed(String, String)
    case notAGitRepository(String)
    case notMacOS
    case noBootedSimulator(String?)
    case portsUnsupported
    case prebuildFailed(String, String?)
    case invalidPreviewURL(String)
    case openSSHTooOld(Int, host: String)
    case simulatorWindowUnsupported
    case screenWindowUnsupported
    case noSandboxNamed(String, account: String)

    var errorDescription: String? {
        switch self {
        case .missingAccount:
            return "No sandbox account selected. Pass --account <account-handle> or run the command from a Tuist project with a configured full handle."
        case .commandKilled:
            return "The command was killed before it exited."
        case let .lostTrack(reason):
            return "Lost track of the command's output: \(reason) The command may still be running in the sandbox."
        case let .commandEnded(status):
            return "The command ended without an exit code (\(status))."
        case let .stepFailed(step, output):
            let output = output.trimmingCharacters(in: .whitespacesAndNewlines)
            return output.isEmpty ? "\(step) failed." : "\(step) failed:\n\(output.suffix(4000))"
        case let .notAGitRepository(path):
            return "\(path) is not in a Git repository. Sync mirrors a Git worktree."
        case .notMacOS:
            return "Screenshots need a macOS sandbox. Create one with `tuist sandbox create --platform macos`."
        case .portsUnsupported:
            return "macOS and Linux sandboxes forward ports; only macOS sandboxes take reverse forwards (-R)."
        case let .noBootedSimulator(device):
            let boot = device.map { "xcrun simctl boot \"\($0)\"" } ?? "xcrun simctl boot \"<name>\""
            return "\(device.map { "The simulator \($0) is not booted" } ?? "No simulator is booted") in the sandbox. "
                + "Boot it with `tuist sandbox exec <id> -- \(boot)` (`xcrun simctl list devices available` lists them), "
                + "or pass --screen to capture the whole screen."
        case let .prebuildFailed(id, error):
            return "Prebuild \(id) failed\(error.map { ": \($0)" } ?? ".") "
                + "`tuist sandbox prebuilds show \(id)` prints its output."
        case let .invalidPreviewURL(url):
            return "\(url) is not a Preview link. Pass a Preview's ID or a link like https://tuist.dev/<account>/<project>/previews/<id>."
        case let .openSSHTooOld(major, host):
            return "The rule needs OpenSSH 10.0 or later, the first to expand tokens in User, and this machine's ssh is "
                + "OpenSSH \(major). Upgrade it, or reach a sandbox with ssh <org>+<name>@\(host)."
        case .simulatorWindowUnsupported:
            return "The simulator window needs macOS. Pass --json for the view's WebSocket and tokens to show it another way."
        case .screenWindowUnsupported:
            return "The screen window needs macOS. Pass --json for the view's WebSocket and tokens, or open its dashboard_url in a browser."
        case let .noSandboxNamed(name, account):
            return "The account \(account) has no sandbox named \(name). `tuist sandbox list` shows its sandboxes."
        }
    }
}

/// Runs `tuist sandbox` subcommands against the sandbox API, which shares its contract with the MCP sandbox tools
/// (`server/lib/tuist/sandboxes/query.ex`).
struct SandboxCommandService { // swiftlint:disable:this type_body_length
    private let configLoader: ConfigLoading
    private let serverEnvironmentService: ServerEnvironmentServicing
    private let fullHandleService: FullHandleServicing
    private let sandboxesService: SandboxesServicing
    let simulatorsService: SimulatorsServicing
    private let prebuildsService: PrebuildsServicing
    private let snapshotsService: SandboxSnapshotsServicing
    let agentEnvironmentsService: AgentEnvironmentsServicing
    let commandRunner: CommandRunning
    private let serverAuthenticationController: ServerAuthenticationControlling
    let now: @Sendable () -> Date
    let sleep: @Sendable (TimeInterval) async throws -> Void
    let onWait: @Sendable (String) -> Void

    init(
        configLoader: ConfigLoading = ConfigLoader(),
        serverEnvironmentService: ServerEnvironmentServicing = ServerEnvironmentService(),
        fullHandleService: FullHandleServicing = FullHandleService(),
        sandboxesService: SandboxesServicing = SandboxesService(),
        simulatorsService: SimulatorsServicing = SimulatorsService(),
        prebuildsService: PrebuildsServicing = PrebuildsService(),
        snapshotsService: SandboxSnapshotsServicing = SandboxSnapshotsService(),
        agentEnvironmentsService: AgentEnvironmentsServicing = AgentEnvironmentsService(),
        commandRunner: CommandRunning = CommandRunner(),
        serverAuthenticationController: ServerAuthenticationControlling = ServerAuthenticationController(),
        now: @escaping @Sendable () -> Date = { Date() },
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) },
        onWait: @escaping @Sendable (String) -> Void = { SandboxCommandService.note($0) }
    ) {
        self.configLoader = configLoader
        self.serverEnvironmentService = serverEnvironmentService
        self.fullHandleService = fullHandleService
        self.sandboxesService = sandboxesService
        self.simulatorsService = simulatorsService
        self.prebuildsService = prebuildsService
        self.snapshotsService = snapshotsService
        self.agentEnvironmentsService = agentEnvironmentsService
        self.commandRunner = commandRunner
        self.serverAuthenticationController = serverAuthenticationController
        self.now = now
        self.sleep = sleep
        self.onWait = onWait
    }

    func list(
        options: SandboxOptions.Values,
        search: String?,
        name: String? = nil,
        labels: [String: String] = [:],
        status: String?,
        vcpus: Int?,
        sortBy: String?,
        sortOrder: String?,
        page: Int,
        pageSize: Int
    ) async throws {
        let (accountHandle, serverURL) = try await resolve(options)
        let load = { (page: Int) in
            try await sandboxesService.listSandboxes(
                accountHandle: accountHandle,
                serverURL: serverURL,
                search: search,
                name: name,
                labels: labels,
                status: status,
                vcpus: vcpus,
                sortBy: sortBy,
                sortOrder: sortOrder,
                page: page,
                pageSize: pageSize
            )
        }
        let response = try await load(page)
        if options.json {
            try Noora.current.json(response)
            return
        }
        guard !response.sandboxes.isEmpty else {
            Noora.current.passthrough("No sandboxes found on page \(page).\n")
            return
        }
        try await Noora.current.paginatedTable(
            headers: ["ID", "Name", "Status", "Platform", "vCPUs", "Memory", "Last active", "Expires"],
            pageSize: pageSize,
            totalPages: response.pagination_metadata.total_pages,
            startPage: page - 1,
            loadPage: { pageIndex in
                let sandboxes = pageIndex == page - 1 ? response.sandboxes : try await load(pageIndex + 1).sandboxes
                return sandboxes.map(SandboxOutput.row)
            }
        )
    }

    func show(options: SandboxOptions.Values, sandboxID: String) async throws {
        let (accountHandle, serverURL) = try await resolve(options)
        let sandbox = try await sandboxesService.getSandbox(
            accountHandle: accountHandle,
            serverURL: serverURL,
            sandboxID: sandboxID
        )
        try output(sandbox, options: options) { SandboxOutput.details($0) }
    }

    func expose(options: SandboxOptions.Values, sandboxID: String, port: Int, wake: Bool? = nil) async throws {
        guard (1 ... 65535).contains(port) else { throw ValidationError("The port must be between 1 and 65535.") }
        let (accountHandle, serverURL) = try await resolve(options)
        let exposure = try await sandboxesService.exposeSandboxPort(
            accountHandle: accountHandle, serverURL: serverURL, sandboxID: sandboxID, port: port, wake: wake
        )
        if options.json {
            try Noora.current.json(exposure)
        } else {
            Noora.current.passthrough("\(exposure.url)\n")
        }
        // The URL works only while the sandbox runs; say when its lifetime ends it, on stderr so the URL stays
        // the only output.
        if let sandbox = try? await sandboxesService.getSandbox(
            accountHandle: accountHandle, serverURL: serverURL, sandboxID: sandboxID
        ), let expiresAt = sandbox.expires_at {
            Self.note(
                "The URL serves the application while sandbox \(sandboxID) runs. It pauses when its lifetime ends at "
                    + "\(Formatters.formatDate(expiresAt)), which stops the application; run `tuist sandbox extend "
                    + "\(sandboxID)` to keep it running."
            )
        }
    }

    func ports(options: SandboxOptions.Values, sandboxID: String) async throws {
        let (accountHandle, serverURL) = try await resolve(options)
        let ports = try await sandboxesService.listSandboxPorts(
            accountHandle: accountHandle, serverURL: serverURL, sandboxID: sandboxID
        )
        if options.json {
            try Noora.current.json(ports)
        } else {
            let text = ports.ports.isEmpty ? "No exposed HTTPS ports.\n" : ports.ports.map {
                "\($0.port)\t\($0.url)\t\($0.visibility.rawValue)\n"
            }.joined()
            Noora.current.passthrough("\(text)")
        }
    }

    func unexpose(options: SandboxOptions.Values, sandboxID: String, port: Int) async throws {
        guard (1 ... 65535).contains(port) else { throw ValidationError("The port must be between 1 and 65535.") }
        let (accountHandle, serverURL) = try await resolve(options)
        try await sandboxesService.unexposeSandboxPort(
            accountHandle: accountHandle, serverURL: serverURL, sandboxID: sandboxID, port: port
        )
        if options.json {
            try Noora.current.json(["revoked": true])
        } else {
            Noora.current.passthrough("HTTPS URL revoked. Existing streams close within 45 seconds.\n")
        }
    }

    func analytics(options: SandboxOptions.Values, start: Date?, end: Date?) async throws {
        let (accountHandle, serverURL) = try await resolve(options)
        let analytics = try await sandboxesService.getSandboxAnalytics(
            accountHandle: accountHandle,
            serverURL: serverURL,
            start: start,
            end: end
        )
        try output(analytics, options: options) { SandboxOutput.analytics($0) }
    }

    func usage(options: SandboxOptions.Values) async throws {
        let (accountHandle, serverURL) = try await resolve(options)
        let usage = try await sandboxesService.getSandboxUsage(accountHandle: accountHandle, serverURL: serverURL)
        try output(usage, options: options) { SandboxOutput.usage($0, account: accountHandle) }
    }

    func showSettings(options: SandboxOptions.Values) async throws {
        let (accountHandle, serverURL) = try await resolve(options)
        let settings = try await sandboxesService.getSandboxSettings(accountHandle: accountHandle, serverURL: serverURL)
        try output(settings, options: options) { SandboxOutput.settings($0) }
    }

    func updateSettings(
        options: SandboxOptions.Values,
        memberLimitEnabled: Bool?,
        runningPerMember: Int?,
        creatorOnlyAccess: Bool? = nil
    ) async throws {
        let (accountHandle, serverURL) = try await resolve(options)
        let settings = try await sandboxesService.updateSandboxSettings(
            accountHandle: accountHandle,
            serverURL: serverURL,
            memberLimitEnabled: memberLimitEnabled,
            runningSandboxesPerMember: runningPerMember,
            creatorOnlyAccess: creatorOnlyAccess
        )
        try output(settings, options: options) { SandboxOutput.settings($0) }
    }

    func create(
        options: SandboxOptions.Values,
        platform: ServerSandboxPlatform?,
        template: String?,
        xcodeVersion: String? = nil,
        osVersion: String? = nil,
        vcpus: Int?,
        memoryGB: Int?,
        workspaceGB: Int?,
        guaranteedVCPUs: Double? = nil,
        lifetimeMinutes: Int? = nil,
        persistent: Bool = false,
        retentionDays: Int? = nil,
        repository: String? = nil,
        name: String? = nil,
        labels: [String: String] = [:],
        egress: ServerSandboxEgress? = nil,
        egressPolicy: String? = nil,
        snapshotID: String? = nil,
        waitTimeout: TimeInterval? = nil
    ) async throws {
        let (accountHandle, serverURL) = try await resolve(options)
        let create = {
            try await sandboxesService.createSandbox(
                accountHandle: accountHandle,
                serverURL: serverURL,
                platform: platform,
                template: template,
                xcodeVersion: xcodeVersion,
                osVersion: osVersion,
                vcpus: vcpus,
                memoryMB: memoryGB.map { $0 * 1024 },
                workspaceGB: workspaceGB,
                guaranteedVCPUs: guaranteedVCPUs,
                lifetimeSeconds: lifetimeMinutes.map { $0 * 60 },
                persistent: persistent,
                retentionDays: retentionDays,
                repository: repository,
                name: name,
                labels: labels,
                egress: egress,
                egressPolicy: egressPolicy,
                snapshotID: snapshotID
            )
        }
        // The server waits up to 25 seconds for a host when every one is busy. When they stay busy it answers
        // `fleet_busy` with a `retry-after` of several minutes and a message saying not to retry in a loop, which the
        // error shows as is. Only `--wait-timeout` retries it, until its deadline.
        let sandbox = try await step(
            "Booting sandbox (waiting up to \(waitTimeout.map(Self.spoken) ?? "25 seconds") if every host is busy)...",
            done: "Sandbox booted",
            options: options
        ) {
            guard let waitTimeout else { return try await create() }
            return try await waitingForHost(until: now().addingTimeInterval(waitTimeout), create)
        }
        try output(sandbox, options: options) { SandboxOutput.details($0) }
    }

    /// The least time between two create attempts while waiting for a host. Each attempt already waits up to 25
    /// seconds on the server, so this keeps a wait at about two creates a minute, well under the account's 10.
    static let hostWaitInterval: TimeInterval = 30

    /// Sends `create` again after each `fleet_busy`, with attempts at least `hostWaitInterval` apart, until
    /// `deadline`; no attempt starts past it, and the last `fleet_busy` is thrown as is. Any other error is final:
    /// a create is not idempotent, and the account's limits say themselves when to try again.
    private func waitingForHost(
        until deadline: Date,
        _ create: () async throws -> ServerSandbox
    ) async throws -> ServerSandbox {
        let started = now()
        var nextNotice = started
        while true {
            let attempted = now()
            do {
                return try await create()
            } catch let error as SandboxesServiceError where error.code == "fleet_busy" {
                if now() >= nextNotice {
                    let minutes = Int(now().timeIntervalSince(started)) / 60
                    let reason = error.localizedDescription
                    onWait(
                        minutes == 0
                            ? "Waiting up to \(Self.spoken(deadline.timeIntervalSince(started))) for a sandbox host: \(reason)"
                            : "Still waiting for a sandbox host after \(minutes) min: \(reason)"
                    )
                    nextNotice = now().addingTimeInterval(60)
                }
                let delay = min(
                    max(5, Self.hostWaitInterval - now().timeIntervalSince(attempted)),
                    deadline.timeIntervalSince(now())
                )
                if delay > 0 { try await sleep(delay) }
                if now() >= deadline { throw error }
            }
        }
    }

    /// "5 minutes" or "90 seconds".
    private static func spoken(_ seconds: TimeInterval) -> String {
        let seconds = Int(seconds)
        return seconds % 60 == 0 ? "\(seconds / 60) minute\(seconds == 60 ? "" : "s")" : "\(seconds) seconds"
    }

    /// Starts the sandbox's lifetime again from now, so it keeps running past its current `expires_at`.
    func extend(options: SandboxOptions.Values, sandboxID: String, lifetimeMinutes: Int?) async throws {
        let (accountHandle, serverURL) = try await resolve(options)
        let sandbox = try await sandboxesService.extendSandbox(
            accountHandle: accountHandle,
            serverURL: serverURL,
            sandboxID: sandboxID,
            lifetimeSeconds: lifetimeMinutes.map { $0 * 60 }
        )
        try output(sandbox, options: options) { sandbox in
            let expiry = sandbox.expires_at.map { " until \(Formatters.formatDate($0))" } ?? ""
            return "Extended sandbox \(sandbox.id)\(expiry)."
        }
    }

    func updateEgress(options: SandboxOptions.Values, sandboxID: String, egress: ServerSandboxEgress?) async throws {
        let (accountHandle, serverURL) = try await resolve(options)
        let sandbox = try await sandboxesService.updateSandboxEgress(
            accountHandle: accountHandle,
            serverURL: serverURL,
            sandboxID: sandboxID,
            egress: egress
        )
        try output(sandbox, options: options) { sandbox in
            guard let egress = sandbox.egress else { return "Sandbox \(sandbox.id) reaches the internet." }
            let policy = SandboxEgress.describe(cidrs: egress.cidrs, domains: egress.domains, observing: egress.mode == .observe)
            return "Sandbox \(sandbox.id) egress: \(policy)."
        }
    }

    func applyEgressPolicy(options: SandboxOptions.Values, sandboxID: String, policy: String) async throws {
        let (accountHandle, serverURL) = try await resolve(options)
        let sandbox = try await sandboxesService.applySandboxEgressPolicy(
            accountHandle: accountHandle,
            serverURL: serverURL,
            sandboxID: sandboxID,
            policy: policy
        )
        try output(sandbox, options: options) { sandbox in
            let rules = sandbox.egress.map {
                SandboxEgress.describe(cidrs: $0.cidrs, domains: $0.domains, observing: $0.mode == .observe)
            } ?? "the internet"
            return "Sandbox \(sandbox.id) follows egress policy \(policy): \(rules)."
        }
    }

    func listEgressPolicies(options: SandboxOptions.Values) async throws {
        let (accountHandle, serverURL) = try await resolve(options)
        let policies = try await sandboxesService.listSandboxEgressPolicies(accountHandle: accountHandle, serverURL: serverURL)
        try output(policies, options: options) { policies in
            guard !policies.isEmpty else {
                return "No egress policies. Create one with `tuist sandbox egress policies create <name> --allow <destination>`."
            }
            return policies.map(SandboxEgress.policyLine).joined(separator: "\n")
        }
    }

    func showEgressPolicy(options: SandboxOptions.Values, policy: String) async throws {
        let (accountHandle, serverURL) = try await resolve(options)
        let found = try await sandboxesService.getSandboxEgressPolicy(
            accountHandle: accountHandle,
            serverURL: serverURL,
            policy: policy
        )
        try output(found, options: options, human: SandboxEgress.policyLine)
    }

    func createEgressPolicy(
        options: SandboxOptions.Values,
        name: String,
        egress: ServerSandboxEgress,
        isDefault: Bool
    ) async throws {
        let (accountHandle, serverURL) = try await resolve(options)
        let created = try await sandboxesService.createSandboxEgressPolicy(
            accountHandle: accountHandle,
            serverURL: serverURL,
            name: name,
            egress: egress,
            isDefault: isDefault
        )
        try output(created, options: options) { "Created egress policy \(SandboxEgress.policyLine($0))" }
    }

    func updateEgressPolicy(
        options: SandboxOptions.Values,
        policy: String,
        name: String?,
        egress: ServerSandboxEgress?,
        isDefault: Bool?
    ) async throws {
        let (accountHandle, serverURL) = try await resolve(options)
        let updated = try await sandboxesService.updateSandboxEgressPolicy(
            accountHandle: accountHandle,
            serverURL: serverURL,
            policy: policy,
            name: name,
            egress: egress,
            isDefault: isDefault
        )
        try output(updated, options: options) {
            "Updated egress policy \(SandboxEgress.policyLine($0)). Sandboxes that already got it keep their rules."
        }
    }

    func deleteEgressPolicy(options: SandboxOptions.Values, policy: String) async throws {
        let (accountHandle, serverURL) = try await resolve(options)
        try await sandboxesService.deleteSandboxEgressPolicy(accountHandle: accountHandle, serverURL: serverURL, policy: policy)
        if options.json {
            try Noora.current.json(SandboxDeleted(id: policy, deleted: true))
        } else {
            Noora.current.passthrough("Deleted egress policy \(policy). Sandboxes that used it keep their rules.\n")
        }
    }

    func egressLog(options: SandboxOptions.Values, sandboxID: String, since: Date?, onlyNew: Bool = false) async throws {
        let (accountHandle, serverURL) = try await resolve(options)
        let log = try await sandboxesService.getSandboxEgressLog(
            accountHandle: accountHandle,
            serverURL: serverURL,
            sandboxID: sandboxID,
            since: since
        )
        try output(log, options: options) { SandboxEgress.log($0, sandboxID: sandboxID, onlyNew: onlyNew) }
    }

    /// Streams the command's output as it runs, however long that is, and exits with its status, so scripts can rely
    /// on it as on a local command. An interrupt cancels the command in the sandbox. With `--json`, the output is
    /// printed as one object once the command ends.
    ///
    /// `attach` follows a command started earlier, from `offsets`, instead of starting `command`. With `waitSeconds`,
    /// it stops following once they have passed and leaves the command running, so an agent whose tool calls have a
    /// time limit comes back to it in its next call: it says how on stderr (or returns `running` with the offsets
    /// in JSON) and exits with 75 (`EX_TEMPFAIL`).
    /// How long a start waits for the command to end and answers its output (`POST .../commands`'s `wait_seconds`).
    static let startWaitSeconds = 5

    func exec(
        options: SandboxOptions.Values,
        sandboxID: String,
        command: String,
        cwd: String?,
        environment: [String: String],
        timeoutMs: Int?,
        background: Bool = false,
        waitSeconds: Int? = nil,
        attach: String? = nil,
        offsets: SandboxRemote.Offsets = .init(),
        afterInterrupt: (@Sendable () async -> Void)? = nil
    ) async throws {
        let deadline = waitSeconds.map { Date().addingTimeInterval(TimeInterval($0)) }
        let remote = try await remote(options, sandboxID: sandboxID)
        var stdout = ""
        var stderr = ""
        var offsets = offsets
        let write: (Bool, String) -> Void = { isStandardError, data in
            if options.json {
                if isStandardError { stderr += data } else { stdout += data }
            } else if !data.isEmpty {
                (isStandardError ? FileHandle.standardError : FileHandle.standardOutput).write(Data(data.utf8))
            }
        }
        var started: ServerSandboxCommand?
        if attach == nil {
            // A short command's output comes back on the start, which saves a round trip to the server: from New
            // Zealand, about 0.3 s.
            let answer = try await remote.start(
                command,
                cwd: cwd,
                environment: environment,
                timeoutMs: timeoutMs,
                background: background,
                waitSeconds: min(Self.startWaitSeconds, waitSeconds ?? Self.startWaitSeconds),
                until: deadline
            )
            started = answer
            if let stdoutOffset = answer.stdout_offset, let stderrOffset = answer.stderr_offset {
                write(false, answer.stdout ?? "")
                write(true, answer.stderr ?? "")
                offsets = .init(stdout: stdoutOffset, stderr: stderrOffset)
            }
        }
        let commandID = attach ?? started!.id
        // A background command, such as a server, runs until it stops on its own, so return once it has started
        // instead of following it; one that already ended reports like any other.
        if background, let started, started.complete != true {
            if options.json {
                try Noora.current.json(SandboxExecOutput(
                    commandID: commandID, status: "running", exitCode: nil, stdout: stdout, stderr: stderr,
                    stdoutOffset: offsets.stdout, stderrOffset: offsets.stderr
                ))
            } else {
                Self.note(
                    "Command \(commandID) runs in the background. Follow its output with: tuist sandbox exec \(sandboxID) "
                        + "--account \(remote.accountHandle) --attach \(commandID) --stdout-offset \(offsets.stdout) "
                        + "--stderr-offset \(offsets.stderr) --wait 30"
                )
            }
            return
        }
        let interrupt = Self.onInterrupt {
            try? await remote.cancel(commandID)
            await afterInterrupt?()
        }
        defer { interrupt.cancel() }
        let exit: SandboxRemote.Exit? = if let started, started.complete == true {
            SandboxRemote.Exit(status: started.status.rawValue, exitCode: started.exit_code)
        } else {
            try await remote.follow(commandID, offsets: &offsets, until: deadline, output: write)
        }
        if options.json {
            try Noora.current.json(SandboxExecOutput(
                commandID: commandID,
                status: exit?.status ?? "running",
                exitCode: exit?.exitCode,
                stdout: stdout,
                stderr: stderr,
                stdoutOffset: offsets.stdout,
                stderrOffset: offsets.stderr
            ))
        }
        guard let exit else {
            if !options.json {
                let wait = waitSeconds.map { " --wait \($0)" } ?? ""
                Self.note(
                    "The command is still running after \(waitSeconds ?? 0) seconds. Continue it with: tuist sandbox exec "
                        + "\(sandboxID) --account \(remote.accountHandle) --attach \(commandID) --stdout-offset \(offsets.stdout) "
                        + "--stderr-offset \(offsets.stderr)\(wait)"
                )
            }
            throw ExitCode(Self.stillRunningExitCode)
        }
        switch (exit.status, exit.exitCode) {
        case (_, 0?): return
        case let (_, exitCode?): throw ExitCode(Int32(clamping: exitCode))
        case ("timed_out", nil):
            Self.note("The command timed out.")
            throw ExitCode(124)
        case ("cancelled", nil): throw ExitCode(130)
        case let (status, nil): throw SandboxCommandError.commandEnded(status)
        }
    }

    /// `EX_TEMPFAIL`: `exec --wait` returned before the command ended.
    static let stillRunningExitCode: Int32 = 75

    private struct SandboxExecOutput: Codable {
        let commandID: String
        let status: String
        let exitCode: Int?
        let stdout: String
        let stderr: String
        let stdoutOffset: Int
        let stderrOffset: Int

        enum CodingKeys: String, CodingKey {
            case status, stdout, stderr
            case commandID = "command_id"
            case exitCode = "exit_code"
            case stdoutOffset = "stdout_offset"
            case stderrOffset = "stderr_offset"
        }
    }

    /// `tuist exec`: mirrors the Git worktree at `options.path` (default: the working directory) into a sandbox, runs
    /// `command` in the same directory there, copies the `copyBack` paths (relative to that directory) back, and exits
    /// with the command's status. Without `sandbox` it creates one for the run and deletes it at the end, also after a
    /// failure or an interrupt, unless `keep`; a sandbox it names, by ID or name, is reused and kept. Progress notes go
    /// to stderr, so stdout carries only the command's output.
    func run( // swiftlint:disable:this function_parameter_count
        options: SandboxOptions.Values,
        sandbox: String?,
        keep: Bool,
        platform: ServerSandboxPlatform?,
        snapshotID: String?,
        lifetimeMinutes: Int?,
        waitTimeout: TimeInterval?,
        command: String,
        environment: [String: String],
        timeoutMs: Int?,
        copyBack: [String]
    ) async throws {
        let directory = try await Environment.current.pathRelativeToWorkingDirectory(options.path)
        // The repository's root and the directory's path within it, such as `ios/App/`, or nothing at the root.
        let lines = try? await commandRunner.run(
            arguments: ["git", "-C", directory.pathString, "rev-parse", "--show-toplevel", "--show-prefix"]
        ).concatenatedString(including: [.standardOutput]).split(separator: "\n", omittingEmptySubsequences: false)
        guard let lines, let topLevel = lines.first, let repository = try? AbsolutePath(validating: String(topLevel)) else {
            throw SandboxCommandError.notAGitRepository(directory.pathString)
        }
        let prefix = lines.dropFirst().first.map { String($0).trimmingCharacters(in: CharacterSet(charactersIn: "/")) } ?? ""
        let (accountHandle, serverURL) = try await resolve(options)

        let sandboxID: String
        let deleteAtEnd: Bool
        if let sandbox {
            sandboxID = try await self.sandboxID(sandbox, accountHandle: accountHandle, serverURL: serverURL)
            deleteAtEnd = false
        } else {
            Self.note("Creating a sandbox...")
            let create = {
                try await sandboxesService.createSandbox(
                    accountHandle: accountHandle,
                    serverURL: serverURL,
                    platform: platform,
                    template: nil,
                    xcodeVersion: nil,
                    osVersion: nil,
                    vcpus: nil,
                    memoryMB: nil,
                    workspaceGB: nil,
                    guaranteedVCPUs: nil,
                    lifetimeSeconds: lifetimeMinutes.map { $0 * 60 },
                    persistent: false,
                    retentionDays: nil,
                    repository: nil,
                    name: nil,
                    labels: [:],
                    egress: nil,
                    egressPolicy: nil,
                    snapshotID: snapshotID
                )
            }
            let created = if let waitTimeout {
                try await waitingForHost(until: now().addingTimeInterval(waitTimeout), create)
            } else {
                try await create()
            }
            sandboxID = created.id
            deleteAtEnd = !keep
            Self.note("Created sandbox \(created.name.map { "\($0) (\(created.id))" } ?? created.id).")
        }

        let service = sandboxesService
        let finish: @Sendable () async -> Void = {
            guard deleteAtEnd else {
                Self.note(
                    "Kept sandbox \(sandboxID). Run again in it with `tuist exec --sandbox \(sandboxID) -- <command>`, "
                        + "and delete it with `tuist sandbox delete \(sandboxID) --yes`."
                )
                return
            }
            do {
                try await service.deleteSandbox(accountHandle: accountHandle, serverURL: serverURL, sandboxID: sandboxID)
            } catch {
                Self.note(
                    "Could not delete sandbox \(sandboxID): \(error.localizedDescription) "
                        + "Delete it with `tuist sandbox delete \(sandboxID) --yes`; its lifetime ends it otherwise."
                )
            }
        }

        let outcome: Result<Void, any Error>
        // Until the end, an interrupt deletes the sandbox; while the command runs, `exec`'s handler, which also
        // cancels the command, takes over.
        let interrupt = Self.onInterrupt(finish)
        do {
            let remote = try await remote(options, sandboxID: sandboxID)
            let synced = try await SandboxSync(remote: remote, commandRunner: commandRunner).sync(
                repository: repository,
                destination: nil
            )
            if synced.uploaded {
                let size = ByteCountFormatter.string(fromByteCount: Int64(synced.bytes), countStyle: .file)
                Self.note("Synced \(synced.changedFiles) changed file\(synced.changedFiles == 1 ? "" : "s") (\(size)).")
            }
            let cwd = prefix.isEmpty ? synced.root : "\(synced.root)/\(prefix)"
            var failure: (any Error)?
            do {
                try await exec(
                    options: options,
                    sandboxID: sandboxID,
                    command: command,
                    cwd: cwd,
                    environment: environment,
                    timeoutMs: timeoutMs,
                    afterInterrupt: finish
                )
            } catch {
                failure = error
            }
            // After a failure too, since that is when test reports and logs matter most.
            let copy = SandboxCopy(remote: remote, commandRunner: commandRunner)
            for path in copyBack {
                do {
                    let relative = try RelativePath(validating: path)
                    let local = directory.appending(relative)
                    let remotePath = relative.components.joined(separator: "/")
                    _ = try await copy.download("\(cwd)/\(remotePath)", to: local.parentDirectory, into: true)
                    Self.note("Copied \(path) back.")
                } catch {
                    if failure == nil { failure = error } else {
                        Self.note("Could not copy \(path) back: \(error.localizedDescription)")
                    }
                }
            }
            outcome = failure.map { .failure($0) } ?? .success(())
        } catch {
            outcome = .failure(error)
        }
        interrupt.cancel()
        await finish()
        try outcome.get()
    }

    /// A sandbox's ID from its ID or its name.
    private func sandboxID(_ idOrName: String, accountHandle: String, serverURL: URL) async throws -> String {
        if UUID(uuidString: idOrName) != nil { return idOrName.lowercased() }
        let page = try await sandboxesService.listSandboxes(
            accountHandle: accountHandle,
            serverURL: serverURL,
            search: nil,
            name: idOrName,
            labels: [:],
            status: nil,
            vcpus: nil,
            sortBy: nil,
            sortOrder: nil,
            page: 1,
            pageSize: 1
        )
        guard let sandbox = page.sandboxes.first(where: { $0.name == idOrName }) else {
            throw SandboxCommandError.noSandboxNamed(idOrName, account: accountHandle)
        }
        return sandbox.id
    }

    /// Mirrors the Git worktree at `options.path` (default: the working directory) into the sandbox.
    func sync(options: SandboxOptions.Values, sandboxID: String, destination: String?) async throws {
        let directory = try await Environment.current.pathRelativeToWorkingDirectory(options.path)
        let topLevel = try? await commandRunner.run(
            arguments: ["git", "-C", directory.pathString, "rev-parse", "--show-toplevel"]
        ).concatenatedString(including: [.standardOutput]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let topLevel, let repository = try? AbsolutePath(validating: topLevel) else {
            throw SandboxCommandError.notAGitRepository(directory.pathString)
        }
        let remote = try await remote(options, sandboxID: sandboxID)
        let interactive = Environment.hasOutputTerminal
        let result = try await step("Syncing the worktree...", done: "Worktree synced", options: options, show: interactive) {
            try await SandboxSync(remote: remote, commandRunner: commandRunner).sync(
                repository: repository,
                destination: destination
            )
        }
        try output(result, options: options) { result in
            guard result.uploaded else { return "\(result.root) is already up to date." }
            let size = ByteCountFormatter.string(fromByteCount: Int64(result.bytes), countStyle: .file)
            let files = result.changedFiles == 1 ? "1 changed file" : "\(result.changedFiles) changed files"
            return "Synced \(files) (\(size)) to \(result.root)."
        }
    }

    /// Copies a file or directory out of the sandbox to `localPath`, or into it when that is an existing directory or
    /// ends with `/`.
    func download(options: SandboxOptions.Values, sandboxID: String, remotePath: String, localPath: String) async throws {
        let requested = try await Environment.current.pathRelativeToWorkingDirectory(localPath)
        let copy = SandboxCopy(remote: try await remote(options, sandboxID: sandboxID), commandRunner: commandRunner)
        let path = try await copy.download(remotePath, to: requested, into: localPath.hasSuffix("/"))
        try copied(remotePath, to: path.pathString, options: options)
    }

    /// Copies a local file or directory into the sandbox at `remotePath`, or into it when that is an existing
    /// directory there or ends with `/`.
    func upload(options: SandboxOptions.Values, sandboxID: String, localPath: String, remotePath: String) async throws {
        let source = try await Environment.current.pathRelativeToWorkingDirectory(localPath)
        guard FileManager.default.fileExists(atPath: source.pathString) else {
            throw SandboxCommandError.stepFailed("Copying \(localPath) to the sandbox", "\(source.pathString) does not exist.")
        }
        let copy = SandboxCopy(remote: try await remote(options, sandboxID: sandboxID), commandRunner: commandRunner)
        let path = try await copy.upload(source, to: remotePath)
        try copied(source.pathString, to: path, options: options)
    }

    /// Captures the sandbox's booted simulator, or its screen, as a PNG at `localPath`.
    func screenshot(
        options: SandboxOptions.Values,
        sandboxID: String,
        target: SandboxScreenshotCommand.Target,
        device: String?,
        localPath: String
    ) async throws {
        let local = try await Environment.current.pathRelativeToWorkingDirectory(localPath)
        let screenshot = SandboxScreenshot(remote: try await remote(options, sandboxID: sandboxID))
        let result = try await screenshot.capture(target, device: device, to: local)
        try output(result, options: options) {
            "Saved the \(target.rawValue) screenshot (\($0.width)×\($0.height)) to \($0.path)."
        }
    }

    /// Shows a macOS sandbox's whole screen in a window until it closes, or with `--json` prints the view for another
    /// program.
    func openScreen(options: SandboxOptions.Values, sandboxID: String) async throws {
        let (accountHandle, serverURL) = try await resolve(options)
        let service = sandboxesService
        let open = { @Sendable in
            try await service.openSandboxView(accountHandle: accountHandle, serverURL: serverURL, sandboxID: sandboxID)
        }
        if options.json {
            return try output(try await open(), options: options) { $0.websocket_url }
        }
        #if os(macOS)
            let sandbox = try? await sandboxesService.getSandbox(
                accountHandle: accountHandle,
                serverURL: serverURL,
                sandboxID: sandboxID
            )
            Noora.current.passthrough("Showing sandbox \(sandboxID)'s screen. Closing the window leaves the sandbox running.\n")
            try await SimulatorWindow.show(
                title: sandbox?.name ?? "Sandbox \(sandboxID.prefix(8))",
                subtitle: "macOS sandbox",
                deviceType: nil,
                platform: nil,
                desktop: true
            ) {
                let view = try await open()
                guard let url = URL(string: view.websocket_url) else { throw URLError(.badURL) }
                return .init(url: url, accessToken: view.access_token, streamToken: view.stream_token, frame: nil)
            }
        #else
            throw SandboxCommandError.screenWindowUnsupported
        #endif
    }

    /// Forwards connections to a local port to a port on the sandbox's loopback until the process ends.
    func portForward(options: SandboxOptions.Values, sandboxID: String, ports: String, keepAlive: Bool = false) async throws {
        let (localPort, sandboxPort) = try SandboxPortForward.ports(ports)
        let (accountHandle, serverURL) = try await resolve(options)
        // Fail before listening when the sandbox is missing or cannot forward; servers that send no platform try.
        let sandbox = try await sandboxesService.getSandbox(
            accountHandle: accountHandle,
            serverURL: serverURL,
            sandboxID: sandboxID
        )
        if let platform = sandbox.platform, ![.darwin, .linux].contains(platform) { throw SandboxCommandError.portsUnsupported }
        let listener = try SandboxPortForward.listen(port: localPort)
        let authentication = serverAuthenticationController
        var forward = SandboxPortForward(
            url: SandboxPortForward.connectURL(
                serverURL: serverURL,
                accountHandle: accountHandle,
                sandboxID: sandboxID,
                port: sandboxPort
            ),
            token: {
                guard let token = try await authentication.authenticationToken(serverURL: serverURL, refreshIfNeeded: true)
                else { throw ServerSessionControllerError.unauthenticated }
                return token.value
            },
            urlSession: .tuistShared,
            onNote: { Self.note($0) }
        )
        forward.tunnel = forward.makeTunnel(
            SandboxPortForward.tunnelURL(
                serverURL: serverURL,
                accountHandle: accountHandle,
                sandboxID: sandboxID,
                port: sandboxPort
            )
        )
        try output(SandboxPortForwarding(localPort: listener.port, port: sandboxPort), options: options) {
            "Forwarding 127.0.0.1:\($0.localPort) to port \($0.port) of sandbox \(sandboxID). Press Ctrl-C to stop."
        }
        let lifetime = watchLifetime(sandbox, keepAlive: keepAlive, accountHandle: accountHandle, serverURL: serverURL)
        defer { lifetime?.cancel() }
        try await forward.serve(listener: listener.socket)
    }

    /// Forwards connections made to a port on the sandbox's loopback to a target this machine reaches, until the
    /// process ends.
    func reversePortForward(
        options: SandboxOptions.Values,
        sandboxID: String,
        target: String,
        keepAlive: Bool = false
    ) async throws {
        let (sandboxPort, host, port) = try SandboxPortForward.reverseTarget(target)
        let (accountHandle, serverURL) = try await resolve(options)
        let sandbox = try await sandboxesService.getSandbox(
            accountHandle: accountHandle,
            serverURL: serverURL,
            sandboxID: sandboxID
        )
        if let platform = sandbox.platform, platform != .darwin { throw SandboxCommandError.portsUnsupported }
        let authentication = serverAuthenticationController
        var forward = SandboxPortForward(
            url: SandboxPortForward.listenURL(
                serverURL: serverURL,
                accountHandle: accountHandle,
                sandboxID: sandboxID,
                port: sandboxPort
            ),
            token: {
                guard let token = try await authentication.authenticationToken(serverURL: serverURL, refreshIfNeeded: true)
                else { throw ServerSessionControllerError.unauthenticated }
                return token.value
            },
            urlSession: .tuistShared,
            onNote: { Self.note($0) }
        )
        forward.tunnel = forward.makeTunnel(
            SandboxPortForward.tunnelURL(
                serverURL: serverURL,
                accountHandle: accountHandle,
                sandboxID: sandboxID,
                port: sandboxPort
            )
        )
        let json = options.json
        let lifetime = watchLifetime(sandbox, keepAlive: keepAlive, accountHandle: accountHandle, serverURL: serverURL)
        defer { lifetime?.cancel() }
        try await forward.serveReverse(
            connectURL: { connection in
                SandboxPortForward.connectURL(
                    serverURL: serverURL,
                    accountHandle: accountHandle,
                    sandboxID: sandboxID,
                    port: sandboxPort,
                    connection: connection
                )
            },
            host: host,
            port: port,
            onListening: {
                let listening = SandboxReverseForwarding(port: sandboxPort, host: host, targetPort: port)
                if json {
                    try? Noora.current.json(listening)
                } else {
                    Noora.current.passthrough(
                        "Forwarding port \(sandboxPort) of sandbox \(sandboxID) to \(host):\(port). Press Ctrl-C to stop.\n"
                    )
                }
            }
        )
    }

    private struct SandboxReverseForwarding: Codable {
        let port: Int
        let host: String
        let targetPort: Int

        enum CodingKeys: String, CodingKey {
            case port, host
            case targetPort = "target_port"
        }
    }

    private struct SandboxPortForwarding: Codable {
        let localPort: Int
        let port: Int

        enum CodingKeys: String, CodingKey {
            case localPort = "local_port"
            case port
        }
    }

    private func copied(_ source: String, to path: String, options: SandboxOptions.Values) throws {
        if options.json {
            try Noora.current.json(SandboxCopied(path: path))
        } else {
            Noora.current.passthrough("Copied \(source) to \(path).\n")
        }
    }

    private struct SandboxCopied: Codable {
        let path: String
    }

    private func remote(_ options: SandboxOptions.Values, sandboxID: String) async throws -> SandboxRemote {
        let (accountHandle, serverURL) = try await resolve(options)
        var remote = SandboxRemote(
            accountHandle: accountHandle,
            serverURL: serverURL,
            sandboxID: sandboxID,
            sandboxesService: sandboxesService
        )
        remote.onWait = { Self.note($0) }
        return remote
    }

    /// When the sandbox's lifetime ends, it is paused and the forwarded application stops.
    /// Says so when forwarding starts and shortly before the end, or, with `keepAlive`, extends the sandbox shortly
    /// before each end for as long as this process forwards. Sandboxes without a lifetime need neither.
    private func watchLifetime(
        _ sandbox: ServerSandbox,
        keepAlive: Bool,
        accountHandle: String,
        serverURL: URL
    ) -> Task<Void, Never>? {
        guard var expiresAt = sandbox.expires_at else { return nil }
        let id = sandbox.id
        let service = sandboxesService
        Self.note(
            keepAlive
                ? "Extending sandbox \(id) before its lifetime ends, while this forward runs."
                : "Sandbox \(id) pauses when its lifetime ends at \(Formatters.formatDate(expiresAt)), which stops "
                + "the forwarded application. Pass --keep-alive to extend it while forwarding."
        )
        return Task {
            while !Task.isCancelled {
                let wait = SandboxLifetime.secondsBeforeActing(expiresAt: expiresAt, now: Date())
                if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
                if Task.isCancelled { return }
                do {
                    if keepAlive {
                        let extended = try await service.extendSandbox(
                            accountHandle: accountHandle, serverURL: serverURL, sandboxID: id, lifetimeSeconds: nil
                        )
                        guard let next = extended.expires_at, next > expiresAt else { return }
                        expiresAt = next
                        Self.note("Extended sandbox \(id) until \(Formatters.formatDate(next)).")
                    } else {
                        // Someone may have extended it, or a resume started a new lifetime, since forwarding began.
                        let current = try await service.getSandbox(
                            accountHandle: accountHandle, serverURL: serverURL, sandboxID: id
                        )
                        if let next = current.expires_at, next > expiresAt {
                            expiresAt = next
                            continue
                        }
                        // Already paused: the next connection resumes it with a new lifetime, so look again later.
                        if expiresAt <= Date() {
                            try? await Task.sleep(nanoseconds: 60_000_000_000)
                            continue
                        }
                        Self.note(
                            "Sandbox \(id) pauses at \(Formatters.formatDate(expiresAt)) when its lifetime ends, "
                                + "which stops the forwarded application. Run `tuist sandbox extend \(id)` to keep it running."
                        )
                        return
                    }
                } catch {
                    Self.note("Could not check sandbox \(id)'s lifetime: \(error.localizedDescription) Trying again in a minute.")
                    try? await Task.sleep(nanoseconds: 60_000_000_000)
                }
            }
        }
    }

    /// Progress notes go to stderr, so they never mix with a command's output on stdout.
    static func note(_ message: String) {
        FileHandle.standardError.write(Data("tuist: \(message)\n".utf8))
    }

    /// Runs `cancel` on SIGINT or SIGTERM until the returned interrupt is cancelled, then exits as the signal would have.
    /// A later call's `cancel` runs instead of an earlier one's while both are active.
    private static func onInterrupt(_ cancel: @escaping @Sendable () async -> Void) -> Interrupt {
        #if os(Windows)
            Interrupt.push {
                await cancel()
                ExitProcess(130)
            }
        #else
            Interrupt.push(cancel)
        #endif
    }

    /// The SIGINT and SIGTERM sources stay for the whole process: on Linux, libdispatch installs its signal handler
    /// only for the first source a signal gets, so a second `signal(_, SIG_IGN)` would leave the signal ignored, and
    /// `tuist exec` takes over interrupts once while it syncs and again while the command runs.
    final class Interrupt: @unchecked Sendable {
        private static let lock = NSLock()
        #if os(Windows)
            private static let handler: PHANDLER_ROUTINE = { event in
                guard event == CTRL_C_EVENT || event == CTRL_BREAK_EVENT,
                      let action = Interrupt.lock.withLock({ Interrupt.actions.last?.action }) else { return false }
                Task { await action() }
                return true
            }
        #else
            private static var sources: [any DispatchSourceSignal] = []
        #endif
        private static var actions: [Interrupt] = []

        private let action: @Sendable () async -> Void

        private init(_ action: @escaping @Sendable () async -> Void) {
            self.action = action
        }

        static func push(_ action: @escaping @Sendable () async -> Void) -> Interrupt {
            let interrupt = Interrupt(action)
            lock.withLock {
                #if os(Windows)
                    if actions.isEmpty { SetConsoleCtrlHandler(handler, true) }
                #else
                    if sources.isEmpty {
                        sources = [SIGINT, SIGTERM].map { signalNumber in
                            signal(signalNumber, SIG_IGN)
                            let source = DispatchSource.makeSignalSource(signal: signalNumber, queue: .global())
                            source.setEventHandler {
                                let action = lock.withLock { actions.last?.action }
                                Task {
                                    await action?()
                                    exit(128 + signalNumber)
                                }
                            }
                            source.resume()
                            return source
                        }
                    }
                #endif
                actions.append(interrupt)
            }
            return interrupt
        }

        func cancel() {
            Self.lock.withLock {
                Self.actions.removeAll { $0 === self }
                #if os(Windows)
                    if Self.actions.isEmpty { SetConsoleCtrlHandler(Self.handler, false) }
                #endif
            }
        }
    }

    func transition(_ transition: SandboxTransition, options: SandboxOptions.Values, sandboxID: String) async throws {
        let (accountHandle, serverURL) = try await resolve(options)
        let (message, done) = switch transition {
        case .pause: ("Pausing sandbox...", "Sandbox \(sandboxID) is paused")
        case .resume: ("Resuming sandbox...", "Resumed sandbox \(sandboxID)")
        case .archive: ("Queuing the archive...", "Archive queued")
        }
        let sandbox = try await step(message, done: done, options: options) { () async throws -> ServerSandbox in
            do {
                return try await sandboxesService.transitionSandbox(
                    transition,
                    accountHandle: accountHandle,
                    serverURL: serverURL,
                    sandboxID: sandboxID
                )
            } catch let SandboxesServiceError.refused(reason) where transition == .pause {
                // The server refuses to pause a paused sandbox, such as one it paused itself after it went idle, but
                // that sandbox is already where the caller wants it.
                guard let sandbox = try? await sandboxesService.getSandbox(
                    accountHandle: accountHandle,
                    serverURL: serverURL,
                    sandboxID: sandboxID
                ), sandbox.state == .paused else { throw SandboxesServiceError.refused(reason) }
                return sandbox
            }
        }
        guard options.json || transition == .archive else { return }
        try output(sandbox, options: options) { sandbox in
            "Archiving sandbox \(sandbox.id). It stays paused until its disks are uploaded, then shows as archived."
        }
    }

    func delete(options: SandboxOptions.Values, sandboxID: String) async throws {
        let (accountHandle, serverURL) = try await resolve(options)
        try await step("Deleting sandbox...", done: "Deleted sandbox \(sandboxID)", options: options) {
            try await sandboxesService.deleteSandbox(accountHandle: accountHandle, serverURL: serverURL, sandboxID: sandboxID)
        }
        if options.json {
            try Noora.current.json(SandboxDeleted(id: sandboxID, deleted: true))
        }
    }

    private struct SandboxDeleted: Codable {
        let id: String
        let deleted: Bool
    }

    func createPrebuild(
        options: SandboxOptions.Values,
        repository: String,
        platform: ServerPrebuildPlatform?,
        xcodeVersion: String?,
        osVersion: String? = nil,
        wait: Bool = false
    ) async throws {
        let (accountHandle, serverURL) = try await resolve(options)
        let build = try await prebuildsService.createPrebuild(
            accountHandle: accountHandle,
            serverURL: serverURL,
            repository: repository,
            platform: platform,
            xcodeVersion: xcodeVersion,
            osVersion: osVersion
        )
        guard wait else {
            try output(build, options: options) { build in
                "Started prebuild \(build.id) for \(repository). Follow it with `tuist sandbox prebuilds show \(build.id)`."
            }
            return
        }
        if !options.json {
            Noora.current.passthrough("Started prebuild \(build.id) for \(repository). Waiting for it to finish...\n")
        }
        let finished = try await followPrebuild(
            accountHandle: accountHandle,
            serverURL: serverURL,
            buildID: build.id,
            options: options
        )
        if options.json { try Noora.current.json(finished) }
        guard finished.state == "ready" else {
            throw SandboxCommandError.prebuildFailed(finished.id, finished.error_message ?? finished.state)
        }
        if !options.json {
            let snapshot = finished.snapshot_id.map { " (snapshot \($0))" } ?? ""
            Noora.current.passthrough("Prebuild \(finished.id) is ready\(snapshot).\n")
        }
    }

    /// Polls a build until it leaves `building`, printing the setup script's output as the server records it, so a CI
    /// job shows the prebuild's log and fails with it. The server keeps each stream's last MiB, so once that window
    /// moves, printing resumes after the last text already printed.
    private func followPrebuild(
        accountHandle: String,
        serverURL: URL,
        buildID: String,
        options: SandboxOptions.Values
    ) async throws -> ServerPrebuildDetails {
        var printed: [String: String] = [:]
        while true {
            let build = try await prebuildsService.getPrebuild(
                accountHandle: accountHandle,
                serverURL: serverURL,
                buildID: buildID
            )
            if !options.json {
                for (name, log) in [("stdout", build.stdout), ("stderr", build.stderr)] {
                    guard let log, !log.isEmpty else { continue }
                    let new = Self.unprinted(log, after: printed[name, default: ""])
                    if !new.isEmpty { Noora.current.passthrough("\(new)") }
                    printed[name] = log
                }
            }
            if build.state != "building" { return build }
            try await sleep(10)
        }
    }

    /// The part of `log` after what `previous` already showed.
    static func unprinted(_ log: String, after previous: String) -> String {
        if log.hasPrefix(previous) { return String(log.dropFirst(previous.count)) }
        let tail = String(previous.suffix(4096))
        if !tail.isEmpty, let range = log.range(of: tail, options: .backwards) { return String(log[range.upperBound...]) }
        return log
    }

    func listPrebuilds(options: SandboxOptions.Values, page: Int, pageSize: Int) async throws {
        let (accountHandle, serverURL) = try await resolve(options)
        let load = { (page: Int) in
            try await prebuildsService.listPrebuilds(
                accountHandle: accountHandle,
                serverURL: serverURL,
                page: page,
                pageSize: pageSize
            )
        }
        let response = try await load(page)
        if options.json {
            try Noora.current.json(response)
            return
        }
        guard !response.prebuilds.isEmpty else {
            Noora.current.passthrough("No prebuilds found on page \(page).\n")
            return
        }
        try await Noora.current.paginatedTable(
            headers: ["ID", "Repository", "Platform", "State", "Started", "Finished"],
            pageSize: pageSize,
            totalPages: response.pagination_metadata.total_pages,
            startPage: page - 1,
            loadPage: { pageIndex in
                let builds = pageIndex == page - 1 ? response.prebuilds : try await load(pageIndex + 1).prebuilds
                return builds.map(SandboxOutput.buildRow)
            }
        )
    }

    func showPrebuild(options: SandboxOptions.Values, buildID: String) async throws {
        let (accountHandle, serverURL) = try await resolve(options)
        let build = try await prebuildsService.getPrebuild(
            accountHandle: accountHandle,
            serverURL: serverURL,
            buildID: buildID
        )
        try output(build, options: options) { SandboxOutput.build($0) }
    }

    func createSnapshot(options: SandboxOptions.Values, sandboxID: String, name: String?, expiresInSeconds: Int?) async throws {
        let (accountHandle, serverURL) = try await resolve(options)
        let snapshot = try await step("Saving the sandbox's disks...", done: "Snapshot saved", options: options) {
            try await snapshotsService.createSnapshot(
                accountHandle: accountHandle,
                serverURL: serverURL,
                sandboxID: sandboxID,
                name: name,
                expiresInSeconds: expiresInSeconds
            )
        }
        try output(snapshot, options: options) { snapshot in
            SandboxOutput.snapshot(snapshot) + "\n\nCreate a sandbox from it with `tuist sandbox create --snapshot \(snapshot.id)`."
        }
    }

    func listSnapshots(options: SandboxOptions.Values, page: Int, pageSize: Int) async throws {
        let (accountHandle, serverURL) = try await resolve(options)
        let load = { (page: Int) in
            try await snapshotsService.listSnapshots(
                accountHandle: accountHandle,
                serverURL: serverURL,
                page: page,
                pageSize: pageSize
            )
        }
        let response = try await load(page)
        if options.json {
            try Noora.current.json(response)
            return
        }
        guard !response.snapshots.isEmpty else {
            Noora.current.passthrough("No snapshots found on page \(page).\n")
            return
        }
        try await Noora.current.paginatedTable(
            headers: ["ID", "Name", "Platform", "Status", "Sandbox", "Created", "Expires"],
            pageSize: pageSize,
            totalPages: response.pagination_metadata.total_pages,
            startPage: page - 1,
            loadPage: { pageIndex in
                let snapshots = pageIndex == page - 1 ? response.snapshots : try await load(pageIndex + 1).snapshots
                return snapshots.map(SandboxOutput.snapshotRow)
            }
        )
    }

    func showSnapshot(options: SandboxOptions.Values, snapshotID: String) async throws {
        let (accountHandle, serverURL) = try await resolve(options)
        let snapshot = try await snapshotsService.getSnapshot(
            accountHandle: accountHandle,
            serverURL: serverURL,
            snapshotID: snapshotID
        )
        try output(snapshot, options: options) { SandboxOutput.snapshot($0) }
    }

    func deleteSnapshot(options: SandboxOptions.Values, snapshotID: String) async throws {
        let (accountHandle, serverURL) = try await resolve(options)
        try await step("Deleting snapshot...", done: "Deleted snapshot \(snapshotID)", options: options) {
            try await snapshotsService.deleteSnapshot(
                accountHandle: accountHandle,
                serverURL: serverURL,
                snapshotID: snapshotID
            )
        }
        if options.json {
            try Noora.current.json(SandboxDeleted(id: snapshotID, deleted: true))
        }
    }

    /// A spinner while the server works, which can take a while when it boots, restores or waits for a node.
    /// JSON output skips it so scripts read only the response.
    func step<Value>(
        _ message: String,
        done: String,
        options: SandboxOptions.Values,
        show: Bool = true,
        _ work: @escaping () async throws -> Value
    ) async throws -> Value {
        guard show, !options.json else { return try await work() }
        return try await Noora.current.progressStep(
            message: message,
            successMessage: done,
            errorMessage: nil,
            showSpinner: true
        ) { _ in try await work() }
    }

    func output<Value: Codable>(
        _ value: Value,
        options: SandboxOptions.Values,
        human: (Value) -> String
    ) throws {
        if options.json {
            try Noora.current.json(value)
        } else {
            Noora.current.passthrough("\(human(value))\n")
        }
    }

    /// The account from `--account`, falling back to the account in the project's full handle, and the server URL
    /// from the project's configuration.
    func resolve(_ options: SandboxOptions.Values) async throws -> (String, URL) {
        let directory = try await Environment.current.pathRelativeToWorkingDirectory(options.path)
        let config = try await configLoader.loadConfig(path: directory)
        guard let accountHandle = try options.account
            ?? config.fullHandle.map({ try fullHandleService.parse($0).accountHandle }),
            !accountHandle.isEmpty
        else {
            throw SandboxCommandError.missingAccount
        }
        return (accountHandle, try serverEnvironmentService.url(configServerURL: config.url))
    }
}

/// When a forward acts on the sandbox's lifetime: ten minutes before it ends, or halfway through what is left when
/// that is shorter, so a five-minute lifetime is extended every two and a half minutes rather than continuously.
enum SandboxLifetime {
    static let lead: TimeInterval = 600

    static func secondsBeforeActing(expiresAt: Date, now: Date) -> TimeInterval {
        let remaining = expiresAt.timeIntervalSince(now)
        guard remaining > 0 else { return 0 }
        return remaining - min(lead, remaining / 2)
    }
}
