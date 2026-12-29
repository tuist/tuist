import Foundation
import Path
import XcodeGraph

/// The coverage paths a run sends with its coverage and its coverage-based test selection request:
/// `Tuist.swift`'s `testInsights.coverage.paths`, made repository-relative, plus the directories of the
/// local Swift packages the graph builds from inside the repository, whose code the tests run. The
/// packages are added only when at least one include is set: with excludes alone, everything not
/// excluded is in scope already. Empty when the project configured none, which is the whole repository.
///
/// Globs follow the server's rules (`Tuist.Tests.Coverage.Scope`): `*` and `?` stay within a
/// directory, `**/` matches any number of directories, `[...]` is a character class, and a `!`
/// pattern excludes. Excludes win.
struct CoveragePaths: Equatable {
    let patterns: [String]

    init(patterns: [String]) {
        self.patterns = patterns
    }

    /// - Parameters:
    ///   - configured: The configured patterns, absolute (`TuistConfig.Tuist.TestInsights.Coverage.paths`).
    ///   - packageDirectories: The local Swift packages' directories (`localPackageDirectories(graph:)`).
    ///   - repository: The repository's top level.
    init(configured: [String], packageDirectories: [AbsolutePath], repository: AbsolutePath) {
        let configured = TestImpactSelector.repositoryRelative(configured, repository: repository)
        guard configured.contains(where: { !$0.hasPrefix("!") }) else {
            patterns = configured
            return
        }
        let packages = TestImpactSelector.repositoryRelative(
            packageDirectories.map { $0.pathString + "/**" },
            repository: repository
        )
        var seen = Set<String>()
        patterns = (configured + packages).filter { seen.insert($0).inserted }
    }

    var isEmpty: Bool { patterns.isEmpty }

    /// Whether a repository-relative path is in scope.
    func contains(_ path: String) -> Bool {
        matcher.contains(path)
    }

    private var matcher: Matcher { Matcher(patterns) }

    /// A compiled scope, for matching many paths.
    struct Matcher {
        private let include: NSRegularExpression?
        private let exclude: NSRegularExpression?
        private let everything: Bool

        init(_ patterns: [String]) {
            let trimmed = patterns.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && $0 != "!" }
            let excludes = trimmed.filter { $0.hasPrefix("!") }.map { String($0.dropFirst()) }
            let includes = trimmed.filter { !$0.hasPrefix("!") }
            everything = trimmed.isEmpty
            include = Self.regex(includes)
            exclude = Self.regex(excludes)
        }

        func contains(_ path: String) -> Bool {
            guard !everything else { return true }
            let range = NSRange(path.startIndex..., in: path)
            if let exclude, exclude.firstMatch(in: path, range: range) != nil { return false }
            guard let include else { return true }
            return include.firstMatch(in: path, range: range) != nil
        }

        private static func regex(_ globs: [String]) -> NSRegularExpression? {
            guard !globs.isEmpty else { return nil }
            return try? NSRegularExpression(pattern: "^(?:" + globs.map(translate).joined(separator: "|") + ")$")
        }

        /// The server's translation (`Tuist.Tests.Coverage.ExcludedPaths`), so both sides scope alike.
        static func translate(_ glob: String) -> String {
            var result = ""
            var characters = Array(glob)[...]
            var atSegmentStart = true
            while let character = characters.first {
                if atSegmentStart, characters.starts(with: "**/") {
                    result += "(?:.*/)?"
                    characters = characters.dropFirst(3)
                    continue
                }
                if characters.starts(with: "**") {
                    result += atSegmentStart && characters.count == 2 ? ".*" : "[^/]*"
                    characters = characters.dropFirst(2)
                    atSegmentStart = false
                    continue
                }
                characters = characters.dropFirst()
                switch character {
                case "*": result += "[^/]*"; atSegmentStart = false
                case "?": result += "[^/]"; atSegmentStart = false
                case "/": result += "/"; atSegmentStart = true
                case "\\":
                    if let escaped = characters.first {
                        result += NSRegularExpression.escapedPattern(for: String(escaped))
                        characters = characters.dropFirst()
                    }
                    atSegmentStart = false
                case "[":
                    if let close = characters.firstIndex(of: "]"), close > characters.startIndex {
                        var `class` = String(characters[characters.startIndex ..< close])
                        var negated = false
                        if `class`.hasPrefix("!") || `class`.hasPrefix("^") {
                            negated = true
                            `class`.removeFirst()
                        }
                        let escaped = `class`.replacingOccurrences(of: "\\", with: "\\\\")
                            .replacingOccurrences(of: "[", with: "\\[")
                            .replacingOccurrences(of: "^", with: "\\^")
                        result += "[" + (negated ? "^" : "") + escaped + "]"
                        characters = characters[characters.index(after: close)...]
                    } else {
                        result += "\\["
                    }
                    atSegmentStart = false
                default:
                    result += NSRegularExpression.escapedPattern(for: String(character))
                    atSegmentStart = false
                }
            }
            return result
        }
    }

    /// The directories of the local Swift packages the graph builds: `.package(path:)` dependencies
    /// in `Tuist/Package.swift`, which load as external projects outside any dependency checkout, and
    /// `Package.local(path:)` in a project's packages. Remote and registry packages are checked out
    /// under `.build`, so they aren't the repository's code.
    static func localPackageDirectories(graph: Graph?) -> [AbsolutePath] {
        guard let graph else { return [] }
        var directories = Set<AbsolutePath>()
        for project in graph.projects.values {
            if case .external = project.type, !isDependencyCheckout(project.path) {
                directories.insert(project.path)
            }
            for case let .local(path) in project.packages where !isDependencyCheckout(path) {
                directories.insert(path)
            }
        }
        return directories.sorted()
    }

    private static func isDependencyCheckout(_ path: AbsolutePath) -> Bool {
        let checkoutDirectories: Set<String> = [".build", "DerivedData", "SourcePackages", "Pods", "Carthage"]
        return path.components.contains { checkoutDirectories.contains($0) }
    }
}
