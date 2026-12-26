import Foundation
import TuistConfigLoader
import TuistEnvironment
import TuistHTTP
import TuistServer
#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#elseif os(Windows)
    import WinSDK
#endif

enum RemoteXcodeBuildError: LocalizedError, Equatable {
    case missingProject
    case missingAction
    case missingScheme
    case unsupportedArgument(String)
    case notAGitRepository
    case git(String)
    case jobFailed(conclusion: String)
    case missingGradleArguments
    case missingGradleWrapper

    var errorDescription: String? {
        switch self {
        case .missingProject:
            "Remote builds need the project's full handle: set `project` in tuist.toml or `fullHandle` in Tuist.swift."
        case .missingAction:
            "Pass `build` or `test`, such as `tuist xcodebuild build -scheme App --remote`."
        case .missingScheme: "Pass the scheme to build with -scheme."
        case let .unsupportedArgument(argument):
            "Remote builds don't support \(argument) yet. They take -scheme, -configuration, -destination, -workspace, -project and -only-testing."
        case .notAGitRepository: "Remote builds send the repository's changes, so run them inside a Git repository."
        case let .git(message): "Git failed: \(message)"
        case let .jobFailed(conclusion): "The remote job finished as \(conclusion)."
        case .missingGradleArguments: "Pass the tasks to run, such as `tuist gradle :app:assembleDebug --remote`."
        case .missingGradleWrapper:
            "Remote Gradle builds run the project's Gradle wrapper, and there is no gradlew in this directory or above it in the repository."
        }
    }
}

/// `tuist xcodebuild build|test --remote`: sends HEAD and the worktree's changes to Tuist, which builds
/// or tests the scheme on a macOS runner (`Tuist.Runners.RemoteBuilds`), and follows the job.
struct RemoteXcodeBuildService {
    struct Request: Equatable {
        var action: String
        var scheme: String
        var configuration: String?
        var destination: String?
        var workspace: String?
        var project: String?
        var onlyTesting: [String] = []
    }

    struct Options: Equatable {
        var detach = false
        var preview = true
        var path: String?
    }

    private let configLoader: ConfigLoading
    private let serverEnvironmentService: ServerEnvironmentServicing
    private let fullHandleService: FullHandleServicing
    private let remoteBuildsService: RemoteBuildsServicing

    init(
        configLoader: ConfigLoading = ConfigLoader(),
        serverEnvironmentService: ServerEnvironmentServicing = ServerEnvironmentService(),
        fullHandleService: FullHandleServicing = FullHandleService(),
        remoteBuildsService: RemoteBuildsServicing = RemoteBuildsService()
    ) {
        self.configLoader = configLoader
        self.serverEnvironmentService = serverEnvironmentService
        self.fullHandleService = fullHandleService
        self.remoteBuildsService = remoteBuildsService
    }

    /// Parses xcodebuild's own arguments, which remote builds pass on as fields rather than as a command line.
    static func request(from arguments: [String]) throws -> Request {
        var action: String?
        var values: [String: String] = [:]
        var onlyTesting: [String] = []
        var index = 0
        let valued = ["-scheme", "-configuration", "-destination", "-workspace", "-project"]
        while index < arguments.count {
            let argument = arguments[index]
            if ["build", "test"].contains(argument), action == nil {
                action = argument
            } else if valued.contains(argument), index + 1 < arguments.count {
                values[argument] = arguments[index + 1]
                index += 1
            } else if argument == "-only-testing", index + 1 < arguments.count {
                onlyTesting.append(arguments[index + 1])
                index += 1
            } else if argument.hasPrefix("-only-testing:") {
                onlyTesting.append(String(argument.dropFirst("-only-testing:".count)))
            } else {
                throw RemoteXcodeBuildError.unsupportedArgument(argument)
            }
            index += 1
        }
        guard let action else { throw RemoteXcodeBuildError.missingAction }
        guard let scheme = values["-scheme"] else { throw RemoteXcodeBuildError.missingScheme }
        return Request(
            action: action,
            scheme: scheme,
            configuration: values["-configuration"],
            destination: values["-destination"],
            workspace: values["-workspace"],
            project: values["-project"],
            onlyTesting: onlyTesting
        )
    }

    func run(_ request: Request, options: Options) async throws {
        try await submit(options: options, workPrefix: "/Users/runner/work/") { context in
            .init(
                action: request.action == "test" ? .test : .build,
                commit_sha: context.snapshot.base,
                config: context.repositoryConfig,
                configuration: request.configuration,
                destination: request.destination,
                idempotency_key: UUID().uuidString,
                only_testing: request.onlyTesting.isEmpty ? nil : request.onlyTesting,
                preview: options.preview ? nil : false,
                project: context.projectHandle,
                project_path: try request.project.map { try context.git.relative($0, root: context.root) },
                ref: context.snapshot.ref,
                scheme: request.scheme,
                source_bundle: true,
                source_id: "",
                workspace: try request.workspace.map { try context.git.relative($0, root: context.root) }
            )
        } next: { previewID in
            "tuist simulator install <simulator> --preview \(previewID)"
        }
    }

    /// `tuist gradle <tasks> --remote`: the Gradle wrapper nearest the directory, up to the repository's root,
    /// runs the arguments on a Linux runner.
    func runGradle(_ arguments: [String], options: Options) async throws {
        guard !arguments.isEmpty else { throw RemoteXcodeBuildError.missingGradleArguments }
        try await submit(options: options, workPrefix: "/home/runner/work/") { context in
            .init(
                action: .gradle,
                arguments: arguments,
                commit_sha: context.snapshot.base,
                config: context.repositoryConfig,
                directory: try Self.gradleWrapperDirectory(from: context.directory, root: context.root),
                idempotency_key: UUID().uuidString,
                preview: options.preview ? nil : false,
                project: context.projectHandle,
                ref: context.snapshot.ref,
                source_bundle: true,
                source_id: ""
            )
        } next: { _ in nil }
    }

    /// The directory, relative to the repository's root, of the nearest `gradlew` from `directory` upwards.
    static func gradleWrapperDirectory(from directory: String, root: String) throws -> String {
        // Resolved, as Git resolves the root: a working directory under /tmp is /private/tmp on macOS.
        var current = URL(fileURLWithPath: directory).resolvingSymlinksInPath()
        let root = URL(fileURLWithPath: root).resolvingSymlinksInPath()
        while true {
            if FileManager.default.fileExists(atPath: current.appendingPathComponent("gradlew").path) {
                guard current.path != root.path else { return "." }
                guard current.pathComponents.starts(with: root.pathComponents) else { break }
                return current.pathComponents.dropFirst(root.pathComponents.count).joined(separator: "/")
            }
            guard current.path != root.path, current.pathComponents.starts(with: root.pathComponents) else { break }
            current = current.deletingLastPathComponent()
        }
        throw RemoteXcodeBuildError.missingGradleWrapper
    }

    struct Context {
        let git: RemoteGit
        let directory: String
        let root: String
        let snapshot: RemoteGit.Snapshot
        let projectHandle: String
        let repositoryConfig: String
    }

    /// Uploads the source, queues the build `request` describes and follows it. `workPrefix` is where the runner
    /// checks repositories out, and `next` the command that uses a Preview.
    private func submit(
        options: Options,
        workPrefix: String,
        request: (Context) throws -> ServerRemoteBuildRequest,
        next: (String) -> String?
    ) async throws {
        let directory = try await Environment.current.pathRelativeToWorkingDirectory(options.path)
        let config = try await configLoader.loadConfig(path: directory)
        guard let fullHandle = config.fullHandle else { throw RemoteXcodeBuildError.missingProject }
        let handle = try fullHandleService.parse(fullHandle)
        let serverURL = try serverEnvironmentService.url(configServerURL: config.url)

        let git = RemoteGit(directory: directory.pathString)
        let root = try git.root()
        let snapshot = try git.snapshot(root: root)
        defer { try? FileManager.default.removeItem(at: snapshot.directory) }
        let configPath = URL(fileURLWithPath: root).appendingPathComponent("tuist.toml").path
        let repositoryConfig = (try? String(contentsOfFile: configPath, encoding: .utf8)) ?? ""

        // Built before the upload, so a request the server could not run fails without sending anything.
        var body = try request(Context(
            git: git,
            directory: directory.pathString,
            root: root,
            snapshot: snapshot,
            projectHandle: handle.projectHandle,
            repositoryConfig: repositoryConfig
        ))

        // The commit travels as a bundle, so the runner never clones the repository, which a private one would
        // need the GitHub App's read access for.
        body.source_id = try await remoteBuildsService.uploadSource(
            accountHandle: handle.accountHandle,
            serverURL: serverURL,
            bundle: snapshot.bundle,
            patch: snapshot.patch
        )
        note(
            "✔ Sent \(snapshot.base.prefix(10)) (\(Self.bytes(snapshot.bundleBytes))) and \(snapshot.changedFiles) changed files (\(Self.bytes(snapshot.patchBytes)))"
        )

        let jobID = try await remoteBuildsService.createRemoteBuild(
            accountHandle: handle.accountHandle,
            serverURL: serverURL,
            request: body
        )
        let remoteBuild = try await remoteBuildsService.getRemoteBuild(
            accountHandle: handle.accountHandle,
            serverURL: serverURL,
            jobID: jobID
        )
        note("✔ Queued job \(jobID)")

        if options.detach {
            print("""

            Dashboard  \(remoteBuild.job_url)
            Terminal   tuist runner job logs \(jobID) --follow
            """)
            return
        }

        let follower = RemoteJobFollower(
            remoteBuildsService: remoteBuildsService,
            accountHandle: handle.accountHandle,
            serverURL: serverURL,
            jobID: jobID,
            pathRewrite: (from: workPrefix, to: root)
        )
        let conclusion = try await follower.follow(cancelOnInterrupt: true)
        let finished = try await remoteBuildsService.getRemoteBuild(
            accountHandle: handle.accountHandle,
            serverURL: serverURL,
            jobID: jobID
        )

        print("")
        if conclusion == "success", let previewURL = finished.preview_url, let previewID = finished.preview_id {
            print("Preview    \(previewURL)")
            print("Dashboard  \(finished.job_url)")
            if let next = next(previewID) { print("\nNext: \(next)") }
        } else {
            print("Dashboard  \(finished.job_url)")
        }
        guard conclusion == "success" else { throw RemoteXcodeBuildError.jobFailed(conclusion: conclusion) }
    }

    static func bytes(_ count: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(count), countStyle: .file)
    }

    private func note(_ message: String) {
        FileHandle.standardError.write(Data("\(message)\n".utf8))
    }
}

/// Streams a runner job's log until it completes. Ctrl-C cancels the job.
struct RemoteJobFollower {
    let remoteBuildsService: RemoteBuildsServicing
    let accountHandle: String
    let serverURL: URL
    let jobID: Int
    /// The remote checkout's prefix and the local root, so compiler paths open in a local editor.
    var pathRewrite: (from: String, to: String)?

    /// Returns the job's conclusion.
    func follow(cancelOnInterrupt: Bool) async throws -> String {
        #if os(Windows)
            if cancelOnInterrupt {
                Self.lock.withLock { Self.active = self }
                SetConsoleCtrlHandler(Self.handler, true)
            }
            defer {
                if cancelOnInterrupt {
                    SetConsoleCtrlHandler(Self.handler, false)
                    Self.lock.withLock { Self.active = nil }
                }
            }
        #else
            let interrupts = cancelOnInterrupt ? onInterrupt() : []
            defer { interrupts.forEach { $0.cancel() } }
        #endif

        var offset = 0
        while true {
            let job = try await remoteBuildsService.getRunnerJob(
                accountHandle: accountHandle,
                serverURL: serverURL,
                jobID: jobID
            )
            let lines = try await remoteBuildsService.listRunnerJobLogs(
                accountHandle: accountHandle,
                serverURL: serverURL,
                jobID: jobID,
                offset: offset
            )
            for line in lines {
                print(rewrite(line.message))
            }
            offset += lines.count
            if job.status == "completed", lines.isEmpty {
                return job.conclusion
            }
            if lines.count < 500 {
                try await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
    }

    private func rewrite(_ message: String) -> String {
        guard let pathRewrite, let range = message.range(of: pathRewrite.from) else { return message }
        // /Users/runner/work/<name>/<name>/Sources/... → <root>/Sources/...
        let rest = message[range.upperBound...].split(separator: "/", maxSplits: 2, omittingEmptySubsequences: false)
        guard rest.count == 3 else { return message }
        return message[..<range.lowerBound] + pathRewrite.to + "/" + rest[2]
    }

    #if os(Windows)
        private static let lock = NSLock()
        private static var active: RemoteJobFollower?
        private static let handler: PHANDLER_ROUTINE = { event in
            guard event == CTRL_C_EVENT || event == CTRL_BREAK_EVENT,
                  let job = RemoteJobFollower.lock.withLock({ RemoteJobFollower.active }) else { return false }
            Task {
                FileHandle.standardError.write(Data("\nCancelling job \(job.jobID)...\n".utf8))
                try? await job.remoteBuildsService.cancelRunnerJob(
                    accountHandle: job.accountHandle, serverURL: job.serverURL, jobID: job.jobID
                )
                ExitProcess(130)
            }
            return true
        }
    #else
        private func onInterrupt() -> [any DispatchSourceSignal] {
            let service = remoteBuildsService
            let (accountHandle, serverURL, jobID) = (accountHandle, serverURL, jobID)
            return [SIGINT, SIGTERM].map { signalNumber in
                signal(signalNumber, SIG_IGN)
                let source = DispatchSource.makeSignalSource(signal: signalNumber, queue: .global())
                source.setEventHandler {
                    Task {
                        FileHandle.standardError.write(Data("\nCancelling job \(jobID)...\n".utf8))
                        try? await service.cancelRunnerJob(accountHandle: accountHandle, serverURL: serverURL, jobID: jobID)
                        exit(128 + signalNumber)
                    }
                }
                source.setCancelHandler { signal(signalNumber, SIG_DFL) }
                source.resume()
                return source
            }
        }
    #endif
}

/// The Git a remote build needs: HEAD as a bundle of that commit alone, and a binary patch from it to the worktree,
/// untracked files included. Both are made in scratch space (an index, a repository) so the user's staging area and
/// refs are untouched.
struct RemoteGit {
    struct Snapshot {
        let base: String
        let ref: String?
        let directory: URL
        let bundle: URL
        let bundleBytes: Int
        let patch: URL
        let patchBytes: Int
        let changedFiles: Int
    }

    /// The bundle's one ref, which the runner fetches (`tuist-job-runner`).
    static let bundleRef = "refs/tuist/remote-build"

    let directory: String

    func root() throws -> String {
        do {
            return try run(["rev-parse", "--show-toplevel"], in: directory)
        } catch { throw RemoteXcodeBuildError.notAGitRepository }
    }

    func relative(_ path: String, root: String) throws -> String {
        #if os(Windows)
            let base = URL(fileURLWithPath: directory, isDirectory: true)
            let absolute = URL(fileURLWithPath: path, relativeTo: base).standardized.path.replacingOccurrences(
                of: "\\",
                with: "/"
            )
        #else
            let absolute = path.hasPrefix("/") ? path : URL(fileURLWithPath: directory).appendingPathComponent(path).standardized
                .path
        #endif
        guard absolute.hasPrefix(root + "/") else { return path }
        return String(absolute.dropFirst(root.count + 1))
    }

    func snapshot(root: String) throws -> Snapshot {
        let base = try run(["rev-parse", "HEAD"], in: root)
        let branch = try? run(["symbolic-ref", "--quiet", "--short", "HEAD"], in: root)

        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("tuist-remote-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)

        // A depth-1 fetch into a scratch repository leaves the commit without its history, which the runner marks
        // shallow, so the upload is one tree rather than the repository.
        let bundleRepository = scratch.appendingPathComponent("bundle-repository").path
        let bundle = scratch.appendingPathComponent("source.bundle")
        _ = try run(["init", "--quiet", bundleRepository], in: root)
        _ = try run(
            ["-c", "protocol.version=2", "fetch", "--quiet", "--no-tags", "--depth=1", root, base],
            in: bundleRepository
        )
        _ = try run(["update-ref", Self.bundleRef, base], in: bundleRepository)
        _ = try run(["bundle", "create", "--quiet", bundle.path, Self.bundleRef], in: bundleRepository)
        try? FileManager.default.removeItem(atPath: bundleRepository)
        let bundleBytes = (try? FileManager.default.attributesOfItem(atPath: bundle.path)[.size] as? Int) ?? 0

        let index = scratch.appendingPathComponent("index").path
        let environment = ["GIT_INDEX_FILE": index]
        _ = try run(["read-tree", "HEAD"], in: root, environment: environment)
        _ = try run(["add", "-A"], in: root, environment: environment)
        let names = try run(["diff", "--cached", "--name-only", base], in: root, environment: environment)
        let patch = scratch.appendingPathComponent("changes.patch")
        let data = try runData(
            ["diff", "--cached", "--binary", "--no-color", "--no-ext-diff", base],
            in: root,
            environment: environment
        )
        try data.write(to: patch)
        try? FileManager.default.removeItem(atPath: index)
        return Snapshot(
            base: base,
            ref: branch.map { "refs/heads/\($0)" },
            directory: scratch,
            bundle: bundle,
            bundleBytes: bundleBytes,
            patch: patch,
            patchBytes: data.count,
            changedFiles: names.split(separator: "\n").count
        )
    }

    private func run(_ arguments: [String], in directory: String, environment: [String: String] = [:]) throws -> String {
        let data = try runData(arguments, in: directory, environment: environment)
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func runData(_ arguments: [String], in directory: String, environment: [String: String] = [:]) throws -> Data {
        let process = Process()
        #if os(Windows)
            let path = ProcessInfo.processInfo.environment.first { $0.key.uppercased() == "PATH" }?.value ?? ""
            guard let executable = path.split(separator: ";").lazy.map({
                URL(fileURLWithPath: String($0)).appendingPathComponent("git.exe")
            }).first(where: { FileManager.default.fileExists(atPath: $0.path) }) else {
                throw RemoteXcodeBuildError.git("Could not find git.exe on PATH.")
            }
            process.executableURL = executable
            process.arguments = ["-C", directory] + arguments
        #else
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = ["git", "-C", directory] + arguments
        #endif
        process.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 }
        let output = Pipe()
        let error = Pipe()
        process.standardOutput = output
        process.standardError = error
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        let errorData = error.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw RemoteXcodeBuildError
                .git(String(decoding: errorData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return data
    }
}
