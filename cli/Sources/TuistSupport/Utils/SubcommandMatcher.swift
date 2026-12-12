import Foundation

public struct SubcommandNode: Sendable, Equatable {
    public let name: String
    public let isDisplayed: Bool
    public let hasDefaultSubcommand: Bool
    public let acceptsPositionalArguments: Bool
    public let subcommands: [SubcommandNode]

    public init(
        name: String,
        isDisplayed: Bool = true,
        hasDefaultSubcommand: Bool = false,
        acceptsPositionalArguments: Bool = false,
        subcommands: [SubcommandNode] = []
    ) {
        self.name = name
        self.isDisplayed = isDisplayed
        self.hasDefaultSubcommand = hasDefaultSubcommand
        self.acceptsPositionalArguments = acceptsPositionalArguments
        self.subcommands = subcommands
    }
}

public struct UnknownSubcommandMatch: Sendable, Equatable {
    public let unknownSubcommand: String
    public let commandPath: [String]
    public let suggestions: [String]

    public var formattedMessage: String {
        let parent = commandPath.joined(separator: " ")
        var lines = ["Error: Unknown command '\(unknownSubcommand)' for '\(parent)'."]
        if suggestions.count == 1, let suggestion = suggestions.first {
            lines.append("Did you mean '\(suggestion)'?")
        } else if suggestions.count > 1 {
            let formatted = suggestions.map { "'\($0)'" }.joined(separator: ", ")
            lines.append("Did you mean one of: \(formatted)?")
        }
        lines.append("Run '\(parent) --help' to see available commands.")
        return lines.joined(separator: "\n")
    }
}

public enum SubcommandMatcher {
    public static func match(
        arguments: [String],
        root: SubcommandNode
    ) -> UnknownSubcommandMatch? {
        if arguments.first == "help" {
            return nil
        }

        var current = root
        var commandPath = [root.name]

        for argument in arguments {
            if argument.hasPrefix("-") {
                return nil
            }
            guard !current.subcommands.isEmpty else {
                return nil
            }
            if let matched = current.subcommands.first(where: { $0.name == argument }) {
                current = matched
                commandPath.append(matched.name)
                continue
            }
            if current.hasDefaultSubcommand || current.acceptsPositionalArguments {
                return nil
            }
            let candidates = current.subcommands
                .filter(\.isDisplayed)
                .map(\.name)
            return UnknownSubcommandMatch(
                unknownSubcommand: argument,
                commandPath: commandPath,
                suggestions: suggest(for: argument, candidates: candidates)
            )
        }

        return nil
    }

    private struct ScoredCandidate {
        let name: String
        let distance: Int
        let isPrefix: Bool
    }

    static func suggest(for input: String, candidates: [String]) -> [String] {
        let normalizedInput = input.lowercased()
        guard !normalizedInput.isEmpty else { return [] }

        let maxDistance = normalizedInput.count <= 2 ? 1 : min(3, max(2, normalizedInput.count / 2))

        let scored: [ScoredCandidate] = candidates.compactMap { candidate in
            let normalizedCandidate = candidate.lowercased()
            let distance = damerauLevenshteinDistance(normalizedInput, normalizedCandidate)
            let isPrefix = normalizedInput.count >= 2 && normalizedCandidate.hasPrefix(normalizedInput)
            guard distance <= maxDistance || isPrefix else { return nil }
            return ScoredCandidate(name: candidate, distance: distance, isPrefix: isPrefix)
        }

        guard !scored.isEmpty else { return [] }

        let sorted = scored.sorted { lhs, rhs in
            if lhs.distance != rhs.distance {
                return lhs.distance < rhs.distance
            }
            if lhs.isPrefix != rhs.isPrefix {
                return lhs.isPrefix && !rhs.isPrefix
            }
            return lhs.name < rhs.name
        }

        if let bestDistance = sorted.first?.distance, bestDistance <= 1 {
            return Array(sorted.filter { $0.distance <= 1 }.prefix(3).map(\.name))
        }

        return Array(sorted.prefix(3).map(\.name))
    }

    static func damerauLevenshteinDistance(_ lhs: String, _ rhs: String) -> Int {
        let a = Array(lhs)
        let b = Array(rhs)
        let m = a.count
        let n = b.count
        if m == 0 { return n }
        if n == 0 { return m }

        var dp = Array(repeating: Array(repeating: 0, count: n + 1), count: m + 1)
        for i in 0 ... m {
            dp[i][0] = i
        }
        for j in 0 ... n {
            dp[0][j] = j
        }

        for i in 1 ... m {
            for j in 1 ... n {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                var value = min(
                    dp[i - 1][j] + 1,
                    dp[i][j - 1] + 1,
                    dp[i - 1][j - 1] + cost
                )
                if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1] {
                    value = min(value, dp[i - 2][j - 2] + 1)
                }
                dp[i][j] = value
            }
        }

        return dp[m][n]
    }
}
