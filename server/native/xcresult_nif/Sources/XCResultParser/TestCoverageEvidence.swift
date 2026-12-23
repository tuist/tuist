import Foundation

/// Which files each test of a run executed: the evidence test selection plans over ("a test is a
/// candidate when a file it covered changed") and what says how much of the suite has evidence.
///
/// TestCoverageAttribution, linked into the test targets, records per test the coverage counters
/// that moved; the client reduces them to source files and writes the result into the result
/// bundle as ``fileName``, with the paths as the compiler recorded them. Whoever parses the
/// bundle ties them to the repository with the run's ``XcodeCoverageManifest``
/// (``inRepository(manifest:)``), so the local-mode payload and the server's processor report
/// the same evidence.
public struct TestCoverageEvidence: Codable, Equatable, Sendable {
    public static let fileName = "tuist_test_coverage_evidence.json"

    public enum Kind: String, Codable, Sendable {
        /// What one test executed, between its start and its end.
        case test
        /// What ran around a suite's tests and belongs to none: class `setUp`, a one-time
        /// bootstrap. Every test of the suite may depend on it.
        case suite
        /// Everything the target's process executed. Older clients wrote it; it's decoded so their
        /// bundles still parse, and ``inRepository(manifest:)`` drops it.
        case target
    }

    public struct Scope: Codable, Equatable, Sendable {
        public var kind: Kind
        public var module: String
        /// Empty for a test outside any suite.
        public var suite: String
        /// Empty unless the scope is a test.
        public var name: String
        /// Indices into ``TestCoverageEvidence/paths``, ascending.
        public var files: [Int]
        /// The lines the scope ran in each of ``files``, in the same order, as inclusive ranges
        /// flattened (`[3, 5, 9, 9]` is lines 3 to 5 and line 9); empty for a file without line
        /// evidence. Nil when the scope has none at all, and then only ``files`` is known.
        public var lines: [[Int]]?
        /// In the bundle, set on every test scope of a run that measured all its repository
        /// targets; once tied to the repository (``TestCoverageEvidence/inRepository(manifest:)``),
        /// only on the test scopes left with no file. Nil otherwise.
        public var evidence: Evidence?

        public enum Evidence: String, Codable, Sendable {
            /// The test ran, every repository target of the run was instrumented, and none of
            /// their code moved: what it executed lives outside the repository (a dependency, the
            /// SDK). Its scope has no files, and test selection skips it until its own suite changes.
            case external
        }

        public init(
            kind: Kind,
            module: String,
            suite: String,
            name: String,
            files: [Int],
            lines: [[Int]]? = nil,
            evidence: Evidence? = nil
        ) {
            self.kind = kind
            self.module = module
            self.suite = suite
            self.name = name
            self.files = files
            self.lines = lines
            self.evidence = evidence
        }

        public static func ranges(of lines: IndexSet) -> [Int] {
            lines.rangeView.flatMap { [$0.lowerBound, $0.upperBound - 1] }
        }

        public static func lines(ofRanges ranges: [Int]) -> IndexSet {
            var result = IndexSet()
            // The bounds come from an uploaded bundle. `IndexSet`'s domain is `0 ..< Int.max`, so a
            // negative bound or one at `Int.max` traps; skip a range outside it rather than crash.
            for index in stride(from: 0, to: ranges.count - 1, by: 2)
                where ranges[index] >= 0 && ranges[index] <= ranges[index + 1] && ranges[index + 1] < Int.max
            {
                result.insert(integersIn: ranges[index] ... ranges[index + 1])
            }
            return result
        }
    }

    /// A test TestCoverageAttribution recorded only as overlapping another test of its process
    /// (Swift Testing running in parallel), so nothing could be attributed to it.
    public struct OverlappedTest: Codable, Equatable, Hashable, Sendable {
        public var module: String
        /// Empty for a test outside any suite.
        public var suite: String
        public var name: String

        public init(module: String, suite: String, name: String) {
            self.module = module
            self.suite = suite
            self.name = name
        }
    }

    /// Whether the run collected evidence, so a run without scopes still says why.
    public enum Status: String, Codable, Sendable {
        /// The test processes recorded evidence.
        case collected
        /// The run asked for evidence but no test process recorded any: no test target links
        /// TestCoverageAttribution.
        case notLinked = "not_linked"
        /// What the test processes recorded could not be read.
        case failed
    }

    /// Every file some scope covered, once; scopes refer to them by index.
    public var paths: [String]
    public var scopes: [Scope]
    /// The tests that have no scope because they overlapped another, sorted.
    public var overlappedTests: [OverlappedTest]
    /// Nil in bundles written before clients reported it.
    public var status: Status?

    enum CodingKeys: String, CodingKey {
        case paths, scopes, status
        case overlappedTests = "overlapped_tests"
    }

    public init(paths: [String], scopes: [Scope], overlappedTests: [OverlappedTest] = [], status: Status? = nil) {
        self.paths = paths
        self.scopes = scopes
        self.overlappedTests = overlappedTests
        self.status = status
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        paths = try container.decode([String].self, forKey: .paths)
        scopes = try container.decode([Scope].self, forKey: .scopes)
        // Bundles written before clients reported it.
        overlappedTests = try container.decodeIfPresent([OverlappedTest].self, forKey: .overlappedTests) ?? []
        status = try container.decodeIfPresent(Status.self, forKey: .status)
    }

    /// The evidence over repository-relative paths, without the files Git cannot vouch for
    /// (outside the checkout, or in a dependency checkout), without the target scopes older
    /// clients wrote, and without the scopes left with nothing, except a test the client marked
    /// ``Scope/Evidence/external``, which keeps its scope with no files.
    public func inRepository(manifest: XcodeCoverageManifest) -> TestCoverageEvidence {
        let roots = XcodeCoverageParser.roots(manifest.rootDirectories)
        var keptPaths: [String] = []
        var indexByPath: [String: Int] = [:]
        var newIndex: [Int?] = Array(repeating: nil, count: paths.count)
        for (index, path) in paths.enumerated() {
            let relative = XcodeCoverageParser.relativize(path, to: roots)
            guard !relative.hasPrefix("/"), !XcodeCoverageParser.isDependencyPath(relative) else { continue }
            if let existing = indexByPath[relative] {
                newIndex[index] = existing
            } else {
                indexByPath[relative] = keptPaths.count
                newIndex[index] = keptPaths.count
                keptPaths.append(relative)
            }
        }
        let keptScopes = scopes.compactMap { scope -> Scope? in
            guard scope.kind != .target else { return nil }
            var linesByFile: [Int: IndexSet] = [:]
            for (position, file) in scope.files.enumerated() {
                // `file` comes from an uploaded bundle, so it can be out of range either way.
                guard newIndex.indices.contains(file), let kept = newIndex[file] else { continue }
                let ranges = scope.lines.flatMap { position < $0.count ? $0[position] : nil } ?? []
                linesByFile[kept, default: IndexSet()].formUnion(Scope.lines(ofRanges: ranges))
            }
            var scope = scope
            guard !linesByFile.isEmpty else {
                guard scope.kind == .test, scope.evidence == .external else { return nil }
                scope.files = []
                scope.lines = nil
                return scope
            }
            scope.evidence = nil
            scope.files = linesByFile.keys.sorted()
            scope.lines = scope.lines == nil ? nil : scope.files.map { Scope.ranges(of: linesByFile[$0] ?? IndexSet()) }
            return scope
        }
        return TestCoverageEvidence(paths: keptPaths, scopes: keptScopes, overlappedTests: overlappedTests, status: status)
    }

    /// The evidence a client wrote into the bundle, or nil when it did not.
    public static func read(fromResultBundle path: URL) -> TestCoverageEvidence? {
        let file = path.appendingPathComponent(fileName)
        guard let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode(TestCoverageEvidence.self, from: data)
    }

    public func write(toResultBundle path: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(self).write(to: path.appendingPathComponent(Self.fileName), options: .atomic)
    }
}

extension TestSummary {
    /// The summary with the run's evidence attached; evidence with no scope left is dropped,
    /// unless it says whether the run collected any.
    public func applying(coverageEvidence evidence: TestCoverageEvidence?) -> TestSummary {
        guard let evidence, !evidence.scopes.isEmpty || evidence.status != nil else { return self }
        var summary = self
        summary.coverageEvidence = evidence
        return summary
    }
}
