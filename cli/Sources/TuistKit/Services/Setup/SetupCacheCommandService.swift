import FileSystem
import Foundation
import Path
import struct TSCUtility.Version
import TuistAlert
import TuistCAS
import TuistConfig
import TuistConfigLoader
import TuistConstants
import TuistCore
import TuistEnvironment
import TuistGit
import TuistLaunchctl
import TuistLoader
import TuistLogging
import TuistServer
import TuistSupport

enum SetupCacheCommandServiceError: Equatable, LocalizedError {
    case missingFullHandle
    case notAuthenticated
    case cacheDaemonNotReady(label: String, socketPath: String, logPath: String)
    case registryNotReplaced(String, Int32)
    case fileNotLocked(String, Int32)
    case casPluginNotInstalled(String, Int32)

    var errorDescription: String? {
        switch self {
        case .missingFullHandle:
            return
                "The 'Tuist.swift' file is missing a fullHandle. See how to set up a Tuist project at: https://tuist.dev/en/docs/guides/server/accounts-and-projects#projects"
        case .notAuthenticated:
            return
                "You must be authenticated to set up the cache. Run `tuist auth login` (or set the `TUIST_TOKEN` environment variable) and run `tuist setup cache` again."
        case let .cacheDaemonNotReady(label, socketPath, logPath):
            return
                "The Xcode cache daemon '\(label)' did not start listening at \(socketPath), so its launch agent was stopped. Check the daemon log at \(logPath), address the reported error, and run `tuist setup cache` again."
        case let .registryNotReplaced(path, code):
            return "Could not update the cache proxy's registry at \(path) (errno \(code))."
        case let .fileNotLocked(path, code):
            return "Could not lock \(path) (errno \(code))."
        case let .casPluginNotInstalled(path, code):
            return "Could not install the Xcode cache plugin at \(path) (errno \(code))."
        }
    }
}

/// What setup knows about a project that the proxy cannot work out for itself
/// (see `load_sources` in cas-plugin).
///
/// The registry is a JSON object of instance -> this. JSON because we write it
/// and the proxy reads it from another language: a format each side hand-rolls
/// is one each side can drift on, and every value here is optional, which is the
/// shape a hand-rolled one gets wrong first.
private struct RegisteredSource: Codable {
    /// The project's configured default branch, which is a server-side decision.
    /// The proxy would otherwise have to guess it from the local clone's
    /// `origin/HEAD`, a property of how this machine cloned rather than of the
    /// project.
    let trunk: String?
    /// Recorded only on CI. See `ciBranch`.
    let branch: String?
    /// The project's `xcodeCache.upload`. The proxy is the only place that can
    /// enforce this: the plugin reads it as a compiler option, which reaches
    /// Swift, while the build system's Clang caching runs in its own process
    /// with no plugin options at all. Recorded here so one answer covers both.
    let upload: Bool
    /// The project's `xcodeCache.storeSizeLimit`, in bytes. The proxy prunes the
    /// project's stores back to it while the machine is idle.
    let storeSizeLimit: Int?

    init(trunk: String?, branch: String?, upload: Bool, storeSizeLimit: Int?) {
        self.trunk = trunk
        self.branch = branch
        self.upload = upload
        self.storeSizeLimit = storeSizeLimit
    }

    /// Hand-written rather than synthesized, so that an absent field means here
    /// what it means to the proxy. The synthesized one requires every
    /// non-optional, which would make this side reject a registry the proxy
    /// reads happily: the drift that using one format on both sides exists to
    /// prevent.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        trunk = try container.decodeIfPresent(String.self, forKey: .trunk)
        branch = try container.decodeIfPresent(String.self, forKey: .branch)
        // Nothing recorded is nothing to withhold (`uploads_by_default` there).
        upload = try container.decodeIfPresent(Bool.self, forKey: .upload) ?? true
        storeSizeLimit = try container.decodeIfPresent(Int.self, forKey: .storeSizeLimit)
    }
}

struct SetupCacheCommandService { // swiftlint:disable:this type_body_length
    private let launchAgentService: LaunchAgentServicing
    private let configLoader: ConfigLoading
    private let serverEnvironmentService: ServerEnvironmentServicing
    private let serverAuthenticationController: ServerAuthenticationControlling
    private let manifestLoader: ManifestLoading
    private let fileSystem: FileSysteming
    private let getProjectService: GetProjectServicing
    private let gitController: GitControlling
    private let cacheSocketService: CacheSocketServicing
    private let resourceLocator: ResourceLocating
    private let xcodeController: XcodeControlling
    private let cacheDaemonStartupTimeout: Duration
    private let installationStore: XcodeCacheInstallationStoring
    private let jobStore: CacheProxyJobStoring
    private let tuistVersion: String

    private var usesManagedLauncher: Bool {
        (try? Version(versionString: tuistVersion)) != nil &&
            ["TUIST_CAS_PLUGIN_PATH", "TUIST_CAS_PROXY_PATH"].allSatisfy {
                Environment.current.variables[$0, default: ""].isEmpty
            }
    }

    init(
        launchAgentService: LaunchAgentServicing = LaunchAgentService(executablePath: "/bin/sh"),
        configLoader: ConfigLoading = ConfigLoader(),
        serverEnvironmentService: ServerEnvironmentServicing = ServerEnvironmentService(),
        serverAuthenticationController: ServerAuthenticationControlling = ServerAuthenticationController(),
        manifestLoader: ManifestLoading = ManifestLoader.current,
        fileSystem: FileSysteming = FileSystem(),
        getProjectService: GetProjectServicing = GetProjectService(),
        gitController: GitControlling = GitController(),
        cacheSocketService: CacheSocketServicing = CacheSocketService(),
        resourceLocator: ResourceLocating = ResourceLocator(),
        xcodeController: XcodeControlling = XcodeController.current,
        cacheDaemonStartupTimeout: Duration = .seconds(10),
        installationStore: XcodeCacheInstallationStoring? = nil,
        jobStore: CacheProxyJobStoring = CacheProxyJobStore(),
        tuistVersion: String = Constants.version
    ) {
        self.launchAgentService = launchAgentService
        self.configLoader = configLoader
        self.serverEnvironmentService = serverEnvironmentService
        self.serverAuthenticationController = serverAuthenticationController
        self.manifestLoader = manifestLoader
        self.fileSystem = fileSystem
        self.getProjectService = getProjectService
        self.gitController = gitController
        self.cacheSocketService = cacheSocketService
        self.resourceLocator = resourceLocator
        self.xcodeController = xcodeController
        self.cacheDaemonStartupTimeout = cacheDaemonStartupTimeout
        self.installationStore = installationStore ?? XcodeCacheInstallationStore(fileSystem: fileSystem)
        self.jobStore = jobStore
        self.tuistVersion = tuistVersion
    }

    /// The project's default branch, which is what a trunk-scoped cache snapshot is
    /// anchored to. Best-effort: a setup that cannot reach the server still installs
    /// a working cache, and an unscoped snapshot is what this branch improves on
    /// rather than a regression.
    private func trunkBranch(fullHandle: String, serverURL: URL) async -> String? {
        do {
            return try await getProjectService.getProject(fullHandle: fullHandle, serverURL: serverURL)
                .defaultBranch
        } catch {
            Logger.current.debug(
                "Could not resolve \(fullHandle)'s default branch for the cache proxy: \(error). Its snapshot will not be trunk-scoped."
            )
            return nil
        }
    }

    /// The branch to record for a CI checkout. Only this command runs inside the
    /// job and can see it: the proxy is a launchd agent and does not inherit the
    /// job's environment, and a CI checkout's HEAD is detached, so nothing it
    /// could read from the repository would answer either.
    ///
    /// `nil` off CI on purpose, which leaves a developer's publishes untagged and
    /// therefore outside the trunk view. CI is the only publisher that view is
    /// built from, so it is the only one whose branch has to be right.
    private func ciBranch(sourceRoot: AbsolutePath) async -> String? {
        guard Environment.current.isCI else { return nil }
        do {
            return try await gitController.gitInfo(workingDirectory: sourceRoot).branch
        } catch {
            Logger.current.debug(
                "Could not resolve the CI branch for the cache proxy: \(error). Publishes from this job will be untagged."
            )
            return nil
        }
    }

    /// Records a `RegisteredSource` for this project in the proxy's sources
    /// registry (`<state>/cas-proxy.sock.registry.sources`, honoring the same
    /// `TUIST_CAS_PROXY_REGISTRY` override the proxy reads).
    ///
    /// Upserts, so setting up a second project does not clobber the first.
    private func registerSource(
        fullHandle: String,
        trunk: String?,
        branch: String?,
        upload: Bool,
        storeSizeLimit: Int?
    ) async throws {
        // Derived from the proxy's OWN socket, not from `stateDirectory`. The two
        // agree by default and diverge under `XDG_STATE_HOME`, which the socket
        // deliberately ignores (see `casProxySocketPath`) because the plugin must
        // resolve it from HOME alone. Writing this file where the proxy is not
        // reading loses the trunk silently: unscoped snapshots and untagged
        // publishes, with nothing to show for it.
        let sourcesPath: AbsolutePath
        if let registry = Environment.current.variables["TUIST_CAS_PROXY_REGISTRY"] {
            sourcesPath = try AbsolutePath(validating: registry + ".sources")
        } else {
            sourcesPath = try AbsolutePath(
                validating: Environment.current.casProxySocketPath().pathString + ".registry.sources"
            )
        }

        if try await !fileSystem.exists(sourcesPath.parentDirectory, isDirectory: true) {
            try await fileSystem.makeDirectory(at: sourcesPath.parentDirectory)
        }

        // The whole read-modify-write is serialized across processes. Atomic
        // rename gives a READER the old file or the new one, never a torn one,
        // but it does nothing for two setups racing: both read the registry
        // before either renames, and the later rename drops the project the
        // earlier one added, silently losing its trunk and upload policy. An
        // exclusive lock on a sidecar file makes the second setup wait for the
        // first, so it reads the already-updated registry and upserts onto it.
        let lockPath = sourcesPath.parentDirectory
            .appending(component: "\(sourcesPath.basename).lock")
        try await withFileLock(at: lockPath) {
            // Read every other project back: this rewrites the whole file, so
            // anything lost here is a project silently losing its policy. A
            // registry we cannot decode therefore fails the command rather than
            // being written over with just this project, which would erase every
            // other one's.
            var entries: [String: RegisteredSource] = [:]
            if try await fileSystem.exists(sourcesPath) {
                let contents = try await fileSystem.readTextFile(at: sourcesPath)
                entries = try JSONDecoder().decode([String: RegisteredSource].self, from: Data(contents.utf8))
            }
            entries[fullHandle] = RegisteredSource(
                trunk: trunk,
                branch: branch,
                upload: upload,
                // The proxy reads the limit as an unsigned integer and rejects the
                // whole registry when one does not parse, so a non-positive limit
                // is recorded as none.
                storeSizeLimit: storeSizeLimit.flatMap { $0 > 0 ? $0 : nil }
            )

            let encoder = JSONEncoder()
            // Sorted so a rewrite that changes nothing produces the same bytes,
            // and unescaped because every key here is an `account/project`.
            encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
            let body = String(decoding: try encoder.encode(entries), as: UTF8.self)

            // Swapped in, never rewritten in place, and `rename` rather than a
            // remove followed by a write or a move: it is the only one of the
            // three that leaves no instant where the file is missing or
            // half-written.
            //
            // The proxy re-reads this on a timer while we write it, and it
            // carries the upload policy. A reader that finds no file sees no
            // projects, and an unknown project has to be allowed to upload, so
            // any gap here hands an opted-out project a window in which its Clang
            // outputs are published. `rename` gives every reader either the whole
            // old file or the whole new one, and both are answers we can live
            // with.
            let staged = sourcesPath.parentDirectory
                .appending(component: "\(sourcesPath.basename).\(UUID().uuidString)")
            try await fileSystem.writeText(body, at: staged)
            guard rename(staged.pathString, sourcesPath.pathString) == 0 else {
                let code = errno
                try? await fileSystem.remove(staged)
                throw SetupCacheCommandServiceError.registryNotReplaced(sourcesPath.pathString, code)
            }
        }
    }

    /// Serializes cooperating processes using an advisory lock. Keep the lock
    /// file in place: deleting it would let another process lock a different inode.
    /// Closing the descriptor releases the lock, including when setup crashes.
    private func withFileLock(at lockPath: AbsolutePath, _ body: () async throws -> Void) async throws {
        let descriptor = open(lockPath.pathString, O_CREAT | O_RDWR, 0o644)
        guard descriptor >= 0 else {
            throw SetupCacheCommandServiceError.fileNotLocked(lockPath.pathString, errno)
        }
        defer { close(descriptor) }
        // Setup can hold this lock across proxy shutdown and readiness waits.
        // Poll without blocking a cooperative executor thread, and allow cancellation.
        while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            let code = errno
            guard code == EWOULDBLOCK || code == EINTR else {
                throw SetupCacheCommandServiceError.fileNotLocked(lockPath.pathString, code)
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        defer { flock(descriptor, LOCK_UN) }
        try Task.checkCancellation()
        try await body()
    }

    private func ensureCacheDaemonIsListening(
        label: String,
        socketPath: AbsolutePath,
        displacing displacedProcessIdentifier: Int32?
    ) async throws {
        if await isCacheDaemonReady(label: label, socketPath: socketPath, displacing: displacedProcessIdentifier) {
            return
        }

        Logger.current.debug(
            "The Xcode cache daemon did not start listening at \(socketPath.pathString). Restarting \(label) once."
        )
        do {
            try await launchAgentService.restartLaunchAgent(label: label)
            if await isCacheDaemonReady(label: label, socketPath: socketPath, displacing: displacedProcessIdentifier) {
                return
            }
        } catch {
            Logger.current.debug("Could not restart \(label): \(error.localizedDescription)")
        }

        try? await launchAgentService.teardownLaunchAgent(
            label: label,
            plistFileName: "\(label).plist"
        )
        let logPath = Environment.current.stateDirectory.appending(component: "\(label).stderr.log")
        throw SetupCacheCommandServiceError.cacheDaemonNotReady(
            label: label,
            socketPath: socketPath.pathString,
            logPath: logPath.pathString
        )
    }

    /// The socket answering is not on its own evidence that the daemon this setup
    /// installed is the one serving it: a daemon booted out moments ago goes on
    /// accepting connections until it leaves, so its socket confirms a
    /// configuration that never took effect. Pairing the socket with the process
    /// behind the label is what tells the two apart, and what lets a connection
    /// answered by the outgoing daemon reach the restart above instead of being
    /// reported as success.
    private func isCacheDaemonReady(label: String, socketPath: AbsolutePath, displacing displaced: Int32?) async -> Bool {
        guard await cacheSocketService.waitUntilListening(at: socketPath, timeout: cacheDaemonStartupTimeout) else {
            return false
        }
        return await launchAgentService.runningProcessIdentifier(label: label) != displaced
    }

    func run(
        path: String?,
        keepRunning: Bool = false
    ) async throws {
        let path = try await Environment.current.pathRelativeToWorkingDirectory(path)
        let config = try await configLoader.loadConfig(path: path)

        guard let fullHandle = config.fullHandle else {
            throw SetupCacheCommandServiceError.missingFullHandle
        }

        let serverURL = try serverEnvironmentService.url(configServerURL: config.url)

        let networkTrusted = try await ServerCacheAccessMode.usesNetworkTrust(
            serverURL: serverURL, authenticationController: serverAuthenticationController
        )
        if !networkTrusted,
           try await serverAuthenticationController.authenticationToken(serverURL: serverURL) == nil
        {
            throw SetupCacheCommandServiceError.notAuthenticated
        }

        let casPlugin = try await installCache(
            config: config, fullHandle: fullHandle, path: path, serverURL: serverURL, networkTrusted: networkTrusted,
            keepRunning: keepRunning
        )

        if try await manifestLoader.hasRootManifest(at: path) {
            if let generationOptions = config.project.generatedProject?.generationOptions,
               generationOptions.enableCaching == true
            {
                AlertController.current.success(
                    .alert(
                        "Xcode Cache has been enabled 🎉",
                        takeaways: [
                            "Learn more in the \(.link(title: "Xcode cache docs", href: "https://tuist.dev/en/docs/guides/features/cache/xcode-cache"))",
                            "Xcode Cache is set up; `tuist generate` wires it into your project automatically",
                        ]
                    )
                )
            } else {
                Logger.current.info(
                    """
                    Xcode Cache setup is almost complete!

                    To enable Xcode Cache for this project, set the enableCaching property in your Tuist.swift file to true:

                    let tuist = Tuist(
                        fullHandle: "\(fullHandle)",
                        project: .tuist(
                            generationOptions: .options(
                                enableCaching: true
                            )
                        )
                    )

                    Xcode Cache is set up; `tuist generate` will wire it into your project.
                    """
                )
            }
        } else {
            let proxySocketPath = Environment.current.casProxySocketPathString()
            // Resolved before the log call: `Logger.info` takes an autoclosure,
            // which can't await.
            let prefixMapping = await prefixMappingInstructions()
            let (pluginPath, missingPluginNote) = pluginPathInstructions(casPlugin)
            Logger.current.info(
                """
                Xcode Cache setup is almost complete!

                For projects not generated by Tuist, set these build settings in the Xcode projects you want to cache:
                COMPILATION_CACHE_ENABLE_CACHING=YES
                COMPILATION_CACHE_ENABLE_PLUGIN=YES
                COMPILATION_CACHE_PLUGIN_PATH=\(pluginPath)
                COMPILATION_CACHE_REMOTE_SERVICE_PATH=\(proxySocketPath)
                COMPILATION_CACHE_ENABLE_DETACHED_KEY_QUERIES=YES
                COMPILATION_CACHE_ENABLE_DIAGNOSTIC_REMARKS=YES
                OTHER_SWIFT_FLAGS=$(inherited) -cas-plugin-option tuist-instance=\(fullHandle)\(prefixMapping)

                `COMPILATION_CACHE_REMOTE_SERVICE_PATH` is what lets C, Objective-C and precompiled modules be shared too. Without it only Swift is shared, and a machine with a cold cache recompiles the rest.

                `COMPILATION_CACHE_ENABLE_DETACHED_KEY_QUERIES` lets the remote cache lookups for those compilations run at the same time instead of a few at a time.

                `COMPILATION_CACHE_ENABLE_PLUGIN`, `COMPILATION_CACHE_PLUGIN_PATH`, `COMPILATION_CACHE_REMOTE_SERVICE_PATH` and `COMPILATION_CACHE_ENABLE_DETACHED_KEY_QUERIES` are not directly exposed by Xcode; add them as user-defined build settings.\
                \(missingPluginNote)
                """
            )
        }
    }

    private func installCache(
        config: Tuist,
        fullHandle: String,
        path: AbsolutePath,
        serverURL: URL,
        networkTrusted: Bool,
        keepRunning: Bool
    ) async throws -> AbsolutePath? {
        let trunk = networkTrusted ? nil : await trunkBranch(fullHandle: fullHandle, serverURL: serverURL)
        let branch = await ciBranch(sourceRoot: path)
        let installationDirectory = Environment.current.casPluginInstallPath().parentDirectory
        try await fileSystem.makeDirectory(at: installationDirectory)
        var casPlugin: AbsolutePath?
        // Serialize setups that honor this lock. Older CLIs and active builds
        // do not participate, so setup must still run only when builds are idle.
        try await withFileLock(at: installationDirectory.appending(component: "cas-setup.lock")) {
            // Register before starting the proxy, whose startup snapshot must use
            // the project's trunk and upload policy from its very first request.
            try await registerSource(
                fullHandle: fullHandle,
                trunk: trunk,
                branch: branch,
                upload: config.xcodeCache.upload,
                storeSizeLimit: config.xcodeCache.storeSizeLimit
            )
            guard let executable = Environment.current.currentExecutablePath() else {
                throw LaunchAgentServiceError.missingExecutablePath
            }
            if usesManagedLauncher {
                _ = try await installationStore.update(
                    executable: executable,
                    tuistVersion: tuistVersion,
                    onlyIfInstalled: false
                )
            }
            let started = try await installProxy(
                fullHandle: fullHandle, serverURL: serverURL, executable: executable, keepRunning: keepRunning
            )
            // Managed plugins belong to the proxy that actually adopted the target,
            // not to setup's selected version. A current older proxy may still be draining.
            if !usesManagedLauncher {
                // Disable automatic selection only after the replacement is ready.
                // Failed readiness must not also discard the previous launch files.
                try await installationStore.invalidate()
                if started { casPlugin = try await installCASPlugin() }
                else if try await fileSystem.exists(Environment.current.casPluginInstallPath()) {
                    casPlugin = Environment.current.casPluginInstallPath()
                }
            } else if try await fileSystem.exists(Environment.current.casPluginInstallPath()) {
                casPlugin = Environment.current.casPluginInstallPath()
            }
        }
        return casPlugin
    }

    /// The `COMPILATION_CACHE_PLUGIN_PATH` value for the manual build-setting
    /// instructions, and a note to append to them when there is no plugin to point at.
    private func pluginPathInstructions(_ casPlugin: AbsolutePath?) -> (path: String, missingPluginNote: String) {
        guard let casPlugin else {
            return (
                "<path to libtuist_cas_plugin.dylib>",
                """

                The CAS plugin (libtuist_cas_plugin.dylib) was not found next to `tuist`, so the path above is a placeholder. Reinstall Tuist, or set TUIST_CAS_PLUGIN_PATH to the dylib, and run `tuist setup cache` again.
                """
            )
        }
        return (Environment.current.homeRelativePathString(casPlugin), "")
    }

    /// Copies the CAS plugin that ships with this Tuist to `casPluginInstallPath()` and
    /// returns that path, or `nil` when this Tuist ships no plugin.
    ///
    /// Only explicit custom/source-built setup copies here, after starting its proxy.
    /// Managed releases refresh from the adopting proxy instead. Rename preserves
    /// the inode of a plugin already loaded by a compiler.
    private func installCASPlugin() async throws -> AbsolutePath? {
        guard let plugin = try await resourceLocator.casPlugin() else { return nil }
        let installPath = Environment.current.casPluginInstallPath()
        let pluginData = try await fileSystem.readFile(at: plugin)
        if (try? await fileSystem.readFile(at: installPath)) == pluginData {
            return installPath
        }

        let staged = installPath.parentDirectory
            .appending(component: "\(installPath.basename).\(UUID().uuidString)")
        try await fileSystem.copy(plugin, to: staged)
        guard rename(staged.pathString, installPath.pathString) == 0 else {
            let code = errno
            try? await fileSystem.remove(staged)
            throw SetupCacheCommandServiceError.casPluginNotInstalled(installPath.pathString, code)
        }
        return installPath
    }

    /// The prefix-mapping settings to append to the manual build-setting
    /// instructions, or an empty string on Xcode versions that don't implement
    /// them.
    ///
    /// Without these, a compilation-cache key embeds absolute paths — most
    /// importantly DerivedData's — so the same compilation caches under a
    /// different key on every machine and artifacts can't be reused between
    /// developers or between local and CI. Xcode 27 (Swift 6.4) is the first
    /// version whose build system implements the source/build directory mappings,
    /// and Apple ships them off by default (staged adoption), so they have to be
    /// opted into. `tuist generate` sets them automatically; this is the
    /// equivalent for projects Tuist doesn't generate.
    private func prefixMappingInstructions() async -> String {
        guard let version = try? await xcodeController.selectedVersion(),
              version >= Version(27, 0, 0)
        else { return "" }
        return """

        SWIFT_ENABLE_PREFIX_MAPPING=$(TUIST_PREFIX_MAPPING_FOR_COVERAGE_$(CLANG_COVERAGE_MAPPING))
        SWIFT_ENABLE_PROJECT_PREFIX_MAPPING=YES
        CLANG_ENABLE_PREFIX_MAPPING=$(TUIST_PREFIX_MAPPING_FOR_COVERAGE_$(CLANG_COVERAGE_MAPPING))
        CLANG_ENABLE_PROJECT_PREFIX_MAPPING=YES
        TUIST_PREFIX_MAPPING_FOR_COVERAGE_=YES
        TUIST_PREFIX_MAPPING_FOR_COVERAGE_NO=YES
        TUIST_PREFIX_MAPPING_FOR_COVERAGE_YES=NO

        The four *_PREFIX_MAPPING settings make cache keys independent of where the project and DerivedData live, so artifacts are reusable across machines and CI. They are Xcode 27+ only, are not exposed by Xcode (add them as user-defined build settings), and enabling them changes every cache key — the next build re-populates the cache from cold, once. The TUIST_PREFIX_MAPPING_FOR_COVERAGE_* settings turn prefix mapping off in builds that gather code coverage, whose reports would otherwise leave out every source compiled with it. When you pass these settings to xcodebuild on the command line, single-quote the ones that contain $(...) so the shell doesn't expand them.
        """
    }

    /// Records the self-hosted GitHub Actions job this runs in and returns the file
    /// the proxy watches to stop once every recorded job has ended, or `nil` when it
    /// should keep running.
    ///
    /// The agent holds the job's token, which any later job of the same user could
    /// read from it. Without a token it holds nothing worth stopping for. The job is
    /// recorded either way, because a job with a token may share this proxy and must
    /// not stop it under this one.
    ///
    /// GitHub calls Tuist's own runners self-hosted too. Their machine is discarded
    /// after the job, and its teardown (`dispatch-poll.sh`) still needs the proxy to
    /// drain and prune the store, so the proxy must not stop by itself there.
    private func recordJob(holdsToken: Bool, keepRunning: Bool) async throws -> AbsolutePath? {
        let variables = Environment.current.variables
        guard variables["GITHUB_ACTIONS"] == "true",
              variables["RUNNER_ENVIRONMENT"] != "github-hosted",
              variables["TUIST_RUNNER_DISPATCH_URL"] == nil
        else { return nil }
        guard let job = jobStore.currentJob() else {
            if holdsToken, !keepRunning {
                AlertController.current.warning(.alert(
                    "The Xcode cache service keeps `TUIST_TOKEN` after this job ends, because the runner process of the job was not found. Run `tuist teardown cache` at the end of the job."
                ))
            }
            return nil
        }
        let jobsFile = try await jobStore.record(
            job,
            launchAgent: Environment.current.homeDirectory.appending(
                components: "Library", "LaunchAgents", "\(Environment.current.casProxyLaunchAgentLabel()).plist"
            )
        )
        guard holdsToken, !keepRunning else { return nil }
        Logger.current.info(
            "The Xcode cache service stops when this job ends, so that later jobs can't read its `TUIST_TOKEN`. Jobs that use the cache have to run `tuist setup cache` themselves. To keep the service running instead, pass `--keep-running` or set `TUIST_SETUP_CACHE_KEEP_RUNNING=1`."
        )
        return jobsFile
    }

    /// Installs the machine-wide CAS proxy: one launchd agent that
    /// multiplexes every project on the machine by instance.
    private func installProxy(
        fullHandle: String,
        serverURL: URL,
        executable: AbsolutePath,
        keepRunning: Bool
    ) async throws -> Bool {
        let accountHandle = fullHandle.split(separator: "/").first.map(String.init)

        let directory = Environment.current.casPluginInstallPath().parentDirectory
        var programArguments = usesManagedLauncher ? [
            directory.appending(component: "cas-launcher.sh").pathString,
            directory.appending(component: "cas-launch-target.json").pathString,
        ] : ["-c", "exec \"$@\"", "tuist-cas-launcher", executable.pathString]
        programArguments.append(contentsOf: ["cache-proxy", "--url", serverURL.absoluteString])
        if let accountHandle {
            programArguments.append(contentsOf: ["--account", accountHandle])
        }

        var environmentVariables: [String: String] = [:]
        // The proxy fetches and refreshes its bearer itself by shelling out to
        // `tuist auth token`. On CI, where the credential is an environment token
        // rather than a keychain session, seed it directly. `TUIST_TOKEN` is
        // forwarded alongside `TUIST_CAS_TOKEN` because the `cache-proxy` wrapper
        // gates on `ServerAuthenticationController.authenticationToken`, whose env
        // lookup reads `TUIST_TOKEN`/`TUIST_CONFIG_TOKEN` (not `TUIST_CAS_TOKEN`)
        // before the keychain — and under launchd on CI the keychain is empty, so
        // without this the wrapper exits cleanly and the proxy never starts.
        if let token = Environment.current.tuistVariables[Constants.EnvironmentVariables.token] {
            environmentVariables["TUIST_CAS_TOKEN"] = token
            environmentVariables[Constants.EnvironmentVariables.token] = token
        } else if let token = Environment.current.tuistVariables[Constants.EnvironmentVariables.deprecatedToken] {
            AlertController.current
                .warning("Use `TUIST_TOKEN` environment variable instead of `TUIST_CONFIG_TOKEN` to authenticate on the CI")
            environmentVariables["TUIST_CAS_TOKEN"] = token
            environmentVariables[Constants.EnvironmentVariables.token] = token
        }

        if let jobsFile = try await recordJob(
            holdsToken: environmentVariables["TUIST_CAS_TOKEN"] != nil,
            keepRunning: keepRunning
        ) {
            environmentVariables["TUIST_CAS_JOBS_FILE"] = jobsFile.pathString
        }

        // The proxy runs as a launchd agent that does not inherit the caller's
        // environment. Forward the client feature flags so it behaves like the
        // rest of the CLI.
        for (key, value) in ClientFeatureFlags.environmentVariables() {
            environmentVariables[key] = value
        }

        // Forward the cache-endpoint override. The runner-cache dispatch hands
        // runners the private-network cache as a hard TUIST_CACHE_ENDPOINT
        // override, which CacheURLStore honors when the proxy resolves its
        // endpoint at launch.
        if let cacheEndpoint = Environment.current.variables["TUIST_CACHE_ENDPOINT"] {
            environmentVariables["TUIST_CACHE_ENDPOINT"] = cacheEndpoint
        }
        // Without this the agent falls back to `<socket>.registry` and never reads
        // the sources file written beside the override above.
        if let registry = Environment.current.variables["TUIST_CAS_PROXY_REGISTRY"] {
            environmentVariables["TUIST_CAS_PROXY_REGISTRY"] = registry
        }
        // The proxy's diagnostics (the `incomplete closure` shapes and the
        // periodic stats line) are written only to the file this variable names,
        // never to stdout or stderr, so without forwarding it there is no way to
        // turn them on for a proxy running under launchd.
        if let logPath = Environment.current.variables["TUIST_CAS_LOG"] {
            environmentVariables["TUIST_CAS_LOG"] = logPath
        } else if Environment.current.isCI {
            // The counters that tell the CAS failure shapes apart are written ONLY
            // to this file, so a variable nobody knew to set is off during every
            // incident that needs it. What makes defaulting it acceptable is that
            // the plugin bounds the file, truncating it in place past a cap.
            //
            // Only the PROXY's half is defaulted here. The plugin resolves the same
            // path itself (`default_log_path`), which is what covers the compiler
            // frontends however `xcodebuild` was invoked, including workflows that
            // generate and then drive `xcodebuild` or Fastlane directly. The proxy
            // cannot do the same because launchd hands it no CI markers to key on.
            //
            // CI only, and deliberately not on developer machines: the proxy there
            // is a long-lived LaunchAgent, so even a bounded file is state we would
            // create on every `tuist setup cache` for a reader who never asked for
            // it. A CI machine is ephemeral and the job bounds it.
            environmentVariables["TUIST_CAS_LOG"] = Environment.current.casLogPath().pathString
        }
        // A fresh CI machine fetches artifact bytes while Xcode plans the build, so
        // it does not pay for demand reads on each cache hit. A machine whose
        // compilation cache already sits on a durable store, such as a Tuist
        // runner's attached volume, prefetches only keys: its bytes are mostly
        // local, and a full prefetch competes with the reads the build waits on.
        // On Riverside's runners it raised the share of remote reads over 150 ms
        // from 1% to 11%.
        if let prefetch = Environment.current.variables["TUIST_CAS_PREFETCH"] {
            environmentVariables["TUIST_CAS_PREFETCH"] = prefetch
        } else if Environment.current.isCI {
            let hasDurableStore = !(Environment.current.variables["TUIST_COMPILATION_CACHE_CAS_PATH"] ?? "").isEmpty
            environmentVariables["TUIST_CAS_PREFETCH"] = hasDurableStore ? "keys" : "full"
        }

        // Keeps the post-quantum key share out of the proxy's TLS handshake with
        // the cache, for networks whose middleboxes drop the larger ClientHello.
        if let classicalKeyExchange = Environment.current.variables["TUIST_CAS_CLASSICAL_KEY_EXCHANGE"] {
            environmentVariables["TUIST_CAS_CLASSICAL_KEY_EXCHANGE"] = classicalKeyExchange
        }

        for key in ["TUIST_CAS_PLUGIN_PATH", "TUIST_CAS_PROXY_PATH", "TUIST_CAS_UPSTREAM_PLUGIN"] {
            if let value = Environment.current.variables[key] {
                environmentVariables[key] = value
            }
        }

        // The proxy loads its CAS plugin from this Xcode once, when it starts, and
        // launchd would otherwise hand it the system-wide selection even when this
        // job selected another Xcode through `DEVELOPER_DIR`. Passing it also makes
        // a switch to another Xcode a changed configuration, which a running proxy
        // has to be restarted for.
        let developerDirectory = try? await xcodeController.developerDirectory()
        if let developerDirectory {
            environmentVariables["DEVELOPER_DIR"] = developerDirectory.pathString
        }

        // One proxy per machine. Boot out any legacy per-project cache daemon so
        // the two do not both run.
        let legacyLabel = Environment.current.cacheLaunchAgentLabel(for: fullHandle)
        try? await launchAgentService.teardownLaunchAgent(
            label: legacyLabel,
            plistFileName: "\(legacyLabel).plist"
        )

        let label = Environment.current.casProxyLaunchAgentLabel()
        let socketPath = Environment.current.casProxySocketPath()

        // Every CI job runs this, and between two jobs on one machine what differs
        // is usually only what `registerSource` wrote, which a running proxy reads
        // by itself (the upload policy included). Reinstalling the proxy then
        // changes nothing but its process, and puts the job through a bootout
        // for nothing.
        // The pointer is intentionally not a launch input: the running proxy adopts
        // it only after its requests and publications drain, without a setup restart.
        var launchInputs = usesManagedLauncher ? [directory.appending(component: "cas-launcher.sh")] : [executable]
        if usesManagedLauncher, try await !fileSystem.exists(Environment.current.casPluginInstallPath()) {
            // A missing input makes the agent stale, so explicit idle setup can
            // restart the selected proxy to retry a missing/failed plugin refresh.
            launchInputs.append(Environment.current.casPluginInstallPath())
        }
        if !usesManagedLauncher {
            if let proxy = try await resourceLocator.casProxy() { launchInputs.append(proxy) }
            if let plugin = try await resourceLocator.casPlugin() { launchInputs.append(plugin) }
        }
        if let developerDirectory {
            let upstream = developerDirectory.appending(components: "usr", "lib", "libToolchainCASPlugin.dylib")
            if try await fileSystem.exists(upstream) { launchInputs.append(upstream) }
        }
        if await launchAgentService.isLaunchAgentCurrent(
            label: label,
            plistFileName: "\(label).plist",
            programArguments: programArguments,
            environmentVariables: environmentVariables,
            launchInputs: launchInputs
        ), await isCacheDaemonReady(label: label, socketPath: socketPath, displacing: nil) {
            Logger.current.debug("\(label) is already running this configuration. Leaving it running.")
            return false
        }

        let displacedProcessIdentifier = try await launchAgentService.setupLaunchAgent(
            label: label,
            plistFileName: "\(label).plist",
            programArguments: programArguments,
            environmentVariables: environmentVariables
        )
        try await ensureCacheDaemonIsListening(
            label: label,
            socketPath: socketPath,
            displacing: displacedProcessIdentifier
        )
        return true
    }
}
