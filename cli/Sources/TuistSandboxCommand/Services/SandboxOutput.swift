import Foundation
import Noora
import TuistNooraExtension
import TuistServer

enum SandboxOutput {
    static func row(_ sandbox: SandboxesPage.sandboxesPayloadPayload) -> [String] {
        [
            sandbox.id, status(sandbox.status, state: sandbox.state.rawValue), platform(sandbox.platform?.rawValue),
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
        if let lifetime = sandbox.lifetime_seconds {
            let expiry = sandbox.expires_at.map { ", expires \(Formatters.formatDate($0))" } ?? ""
            lines.append("Lifetime: \(minutes(lifetime))\(expiry)")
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
