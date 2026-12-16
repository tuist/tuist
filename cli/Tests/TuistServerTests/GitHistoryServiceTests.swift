import Foundation
import Mockable
import Path
import TestCoverageAttribution
import Testing
import TuistAlert
import TuistEnvironment
import TuistGit
import TuistTesting
@testable import TuistServer

@Suite(.coverageAttribution)
struct GitHistoryServiceTests {
    private let gitController = MockGitControlling()
    private let settingsService = MockGetGitHistorySettingsServicing()
    private let missingCommitsService = MockFindMissingCommitsServicing()
    private let uploadCommitsService = MockUploadCommitsServicing()
    private let missingListingsService = MockFindMissingCommitListingsServicing()
    private let uploadListingService = MockUploadCommitListingServicing()
    private let missingHistoryService = MockFindMissingGitHistoryServicing()
    private let uploadHistoryService = MockUploadGitHistoryServicing()
    private let missingFilesService = MockFindMissingCommitFilesServicing()
    private let uploadFilesService = MockUploadCommitFilesServicing()
    private let filesStorage = MockCommitFilesStoring()
    private let subject: GitHistoryService
    private let workingDirectory = try! AbsolutePath(validating: "/repo")
    private let serverURL = URL(string: "https://tuist.dev")!
    private let gitInfo = GitInfo(
        ref: "refs/heads/feature",
        branch: "feature",
        sha: "head",
        remoteURLOrigin: "git@github.com:acme/app.git",
        baseBranch: "main"
    )

    init() {
        subject = GitHistoryService(
            gitController: gitController,
            settingsService: settingsService,
            missingCommitsService: missingCommitsService,
            uploadCommitsService: uploadCommitsService,
            missingListingsService: missingListingsService,
            uploadListingService: uploadListingService,
            missingHistoryService: missingHistoryService,
            uploadHistoryService: uploadHistoryService,
            missingFilesService: missingFilesService,
            uploadFilesService: uploadFilesService,
            filesStorage: filesStorage,
            cache: GitHistoryCache()
        )
        // A server without the commit files endpoints unless a test says otherwise.
        given(missingHistoryService)
            .findMissingGitHistory(
                fullHandle: .any, serverURL: .any, repositoryURL: .any, shas: .any, filesSHA: .any, parentSHAs: .any
            )
            .willThrow(CommitFilesServiceError.notFound)
        given(missingFilesService)
            .findMissingCommitFiles(fullHandle: .any, serverURL: .any, repositoryURL: .any, shas: .any, parentSHAs: .any)
            .willThrow(CommitFilesServiceError.notFound)
        given(gitController).isInGitRepository(workingDirectory: .any).willReturn(true)
        given(gitController)
            .gitHistory(workingDirectory: .any, headSHA: .any, baseBranch: .any, limits: .any)
            .willReturn(
                GitHistory(
                    objectFormat: "sha1",
                    headSHA: "head",
                    baseBranch: "main",
                    mergeBaseSHA: "base",
                    commits: [
                        GitHistoryCommit(sha: "base", parents: [], committedAt: Date(timeIntervalSince1970: 1)),
                        GitHistoryCommit(sha: "head", parents: ["base"], committedAt: Date(timeIntervalSince1970: 2)),
                    ],
                    fallbackReason: nil
                )
            )
        stubConnectedHistory(gitController)
        given(settingsService)
            .getGitHistorySettings(fullHandle: .any, serverURL: .any)
            .willReturn(GitHistorySettings(
                windowDays: 30,
                windowCommits: 100,
                deepenBudgetSeconds: 10,
                uploadBatchSize: 50,
                commitFileLimit: 3
            ))
    }

    /// A checkout whose history already reaches what the server has.
    private func stubConnectedHistory(_ gitController: MockGitControlling) {
        given(gitController)
            .connectedGitHistory(.any, workingDirectory: .any, refs: .any, limits: .any, unknown: .any)
            .willProduce { history, _, _, _, _ in history }
    }

    @Test(.withMockedEnvironment())
    func connectsTheHistoryToWhatTheServerHasBeforeUploadingIt() async throws {
        Environment.mocked?.variables["CI"] = "1"
        // The checkout stopped at `base`, whose parent the server lacks: the deepened history
        // brings it, and it is uploaded with the commits above it.
        given(missingCommitsService)
            .findMissingCommits(fullHandle: .any, serverURL: .any, repositoryURL: .any, shas: .value(["parent"]))
            .willReturn(["parent"])
        given(missingCommitsService)
            .findMissingCommits(fullHandle: .any, serverURL: .any, repositoryURL: .any, shas: .value(["parent", "base", "head"]))
            .willReturn(["parent", "head"])
        given(uploadCommitsService)
            .uploadCommits(
                fullHandle: .any, serverURL: .any, repositoryURL: .any, objectFormat: .any, commits: .any, branchHeads: .any
            )
            .willReturn(())
        gitController.reset()
        given(gitController).isInGitRepository(workingDirectory: .any).willReturn(true)
        given(gitController).uncommittedTrackedFiles(workingDirectory: .any).willReturn([])
        let collected = GitHistory(
            objectFormat: "sha1",
            headSHA: "head",
            baseBranch: "main",
            mergeBaseSHA: "base",
            commits: [
                GitHistoryCommit(sha: "base", parents: ["parent"], committedAt: Date(timeIntervalSince1970: 2)),
                GitHistoryCommit(sha: "head", parents: ["base"], committedAt: Date(timeIntervalSince1970: 3)),
            ],
            fallbackReason: nil
        )
        given(gitController)
            .gitHistory(workingDirectory: .any, headSHA: .any, baseBranch: .any, limits: .any)
            .willReturn(collected)
        let parent = GitHistoryCommit(sha: "parent", parents: [], committedAt: Date(timeIntervalSince1970: 1))
        nonisolated(unsafe) var unknown: (([String]) async -> [String])?
        given(gitController)
            .connectedGitHistory(.any, workingDirectory: .any, refs: .value(["refs/heads/main"]), limits: .any, unknown: .any)
            .willProduce { history, _, _, _, ask in
                unknown = ask
                return GitHistory(
                    objectFormat: history.objectFormat,
                    headSHA: history.headSHA,
                    baseBranch: history.baseBranch,
                    mergeBaseSHA: history.mergeBaseSHA,
                    commits: [parent] + history.commits,
                    fallbackReason: history.fallbackReason
                )
            }

        _ = await subject.publish(
            gitInfo: gitInfo,
            workingDirectory: workingDirectory,
            fullHandle: "tuist/tuist",
            serverURL: serverURL,
            coverage: true
        )

        verify(uploadCommitsService).uploadCommits(
            fullHandle: .any,
            serverURL: .any,
            repositoryURL: .any,
            objectFormat: .any,
            commits: .value([
                GitHistoryCommitPayload(sha: "parent", parents: [], committedAt: Date(timeIntervalSince1970: 1)),
                GitHistoryCommitPayload(sha: "head", parents: ["base"], committedAt: Date(timeIntervalSince1970: 3)),
            ]),
            branchHeads: .any
        ).called(1)
        // What the checkout is deepened by is what the server says it lacks.
        #expect(await unknown?(["parent"]) == ["parent"])
    }

    @Test(.withMockedEnvironment())
    func neverDeepensADevelopersOwnClone() async throws {
        // Off CI, a coverage run still collects the history, but the clone is the developer's.
        given(gitController).uncommittedTrackedFiles(workingDirectory: .any).willReturn([])

        let collected = await subject.collect(
            gitInfo: gitInfo,
            workingDirectory: workingDirectory,
            fullHandle: "tuist/tuist",
            serverURL: serverURL,
            coverage: true
        )

        #expect(collected?.history.commits.map(\.sha) == ["base", "head"])
        verify(gitController)
            .connectedGitHistory(.any, workingDirectory: .any, refs: .any, limits: .any, unknown: .any)
            .called(0)
    }

    @Test(.withMockedEnvironment())
    func connectsAPushThroughItsOwnBranchAndTakesAServerThatCannotBeAskedAsHavingTheCommits() async throws {
        Environment.mocked?.variables["CI"] = "1"
        given(missingCommitsService)
            .findMissingCommits(fullHandle: .any, serverURL: .any, repositoryURL: .any, shas: .any)
            .willThrow(TestError("the server predates the commit graph"))
        gitController.reset()
        given(gitController).isInGitRepository(workingDirectory: .any).willReturn(true)
        given(gitController).uncommittedTrackedFiles(workingDirectory: .any).willReturn([])
        given(gitController)
            .gitHistory(workingDirectory: .any, headSHA: .any, baseBranch: .any, limits: .any)
            .willReturn(
                GitHistory(
                    objectFormat: "sha1",
                    headSHA: "head",
                    baseBranch: nil,
                    mergeBaseSHA: nil,
                    commits: [GitHistoryCommit(sha: "head", parents: ["parent"], committedAt: Date(timeIntervalSince1970: 2))],
                    fallbackReason: nil
                )
            )
        nonisolated(unsafe) var unknown: (([String]) async -> [String])?
        given(gitController)
            .connectedGitHistory(.any, workingDirectory: .any, refs: .value(["refs/heads/feature"]), limits: .any, unknown: .any)
            .willProduce { history, _, _, _, ask in
                unknown = ask
                return history
            }

        let collected = await subject.collect(
            gitInfo: GitInfo(
                ref: "refs/heads/feature",
                branch: "feature",
                sha: "head",
                remoteURLOrigin: "git@github.com:acme/app.git",
                baseBranch: nil
            ),
            workingDirectory: workingDirectory,
            fullHandle: "tuist/tuist",
            serverURL: serverURL,
            coverage: true
        )

        #expect(collected?.history.commits.map(\.sha) == ["head"])
        #expect(await unknown?(["parent"]) == [])
    }

    @Test(.withMockedEnvironment(), .withScopedAlertController())
    func collectsTheHistoryWithTheRemoteAndWhetherTheCheckoutIsDirty() async throws {
        // A dirty checkout is collected in full but its listing is never uploaded, and the run says
        // why its coverage won't count toward the commit.
        given(gitController)
            .uncommittedTrackedFiles(workingDirectory: .value(workingDirectory))
            .willReturn((1 ... 12).map { "Sources/File\($0).swift" })
        given(missingCommitsService)
            .findMissingCommits(fullHandle: .any, serverURL: .any, repositoryURL: .any, shas: .any)
            .willReturn([])
        given(uploadCommitsService)
            .uploadCommits(
                fullHandle: .any,
                serverURL: .any,
                repositoryURL: .any,
                objectFormat: .any,
                commits: .any,
                branchHeads: .any
            )
            .willReturn(())

        let collected = try #require(
            await subject.collect(
                gitInfo: GitInfo(
                    ref: "refs/heads/feature",
                    branch: "feature",
                    sha: "1a2b3c4d5e6f7a8b9c0d1e2f3a4b5c6d7e8f9a0b",
                    remoteURLOrigin: "git@github.com:acme/app.git",
                    baseBranch: "main"
                ),
                workingDirectory: workingDirectory,
                fullHandle: "tuist/tuist",
                serverURL: serverURL,
                coverage: true
            )
        )

        #expect(collected.payload.source == "client")
        #expect(collected.payload.dirty)
        #expect(AlertController.current.warnings().map { $0.message.plain() } == [
            """
            This run's coverage won't count toward commit 1a2b3c4 because the checkout has uncommitted changes, so it measured code that isn't the commit's:
                   - Sources/File1.swift
                   - Sources/File2.swift
                   - Sources/File3.swift
                   - Sources/File4.swift
                   - Sources/File5.swift
                   - Sources/File6.swift
                   - Sources/File7.swift
                   - Sources/File8.swift
                   - Sources/File9.swift
                   - Sources/File10.swift
                   and 2 more
                 Commit or discard these changes, or keep the files the CI job writes out of the checkout.
            """,
        ])
        #expect(collected.payload.mergeBaseSHA == "base")
        #expect(collected.repositoryURL == "git@github.com:acme/app.git")
        #expect(collected.settings.commitFileLimit == 3)

        await subject.upload(
            collected,
            workingDirectory: workingDirectory,
            fullHandle: "tuist/tuist",
            serverURL: serverURL,
            coverage: true
        )
        // The branch head goes up with when the checkout was read, so a late upload cannot move
        // the branch back on the server.
        verify(uploadCommitsService).uploadCommits(
            fullHandle: .any,
            serverURL: .any,
            repositoryURL: .any,
            objectFormat: .any,
            commits: .any,
            branchHeads: .value([
                GitHistoryBranchHead(branch: "feature", sha: "head", observedAt: collected.observedAt),
            ])
        ).called(1)
        verify(missingListingsService).findMissingCommitListings(
            fullHandle: .any,
            serverURL: .any,
            repositoryURL: .any,
            shas: .any
        ).called(0)
        verify(gitController).commitFiles(workingDirectory: .any, sha: .any, limit: .any).called(0)
    }

    @Test(.withMockedEnvironment(), .withScopedAlertController())
    func reportsADirtyCheckoutWithoutWarningWhenTheRunHasNoCoverage() async throws {
        Environment.mocked?.variables["CI"] = "1"
        given(gitController).uncommittedTrackedFiles(workingDirectory: .any).willReturn(["Package.resolved"])

        let collected = await subject.collect(
            gitInfo: gitInfo,
            workingDirectory: workingDirectory,
            fullHandle: "tuist/tuist",
            serverURL: serverURL,
            coverage: false
        )

        #expect(collected?.payload.dirty == true)
        #expect(AlertController.current.warnings().isEmpty)
    }

    @Test(.withMockedEnvironment())
    func collectsOnCIWithoutCoverageButNeverUploadsAListing() async throws {
        Environment.mocked?.variables["CI"] = "1"
        given(gitController).uncommittedTrackedFiles(workingDirectory: .any).willReturn([])
        given(missingCommitsService)
            .findMissingCommits(fullHandle: .any, serverURL: .any, repositoryURL: .any, shas: .any)
            .willReturn(["head"])
        given(uploadCommitsService)
            .uploadCommits(
                fullHandle: .any,
                serverURL: .any,
                repositoryURL: .any,
                objectFormat: .any,
                commits: .any,
                branchHeads: .any
            )
            .willReturn(())

        let collected = await subject.collect(
            gitInfo: gitInfo,
            workingDirectory: workingDirectory,
            fullHandle: "tuist/tuist",
            serverURL: serverURL,
            coverage: false
        )
        await subject.upload(
            collected,
            workingDirectory: workingDirectory,
            fullHandle: "tuist/tuist",
            serverURL: serverURL,
            coverage: false
        )

        #expect(collected != nil)
        verify(uploadCommitsService)
            .uploadCommits(
                fullHandle: .any,
                serverURL: .any,
                repositoryURL: .any,
                objectFormat: .any,
                commits: .any,
                branchHeads: .any
            )
            .called(1)
        verify(missingListingsService).findMissingCommitListings(
            fullHandle: .any,
            serverURL: .any,
            repositoryURL: .any,
            shas: .any
        ).called(0)
    }

    @Test(.withMockedEnvironment())
    func publishesOnceAndTheReportReusesTheCollection() async throws {
        // The stress gate publishes before its plan; the run's report then reads the same checkout.
        Environment.mocked?.variables["CI"] = "1"
        given(gitController).uncommittedTrackedFiles(workingDirectory: .any).willReturn([])
        given(missingCommitsService)
            .findMissingCommits(fullHandle: .any, serverURL: .any, repositoryURL: .any, shas: .any)
            .willReturn(["head"])
        given(uploadCommitsService)
            .uploadCommits(
                fullHandle: .any,
                serverURL: .any,
                repositoryURL: .any,
                objectFormat: .any,
                commits: .any,
                branchHeads: .any
            )
            .willReturn(())
        given(missingListingsService)
            .findMissingCommitListings(fullHandle: .any, serverURL: .any, repositoryURL: .any, shas: .any)
            .willReturn([])

        let published = await subject.publish(
            gitInfo: gitInfo,
            workingDirectory: workingDirectory,
            fullHandle: "tuist/tuist",
            serverURL: serverURL,
            coverage: true
        )
        let collected = await subject.collect(
            gitInfo: gitInfo,
            workingDirectory: workingDirectory,
            fullHandle: "tuist/tuist",
            serverURL: serverURL,
            coverage: true
        )
        await subject.upload(
            collected,
            workingDirectory: workingDirectory,
            fullHandle: "tuist/tuist",
            serverURL: serverURL,
            coverage: true
        )

        #expect(published != nil)
        #expect(collected == published)
        verify(gitController).gitHistory(workingDirectory: .any, headSHA: .any, baseBranch: .any, limits: .any).called(1)
        verify(uploadCommitsService)
            .uploadCommits(
                fullHandle: .any,
                serverURL: .any,
                repositoryURL: .any,
                objectFormat: .any,
                commits: .any,
                branchHeads: .any
            )
            .called(1)
        // The listing still goes up with the report, once the run exists.
        verify(missingListingsService).findMissingCommitListings(
            fullHandle: .any,
            serverURL: .any,
            repositoryURL: .any,
            shas: .any
        ).called(1)
    }

    @Test(.withMockedEnvironment())
    func theReportSendsNothingAgainAfterTestSelectionPublished() async throws {
        // Coverage-based test selection publishes before its baseline request; the run's report then
        // publishes and uploads for the same checkout, as `InspectResultBundleService` does.
        given(gitController).uncommittedTrackedFiles(workingDirectory: .any).willReturn([])
        given(missingCommitsService)
            .findMissingCommits(fullHandle: .any, serverURL: .any, repositoryURL: .any, shas: .any)
            .willReturn(["head"])
        given(uploadCommitsService)
            .uploadCommits(
                fullHandle: .any,
                serverURL: .any,
                repositoryURL: .any,
                objectFormat: .any,
                commits: .any,
                branchHeads: .any
            )
            .willReturn(())
        given(missingListingsService)
            .findMissingCommitListings(fullHandle: .any, serverURL: .any, repositoryURL: .any, shas: .any)
            .willReturn([])

        let selected = await subject.publish(
            gitInfo: gitInfo,
            workingDirectory: workingDirectory,
            fullHandle: "tuist/tuist",
            serverURL: serverURL,
            coverage: true
        )
        let reported = await subject.publish(
            gitInfo: gitInfo,
            workingDirectory: workingDirectory,
            fullHandle: "tuist/tuist",
            serverURL: serverURL,
            coverage: true
        )
        await subject.upload(
            reported,
            workingDirectory: workingDirectory,
            fullHandle: "tuist/tuist",
            serverURL: serverURL,
            coverage: true
        )

        #expect(reported == selected)
        verify(gitController).gitHistory(workingDirectory: .any, headSHA: .any, baseBranch: .any, limits: .any).called(1)
        verify(missingCommitsService)
            .findMissingCommits(fullHandle: .any, serverURL: .any, repositoryURL: .any, shas: .any)
            .called(1)
        verify(uploadCommitsService)
            .uploadCommits(
                fullHandle: .any,
                serverURL: .any,
                repositoryURL: .any,
                objectFormat: .any,
                commits: .any,
                branchHeads: .any
            )
            .called(1)
    }

    @Test(.withMockedEnvironment())
    func retriesCommitsTheEarlyPublishCouldNotUpload() async throws {
        Environment.mocked?.variables["CI"] = "1"
        given(gitController).uncommittedTrackedFiles(workingDirectory: .any).willReturn([])
        given(missingCommitsService)
            .findMissingCommits(fullHandle: .any, serverURL: .any, repositoryURL: .any, shas: .any)
            .willThrow(TestError("unavailable"))
            .findMissingCommits(fullHandle: .any, serverURL: .any, repositoryURL: .any, shas: .any)
            .willReturn(["head"])
        given(uploadCommitsService)
            .uploadCommits(
                fullHandle: .any,
                serverURL: .any,
                repositoryURL: .any,
                objectFormat: .any,
                commits: .any,
                branchHeads: .any
            )
            .willReturn(())

        let published = await subject.publish(
            gitInfo: gitInfo,
            workingDirectory: workingDirectory,
            fullHandle: "tuist/tuist",
            serverURL: serverURL,
            coverage: false
        )
        await subject.upload(
            published,
            workingDirectory: workingDirectory,
            fullHandle: "tuist/tuist",
            serverURL: serverURL,
            coverage: false
        )

        verify(uploadCommitsService)
            .uploadCommits(
                fullHandle: .any,
                serverURL: .any,
                repositoryURL: .any,
                objectFormat: .any,
                commits: .any,
                branchHeads: .any
            )
            .called(1)
    }

    @Test(.withMockedEnvironment())
    func collectsNothingOutsideCIWithoutCoverage() async throws {
        let collected = await subject.collect(
            gitInfo: gitInfo,
            workingDirectory: workingDirectory,
            fullHandle: "tuist/tuist",
            serverURL: serverURL,
            coverage: false
        )

        #expect(collected == nil)
        verify(gitController).gitHistory(workingDirectory: .any, headSHA: .any, baseBranch: .any, limits: .any).called(0)
    }

    @Test(.withMockedEnvironment())
    func collectsNothingWhenTheUploadIsDisabled() async throws {
        Environment.mocked?.variables["CI"] = "1"
        Environment.mocked?.variables["TUIST_GIT_UPLOAD_ENABLED"] = "false"

        let collected = await subject.collect(
            gitInfo: gitInfo,
            workingDirectory: workingDirectory,
            fullHandle: "tuist/tuist",
            serverURL: serverURL,
            coverage: true
        )

        #expect(collected == nil)
        verify(gitController).gitHistory(workingDirectory: .any, headSHA: .any, baseBranch: .any, limits: .any).called(0)
    }

    @Test(.withMockedEnvironment())
    func readsTheCheckoutWithoutFetchingWhenUnshallowingIsDisabled() async throws {
        Environment.mocked?.variables["CI"] = "1"
        Environment.mocked?.variables["TUIST_GIT_UNSHALLOW_ENABLED"] = "false"
        given(gitController).uncommittedTrackedFiles(workingDirectory: .any).willReturn([])

        _ = await subject.collect(
            gitInfo: gitInfo,
            workingDirectory: workingDirectory,
            fullHandle: "tuist/tuist",
            serverURL: serverURL,
            coverage: false
        )

        verify(gitController)
            .gitHistory(
                workingDirectory: .any,
                headSHA: .any,
                baseBranch: .any,
                limits: .value(GitHistoryLimits(windowDays: 30, windowCommits: 100, deepenBudgetSeconds: 10, remoteAccess: .none))
            )
            .called(1)
    }

    @Test(.withMockedEnvironment(), arguments: [
        (false, GitHistoryRemoteAccess.baseHead),
        (true, GitHistoryRemoteAccess.history),
    ])
    func fetchesHistoryOnlyForCoverage(coverage: Bool, remoteAccess: GitHistoryRemoteAccess) async throws {
        Environment.mocked?.variables["CI"] = "1"
        given(gitController).uncommittedTrackedFiles(workingDirectory: .any).willReturn([])

        _ = await subject.collect(
            gitInfo: gitInfo,
            workingDirectory: workingDirectory,
            fullHandle: "tuist/tuist",
            serverURL: serverURL,
            coverage: coverage
        )

        verify(gitController)
            .gitHistory(
                workingDirectory: .any,
                headSHA: .any,
                baseBranch: .any,
                limits: .value(GitHistoryLimits(
                    windowDays: 30,
                    windowCommits: 100,
                    deepenBudgetSeconds: 10,
                    remoteAccess: remoteAccess
                ))
            )
            .called(1)
    }

    @Test(.withMockedEnvironment())
    func reportsTheBaseBranchHeadTheRemoteGaveWithoutTheCheckoutHavingIt() async throws {
        // The merge queue's run that tested the commit sent it; this checkout only knows its SHA.
        Environment.mocked?.variables["CI"] = "1"
        let gitController = MockGitControlling()
        stubConnectedHistory(gitController)
        given(gitController).isInGitRepository(workingDirectory: .any).willReturn(true)
        given(gitController).uncommittedTrackedFiles(workingDirectory: .any).willReturn([])
        given(gitController)
            .gitHistory(workingDirectory: .any, headSHA: .any, baseBranch: .any, limits: .any)
            .willReturn(
                GitHistory(
                    objectFormat: "sha1",
                    headSHA: "head",
                    baseBranch: "main",
                    mergeBaseSHA: nil,
                    baseHeadSHA: "mainhead",
                    commits: [GitHistoryCommit(sha: "head", parents: ["base"], committedAt: Date(timeIntervalSince1970: 2))],
                    fallbackReason: "the base branch main is not in the checkout"
                )
            )
        let subject = GitHistoryService(
            gitController: gitController,
            settingsService: settingsService,
            missingCommitsService: missingCommitsService,
            uploadCommitsService: uploadCommitsService,
            missingListingsService: missingListingsService,
            uploadListingService: uploadListingService,
            cache: GitHistoryCache()
        )
        given(missingCommitsService)
            .findMissingCommits(fullHandle: .any, serverURL: .any, repositoryURL: .any, shas: .any)
            .willReturn([])
        given(uploadCommitsService)
            .uploadCommits(
                fullHandle: .any,
                serverURL: .any,
                repositoryURL: .any,
                objectFormat: .any,
                commits: .any,
                branchHeads: .any
            )
            .willReturn(())

        let collected = try #require(
            await subject.publish(
                gitInfo: gitInfo,
                workingDirectory: workingDirectory,
                fullHandle: "tuist/tuist",
                serverURL: serverURL,
                coverage: false
            )
        )

        verify(uploadCommitsService).uploadCommits(
            fullHandle: .any,
            serverURL: .any,
            repositoryURL: .any,
            objectFormat: .any,
            commits: .value([]),
            branchHeads: .value([
                GitHistoryBranchHead(branch: "feature", sha: "head", observedAt: collected.observedAt),
                GitHistoryBranchHead(branch: "main", sha: "mainhead", observedAt: collected.observedAt),
            ])
        ).called(1)
    }

    @Test(.withMockedEnvironment())
    func reportsTheBaseBranchHeadTheCheckoutSaw() async throws {
        Environment.mocked?.variables["CI"] = "1"
        let gitController = MockGitControlling()
        stubConnectedHistory(gitController)
        given(gitController).isInGitRepository(workingDirectory: .any).willReturn(true)
        given(gitController).uncommittedTrackedFiles(workingDirectory: .any).willReturn([])
        given(gitController)
            .gitHistory(workingDirectory: .any, headSHA: .any, baseBranch: .any, limits: .any)
            .willReturn(
                GitHistory(
                    objectFormat: "sha1",
                    headSHA: "head",
                    baseBranch: "main",
                    mergeBaseSHA: "base",
                    baseHeadSHA: "mainhead",
                    commits: [
                        GitHistoryCommit(sha: "mainhead", parents: ["base"], committedAt: Date(timeIntervalSince1970: 3)),
                        GitHistoryCommit(sha: "head", parents: ["base"], committedAt: Date(timeIntervalSince1970: 2)),
                        GitHistoryCommit(sha: "base", parents: [], committedAt: Date(timeIntervalSince1970: 1)),
                    ],
                    fallbackReason: nil
                )
            )
        let subject = GitHistoryService(
            gitController: gitController,
            settingsService: settingsService,
            missingCommitsService: missingCommitsService,
            uploadCommitsService: uploadCommitsService,
            missingListingsService: missingListingsService,
            uploadListingService: uploadListingService,
            cache: GitHistoryCache()
        )
        given(missingCommitsService)
            .findMissingCommits(fullHandle: .any, serverURL: .any, repositoryURL: .any, shas: .any)
            .willReturn([])
        given(uploadCommitsService)
            .uploadCommits(
                fullHandle: .any,
                serverURL: .any,
                repositoryURL: .any,
                objectFormat: .any,
                commits: .any,
                branchHeads: .any
            )
            .willReturn(())

        let collected = try #require(
            await subject.collect(
                gitInfo: gitInfo,
                workingDirectory: workingDirectory,
                fullHandle: "tuist/tuist",
                serverURL: serverURL,
                coverage: false
            )
        )
        await subject.upload(
            collected,
            workingDirectory: workingDirectory,
            fullHandle: "tuist/tuist",
            serverURL: serverURL,
            coverage: false
        )

        verify(uploadCommitsService).uploadCommits(
            fullHandle: .any,
            serverURL: .any,
            repositoryURL: .any,
            objectFormat: .any,
            commits: .any,
            branchHeads: .value([
                GitHistoryBranchHead(branch: "feature", sha: "head", observedAt: collected.observedAt),
                GitHistoryBranchHead(branch: "main", sha: "mainhead", observedAt: collected.observedAt),
            ])
        ).called(1)
    }

    @Test(.withMockedEnvironment())
    func uploadsTheMissingCommitsAndTheListingOfACleanCheckoutOnce() async throws {
        given(gitController).uncommittedTrackedFiles(workingDirectory: .any).willReturn([])
        given(missingCommitsService)
            .findMissingCommits(
                fullHandle: .any,
                serverURL: .any,
                repositoryURL: .value("git@github.com:acme/app.git"),
                shas: .any
            )
            .willReturn(["head"])
        given(uploadCommitsService)
            .uploadCommits(
                fullHandle: .any,
                serverURL: .any,
                repositoryURL: .any,
                objectFormat: .any,
                commits: .any,
                branchHeads: .any
            )
            .willReturn(())
        given(missingListingsService)
            .findMissingCommitListings(fullHandle: .any, serverURL: .any, repositoryURL: .any, shas: .value(["head"]))
            .willReturn(["head"])
        given(gitController)
            .commitFiles(workingDirectory: .value(workingDirectory), sha: .value("head"), limit: .value(3))
            .willReturn(GitCommitFiles(
                files: [
                    GitCommitFile(path: "Package.resolved", blobId: "aaa", mode: 0o100644),
                    GitCommitFile(path: "Sources/A.swift", blobId: "bbb", mode: 0o100644),
                ],
                truncated: true
            ))
        given(uploadListingService)
            .uploadCommitListing(
                fullHandle: .any,
                serverURL: .any,
                repositoryURL: .value("git@github.com:acme/app.git"),
                sha: .value("head"),
                files: .value([
                    GitCommitFilePayload(path: "Package.resolved", blobId: "aaa", mode: 0o100644),
                    GitCommitFilePayload(path: "Sources/A.swift", blobId: "bbb", mode: 0o100644),
                ]),
                complete: .value(true),
                truncated: .value(true),
                filesCount: .value(2)
            )
            .willReturn(())

        let collected = await subject.collect(
            gitInfo: gitInfo,
            workingDirectory: workingDirectory,
            fullHandle: "tuist/tuist",
            serverURL: serverURL,
            coverage: true
        )
        await subject.upload(
            collected,
            workingDirectory: workingDirectory,
            fullHandle: "tuist/tuist",
            serverURL: serverURL,
            coverage: true
        )

        verify(uploadCommitsService)
            .uploadCommits(
                fullHandle: .any,
                serverURL: .any,
                repositoryURL: .value("git@github.com:acme/app.git"),
                objectFormat: .value("sha1"),
                commits: .value([GitHistoryCommitPayload(
                    sha: "head",
                    parents: ["base"],
                    committedAt: Date(timeIntervalSince1970: 2)
                )]),
                branchHeads: .any
            )
            .called(1)
        verify(uploadListingService)
            .uploadCommitListing(
                fullHandle: .any,
                serverURL: .any,
                repositoryURL: .any,
                sha: .any,
                files: .any,
                complete: .any,
                truncated: .any,
                filesCount: .any
            )
            .called(1)
    }

    @Test(.withMockedEnvironment())
    func neverUploadsAListingTheServerHas() async throws {
        given(gitController).uncommittedTrackedFiles(workingDirectory: .any).willReturn([])
        given(missingCommitsService)
            .findMissingCommits(fullHandle: .any, serverURL: .any, repositoryURL: .any, shas: .any)
            .willReturn([])
        given(uploadCommitsService)
            .uploadCommits(
                fullHandle: .any,
                serverURL: .any,
                repositoryURL: .any,
                objectFormat: .any,
                commits: .any,
                branchHeads: .any
            )
            .willReturn(())
        given(missingListingsService)
            .findMissingCommitListings(fullHandle: .any, serverURL: .any, repositoryURL: .any, shas: .any)
            .willReturn([])

        let collected = await subject.collect(
            gitInfo: gitInfo,
            workingDirectory: workingDirectory,
            fullHandle: "tuist/tuist",
            serverURL: serverURL,
            coverage: true
        )
        await subject.upload(
            collected,
            workingDirectory: workingDirectory,
            fullHandle: "tuist/tuist",
            serverURL: serverURL,
            coverage: true
        )

        verify(gitController).commitFiles(workingDirectory: .any, sha: .any, limit: .any).called(0)
        verify(uploadListingService)
            .uploadCommitListing(
                fullHandle: .any,
                serverURL: .any,
                repositoryURL: .any,
                sha: .any,
                files: .any,
                complete: .any,
                truncated: .any,
                filesCount: .any
            )
            .called(0)
        // The branch head still reaches the server when nothing is new.
        verify(uploadCommitsService)
            .uploadCommits(
                fullHandle: .any,
                serverURL: .any,
                repositoryURL: .any,
                objectFormat: .any,
                commits: .value([]),
                branchHeads: .any
            )
            .called(1)
    }

    @Test(.withMockedEnvironment())
    func neverMovesTheBranchToAHeadTheHistoryDoesNotList() async throws {
        // A re-run of a commit older than the window lists nothing; the server would take an
        // unknown head as the branch's new one.
        let gitController = MockGitControlling()
        stubConnectedHistory(gitController)
        given(gitController).isInGitRepository(workingDirectory: .any).willReturn(true)
        given(gitController).uncommittedTrackedFiles(workingDirectory: .any).willReturn([])
        given(gitController)
            .gitHistory(workingDirectory: .any, headSHA: .any, baseBranch: .any, limits: .any)
            .willReturn(
                GitHistory(
                    objectFormat: "sha1",
                    headSHA: "old",
                    baseBranch: nil,
                    mergeBaseSHA: nil,
                    commits: [],
                    fallbackReason: "no base branch is known"
                )
            )
        let subject = GitHistoryService(
            gitController: gitController,
            settingsService: settingsService,
            missingCommitsService: missingCommitsService,
            uploadCommitsService: uploadCommitsService,
            missingListingsService: missingListingsService,
            uploadListingService: uploadListingService,
            cache: GitHistoryCache()
        )
        given(missingListingsService)
            .findMissingCommitListings(fullHandle: .any, serverURL: .any, repositoryURL: .any, shas: .any)
            .willReturn([])
        let rerun = GitInfo(ref: "refs/heads/main", branch: "main", sha: "old", remoteURLOrigin: "git@github.com:acme/app.git")

        let collected = await subject.collect(
            gitInfo: rerun,
            workingDirectory: workingDirectory,
            fullHandle: "tuist/tuist",
            serverURL: serverURL,
            coverage: true
        )
        await subject.upload(
            collected,
            workingDirectory: workingDirectory,
            fullHandle: "tuist/tuist",
            serverURL: serverURL,
            coverage: true
        )

        verify(uploadCommitsService)
            .uploadCommits(
                fullHandle: .any,
                serverURL: .any,
                repositoryURL: .any,
                objectFormat: .any,
                commits: .any,
                branchHeads: .any
            )
            .called(0)
    }

    @Test(.withMockedEnvironment())
    func uploadsNothingWithoutARemote() async throws {
        given(gitController).uncommittedTrackedFiles(workingDirectory: .any).willReturn([])
        let local = GitInfo(ref: "refs/heads/feature", branch: "feature", sha: "head", remoteURLOrigin: nil, baseBranch: "main")

        let collected = await subject.collect(
            gitInfo: local,
            workingDirectory: workingDirectory,
            fullHandle: "tuist/tuist",
            serverURL: serverURL,
            coverage: true
        )
        await subject.upload(
            collected,
            workingDirectory: workingDirectory,
            fullHandle: "tuist/tuist",
            serverURL: serverURL,
            coverage: true
        )

        #expect(collected?.repositoryURL == nil)
        verify(missingCommitsService).findMissingCommits(fullHandle: .any, serverURL: .any, repositoryURL: .any, shas: .any)
            .called(0)
        verify(missingListingsService).findMissingCommitListings(
            fullHandle: .any,
            serverURL: .any,
            repositoryURL: .any,
            shas: .any
        ).called(0)
    }

    @Test(.withMockedEnvironment())
    func reportsARunWithoutARepositoryAsHistorylessButKeepsItsPullRequest() async throws {
        let noRepository = MockGitControlling()
        given(noRepository).isInGitRepository(workingDirectory: .any).willReturn(false)
        let subject = GitHistoryService(
            gitController: noRepository,
            settingsService: settingsService,
            missingCommitsService: missingCommitsService,
            uploadCommitsService: uploadCommitsService,
            missingListingsService: missingListingsService,
            uploadListingService: uploadListingService,
            cache: GitHistoryCache()
        )
        let gitInfo = GitInfo(
            ref: "refs/pull/7/merge",
            branch: "feature",
            sha: "head",
            remoteURLOrigin: nil,
            baseBranch: "main",
            pullRequestNumber: 7
        )

        let collected = try #require(
            await subject.collect(
                gitInfo: gitInfo,
                workingDirectory: workingDirectory,
                fullHandle: "tuist/tuist",
                serverURL: serverURL,
                coverage: true
            )
        )

        #expect(collected.payload.source == "none")
        #expect(collected.payload.fallbackReason == "the working directory is not a Git repository")
        #expect(collected.payload.isPullRequest)
        #expect(collected.payload.pullRequestNumber == 7)
        #expect(collected.payload.baseBranch == "main")
        #expect(collected.payload.dirty == false)
        #expect(collected.history.commits.isEmpty)
    }

    // MARK: - Commit files

    private func stubFilesSync(missingFiles: [MissingCommitFiles], pendingFiles: [String] = [], status: String?) {
        given(gitController).uncommittedTrackedFiles(workingDirectory: .any).willReturn([])
        missingHistoryService.reset()
        given(missingHistoryService)
            .findMissingGitHistory(
                fullHandle: .any, serverURL: .any, repositoryURL: .any, shas: .any, filesSHA: .any, parentSHAs: .any
            )
            .willReturn(MissingGitHistory(missingCommits: ["head"], missingFiles: missingFiles, pendingFiles: pendingFiles))
        given(uploadHistoryService)
            .uploadGitHistory(
                fullHandle: .any, serverURL: .any, repositoryURL: .any, objectFormat: .any, commits: .any,
                branchHeads: .any, files: .any
            )
            .willReturn(status)
        given(filesStorage).store(.any, at: .any).willReturn()
    }

    private let target = MissingCommitFiles(
        sha: "head",
        bases: ["base"],
        storageKey: "files/head",
        uploadURL: URL(string: "https://storage/head")!
    )

    @Test(.withMockedEnvironment())
    func syncsTheCommitsAndTheCommitsFilesInOneMissingRequestAndOneUpload() async throws {
        stubFilesSync(missingFiles: [target], status: "written")
        given(gitController)
            .commitFilesUpload(workingDirectory: .any, sha: .value("head"), bases: .value(["base"]), limits: .any)
            .willReturn(GitCommitFilesUpload(base: "base", output: Data("raw".utf8)))

        _ = await subject.sync(
            gitInfo: gitInfo, workingDirectory: workingDirectory, fullHandle: "tuist/tuist", serverURL: serverURL, coverage: true
        )
        let status = await subject.storeCommitFiles(
            sha: "head", parentSHAs: ["base"], repositoryURL: gitInfo.remoteURLOrigin,
            workingDirectory: workingDirectory, fullHandle: "tuist/tuist", serverURL: serverURL
        )

        #expect(status == .stored)
        verify(missingHistoryService)
            .findMissingGitHistory(
                fullHandle: .any, serverURL: .any, repositoryURL: .value("git@github.com:acme/app.git"),
                shas: .value(["base", "head"]), filesSHA: .value("head"), parentSHAs: .value(["base"])
            )
            .called(1)
        verify(filesStorage).store(.value(Data("raw".utf8)), at: .value(URL(string: "https://storage/head")!)).called(1)
        verify(uploadHistoryService)
            .uploadGitHistory(
                fullHandle: .any, serverURL: .any, repositoryURL: .any, objectFormat: .any,
                commits: .matching { $0.map(\.sha) == ["head"] }, branchHeads: .any,
                files: .value(GitCommitFilesReference(sha: "head", storageKey: "files/head", baseSHA: "base"))
            )
            .called(1)
        // Stored by the sync, so selection asks nothing again, and the old endpoints stay unused.
        verify(missingFilesService)
            .findMissingCommitFiles(fullHandle: .any, serverURL: .any, repositoryURL: .any, shas: .any, parentSHAs: .any)
            .called(0)
        verify(uploadCommitsService)
            .uploadCommits(
                fullHandle: .any, serverURL: .any, repositoryURL: .any, objectFormat: .any, commits: .any, branchHeads: .any
            )
            .called(0)
    }

    @Test(.withMockedEnvironment())
    func reliesOnNoFilesTheServerIsStillWriting() async throws {
        stubFilesSync(missingFiles: [], pendingFiles: ["head"], status: nil)
        missingFilesService.reset()
        given(missingFilesService)
            .findMissingCommitFiles(fullHandle: .any, serverURL: .any, repositoryURL: .any, shas: .any, parentSHAs: .any)
            .willReturn(MissingCommitFilesResult(missing: [], pending: ["head"]))

        _ = await subject.sync(
            gitInfo: gitInfo, workingDirectory: workingDirectory, fullHandle: "tuist/tuist", serverURL: serverURL, coverage: true
        )
        let status = await subject.storeCommitFiles(
            sha: "head", parentSHAs: ["base"], repositoryURL: gitInfo.remoteURLOrigin,
            workingDirectory: workingDirectory, fullHandle: "tuist/tuist", serverURL: serverURL
        )

        #expect(status == .pending)
        verify(filesStorage).store(.any, at: .any).called(0)
    }

    @Test(.withMockedEnvironment(), .withScopedAlertController())
    func sendsTheTreeWhenTheServerRejectsTheDiff() async throws {
        stubFilesSync(missingFiles: [target], status: "rejected")
        given(gitController)
            .commitFilesUpload(workingDirectory: .any, sha: .any, bases: .value(["base"]), limits: .any)
            .willReturn(GitCommitFilesUpload(base: "base", output: Data("diff".utf8)))
        given(gitController)
            .commitFilesUpload(workingDirectory: .any, sha: .any, bases: .value([]), limits: .any)
            .willReturn(GitCommitFilesUpload(base: nil, output: Data("tree".utf8)))
        missingFilesService.reset()
        given(missingFilesService)
            .findMissingCommitFiles(
                fullHandle: .any,
                serverURL: .any,
                repositoryURL: .any,
                shas: .value(["head"]),
                parentSHAs: .any
            )
            .willReturn(MissingCommitFilesResult(
                missing: [MissingCommitFiles(
                    sha: "head",
                    bases: ["base"],
                    storageKey: "files/head-2",
                    uploadURL: URL(string: "https://storage/head-2")!
                )],
                pending: []
            ))
        given(uploadFilesService)
            .uploadCommitFiles(
                fullHandle: .any, serverURL: .any, repositoryURL: .any, sha: .any, storageKey: .any, baseSHA: .any
            )
            .willReturn("written")

        _ = await subject.sync(
            gitInfo: gitInfo, workingDirectory: workingDirectory, fullHandle: "tuist/tuist", serverURL: serverURL, coverage: true
        )
        let status = await subject.storeCommitFiles(
            sha: "head", parentSHAs: ["base"], repositoryURL: gitInfo.remoteURLOrigin,
            workingDirectory: workingDirectory, fullHandle: "tuist/tuist", serverURL: serverURL
        )

        #expect(status == .stored)
        verify(filesStorage).store(.value(Data("tree".utf8)), at: .value(URL(string: "https://storage/head-2")!)).called(1)
        verify(uploadFilesService)
            .uploadCommitFiles(
                fullHandle: .any, serverURL: .any, repositoryURL: .any, sha: .value("head"),
                storageKey: .value("files/head-2"), baseSHA: .value(nil)
            )
            .called(1)
    }

    @Test(.withMockedEnvironment())
    func keepsTodaysUploadsAgainstAServerWithoutCommitFiles() async throws {
        given(gitController).uncommittedTrackedFiles(workingDirectory: .any).willReturn([])
        given(missingCommitsService)
            .findMissingCommits(fullHandle: .any, serverURL: .any, repositoryURL: .any, shas: .any)
            .willReturn(["head"])
        given(uploadCommitsService)
            .uploadCommits(
                fullHandle: .any, serverURL: .any, repositoryURL: .any, objectFormat: .any, commits: .any, branchHeads: .any
            )
            .willReturn(())

        _ = await subject.sync(
            gitInfo: gitInfo, workingDirectory: workingDirectory, fullHandle: "tuist/tuist", serverURL: serverURL, coverage: true
        )
        let status = await subject.storeCommitFiles(
            sha: "head", parentSHAs: ["base"], repositoryURL: gitInfo.remoteURLOrigin,
            workingDirectory: workingDirectory, fullHandle: "tuist/tuist", serverURL: serverURL
        )

        #expect(status == .unsupported)
        verify(uploadCommitsService)
            .uploadCommits(
                fullHandle: .any, serverURL: .any, repositoryURL: .any, objectFormat: .any, commits: .any, branchHeads: .any
            )
            .called(1)
        verify(uploadHistoryService)
            .uploadGitHistory(
                fullHandle: .any, serverURL: .any, repositoryURL: .any, objectFormat: .any, commits: .any,
                branchHeads: .any, files: .any
            )
            .called(0)
    }
}
