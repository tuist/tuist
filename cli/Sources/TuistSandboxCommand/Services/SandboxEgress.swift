import Foundation
import TuistNooraExtension
import TuistServer

/// Turns the CLI's egress flags into the policy the sandbox API takes, and prints a sandbox's traffic.
enum SandboxEgress {
    /// No flag returns `nil`, which leaves the choice to the server. Addresses and CIDRs go to `cidrs`, names to
    /// `domains`; the server validates both. `observe` only logs what the list would refuse.
    static func policy(allow: [String], noInternet: Bool, observe: Bool) -> ServerSandboxEgress? {
        guard noInternet || observe || !allow.isEmpty else { return nil }
        let (cidrs, domains) = allow.reduce(into: ([String](), [String]())) { result, entry in
            if isIPv4OrCIDR(entry) { result.0.append(entry) } else { result.1.append(entry) }
        }
        return ServerSandboxEgress(cidrs: cidrs, domains: domains, mode: observe ? .observe : nil)
    }

    static func isIPv4OrCIDR(_ entry: String) -> Bool {
        let parts = entry.split(separator: "/", omittingEmptySubsequences: false)
        guard (1 ... 2).contains(parts.count) else { return false }
        let octets = parts[0].split(separator: ".", omittingEmptySubsequences: false)
        return octets.count == 4 && octets.allSatisfy { UInt8($0) != nil }
    }

    /// One line for a policy, such as `api.github.com, 203.0.113.0/24 (and Tuist), observing`.
    static func describe(cidrs: [String]?, domains: [String]?, observing: Bool) -> String {
        let allowed = (cidrs ?? []) + (domains ?? [])
        let list = "\(allowed.isEmpty ? "no internet" : allowed.joined(separator: ", ")) (and Tuist)"
        return observing ? "\(list), observing: nothing is blocked" : list
    }

    /// One line for a named policy, such as `ci-github (default): api.github.com (and Tuist)`.
    static func policyLine(_ policy: ServerSandboxEgressPolicy) -> String {
        let rules = describe(
            cidrs: policy.egress.cidrs,
            domains: policy.egress.domains,
            observing: policy.egress.mode == .observe
        )
        return "\(policy.name)\(policy._default ? " (default)" : ""): \(rules)"
    }

    /// The log as tab-separated rows, `NEW` marking destinations no sandbox in the account reached before this one was
    /// created, under a line naming them. `onlyNew` keeps only those rows.
    static func log(_ log: ServerSandboxEgressLog, sandboxID: String, onlyNew: Bool = false) -> String {
        let records = onlyNew ? log.records.filter { $0.new == true } : log.records
        guard !records.isEmpty else {
            if onlyNew {
                return log.records.contains(where: { $0.new == nil })
                    ? "Not enough history yet: new destinations show once the account's log goes back a week."
                    : "No new destinations since \(Formatters.formatDate(log.since))."
            }
            return "No traffic since \(Formatters.formatDate(log.since)). " +
                "Lookups and connections show up about 15 seconds after they happen."
        }
        var lines: [String] = []
        if !log.new_destinations.isEmpty {
            let count = log.new_destinations.count
            lines += [
                "\(count) new destination\(count == 1 ? "" : "s") no sandbox in this account reached before: " +
                    log.new_destinations.joined(separator: ", "),
                "",
            ]
        }
        lines += records.map { record -> String in
            let destination: String
            switch record.kind {
            case .dns: destination = record.host ?? "-"
            case .connection:
                let address = [record.addr, record.port.map(String.init)].compactMap { $0 }.joined(separator: ":")
                destination = record.host.map { "\($0) (\(address))" } ?? address
            }
            let verdict = record.verdict == .observed ? "would block" : record.verdict.rawValue
            let kind = record.kind == .dns ? "lookup" : (record._protocol ?? "connection")
            return [
                record.new == true ? "NEW" : "",
                destination,
                kind,
                verdict,
                String(record.count),
                Formatters.formatDate(record.last_seen),
            ]
            .joined(separator: "\t")
        }
        if let suggested = log.suggested_egress {
            let flags = ((suggested.cidrs ?? []) + (suggested.domains ?? [])).map { "--allow \($0)" }
            let policy = flags.isEmpty ? "--no-internet" : flags.joined(separator: " ")
            lines += ["", "To enforce what it reached:", "  tuist sandbox egress set \(sandboxID) \(policy)"]
        }
        return lines.joined(separator: "\n")
    }
}
