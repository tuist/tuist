#if canImport(TuistGit)
    import Foundation
    import Mockable
    import Path
    import TuistAlert
    import TuistEnvironment
    import TuistGit
    import TuistLogging
    import TuistSupport

    /// A run's Git history as collected from the checkout: the payload sent with the run, the
    /// commits to upload to the server's graph, the remote that names the repository, and the
    /// settings that bounded both.
    public struct CollectedGitHistory: Equatable, Sendable {
        public let payload: TestRunGitHistory
        public let history: GitHistory
        public let branch: String?
        /// The remote the repository is known by on the server; nil when the checkout has none.
        public let repositoryURL: String?
        public let settings: GitHistorySettings
        /// When the checkout's head was read: the server moves the branch only on an observation no
        /// older than the one that last moved it, so a late upload cannot move it back.
        public let observedAt: Date
        /// Whether `settings` are the server's. The combined upload (`sync`) is sized by them, so
        /// without them it isn't attempted.
        var settingsFetched = true
    }

    /// What became of the checked-out commit's files on the server (`storeCommitFiles`).
    public enum CommitFilesStatus: Equatable, Sendable {
        /// The server has them and can diff them.
        case stored
        /// Uploaded, but the server is still writing them, so they can't be diffed yet.
        case pending
        /// The server predates commit files (404).
        case unsupported
        /// They couldn't be uploaded: no remote URL, a failed upload, a status the client didn't
        /// expect.
        case failed(String)
    }

    /// Collects a run's Git history from the checkout, within the limits the server sets, and uploads
    /// what the server's graph lacks: the commits and branch heads before the server is asked anything
    /// that reads the graph (`publish`), and the commit's file listing once the run exists, when the
    /// checkout is clean. With coverage, servers that store commit files get the commits and the
    /// checked-out commit's files together instead (`sync`, `storeCommitFiles`, `uploadFiles`), as a
    /// diff from a commit they know. A process collects and publishes a checkout's history once
    /// (`GitHistoryCache`). Both are best effort: a run is never lost to a history problem, and
    /// whatever could not be collected is reported with the run so the server can complete it from
    /// the VCS provider.
    @Mockable
    public protocol GitHistoryServicing {
        /// `coverage` is whether the run uploads coverage (`UploadResultBundleService.uploadsCoverage`).
        func collect(
            gitInfo: GitInfo,
            workingDirectory: AbsolutePath,
            fullHandle: String,
            serverURL: URL,
            coverage: Bool
        ) async -> CollectedGitHistory?

        /// Collects the history and uploads its commits and branch heads, once per process.
        func publish(
            gitInfo: GitInfo,
            workingDirectory: AbsolutePath,
            fullHandle: String,
            serverURL: URL,
            coverage: Bool
        ) async -> CollectedGitHistory?

        func upload(
            _ collected: CollectedGitHistory?,
            workingDirectory: AbsolutePath,
            fullHandle: String,
            serverURL: URL,
            coverage: Bool
        ) async

        /// `publish`, and, with coverage, the checked-out commit's files in the same requests: one
        /// `findMissingGitHistory` asks which commits and whether the commit's files the server lacks,
        /// the files go to the URL it signs (`storeCommitFiles`' format), and `uploadGitHistory` stores
        /// the commits, the branch heads and the files together. Once per process; the process then
        /// knows whether the files were stored, so neither selection nor the report asks again.
        /// Without coverage, or against a server without the combined endpoints, it is `publish`.
        func sync(
            gitInfo: GitInfo,
            workingDirectory: AbsolutePath,
            fullHandle: String,
            serverURL: URL,
            coverage: Bool
        ) async -> CollectedGitHistory?

        /// Stores the files of the checked-out commit `sha` when the server lacks them: Git's raw diff
        /// from the base the server offers that changes the fewest paths, or the whole tree, raw-DEFLATE
        /// compressed through the URL the server signs, then `uploadCommitFiles`. A diff the server
        /// finds no longer applies is sent again as the tree. Returns `.stored` at once when this
        /// process's `sync` stored them. `parentSHAs` place a commit the server's graph lacks.
        func storeCommitFiles(
            sha: String,
            parentSHAs: [String],
            repositoryURL: String?,
            workingDirectory: AbsolutePath,
            fullHandle: String,
            serverURL: URL
        ) async -> CommitFilesStatus

        /// After the run: the commits and branch heads unless they're up, and, with coverage, the
        /// commit's files unless this process stored them (`storeCommitFiles`), or, to a server
        /// without commit files, a clean checkout's listing.
        func uploadFiles(
            _ collected: CollectedGitHistory?,
            workingDirectory: AbsolutePath,
            fullHandle: String,
            serverURL: URL,
            coverage: Bool
        ) async
    }

    // swiftlint:disable:next type_body_length
    public struct GitHistoryService: GitHistoryServicing {
        private let gitController: GitControlling
        private let settingsService: GetGitHistorySettingsServicing
        private let missingCommitsService: FindMissingCommitsServicing
        private let uploadCommitsService: UploadCommitsServicing
        private let missingListingsService: FindMissingCommitListingsServicing
        private let uploadListingService: UploadCommitListingServicing
        private let missingHistoryService: FindMissingGitHistoryServicing
        private let uploadHistoryService: UploadGitHistoryServicing
        private let missingFilesService: FindMissingCommitFilesServicing
        private let uploadFilesService: UploadCommitFilesServicing
        private let filesStorage: CommitFilesStoring
        private let cache: GitHistoryCache

        public init(
            gitController: GitControlling = GitController(),
            settingsService: GetGitHistorySettingsServicing = GetGitHistorySettingsService(),
            missingCommitsService: FindMissingCommitsServicing = FindMissingCommitsService(),
            uploadCommitsService: UploadCommitsServicing = UploadCommitsService(),
            missingListingsService: FindMissingCommitListingsServicing = FindMissingCommitListingsService(),
            uploadListingService: UploadCommitListingServicing = UploadCommitListingService(),
            missingHistoryService: FindMissingGitHistoryServicing = FindMissingGitHistoryService(),
            uploadHistoryService: UploadGitHistoryServicing = UploadGitHistoryService(),
            missingFilesService: FindMissingCommitFilesServicing = FindMissingCommitFilesService(),
            uploadFilesService: UploadCommitFilesServicing = UploadCommitFilesService(),
            filesStorage: CommitFilesStoring = CommitFilesStorage(),
            cache: GitHistoryCache = .shared
        ) {
            self.gitController = gitController
            self.settingsService = settingsService
            self.missingCommitsService = missingCommitsService
            self.uploadCommitsService = uploadCommitsService
            self.missingListingsService = missingListingsService
            self.uploadListingService = uploadListingService
            self.missingHistoryService = missingHistoryService
            self.uploadHistoryService = uploadHistoryService
            self.missingFilesService = missingFilesService
            self.uploadFilesService = uploadFilesService
            self.filesStorage = filesStorage
            self.cache = cache
        }

        /// History is collected on CI, where it places runs on the default branch's history, and locally
        /// with coverage. `TUIST_GIT_UPLOAD_ENABLED=false` turns it off.
        static func enabled(coverage: Bool) -> Bool {
            guard !Environment.current.isVariableFalsy("TUIST_GIT_UPLOAD_ENABLED") else { return false }
            return Environment.current.isCI || coverage
        }

        /// Only coverage needs the merge base, so only coverage fetches history; any other run reads the
        /// checkout and asks the remote for the base branch's latest commit at most.
        /// `TUIST_GIT_UNSHALLOW_ENABLED=false` keeps every run to what the checkout has.
        public static func remoteAccess(coverage: Bool) -> GitHistoryRemoteAccess {
            guard !Environment.current.isVariableFalsy("TUIST_GIT_UNSHALLOW_ENABLED") else { return .none }
            return coverage ? .history : .baseHead
        }

        /// History is best effort, so outside coverage a failure is only logged: a server that predates
        /// it, or a checkout it cannot read, is no reason to flag every run.
        private static func warn(_ message: String, coverage: Bool) {
            if coverage {
                AlertController.current.warning(.alert("\(message)"))
            } else {
                Logger.current.debug("\(message)")
            }
        }

        static var defaultSettings: GitHistorySettings {
            let defaults = GitHistoryLimits()
            return GitHistorySettings(
                windowDays: defaults.windowDays,
                windowCommits: defaults.windowCommits,
                deepenBudgetSeconds: defaults.deepenBudgetSeconds,
                uploadBatchSize: 500,
                commitFileLimit: 50000
            )
        }

        /// Files per listing upload request.
        static let listingBatchSize = 10000

        public func collect(
            gitInfo: GitInfo,
            workingDirectory: AbsolutePath,
            fullHandle: String,
            serverURL: URL,
            coverage: Bool
        ) async -> CollectedGitHistory? {
            guard Self.enabled(coverage: coverage) else { return nil }
            let key = GitHistoryCache.key(
                workingDirectory: workingDirectory,
                sha: gitInfo.sha,
                fullHandle: fullHandle,
                serverURL: serverURL
            )
            if let collected = await cache.collected(key) { return collected }
            let collected = await collectFromCheckout(
                gitInfo: gitInfo,
                workingDirectory: workingDirectory,
                fullHandle: fullHandle,
                serverURL: serverURL,
                coverage: coverage
            )
            await cache.store(collected, key: key)
            return collected
        }

        public func publish(
            gitInfo: GitInfo,
            workingDirectory: AbsolutePath,
            fullHandle: String,
            serverURL: URL,
            coverage: Bool
        ) async -> CollectedGitHistory? {
            let collected = await collect(
                gitInfo: gitInfo,
                workingDirectory: workingDirectory,
                fullHandle: fullHandle,
                serverURL: serverURL,
                coverage: coverage
            )
            await publishCommits(
                collected,
                workingDirectory: workingDirectory,
                fullHandle: fullHandle,
                serverURL: serverURL,
                coverage: coverage
            )
            return collected
        }

        private func collectFromCheckout(
            gitInfo: GitInfo,
            workingDirectory: AbsolutePath,
            fullHandle: String,
            serverURL: URL,
            coverage: Bool
        ) async -> CollectedGitHistory {
            let observedAt = Date()

            // Without a repository there is nothing to collect, but the run still says so, and keeps
            // the pull request identity CI provided, so the server can complete the history from
            // the VCS provider instead of treating the run as a plain one.
            guard gitInfo.sha != nil, await gitController.isInGitRepository(workingDirectory: workingDirectory) else {
                let reason = gitInfo.sha == nil ? "the run's commit is unknown" : "the working directory is not a Git repository"
                return CollectedGitHistory(
                    payload: TestRunGitHistory(
                        baseBranch: gitInfo.baseBranch,
                        mergeBaseSHA: nil,
                        isPullRequest: gitInfo.pullRequestNumber != nil || gitInfo.ref?.hasPrefix("refs/pull/") == true,
                        pullRequestNumber: gitInfo.pullRequestNumber,
                        objectFormat: nil,
                        source: "none",
                        fallbackReason: reason
                    ),
                    history: GitHistory(
                        objectFormat: "sha1",
                        headSHA: gitInfo.sha ?? "",
                        baseBranch: gitInfo.baseBranch,
                        mergeBaseSHA: nil,
                        commits: [],
                        fallbackReason: reason
                    ),
                    branch: gitInfo.branch,
                    repositoryURL: gitInfo.remoteURLOrigin,
                    settings: Self.defaultSettings,
                    observedAt: observedAt
                )
            }

            let settings: GitHistorySettings
            var settingsFetched = true
            do {
                settings = try await settingsService.getGitHistorySettings(fullHandle: fullHandle, serverURL: serverURL)
            } catch {
                Logger.current.debug("Using the default Git history settings: \(error.localizedDescription)")
                settings = Self.defaultSettings
                settingsFetched = false
            }

            // A dirty checkout measured code that is not the commit's; the server keeps the run's
            // coverage out of the commit's, and the listing is never taken from it.
            let dirty = await isDirtyCheckout(gitController, workingDirectory, warningFor: coverage ? gitInfo.sha : nil)

            let history: GitHistory
            do {
                history = try await checkoutHistory(
                    gitController: gitController,
                    missingCommitsService: missingCommitsService,
                    gitInfo: gitInfo,
                    workingDirectory: workingDirectory,
                    fullHandle: fullHandle,
                    serverURL: serverURL,
                    limits: GitHistoryLimits(
                        windowDays: settings.windowDays,
                        windowCommits: settings.windowCommits,
                        deepenBudgetSeconds: settings.deepenBudgetSeconds,
                        remoteAccess: Self.remoteAccess(coverage: coverage)
                    )
                )
            } catch {
                Self.warn("The run's Git history could not be read: \(error.localizedDescription)", coverage: coverage)
                return CollectedGitHistory(
                    payload: TestRunGitHistory(
                        baseBranch: gitInfo.baseBranch,
                        mergeBaseSHA: nil,
                        isPullRequest: gitInfo.pullRequestNumber != nil,
                        pullRequestNumber: gitInfo.pullRequestNumber,
                        objectFormat: nil,
                        source: "none",
                        fallbackReason: error.localizedDescription,
                        dirty: dirty
                    ),
                    history: GitHistory(
                        objectFormat: "sha1",
                        headSHA: gitInfo.sha ?? "",
                        baseBranch: gitInfo.baseBranch,
                        mergeBaseSHA: nil,
                        commits: [],
                        fallbackReason: error.localizedDescription
                    ),
                    branch: gitInfo.branch,
                    repositoryURL: gitInfo.remoteURLOrigin,
                    settings: settings,
                    observedAt: observedAt
                )
            }

            let payload = TestRunGitHistory(
                baseBranch: history.baseBranch,
                mergeBaseSHA: history.mergeBaseSHA,
                isPullRequest: gitInfo.pullRequestNumber != nil || gitInfo.ref?.hasPrefix("refs/pull/") == true,
                pullRequestNumber: gitInfo.pullRequestNumber,
                objectFormat: history.objectFormat,
                source: "client",
                fallbackReason: history.fallbackReason,
                dirty: dirty
            )

            return CollectedGitHistory(
                payload: payload,
                history: history,
                branch: gitInfo.branch,
                repositoryURL: gitInfo.remoteURLOrigin,
                settings: settings,
                observedAt: observedAt,
                settingsFetched: settingsFetched
            )
        }

        /// Sends the commits the server lacks, oldest first so their generation numbers are exact,
        /// in batches of the server's size, the branch head the run was on and the base branch's as the
        /// checkout saw it, and, with coverage, the commit's file listing when the server lacks it and
        /// the checkout is clean. The repository is named by its remote; a checkout without one has no
        /// graph to upload to.
        public func upload(
            _ collected: CollectedGitHistory?,
            workingDirectory: AbsolutePath,
            fullHandle: String,
            serverURL: URL,
            coverage: Bool
        ) async {
            await publishCommits(
                collected,
                workingDirectory: workingDirectory,
                fullHandle: fullHandle,
                serverURL: serverURL,
                coverage: coverage
            )

            guard coverage, let collected, let repositoryURL = collected.repositoryURL, !repositoryURL.isEmpty
            else { return }
            do {
                try await uploadListing(
                    collected,
                    repositoryURL: repositoryURL,
                    workingDirectory: workingDirectory,
                    fullHandle: fullHandle,
                    serverURL: serverURL
                )
            } catch {
                AlertController.current
                    .warning(.alert("The commit's file listing could not be uploaded: \(error.localizedDescription)"))
            }
        }

        /// Uploads the commits and branch heads unless this process already did, and records it only
        /// once they are up, so a failed attempt is retried when the run is reported.
        private func publishCommits(
            _ collected: CollectedGitHistory?,
            workingDirectory: AbsolutePath,
            fullHandle: String,
            serverURL: URL,
            coverage: Bool
        ) async {
            guard let collected, let repositoryURL = collected.repositoryURL, !repositoryURL.isEmpty else { return }
            let key = GitHistoryCache.key(
                workingDirectory: workingDirectory,
                sha: collected.history.headSHA,
                fullHandle: fullHandle,
                serverURL: serverURL
            )
            guard await !cache.isPublished(key) else { return }
            do {
                try await uploadCommits(collected, repositoryURL: repositoryURL, fullHandle: fullHandle, serverURL: serverURL)
                await cache.markPublished(key)
            } catch {
                Self.warn("The run's Git history could not be uploaded: \(error.localizedDescription)", coverage: coverage)
            }
        }

        private func uploadCommits(
            _ collected: CollectedGitHistory,
            repositoryURL: String,
            fullHandle: String,
            serverURL: URL
        ) async throws {
            let commits = collected.history.commits
            guard !commits.isEmpty else { return }
            let batchSize = max(collected.settings.uploadBatchSize, 1)

            var missing = Set<String>()
            for start in stride(from: 0, to: commits.count, by: 5000) {
                let batch = commits[start ..< min(start + 5000, commits.count)].map(\.sha)
                missing.formUnion(
                    try await missingCommitsService.findMissingCommits(
                        fullHandle: fullHandle,
                        serverURL: serverURL,
                        repositoryURL: repositoryURL,
                        shas: batch
                    )
                )
            }

            let toUpload = Self.commitPayloads(collected, missing: missing)
            let branchHeads = Self.branchHeads(collected)

            if toUpload.isEmpty {
                if !branchHeads.isEmpty {
                    try await uploadCommitsService.uploadCommits(
                        fullHandle: fullHandle,
                        serverURL: serverURL,
                        repositoryURL: repositoryURL,
                        objectFormat: collected.history.objectFormat,
                        commits: [],
                        branchHeads: branchHeads
                    )
                }
                return
            }

            for start in stride(from: 0, to: toUpload.count, by: batchSize) {
                let end = min(start + batchSize, toUpload.count)
                try await uploadCommitsService.uploadCommits(
                    fullHandle: fullHandle,
                    serverURL: serverURL,
                    repositoryURL: repositoryURL,
                    objectFormat: collected.history.objectFormat,
                    commits: Array(toUpload[start ..< end]),
                    branchHeads: end == toUpload.count ? branchHeads : []
                )
            }
        }

        /// The missing commits, oldest first so their generation numbers are exact.
        private static func commitPayloads(_ collected: CollectedGitHistory, missing: Set<String>) -> [GitHistoryCommitPayload] {
            collected.history.commits
                .filter { missing.contains($0.sha) }
                .sorted { $0.committedAt < $1.committedAt }
                .map { GitHistoryCommitPayload(sha: $0.sha, parents: $0.parents, committedAt: $0.committedAt) }
        }

        private static func branchHeads(_ collected: CollectedGitHistory) -> [GitHistoryBranchHead] {
            var branchHeads = collected.branch.map {
                [GitHistoryBranchHead(branch: $0, sha: collected.history.headSHA, observedAt: collected.observedAt)]
            } ?? []
            // A pull request's run is how the default branch's head is seen between the default
            // branch's own runs. The checkout may not have that commit: the run that tested it, a
            // merge queue's typically, sent it already.
            if let baseBranch = collected.history.baseBranch, baseBranch != collected.branch,
               let baseHeadSHA = collected.history.baseHeadSHA
            {
                branchHeads.append(GitHistoryBranchHead(branch: baseBranch, sha: baseHeadSHA, observedAt: collected.observedAt))
            }
            return branchHeads
        }

        // MARK: - Commit files

        public func sync(
            gitInfo: GitInfo,
            workingDirectory: AbsolutePath,
            fullHandle: String,
            serverURL: URL,
            coverage: Bool
        ) async -> CollectedGitHistory? {
            let collected = await collect(
                gitInfo: gitInfo,
                workingDirectory: workingDirectory,
                fullHandle: fullHandle,
                serverURL: serverURL,
                coverage: coverage
            )
            guard coverage, let collected, let repositoryURL = collected.repositoryURL, !repositoryURL.isEmpty,
                  collected.payload.source == "client", !collected.history.headSHA.isEmpty
            else {
                await publishCommits(
                    collected,
                    workingDirectory: workingDirectory,
                    fullHandle: fullHandle,
                    serverURL: serverURL,
                    coverage: coverage
                )
                return collected
            }
            let key = GitHistoryCache.key(
                workingDirectory: workingDirectory,
                sha: collected.history.headSHA,
                fullHandle: fullHandle,
                serverURL: serverURL
            )
            guard await !cache.isPublished(key) else { return collected }
            // The combined requests take at most the server's `window_commits`, which only its settings
            // give: without them nothing goes up, and the report tries again.
            guard collected.settingsFetched else {
                Self.warn(
                    "The run's Git history could not be uploaded: the server's Git history settings could not be read.",
                    coverage: coverage
                )
                return collected
            }

            do {
                try await syncWithFiles(
                    collected,
                    key: key,
                    repositoryURL: repositoryURL,
                    workingDirectory: workingDirectory,
                    fullHandle: fullHandle,
                    serverURL: serverURL
                )
            } catch where error.isCommitFilesEndpointMissing {
                await publishCommits(
                    collected,
                    workingDirectory: workingDirectory,
                    fullHandle: fullHandle,
                    serverURL: serverURL,
                    coverage: coverage
                )
            } catch {
                Self.warn("The run's Git history could not be uploaded: \(error.localizedDescription)", coverage: coverage)
            }
            return collected
        }

        private func syncWithFiles(
            _ collected: CollectedGitHistory,
            key: String,
            repositoryURL: String,
            workingDirectory: AbsolutePath,
            fullHandle: String,
            serverURL: URL
        ) async throws {
            let head = collected.history.headSHA
            let missing = try await missingHistoryService.findMissingGitHistory(
                fullHandle: fullHandle,
                serverURL: serverURL,
                repositoryURL: repositoryURL,
                shas: collected.history.commits.map(\.sha),
                filesSHA: head,
                parentSHAs: collected.history.commits.first { $0.sha == head }?.parents ?? []
            )

            enum Files {
                case known, pending, failed(String), uploaded(GitCommitFilesReference)
            }
            let files: Files
            if missing.pendingFiles.contains(head) {
                files = .pending
            } else if let target = missing.missingFiles.first(where: { $0.sha == head }) {
                do {
                    let upload = try await gitController.commitFilesUpload(
                        workingDirectory: workingDirectory,
                        sha: head,
                        bases: target.bases,
                        limits: Self.filesLimits(collected.settings)
                    )
                    try await filesStorage.store(upload.output, at: target.uploadURL)
                    files = .uploaded(GitCommitFilesReference(sha: head, storageKey: target.storageKey, baseSHA: upload.base))
                } catch {
                    files = .failed(error.localizedDescription)
                }
            } else {
                files = .known
            }

            var reference: GitCommitFilesReference?
            if case let .uploaded(uploaded) = files { reference = uploaded }
            let status = try await uploadHistoryService.uploadGitHistory(
                fullHandle: fullHandle,
                serverURL: serverURL,
                repositoryURL: repositoryURL,
                objectFormat: collected.history.objectFormat,
                commits: Self.commitPayloads(collected, missing: Set(missing.missingCommits)),
                branchHeads: Self.branchHeads(collected),
                files: reference
            )
            await cache.markPublished(key)

            switch files {
            case .known:
                await cache.markFilesStored(key)
            case .pending:
                // An earlier upload's write is still queued: not missing, but not diffable yet.
                return
            case let .failed(problem):
                AlertController.current.warning(.alert("The commit's files could not be uploaded: \(problem)"))
            case let .uploaded(reference):
                switch status {
                case "written":
                    await cache.markFilesStored(key)
                case "queued":
                    // A job finishes the write: the server won't ask for them again, but a selection
                    // can't diff them yet.
                    return
                case "rejected" where reference.baseSHA != nil:
                    // The base's files expired meanwhile: the tree.
                    let tree = await storeFiles(
                        sha: head,
                        parentSHAs: [],
                        repositoryURL: repositoryURL,
                        workingDirectory: workingDirectory,
                        fullHandle: fullHandle,
                        serverURL: serverURL,
                        limits: Self.filesLimits(collected.settings),
                        diff: false
                    )
                    if tree == .stored { await cache.markFilesStored(key) }
                    if case let .failed(problem) = tree {
                        AlertController.current.warning(.alert("The commit's files could not be uploaded: \(problem)"))
                    }
                default:
                    AlertController.current.warning(.alert(
                        "The commit's files could not be uploaded: the server answered \(status ?? "nothing")."
                    ))
                }
            }
        }

        public func storeCommitFiles(
            sha: String,
            parentSHAs: [String],
            repositoryURL: String?,
            workingDirectory: AbsolutePath,
            fullHandle: String,
            serverURL: URL
        ) async -> CommitFilesStatus {
            let key = GitHistoryCache.key(
                workingDirectory: workingDirectory,
                sha: sha,
                fullHandle: fullHandle,
                serverURL: serverURL
            )
            if await cache.filesStored(key) { return .stored }
            guard let repositoryURL, !repositoryURL.isEmpty else { return .failed("the remote URL is unknown") }
            let settings = await cache.collected(key)?.settings ?? Self.defaultSettings
            let status = await storeFiles(
                sha: sha,
                parentSHAs: parentSHAs,
                repositoryURL: repositoryURL,
                workingDirectory: workingDirectory,
                fullHandle: fullHandle,
                serverURL: serverURL,
                limits: Self.filesLimits(settings),
                diff: true
            )
            if status == .stored { await cache.markFilesStored(key) }
            return status
        }

        private func storeFiles(
            sha: String,
            parentSHAs: [String],
            repositoryURL: String,
            workingDirectory: AbsolutePath,
            fullHandle: String,
            serverURL: URL,
            limits: GitHistoryLimits,
            diff: Bool
        ) async -> CommitFilesStatus {
            do {
                let missing = try await missingFilesService.findMissingCommitFiles(
                    fullHandle: fullHandle,
                    serverURL: serverURL,
                    repositoryURL: repositoryURL,
                    shas: [sha],
                    parentSHAs: parentSHAs
                )
                guard let target = missing.missing.first(where: { $0.sha == sha }) else {
                    // Uploaded already, but still being written: nothing to send, nothing to rely on yet.
                    return missing.pending.contains(sha) ? .pending : .stored
                }
                let upload = try await gitController.commitFilesUpload(
                    workingDirectory: workingDirectory,
                    sha: sha,
                    bases: diff ? target.bases : [],
                    limits: limits
                )
                try await filesStorage.store(upload.output, at: target.uploadURL)
                let status = try await uploadFilesService.uploadCommitFiles(
                    fullHandle: fullHandle,
                    serverURL: serverURL,
                    repositoryURL: repositoryURL,
                    sha: sha,
                    storageKey: target.storageKey,
                    baseSHA: upload.base
                )
                switch status {
                case "written": return .stored
                case "queued": return .pending
                case "rejected" where upload.base != nil:
                    // The diff no longer applies to the base's files: the tree.
                    return await storeFiles(
                        sha: sha,
                        parentSHAs: parentSHAs,
                        repositoryURL: repositoryURL,
                        workingDirectory: workingDirectory,
                        fullHandle: fullHandle,
                        serverURL: serverURL,
                        limits: limits,
                        diff: false
                    )
                default: return .failed("the server answered \(status)")
                }
            } catch where error.isCommitFilesEndpointMissing {
                return .unsupported
            } catch {
                return .failed(error.localizedDescription)
            }
        }

        public func uploadFiles(
            _ collected: CollectedGitHistory?,
            workingDirectory: AbsolutePath,
            fullHandle: String,
            serverURL: URL,
            coverage: Bool
        ) async {
            await publishCommits(
                collected,
                workingDirectory: workingDirectory,
                fullHandle: fullHandle,
                serverURL: serverURL,
                coverage: coverage
            )
            guard coverage, let collected, let repositoryURL = collected.repositoryURL, !repositoryURL.isEmpty,
                  collected.payload.source == "client", !collected.history.headSHA.isEmpty
            else { return }

            // Once per commit, dirty checkout or not: it's the commit's tree, not the working tree.
            switch await storeCommitFiles(
                sha: collected.history.headSHA,
                parentSHAs: collected.history.commits.first { $0.sha == collected.history.headSHA }?.parents ?? [],
                repositoryURL: repositoryURL,
                workingDirectory: workingDirectory,
                fullHandle: fullHandle,
                serverURL: serverURL
            ) {
            case .stored, .pending:
                return
            case .unsupported:
                do {
                    try await uploadListing(
                        collected,
                        repositoryURL: repositoryURL,
                        workingDirectory: workingDirectory,
                        fullHandle: fullHandle,
                        serverURL: serverURL
                    )
                } catch {
                    AlertController.current
                        .warning(.alert("The commit's file listing could not be uploaded: \(error.localizedDescription)"))
                }
            case let .failed(problem):
                AlertController.current.warning(.alert("The commit's files could not be uploaded: \(problem)"))
            }
        }

        /// What fetching a base for a commit's files may read from the remote: only on CI, since the
        /// fetch turns the clone into a partial one, which a developer's own clone must not become.
        private static func filesLimits(_ settings: GitHistorySettings) -> GitHistoryLimits {
            GitHistoryLimits(
                deepenBudgetSeconds: settings.deepenBudgetSeconds,
                remoteAccess: Environment.current.isCI ? remoteAccess(coverage: true) : .none
            )
        }

        private func uploadListing(
            _ collected: CollectedGitHistory,
            repositoryURL: String,
            workingDirectory: AbsolutePath,
            fullHandle: String,
            serverURL: URL
        ) async throws {
            let sha = collected.history.headSHA
            guard !sha.isEmpty, collected.payload.source == "client", !collected.payload.dirty else { return }

            let missing = try await missingListingsService.findMissingCommitListings(
                fullHandle: fullHandle,
                serverURL: serverURL,
                repositoryURL: repositoryURL,
                shas: [sha]
            )
            guard missing.contains(sha) else { return }

            let listing = try await gitController.commitFiles(
                workingDirectory: workingDirectory,
                sha: sha,
                limit: collected.settings.commitFileLimit
            )
            let files = listing.files.map { GitCommitFilePayload(path: $0.path, blobId: $0.blobId, mode: $0.mode) }
            let batches = stride(from: 0, to: max(files.count, 1), by: Self.listingBatchSize).map { start in
                Array(files[start ..< min(start + Self.listingBatchSize, files.count)])
            }

            for (index, batch) in batches.enumerated() {
                try await uploadListingService.uploadCommitListing(
                    fullHandle: fullHandle,
                    serverURL: serverURL,
                    repositoryURL: repositoryURL,
                    sha: sha,
                    files: batch,
                    complete: index == batches.count - 1,
                    truncated: listing.truncated,
                    filesCount: files.count
                )
            }
        }
    }

    /// The checkout's history, with the commits between it and what the server has fetched when a
    /// shallow clone stops short of them: the server places a commit on its branch from the parents it
    /// has, so a commit that arrives before its parent leaves the parent off the branch for good. A
    /// server that cannot be asked counts as having them, and nothing is fetched. Only on CI, where
    /// runs race each other and the clone is thrown away: the fetch makes it a partial clone.
    private func checkoutHistory(
        gitController: GitControlling,
        missingCommitsService: FindMissingCommitsServicing,
        gitInfo: GitInfo,
        workingDirectory: AbsolutePath,
        fullHandle: String,
        serverURL: URL,
        limits: GitHistoryLimits
    ) async throws -> GitHistory {
        let history = try await gitController.gitHistory(
            workingDirectory: workingDirectory,
            headSHA: gitInfo.sha,
            baseBranch: gitInfo.baseBranch,
            limits: limits
        )
        guard Environment.current.isCI, let repositoryURL = gitInfo.remoteURLOrigin, !repositoryURL.isEmpty
        else { return history }
        return await gitController.connectedGitHistory(
            history,
            workingDirectory: workingDirectory,
            // The full ref, so a branch name is never read as a tag or as an option of `git fetch`.
            refs: [gitInfo.baseBranch ?? gitInfo.branch].compactMap { $0 }.map { "refs/heads/\($0)" },
            limits: limits,
            unknown: { shas in
                (try? await missingCommitsService.findMissingCommits(
                    fullHandle: fullHandle,
                    serverURL: serverURL,
                    repositoryURL: repositoryURL,
                    shas: shas
                )) ?? []
            }
        )
    }

    /// Whether the checkout changed tracked files. Untracked files, such as the build outputs a CI job
    /// writes, leave the commit's code as it is. With `sha`, a coverage run's commit, a dirty checkout
    /// warns that the run's coverage won't count toward it, listing the first 10 changed paths. The
    /// paths stay here: only whether the checkout is dirty goes with the run. Noora prints a warning's
    /// later lines as they are, so they are indented to sit under the text of its bullet.
    private func isDirtyCheckout(
        _ gitController: GitControlling,
        _ workingDirectory: AbsolutePath,
        warningFor sha: String?
    ) async -> Bool {
        let modified = (try? await gitController.uncommittedTrackedFiles(workingDirectory: workingDirectory)) ?? []
        guard !modified.isEmpty else { return false }
        guard let sha else { return true }
        let listed = modified.prefix(10).map { "       - \($0)" }
        let rest = modified.count - listed.count
        let warning = (
            [
                "This run's coverage won't count toward commit \(sha.prefix(7)) because the checkout has uncommitted changes, so it measured code that isn't the commit's:",
            ]
                + listed
                + (rest > 0 ? ["       and \(rest) more"] : [])
                + ["     Commit or discard these changes, or keep the files the CI job writes out of the checkout."]
        ).joined(separator: "\n")
        AlertController.current.warning(.alert("\(warning)"))
        return true
    }

    /// The history a process collected per checkout and commit, whether its commits are up, and whether
    /// the server stored the commit's files, so the early uploads (coverage-based test selection's
    /// before it decides, the stress gate's before its plan) and the run's report share one collection
    /// and one upload.
    public actor GitHistoryCache {
        public static let shared = GitHistoryCache()

        private var collected: [String: CollectedGitHistory] = [:]
        private var published: Set<String> = []
        private var filesStored: Set<String> = []

        public init() {}

        static func key(workingDirectory: AbsolutePath, sha: String?, fullHandle: String, serverURL: URL) -> String {
            [serverURL.absoluteString, fullHandle, workingDirectory.pathString, sha ?? ""].joined(separator: "\n")
        }

        func collected(_ key: String) -> CollectedGitHistory? { collected[key] }

        func store(_ history: CollectedGitHistory, key: String) { collected[key] = history }

        func isPublished(_ key: String) -> Bool { published.contains(key) }

        func markPublished(_ key: String) { published.insert(key) }

        /// Whether the server has the files of the key's commit and can diff them.
        func filesStored(_ key: String) -> Bool { filesStored.contains(key) }

        func markFilesStored(_ key: String) { filesStored.insert(key) }
    }
#endif
