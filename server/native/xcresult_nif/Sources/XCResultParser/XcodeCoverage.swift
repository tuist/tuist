import Foundation

/// What only the client knows about the checkout a coverage run was built from, and the result
/// bundle cannot tell whoever processes it: where the checkout lived, the Git blob of each file the
/// run covered, and whether the run left tests out on purpose.
///
/// The client writes it into the result bundle as ``fileName`` before uploading it, or hands it
/// to the parser directly when it processes the bundle itself. A bundle without one is not read
/// for coverage: its paths could not be tied to the repository.
public struct XcodeCoverageManifest: Codable, Equatable, Sendable {
    public static let fileName = "tuist_coverage_manifest.json"

    /// The root a binary built for the cache records its sources under (`-coverage-prefix-map
    /// <checkout>=/TUIST_SOURCE_ROOT`), the same on every machine; listed among every manifest's
    /// root directories so such paths tie to the repository like the checkout's own.
    public static let sourceRootPlaceholder = "/TUIST_SOURCE_ROOT"

    /// Every absolute spelling of the checkout's root. The compiler records the one the build
    /// used, which is not always the canonical one (`/tmp` and `/private/tmp` on macOS).
    public let rootDirectories: [String]

    /// Whether the run ran a subset of its tests on purpose (selective testing, `-only-testing`,
    /// `-skip-testing`), so its coverage describes only the tests that ran.
    public let partial: Bool

    /// The covered files Git tracks, relative to the root, with the Git blob of the contents that
    /// were built.
    public let files: [XcodeCoverageSourceFile]

    /// Whether the client measured the run's coverage itself (with `llvm-cov` over the test
    /// products) and sent it with the run. Whoever processes the bundle then leaves its own
    /// coverage alone and uses the manifest only to tie the coverage evidence to the repository.
    public let clientReported: Bool

    /// The project's coverage paths, repository-relative globs where a `!` pattern excludes, as the
    /// client sends them with the run. Whoever stores the bundle's coverage and evidence drops the
    /// files outside them. Empty when the project names none, and in bundles written before clients
    /// recorded them: nothing is dropped.
    public let paths: [String]

    enum CodingKeys: String, CodingKey {
        case partial, files, paths
        case rootDirectories = "root_directories"
        case clientReported = "client_reported"
    }

    public init(
        rootDirectories: [String],
        partial: Bool,
        files: [XcodeCoverageSourceFile],
        clientReported: Bool = false,
        paths: [String] = []
    ) {
        self.rootDirectories = rootDirectories
        self.partial = partial
        self.files = files
        self.clientReported = clientReported
        self.paths = paths
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        rootDirectories = try container.decode([String].self, forKey: .rootDirectories)
        partial = try container.decode(Bool.self, forKey: .partial)
        files = try container.decode([XcodeCoverageSourceFile].self, forKey: .files)
        clientReported = try container.decodeIfPresent(Bool.self, forKey: .clientReported) ?? false
        paths = try container.decodeIfPresent([String].self, forKey: .paths) ?? []
    }
}

public struct XcodeCoverageSourceFile: Codable, Equatable, Hashable, Sendable {
    public let path: String
    /// The Git blob object id of the file's contents: what `git hash-object` prints.
    public let gitBlobId: String

    enum CodingKeys: String, CodingKey {
        case path
        case gitBlobId = "git_blob_id"
    }

    public init(path: String, gitBlobId: String) {
        self.path = path
        self.gitBlobId = gitBlobId
    }
}

/// The line coverage a test run observed, read from the result bundle's coverage report and
/// archive and tied to the repository through an ``XcodeCoverageManifest``.
public struct XcodeCoverageReport: Codable, Equatable, Sendable {
    /// Carried over from the manifest.
    public let partial: Bool
    /// One entry per source file the run's instrumented binaries compiled, whichever targets
    /// linked it.
    public let files: [XcodeCoverageFile]

    public init(partial: Bool, files: [XcodeCoverageFile]) {
        self.partial = partial
        self.files = files
    }
}

public struct XcodeCoverageFile: Codable, Equatable, Sendable {
    /// Relative to the checkout's root when the file lives under it, otherwise the absolute
    /// path the compiler recorded.
    public let path: String
    /// Nil for a file Git does not track: one outside the checkout, generated or ignored.
    public let gitBlobId: String?
    /// The targets whose binaries compiled the file. For product code, only the non-test targets:
    /// a test bundle that links a framework statically compiles the framework's files too.
    public let targets: [String]
    /// Whether only test bundles (`.xctest`) compiled the file: the test code itself, which covers
    /// nothing of the product and is left out of every coverage figure.
    public let isTest: Bool
    public let coveredLines: Int
    public let executableLines: Int
    /// The executable lines, ascending, paired with ``executionCounts``.
    public let lineNumbers: [Int]
    public let executionCounts: [Int]
    public let functions: [XcodeCoverageFunction]

    enum CodingKeys: String, CodingKey {
        case path, targets, functions
        case gitBlobId = "git_blob_id"
        case isTest = "is_test"
        case coveredLines = "covered_lines"
        case executableLines = "executable_lines"
        case lineNumbers = "line_numbers"
        case executionCounts = "execution_counts"
    }

    public init(
        path: String,
        gitBlobId: String?,
        targets: [String],
        isTest: Bool = false,
        coveredLines: Int,
        executableLines: Int,
        lineNumbers: [Int],
        executionCounts: [Int],
        functions: [XcodeCoverageFunction]
    ) {
        self.path = path
        self.gitBlobId = gitBlobId
        self.targets = targets
        self.isTest = isTest
        self.coveredLines = coveredLines
        self.executableLines = executableLines
        self.lineNumbers = lineNumbers
        self.executionCounts = executionCounts
        self.functions = functions
    }
}

public struct XcodeCoverageFunction: Codable, Equatable, Sendable {
    public let name: String
    public let lineNumber: Int
    public let executionCount: Int
    public let coveredLines: Int
    public let executableLines: Int

    enum CodingKeys: String, CodingKey {
        case name
        case lineNumber = "line_number"
        case executionCount = "execution_count"
        case coveredLines = "covered_lines"
        case executableLines = "executable_lines"
    }

    public init(name: String, lineNumber: Int, executionCount: Int, coveredLines: Int, executableLines: Int) {
        self.name = name
        self.lineNumber = lineNumber
        self.executionCount = executionCount
        self.coveredLines = coveredLines
        self.executableLines = executableLines
    }
}
