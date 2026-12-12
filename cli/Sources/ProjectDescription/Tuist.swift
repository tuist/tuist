/// The configuration of your environment.
///
/// Tuist can be configured through a shared `Tuist.swift` manifest.
/// When Tuist is executed, it traverses up the directories to find `Tuist.swift` file.
/// Defining a configuration manifest is not required, but recommended to ensure a consistent behaviour across all the projects
/// that are part of the repository.
///
/// The example below shows a project that has a global `Tuist.swift` file that will be used when Tuist is run from any of the
/// subdirectories:
///
/// ```bash
/// /Workspace.swift
/// /Tuist.swift # Configuration manifest
/// /Framework/Project.swift
/// /App/Project.swift
/// ```
///
/// That way, when executing Tuist in any of the subdirectories, it will use the shared configuration.
///
/// The snippet below shows an example configuration manifest:
///
/// ```swift
/// import ProjectDescription
///
/// let tuist = Config(project: .tuist(generationOptions: .options(additionalPackageResolutionArguments: ["--some-argument"])))
///
/// ```
public typealias Config = Tuist

public struct Tuist: Codable, Equatable, Sendable {
    /// Options for configuring network behavior.
    public struct Network: Codable, Equatable, Sendable {
        /// When `true` (default), Tuist automatically uses the proxy defined by
        /// `HTTPS_PROXY`/`HTTP_PROXY` when present in the environment.
        public let proxy: Bool

        /// Path to a PEM (or DER) CA certificate bundle to trust in addition to the
        /// system root store when connecting to a self-hosted Tuist/Kura server that
        /// uses a private CA. The system root store remains trusted, so public CAs
        /// keep validating normally. The `TUIST_CA_CERTIFICATE` environment variable
        /// takes precedence over this value.
        public let caCertificate: Path?

        /// Creates network options.
        /// - Parameters:
        ///   - proxy: Whether Tuist should use the proxy defined in the environment. Defaults to `true`.
        ///   - caCertificate: Path to a CA certificate bundle to trust on top of the system root store.
        ///     Useful for self-hosted servers with a private CA on hosts where the root can't be installed
        ///     in the System keychain (for example headless CI). Defaults to `nil`.
        public static func network(proxy: Bool = true, caCertificate: Path? = nil) -> Self {
            Network(proxy: proxy, caCertificate: caCertificate)
        }
    }

    /// Options for configuring the Xcode Cache behavior.
    public struct XcodeCache: Codable, Equatable, Sendable {
        /// A size on disk.
        public struct Size: Codable, Equatable, Sendable {
            /// The size in bytes.
            public let bytes: Int

            /// A size in megabytes, where a megabyte is 1024 × 1024 bytes.
            public static func megabytes(_ megabytes: Int) -> Self {
                Size(bytes: megabytes * 1024 * 1024)
            }

            /// A size in gigabytes, where a gigabyte is 1024 × 1024 × 1024 bytes.
            public static func gigabytes(_ gigabytes: Int) -> Self {
                Size(bytes: gigabytes * 1024 * 1024 * 1024)
            }
        }

        /// When `true` (default), the local proxy uploads artifacts to the remote cache.
        /// Set to `false` for read-only mode (downloads only, no uploads).
        public let upload: Bool

        /// The size the project's local compilation cache stores settle at. When no build is running, a store that
        /// occupies more than this size has its oldest cached outputs pruned, and a store can be larger than this
        /// size while builds run. When several projects share a store, the smallest of their limits applies. When
        /// `nil` (default), stores aren't pruned.
        public let storeSizeLimit: Size?

        /// Creates Xcode Cache options.
        /// - Parameters:
        ///   - upload: Whether to upload artifacts to the remote cache. Defaults to `true`.
        ///   - storeSizeLimit: The size the project's local compilation cache stores settle at. Defaults to
        ///     `nil`, which doesn't prune them.
        public static func xcodeCache(upload: Bool = true, storeSizeLimit: Size? = nil) -> Self {
            XcodeCache(upload: upload, storeSizeLimit: storeSizeLimit)
        }

        @available(*, deprecated, renamed: "xcodeCache(upload:storeSizeLimit:)")
        public static func cache(upload: Bool = true) -> Self {
            XcodeCache(upload: upload, storeSizeLimit: nil)
        }
    }

    @available(*, deprecated, renamed: "XcodeCache")
    public typealias Cache = XcodeCache

    /// Options for configuring Test Insights.
    public struct TestInsights: Codable, Equatable, Sendable {
        /// Options for the code coverage of test runs.
        public struct Coverage: Codable, Equatable, Sendable {
            /// When `true`, the code coverage a test run gathered is uploaded with it.
            /// When `false` (default), test runs are uploaded without their coverage.
            public let upload: Bool

            /// The coverage paths: glob patterns (`*`, `**`, `?`, `[...]`), relative to the directory of `Tuist.swift`,
            /// of the files code coverage and coverage-based test selection act on, for a repository that holds other
            /// projects. A pattern starting with `!` excludes, and excludes win; with only excludes, everything else
            /// is in scope. `..` reaches code elsewhere in the repository, such as `../Shared/**`. Files outside them
            /// are left out of the uploaded coverage and the per-test evidence, and a change to them neither selects
            /// a test nor runs every test. When at least one include is set, the local Swift packages the project
            /// builds from inside the repository are added. Empty (default) is the whole repository.
            public let paths: [String]

            /// What a run that uploads coverage records.
            public enum Scope: String, Codable, Equatable, Sendable {
                /// The run's coverage alone. Tests need no attribution and Swift Testing tests may run in parallel.
                case run
                /// The run's coverage and which files each test and suite executed, the evidence coverage-based
                /// test selection selects from. Needs test targets that link TestCoverageAttribution.
                case test
            }

            /// What a run that uploads coverage records. A run scoped to `.run` still selects, from the evidence other
            /// runs recorded, but doesn't refresh it, so a test it passes keeps being selected until a run scoped to
            /// `.test` passes it. `nil` (default) is `.test` with the coverage selective testing strategy, even on runs
            /// that turn selection off, and `.run` otherwise.
            public let scope: Scope?

            /// Creates code coverage options.
            /// - Parameters:
            ///   - upload: Whether to upload the code coverage a test run gathered. Defaults to `false`.
            ///     The `TUIST_COVERAGE_UPLOAD` environment variable takes precedence over this value.
            ///   - paths: Glob patterns, relative to the directory of `Tuist.swift`, of the files coverage and
            ///     coverage-based test selection act on; `!` excludes. Defaults to the whole repository.
            ///   - scope: What a run that uploads coverage records: `.run`, its coverage alone, or `.test`, also which
            ///     files each test executed, for coverage-based test selection. Defaults to `.test` with the coverage
            ///     selective testing strategy and to `.run` otherwise. The
            ///     `TUIST_TEST_COVERAGE_SCOPE` environment variable (`run` or `test`) takes precedence over this value,
            ///     so CI can record evidence on the default branch only.
            public static func coverage(upload: Bool = false, paths: [String] = [], scope: Scope? = nil) -> Self {
                Coverage(upload: upload, paths: paths, scope: scope)
            }

            private init(upload: Bool, paths: [String], scope: Scope?) {
                self.upload = upload
                self.paths = paths
                self.scope = scope
            }

            private enum CodingKeys: String, CodingKey {
                case upload, paths, scope
            }

            public init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                upload = try container.decode(Bool.self, forKey: .upload)
                paths = try container.decodeIfPresent([String].self, forKey: .paths) ?? []
                scope = try container.decodeIfPresent(Scope.self, forKey: .scope)
            }
        }

        /// Options for selective testing, which `tuist test` uses to skip the tests a change can't affect.
        public struct SelectiveTesting: Codable, Equatable, Sendable {
            /// How selective testing decides which tests to skip beyond the test targets whose hash already passed.
            public struct Strategy: Codable, Equatable, Sendable {
                private enum Kind: String, Codable, Sendable {
                    case coverage
                }

                private let kind: Kind

                /// The tracked files: glob patterns (`*`, `**`, `?`, `[...]`), relative to the project's root, whose
                /// change runs every test in scope, because it can affect tests without showing up in their coverage,
                /// such as a fixture a test reads or a generated file. They add to Tuist's defaults for the build
                /// system, such as `**/Package.resolved` and `**/*.xcconfig`. A pattern starting with `!` excludes the
                /// files it matches, Tuist's defaults included. A changed file that no test's coverage includes and
                /// no pattern tracks selects no test.
                public let trackedFiles: [String]

                /// Selects tests by the code coverage of earlier runs. Test targets whose hash already passed are
                /// skipped as with the default; in the test targets left, the tests whose recorded coverage doesn't
                /// include a changed file are skipped too. Swift Testing tests need TestCoverageAttribution's
                /// `.coverageAttribution` trait on their suite; without it, they run whenever their target runs.
                /// Without an earlier run close enough to compare with, every test in scope runs, so that
                /// run can be compared with next time; when coverage can't decide otherwise, such as after a change to
                /// a dependency or build setting, the run uses the default. Every branch selects: pass
                /// `--no-selective-testing` where every test should run, such as on the default branch.
                ///
                /// It selects from the evidence of runs that upload coverage scoped to tests
                /// (`coverage: .coverage(upload: true, scope: .test)`) from test targets that link
                /// [TestCoverageAttribution](https://github.com/tuist/TestCoverageAttribution), which record which files
                /// each test executes. Any other run, without coverage or with coverage scoped to the run, still selects,
                /// from what other runs recorded, such as the default branch's, but records nothing, so a test it
                /// passes keeps being selected until a run that records evidence passes it. `TUIST_TEST_SELECTIVE_TESTING=0`
                /// turns selection off, as `--no-selective-testing` does.
                ///
                /// Coverage selects on CI only: a local `tuist test` runs every test in scope, as with the default.
                /// Pass `local: true` to select locally too; `TUIST_TEST_SELECTIVE_TESTING_LOCAL` (`1`/`0`) overrides it
                /// for one run.
                ///
                /// - Parameter trackedFiles: Glob patterns, relative to the project's root, whose change runs every
                ///   test in scope, on top of Tuist's defaults; `!` excludes. Defaults to none.
                public static func coverage(trackedFiles: [String] = []) -> Self {
                    Strategy(kind: .coverage, trackedFiles: trackedFiles, local: false)
                }

                /// Selects tests by the code coverage of earlier runs, as `coverage(trackedFiles:)` does.
                ///
                /// - Parameters:
                ///   - trackedFiles: Glob patterns, relative to the project's root, whose change runs every test in
                ///     scope, on top of Tuist's defaults; `!` excludes. Defaults to none.
                ///   - local: Whether runs outside CI select too. `TUIST_TEST_SELECTIVE_TESTING_LOCAL` (`1`/`0`)
                ///     overrides it for one run.
                public static func coverage(trackedFiles: [String] = [], local: Bool) -> Self {
                    Strategy(kind: .coverage, trackedFiles: trackedFiles, local: local)
                }

                /// Whether runs outside CI select too. `false` by default.
                public let local: Bool

                private init(kind: Kind, trackedFiles: [String], local: Bool) {
                    self.kind = kind
                    self.trackedFiles = trackedFiles
                    self.local = local
                }

                private enum CodingKeys: String, CodingKey {
                    case kind, trackedFiles, local
                }

                public init(from decoder: Decoder) throws {
                    let container = try decoder.container(keyedBy: CodingKeys.self)
                    kind = try container.decode(Kind.self, forKey: .kind)
                    trackedFiles = try container.decodeIfPresent([String].self, forKey: .trackedFiles) ?? []
                    local = try container.decodeIfPresent(Bool.self, forKey: .local) ?? false
                }
            }

            /// How tests are selected beyond the test targets whose hash already passed. `nil`, the default, skips
            /// only those targets.
            public let strategy: Strategy?

            /// Creates selective testing options.
            /// - Parameter strategy: How tests are selected beyond the test targets whose hash already passed. Omit it
            ///   to skip only those targets.
            public static func selectiveTesting(strategy: Strategy? = nil) -> Self {
                SelectiveTesting(strategy: strategy)
            }
        }

        /// The code coverage options.
        public let coverage: Coverage

        /// The selective testing options. `nil` uses the default selective testing.
        public let selectiveTesting: SelectiveTesting?

        /// Creates Test Insights options.
        /// - Parameters:
        ///   - coverage: The code coverage options.
        ///   - selectiveTesting: The selective testing options. Omit it to use the default selective testing.
        public static func testInsights(
            coverage: Coverage = .coverage(),
            selectiveTesting: SelectiveTesting? = nil
        ) -> Self {
            TestInsights(coverage: coverage, selectiveTesting: selectiveTesting)
        }
    }

    /// Configures the project Tuist will interact with.
    /// When no project is provided, Tuist defaults to the workspace or project in the current directory.
    public let project: TuistProject

    /// The full project handle such as tuist-org/tuist.
    public let fullHandle: String?

    /// The options to use when running `tuist inspect`.
    public let inspectOptions: InspectOptions

    /// The network configuration.
    public let network: Network

    /// The Xcode Cache configuration.
    public let xcodeCache: XcodeCache

    /// The Test Insights configuration.
    public let testInsights: TestInsights

    /// The base URL that points to the Tuist server.
    public let url: String

    /// Creates a tuist configuration.
    ///
    /// - Parameters:
    ///   - compatibleXcodeVersions: List of Xcode versions the project is compatible with.
    ///   - cloud: Cloud configuration.
    ///   - plugins: A list of plugins to extend Tuist.
    ///   - generationOptions: List of options to use when generating the project.
    ///   - installOptions: List of options to use when running `tuist install`.
    @available(
        *,
        deprecated,
        message: "Use the new .init(project: .tuist(...)) that nests the property-related attributes into project."
    )
    public init(
        compatibleXcodeVersions: CompatibleXcodeVersions = .all,
        cloud: Cloud? = nil,
        fullHandle: String? = nil,
        url: String = "https://tuist.dev",
        network: Network = .network(),
        swiftVersion _: Version? = nil,
        plugins: [PluginLocation] = [],
        generationOptions: GenerationOptions = .options(),
        inspectOptions: InspectOptions = .options(),
        installOptions: InstallOptions = .options()
    ) {
        let fullHandle = cloud?.projectId ?? fullHandle
        let url = cloud?.url ?? url
        var generationOptions = generationOptions
        if let cloud {
            generationOptions.optionalAuthentication = cloud.options.contains(.optional)
        }

        project = TuistProject.tuist(
            compatibleXcodeVersions: compatibleXcodeVersions,
            plugins: plugins,
            generationOptions: generationOptions,
            installOptions: installOptions
        )
        self.fullHandle = fullHandle
        self.inspectOptions = inspectOptions
        self.network = network
        xcodeCache = .xcodeCache()
        testInsights = .testInsights()
        self.url = url
        dumpIfNeeded(self)
    }

    public init(
        fullHandle: String? = nil,
        inspectOptions: InspectOptions = .options(),
        xcodeCache: XcodeCache = .xcodeCache(),
        testInsights: TestInsights = .testInsights(),
        url: String = "https://tuist.dev",
        network: Network = .network(),
        project: TuistProject
    ) {
        self.project = project
        self.fullHandle = fullHandle
        self.inspectOptions = inspectOptions
        self.network = network
        self.xcodeCache = xcodeCache
        self.testInsights = testInsights
        self.url = url
        dumpIfNeeded(self)
    }

    @available(*, deprecated, renamed: "init(fullHandle:inspectOptions:xcodeCache:testInsights:url:network:project:)")
    public init(
        fullHandle: String? = nil,
        inspectOptions: InspectOptions = .options(),
        cache: XcodeCache,
        url: String = "https://tuist.dev",
        network: Network = .network(),
        project: TuistProject
    ) {
        self.init(
            fullHandle: fullHandle,
            inspectOptions: inspectOptions,
            xcodeCache: cache,
            url: url,
            network: network,
            project: project
        )
    }
}
