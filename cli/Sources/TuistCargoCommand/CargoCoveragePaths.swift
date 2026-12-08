import Foundation

/// The part of the repository a Cargo project's coverage and coverage-based test selection act on: the
/// configuration's `[test_insights.coverage] paths`, globs written relative to the workspace root as `tracked_files`
/// are (a `!` pattern excludes), sent repository-relative on the test report's `coverage` block and on the runs
/// request. With at least one include, the `src` directories of the workspace's path dependencies inside the
/// repository that aren't workspace members are added, since the tests run their code; members are the project the
/// patterns scope. Without patterns the whole repository counts, as the server reads no `paths`.
enum CargoCoveragePaths {
    /// The paths to send, repository-relative. `metadata` is `cargo metadata --no-deps`, whose members list their
    /// path dependencies' directories.
    static func resolve(_ configured: [String], metadata: [String: Any]?, workspace: String, repository: String) -> [String] {
        let patterns = configured.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !["", "!"].contains($0) }
        let resolved = CargoTestImpact.repositoryRelative(patterns, workspace: workspace, repository: repository)
        guard resolved.contains(where: { !$0.hasPrefix("!") }) else { return resolved }
        let packages = metadata?["packages"] as? [[String: Any]] ?? []
        let members = Set(packages
            .compactMap { ($0["manifest_path"] as? String).map { ($0 as NSString).deletingLastPathComponent } })
        let dependencies = packages.flatMap { $0["dependencies"] as? [[String: Any]] ?? [] }
            .compactMap { $0["path"] as? String }
            .filter { !members.contains($0) }
            .map { ($0 as NSString).appendingPathComponent("src/**") }
        var seen = Set<String>()
        return (resolved + CargoTestImpact.repositoryRelative(dependencies, workspace: workspace, repository: repository))
            .filter { seen.insert($0).inserted }
    }

    /// Whether a repository-relative path is in the paths, with the server's glob rules (`Tuist.Tests.Coverage.Scope`):
    /// `*` and `?` stay within a segment, `**` spans segments, `[...]` is a class, and excludes win.
    struct Scope {
        private let include: NSRegularExpression?
        private let exclude: NSRegularExpression?

        /// Nil for the whole repository.
        init?(_ paths: [String]) {
            let excludes = paths.filter { $0.hasPrefix("!") }.map { String($0.dropFirst()) }
            let includes = paths.filter { !$0.hasPrefix("!") }
            guard !includes.isEmpty || !excludes.isEmpty else { return nil }
            include = Self.regex(includes)
            exclude = Self.regex(excludes)
        }

        func contains(_ path: String) -> Bool {
            !Self.matches(exclude, path) && (include == nil || Self.matches(include, path))
        }

        private static func matches(_ regex: NSRegularExpression?, _ path: String) -> Bool {
            guard let regex else { return false }
            return regex.firstMatch(in: path, range: NSRange(path.startIndex..., in: path)) != nil
        }

        private static func regex(_ globs: [String]) -> NSRegularExpression? {
            guard !globs.isEmpty else { return nil }
            return try? NSRegularExpression(pattern: "^(?:" + globs.map(translate).joined(separator: "|") + ")$")
        }

        /// One glob as a regular expression, as the server translates it.
        static func translate(_ glob: String) -> String {
            var result = ""
            var rest = Substring(glob)
            var segmentStart = true
            while let first = rest.first {
                if segmentStart, rest.hasPrefix("**/") {
                    result += "(?:.*/)?"; rest = rest.dropFirst(3)
                } else if segmentStart, rest == "**" {
                    result += ".*"; rest = rest.dropFirst(2)
                } else if rest.hasPrefix("**") {
                    result += "[^/]*"; rest = rest.dropFirst(2); segmentStart = false
                } else if first == "*" {
                    result += "[^/]*"; rest = rest.dropFirst(); segmentStart = false
                } else if first == "?" {
                    result += "[^/]"; rest = rest.dropFirst(); segmentStart = false
                } else if first == "/" {
                    result += "/"; rest = rest.dropFirst(); segmentStart = true
                } else if first == "\\", let escaped = rest.dropFirst().first {
                    result += NSRegularExpression.escapedPattern(for: String(escaped)); rest = rest.dropFirst(2)
                    segmentStart = false
                } else if first == "[", let close = rest.dropFirst().firstIndex(of: "]"),
                          close > rest.index(after: rest.startIndex)
                {
                    var members = rest[rest.index(after: rest.startIndex) ..< close]
                    var negated = false
                    if members.first == "!" || members.first == "^" { negated = true; members = members.dropFirst() }
                    let escaped = members.map { ["\\", "[", "^"].contains($0) ? "\\\($0)" : String($0) }.joined()
                    result += "[" + (negated ? "^" : "") + escaped + "]"
                    rest = rest[rest.index(after: close)...]; segmentStart = false
                } else {
                    result += NSRegularExpression.escapedPattern(for: String(first)); rest = rest.dropFirst()
                    segmentStart = false
                }
            }
            return result
        }
    }
}
