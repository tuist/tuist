import Foundation
import Noora
import TuistNooraExtension
import TuistServer

enum SandboxOutput {
    static func row(_ sandbox: SandboxesPage.sandboxesPayloadPayload) -> [String] {
        [
            sandbox.id, sandbox.name ?? "-", status(sandbox.status, state: sandbox.state.rawValue),
            platform(sandbox.platform?.rawValue),
            String(sandbox.vcpus),
            megabytes(sandbox.memory_mb),
            sandbox.last_active_at.map(Formatters.formatDate) ?? "Never",
            sandbox.expires_at.map(Formatters.formatDate) ?? "-",
        ]
    }

    static func details(_ sandbox: ServerSandbox) -> String {
        var lines = [
            "Sandbox".bold(),
            "ID: \(sandbox.id)",
            "Status: \(status(sandbox.status, state: sandbox.state.rawValue))",
            "Platform: \(platform(sandbox.platform?.rawValue))",
            "vCPUs: \(sandbox.vcpus)",
            "Memory: \(megabytes(sandbox.memory_mb))",
            "Disk: \(sandbox.workspace_gb) GB",
            "Created: \(Formatters.formatDate(sandbox.inserted_at))",
            "Last active: \(sandbox.last_active_at.map(Formatters.formatDate) ?? "Never")",
        ]
        if let guaranteed = sandbox.guaranteed_vcpus { lines.insert("Guaranteed: \(guaranteed.formatted()) vCPUs", at: 5) }
        if let name = sandbox.name { lines.insert("Name: \(name)", at: 2) }
        if let labels = sandbox.labels?.additionalProperties, !labels.isEmpty {
            lines.append("Labels: \(SandboxLabels.format(labels))")
        }
        if let egress = sandbox.egress {
            let allowed = (egress.cidrs ?? []) + (egress.domains ?? [])
            lines.append("Egress: \(allowed.isEmpty ? "no internet" : allowed.joined(separator: ", ")) (and Tuist)")
        }
        if let lifetime = sandbox.lifetime_seconds {
            let expiry = sandbox.expires_at.map { ", expires \(Formatters.formatDate($0))" } ?? ""
            lines.append("Lifetime: \(minutes(lifetime))\(expiry)")
        }
        if sandbox.persistent == true {
            let retention = sandbox.retention_days.map { ", deleted after \($0) days asleep" } ?? ", never expires"
            lines.append("Persistent: sleeps when idle\(retention)")
        }
        if let pausedAt = sandbox.paused_at { lines.append("Paused: \(Formatters.formatDate(pausedAt))") }
        if let archivedAt = sandbox.archived_at {
            let size = sandbox.archive_bytes.map { " (\(Formatters.formatBytes($0)))" } ?? ""
            lines.append("Archived: \(Formatters.formatDate(archivedAt))\(size)")
        }
        if let error = sandbox.error_message { lines.append("Error: \(error)") }
        return lines.joined(separator: "\n")
    }

    static func analytics(_ analytics: SandboxAnalytics) -> String {
        let concurrency = analytics.concurrency
        let peak = (
            vcpus: concurrency.points.map(\.vcpus).max() ?? 0,
            memory: concurrency.points.map(\.memory_gb).max() ?? 0
        )
        return [
            "Sandbox analytics".bold(),
            "Period: \(Formatters.formatDate(analytics.period.start)) – \(Formatters.formatDate(analytics.period.end))",
            "vCPU-hours: \(String(format: "%.1f", analytics.vcpu_hours))",
            "Sandboxes created: \(analytics.created.count) (\(trend(analytics.created.trend)))",
            "Session duration: \(duration(analytics.session_duration.count, analytics.session_duration.p50_ms, analytics.session_duration.p90_ms))",
            "Setup: \(duration(analytics.setup.count, analytics.setup.p50_ms, analytics.setup.p90_ms))",
            "Time to start: \(duration(analytics.time_to_start.count, analytics.time_to_start.p50_ms, analytics.time_to_start.p90_ms))",
            "Peak vCPUs: \(peak.vcpus) of \(concurrency.limits.vcpus) (\(concurrency.in_use.vcpus) in use now)",
            "Peak memory: \(gigabytes(peak.memory)) of \(gigabytes(concurrency.limits.memory_gb)) (\(gigabytes(concurrency.in_use.memory_gb)) in use now)",
        ].joined(separator: "\n")
    }

    /// A receipt in the dashboard's words: each platform, and each kind of simulator, that ran with its quantity and
    /// rate, the credits taken off its value, what is billed, and the pace sentence.
    static func usage(_ usage: SandboxUsage, account: String) -> String {
        let money = { (cents: Int) -> String in
            let amount = String(format: "%.2f", Double(abs(cents)) / 100)
            let value = usage.currency == "USD" ? "$\(amount)" : "\(amount) \(usage.currency)"
            return cents < 0 ? "−\(value)" : value
        }
        let (macos, linux, simulators) = (usage.macos, usage.linux, usage.simulators)
        let perMinute = { (minutes: Int) in "\(minutes.formatted()) min × \(money(Int(simulators.cents_per_minute)))/min" }
        let platforms = [
            macos.value_cents > 0
                ? ("macOS", "\(macos.minutes.formatted()) min × \(money(Int(macos.cents_per_minute)))/min", macos.value_cents) :
                nil,
            linux.value_cents > 0
                ? (
                    "Linux",
                    "\(String(format: "%.1f", linux.vcpu_hours)) vCPU-h, \(String(format: "%.1f", linux.memory_gib_hours)) GiB-h",
                    linux.value_cents
                ) : nil,
            simulators.ios.value_cents > 0 ? ("iOS", perMinute(simulators.ios.minutes), simulators.ios.value_cents) : nil,
            simulators.android.value_cents > 0
                ? ("Android", perMinute(simulators.android.minutes), simulators.android.value_cents) : nil,
        ].compactMap { $0 }
        let credits = [
            ("Early access", macos.early_access_credit_cents + linux.early_access_credit_cents),
            (
                "Covered by your trial",
                macos.trial_credit_cents + linux.trial_credit_cents + simulators.ios.trial_credit_cents
                    + simulators.android.trial_credit_cents
            ),
            (
                "Free runner minutes",
                macos.free_minutes_credit_cents + linux.free_minutes_credit_cents + simulators.ios.free_minutes_credit_cents
                    + simulators.android.free_minutes_credit_cents
            ),
        ].filter { $0.1 > 0 }.map { ($0.0, -$0.1) }
        let summary = [("Usage value", usage.value_cents)] + credits

        let width = 48
        let row = { (label: String, detail: String, amount: String) -> String in
            let left = detail.isEmpty ? label : label.padding(toLength: 9, withPad: " ", startingAt: 0) + detail
            return "  " + left + String(repeating: " ", count: max(1, width - 2 - left.count - amount.count)) + amount
        }

        var lines = ["\("Sandbox usage".bold()) · \(account)", "  \(period(usage.period.start, usage.period.end))", ""]
        guard !platforms.isEmpty else {
            return (lines + ["  No sandbox or simulator usage this period."]).joined(separator: "\n")
        }
        lines += platforms.map { row($0.0, $0.1, money($0.2)) }
        lines.append("  " + String(repeating: "─", count: width - 2))
        lines += summary.map { row($0.0, "", money($0.1)) }
        lines.append(row("Billed this period", "", money(usage.billed_cents)).bold())
        if let pace = pace(macos) { lines += ["", "  \(pace)"] }
        return lines.joined(separator: "\n")
    }

    /// The dashboard's pace sentence for Macs, which only reads as minutes.
    private static func pace(_ macos: SandboxUsage.macosPayload) -> String? {
        let previous = macos.previous_period_minutes
        guard let projected = macos.projected_minutes else {
            return previous > 0 ? "Last period came to \(previous.formatted()) minutes." : nil
        }
        let pace = "On track for about \(projected.formatted()) minutes this period."
        if previous > 0 { return "\(pace) Last period came to \(previous.formatted())." }
        return macos.minutes > 0 ? "\(pace) Nothing ran last period." : pace
    }

    /// `2026-12-01` to `2027-01-01` as `Dec 1 – Dec 31, 2026`: the period's end is the day after its last.
    private static func period(_ start: String, _ end: String) -> String {
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.timeZone = TimeZone(identifier: "UTC")
        parser.dateFormat = "yyyy-MM-dd"
        guard let first = parser.date(from: start), let after = parser.date(from: end) else { return "\(start) – \(end)" }
        let last = after.addingTimeInterval(-86400)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "MMM d"
        let year = DateFormatter()
        year.locale = formatter.locale
        year.timeZone = formatter.timeZone
        year.dateFormat = "MMM d, yyyy"
        return "\(formatter.string(from: first)) – \(year.string(from: last))"
    }

    static func settings(_ settings: ServerSandboxSettings) -> String {
        let limit = settings.running_sandboxes_per_member.map(String.init) ?? "not set"
        var lines = [
            "Sandbox settings".bold(),
            "Limit running sandboxes per member: \(settings.member_limit_enabled ? "on" : "off")",
            "Running sandboxes per member: \(limit)",
        ]
        // Servers that predate the setting don't send it.
        if let creatorOnly = settings.creator_only_access {
            lines.append("Limit sandbox access to their creator: \(creatorOnly ? "on" : "off")")
        }
        return lines.joined(separator: "\n")
    }

    static func buildRow(_ build: PrebuildsPage.prebuildsPayloadPayload) -> [String] {
        [
            build.id, build.repository ?? "-", platform(build.platform), build.state.capitalized,
            build.started_at.map(Formatters.formatDate) ?? "-", build.finished_at.map(Formatters.formatDate) ?? "-",
        ]
    }

    /// The build's details, then its setup script's output, which the server keeps up to its last MiB of each stream.
    static func build(_ build: ServerPrebuildDetails) -> String {
        var lines = [
            "Prebuild".bold(),
            "ID: \(build.id)",
            "Repository: \(build.repository ?? "-")",
            "Platform: \(platform(build.platform))",
            "State: \(build.state.capitalized)",
        ]
        if let template = build.template { lines.append("Template: \(template)") }
        if let startedAt = build.started_at { lines.append("Started: \(Formatters.formatDate(startedAt))") }
        if let finishedAt = build.finished_at { lines.append("Finished: \(Formatters.formatDate(finishedAt))") }
        if let snapshotID = build.snapshot_id { lines.append("Snapshot: \(snapshotID)") }
        if let error = build.error_message { lines.append("Error: \(error)") }
        guard build.logs_available else {
            lines.append("Output: not available")
            return lines.joined(separator: "\n")
        }
        let truncated = build.logs_truncated ? " (truncated to the last MiB)" : ""
        for (name, log) in [("stdout", build.stdout), ("stderr", build.stderr)] {
            guard let log, !log.isEmpty else { continue }
            lines.append("")
            lines.append("\(name)\(truncated):".bold())
            lines.append(log.trimmingCharacters(in: .newlines))
        }
        return lines.joined(separator: "\n")
    }

    static func snapshotRow(_ snapshot: SandboxSnapshotsPage.snapshotsPayloadPayload) -> [String] {
        [
            snapshot.id, snapshot.name ?? "-", platform(snapshot.platform.rawValue), snapshot.status.capitalized,
            snapshot.sandbox_id ?? "-", Formatters.formatDate(snapshot.created_at), Formatters.formatDate(snapshot.expires_at),
        ]
    }

    static func snapshot(_ snapshot: ServerSandboxSnapshot) -> String {
        var lines = [
            "Snapshot".bold(),
            "ID: \(snapshot.id)",
            "Name: \(snapshot.name ?? "-")",
            "Platform: \(platform(snapshot.platform.rawValue))",
            "Status: \(snapshot.status.capitalized)",
            "Template: \(snapshot.template)",
            "Workspace: \(snapshot.workspace_gb) GB",
            "Sandbox: \(snapshot.sandbox_id ?? "deleted")",
        ]
        if let size = snapshot.size_bytes {
            lines.append("Size: \(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))")
        }
        lines.append("Created: \(Formatters.formatDate(snapshot.created_at))")
        lines.append("Expires: \(Formatters.formatDate(snapshot.expires_at))")
        return lines.joined(separator: "\n")
    }

    /// The status the dashboard shows, which servers before it was added do not send.
    static func status(_ status: String?, state: String) -> String {
        (status ?? state).capitalized
    }

    /// Servers before macOS sandboxes do not send a platform; their sandboxes are all Linux.
    private static func platform(_ platform: String?) -> String {
        platform == "darwin" ? "macOS" : "Linux"
    }

    private static func megabytes(_ value: Int) -> String {
        value % 1024 == 0 ? "\(value / 1024) GB" : "\(value) MB"
    }

    private static func gigabytes(_ value: Double) -> String {
        String(format: value.rounded() == value ? "%.0f GB" : "%.1f GB", value)
    }

    private static func duration(_ count: Int, _ p50: Int, _ p90: Int) -> String {
        guard count > 0 else { return "None in this period" }
        return "p50 \(milliseconds(p50)), p90 \(milliseconds(p90)) across \(count)"
    }

    /// Sessions run for hours, so durations past a minute read as "1h 1m" or "3m 40s" rather than raw seconds.
    private static func milliseconds(_ value: Int) -> String {
        let seconds = value / 1000
        guard seconds >= 60 else { return Formatters.formatDuration(value) }
        let (hours, minutes) = (seconds / 3600, seconds % 3600 / 60)
        return hours > 0 ? "\(hours)h \(minutes)m" : "\(minutes)m \(seconds % 60)s"
    }

    /// Lifetimes are whole minutes from the CLI, so "2h" or "1h 30m" rather than seconds.
    private static func minutes(_ seconds: Int) -> String {
        let (hours, minutes) = (seconds / 3600, seconds % 3600 / 60)
        return switch (hours, minutes) {
        case (0, _): "\(minutes)m"
        case (_, 0): "\(hours)h"
        default: "\(hours)h \(minutes)m"
        }
    }

    private static func trend(_ value: Double) -> String {
        String(format: "%+.1f%% against the previous period", value)
    }
}
