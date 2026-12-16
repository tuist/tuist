import Foundation
import Mockable
import Path
import TestCoverageAttribution
import Testing
import TuistEnvironment
import TuistGit
import TuistServer
import TuistTesting
import XcodeGraph
@testable import TuistKit

@Suite(.coverageAttribution)
struct TestImpactSelectorTests {
    private let gitController = MockGitControlling()
    private let resolveBaselineService = MockResolveTestImpactBaselineServicing()
    private let createRunService = MockCreateTestImpactRunServicing()
    private let gitHistoryService = MockGitHistoryServicing()
    private let repository = try! AbsolutePath(validating: "/repo")
    private let serverURL = URL(string: "https://tuist.dev")!
    private let trackedChanges = TrackedChanges()
    private let subject: TestImpactSelector

    init() {
        subject = Self.selector(
            gitController: gitController,
            resolveBaselineService: resolveBaselineService,
            createRunService: createRunService,
            gitHistoryService: gitHistoryService,
            repository: repository,
            serverURL: serverURL,
            reportsWithoutCredentials: false
        )
        given(gitHistoryService)
            .sync(gitInfo: .any, workingDirectory: .any, fullHandle: .any, serverURL: .any, coverage: .any)
            .willReturn(nil)
        // A server without commit files unless a test says otherwise: the client diffs from the baseline.
        given(gitHistoryService)
            .storeCommitFiles(
                sha: .any, parentSHAs: .any, repositoryURL: .any, workingDirectory: .any, fullHandle: .any, serverURL: .any
            )
            .willReturn(.unsupported)
        given(gitController).uncommittedFiles(workingDirectory: .any).willReturn([])
        given(gitController).isInGitRepository(workingDirectory: .any).willReturn(true)
        given(gitController).topLevelGitDirectory(workingDirectory: .any).willReturn(repository)
        given(gitController).uncommittedTrackedFiles(workingDirectory: .any)
            .willProduce { [trackedChanges] _ in trackedChanges.paths }
        given(gitController).deepenShallowClone(workingDirectory: .any, refs: .any, limits: .any).willReturn(true)
        given(gitController).ancestorSHAs(workingDirectory: .any, limit: .any).willReturn(["parent", "grandparent"])
    }

    @Test func prunes_the_modules_with_no_selected_test() async throws {
        givenPullRequestCheckout()
        givenBaseline(.baseline(sha: "baseline", diffCached: false))
        given(gitController)
            .changedFiles(workingDirectory: .any, since: .any, deepening: .any, limits: .any)
            .willReturn(.changed(GitChangedFiles(
                files: [
                    GitChangedFile(path: "Core/Discount.swift", status: "M", blobId: "blob"),
                    GitChangedFile(path: "README.md", status: "M", blobId: "readme"),
                ],
                dirty: false
            )))
        let selection = TestImpactSelection(
            runID: "run",
            requested: 6,
            selected: 2,
            skipped: 4,
            skippedTests: [
                SkippedTest(module: "CatalogTests", suite: nil, name: nil),
                SkippedTest(module: "CoreTests", suite: "MoneyTests", name: "testAdd()"),
                SkippedTest(module: "OutOfScopeTests", suite: nil, name: nil),
            ]
        )
        given(createRunService).createTestImpactRun(fullHandle: .any, serverURL: .any, request: .any)
            .willReturn(.selected(selection))

        let decision = await subject.decide(
            modules: ["CatalogTests", "CoreTests"],
            skippedModules: ["CachedTests"],
            platform: "ios"
        ) { path in
            path.basename == "Discount.swift" ? ["CoreTests"] : []
        }

        #expect(decision == ["CatalogTests"])
        #expect(await subject.outcome == .selected(selection, skippedModules: ["CatalogTests"]))
        verify(gitController)
            .changedFiles(
                workingDirectory: .value(repository),
                since: .value("baseline"),
                deepening: .value(["refs/pull/7/merge", "main"]),
                limits: .any
            )
            .called(1)
        verify(resolveBaselineService).resolveTestImpactBaseline(
            fullHandle: .any, serverURL: .any, commitSHA: .value("merge"), parentSHAs: .value(["main-tip", "head"]),
            ancestorSHAs: .value([]),
            platform: .any, scheme: .any, testPlan: .any, destination: .any
        ).called(1)
        verify(createRunService).createTestImpactRun(
            fullHandle: .value("acme/shop"),
            serverURL: .value(serverURL),
            request: .value(TestImpactRunRequest(
                headSHA: "merge",
                commitSHA: nil,
                parentSHAs: ["main-tip", "head"],
                basis: .baseline(
                    sha: "baseline",
                    changedFiles: [
                        TestImpactChangedFile(
                            path: "Core/Discount.swift",
                            status: "M",
                            blob: "blob",
                            affectedModules: ["CoreTests"]
                        ),
                        TestImpactChangedFile(path: "README.md", status: "M", blob: "readme", affectedModules: []),
                    ],
                    dirty: false
                ),
                modules: ["CatalogTests", "CoreTests"],
                skippedModules: ["CachedTests"],
                platform: "ios",
                gitBranch: "feature",
                scheme: "Shop",
                testPlan: nil,
                destination: "platform=iOS Simulator,name=iPhone 17"
            ))
        ).called(1)
        // The server knew the checkout's parents, so nothing deepened and no ancestors were sent.
        verify(gitController).deepenShallowClone(workingDirectory: .any, refs: .any, limits: .any).called(0)
        verify(gitController).ancestorSHAs(workingDirectory: .any, limit: .any).called(0)
    }

    @Test func publishes_the_history_of_the_reported_commit_before_asking_for_a_baseline() async throws {
        givenPullRequestCheckout()
        final class Calls {
            var names: [String] = []
        }
        let calls = Calls()
        gitHistoryService.reset()
        given(gitHistoryService)
            .storeCommitFiles(
                sha: .any, parentSHAs: .any, repositoryURL: .any, workingDirectory: .any, fullHandle: .any, serverURL: .any
            )
            .willReturn(.unsupported)
        given(gitHistoryService)
            .sync(gitInfo: .any, workingDirectory: .any, fullHandle: .any, serverURL: .any, coverage: .any)
            .willProduce { _, _, _, _, _ in
                calls.names.append("sync")
                return nil
            }
        given(resolveBaselineService).resolveTestImpactBaseline(
            fullHandle: .any, serverURL: .any, commitSHA: .any, parentSHAs: .any, ancestorSHAs: .any,
            platform: .any, scheme: .any, testPlan: .any, destination: .any
        ).willProduce { _, _, _, _, _, _, _, _, _ in
            calls.names.append("baseline")
            return .baseline(sha: "baseline", diffCached: true)
        }
        given(createRunService).createTestImpactRun(fullHandle: .any, serverURL: .any, request: .any)
            .willReturn(.fallback(runID: "run", reason: .trackedFileChanged, matchedPath: "Package.resolved"))

        _ = await subject.decide(modules: ["CoreTests"], skippedModules: [], platform: "ios") { _ in [] }

        #expect(calls.names == ["sync", "baseline"])
        // The merge commit `gitInfo` reports, from the repository's top level, where the run's
        // report reads the history too.
        verify(gitHistoryService).sync(
            gitInfo: .matching { $0.sha == "merge" },
            workingDirectory: .value(repository),
            fullHandle: .value("acme/shop"),
            serverURL: .value(serverURL),
            coverage: .value(true)
        ).called(1)
        verify(resolveBaselineService).resolveTestImpactBaseline(
            fullHandle: .any, serverURL: .any, commitSHA: .value("merge"), parentSHAs: .value(["main-tip", "head"]),
            ancestorSHAs: .value([]),
            platform: .any, scheme: .any, testPlan: .any, destination: .any
        ).called(1)
        verify(gitController).deepenShallowClone(workingDirectory: .any, refs: .any, limits: .any).called(0)
    }

    @Test func publishes_no_history_when_the_run_reports_without_credentials() async throws {
        let subject = Self.selector(
            gitController: gitController,
            resolveBaselineService: resolveBaselineService,
            createRunService: createRunService,
            gitHistoryService: gitHistoryService,
            repository: repository,
            serverURL: serverURL,
            reportsWithoutCredentials: true
        )
        givenPullRequestCheckout()
        givenBaseline(.baseline(sha: "baseline", diffCached: true))
        given(createRunService).createTestImpactRun(fullHandle: .any, serverURL: .any, request: .any)
            .willReturn(.fallback(runID: "run", reason: .trackedFileChanged, matchedPath: "Package.resolved"))

        _ = await subject.decide(modules: ["CoreTests"], skippedModules: [], platform: "ios") { _ in [] }

        verify(gitHistoryService)
            .sync(gitInfo: .any, workingDirectory: .any, fullHandle: .any, serverURL: .any, coverage: .any)
            .called(0)
        // Nothing is uploaded, so the client diffs from the baseline as it did before commit files.
        verify(gitHistoryService)
            .storeCommitFiles(
                sha: .any, parentSHAs: .any, repositoryURL: .any, workingDirectory: .any, fullHandle: .any, serverURL: .any
            )
            .called(0)
        verify(resolveBaselineService).resolveTestImpactBaseline(
            fullHandle: .any, serverURL: .any, commitSHA: .any, parentSHAs: .any, ancestorSHAs: .any,
            platform: .any, scheme: .any, testPlan: .any, destination: .any
        ).called(1)
        verify(createRunService).createTestImpactRun(fullHandle: .any, serverURL: .any, request: .any).called(1)
    }

    @Test func reuses_the_diff_the_server_has() async throws {
        givenPullRequestCheckout()
        givenBaseline(.baseline(sha: "baseline", diffCached: true))
        given(createRunService).createTestImpactRun(fullHandle: .any, serverURL: .any, request: .any)
            .willReturn(.fallback(runID: "run", reason: .trackedFileChanged, matchedPath: "Package.resolved"))

        let decision = await subject.decide(modules: ["CoreTests"], skippedModules: [], platform: "ios") { _ in [] }

        #expect(decision.isEmpty)
        #expect(await subject.outcome == .fallback(runID: "run", reason: .trackedFileChanged, matchedPath: "Package.resolved"))
        verify(gitController).changedFiles(workingDirectory: .any, since: .any, deepening: .any, limits: .any).called(0)
        verify(gitController).deepenShallowClone(workingDirectory: .any, refs: .any, limits: .any).called(0)
        verify(createRunService).createTestImpactRun(
            fullHandle: .any,
            serverURL: .any,
            request: .matching { $0.basis == .baseline(sha: "baseline", changedFiles: nil, dirty: false) }
        ).called(1)
    }

    @Test func diffs_a_checkout_that_changed_files_git_tracks_even_when_the_server_has_the_diff() async throws {
        givenPullRequestCheckout()
        givenBaseline(.baseline(sha: "baseline", diffCached: true))
        trackedChanges.paths = ["Core/Money.swift"]
        given(gitController)
            .changedFiles(workingDirectory: .any, since: .any, deepening: .any, limits: .any)
            .willReturn(.changed(GitChangedFiles(
                files: [
                    GitChangedFile(path: "Core/Money.swift", status: "M", blobId: "money", dirty: true),
                    GitChangedFile(path: "Core/Tax.swift", status: "A", blobId: "tax"),
                ],
                dirty: true
            )))
        given(createRunService).createTestImpactRun(fullHandle: .any, serverURL: .any, request: .any)
            .willReturn(.fallback(runID: "run", reason: .trackedFileChanged, matchedPath: "Package.resolved"))

        _ = await subject.decide(modules: ["CoreTests"], skippedModules: [], platform: "ios") { _ in ["CoreTests"] }

        verify(createRunService).createTestImpactRun(
            fullHandle: .any,
            serverURL: .any,
            request: .matching {
                $0.basis == .baseline(
                    sha: "baseline",
                    changedFiles: [
                        TestImpactChangedFile(
                            path: "Core/Money.swift",
                            status: "M",
                            blob: "money",
                            affectedModules: ["CoreTests"],
                            dirty: true
                        ),
                        TestImpactChangedFile(path: "Core/Tax.swift", status: "A", blob: "tax", affectedModules: ["CoreTests"]),
                    ],
                    dirty: true
                )
            }
        ).called(1)
    }

    /// What happens when the history the selector published didn't reach the server: the upload failed,
    /// or `TUIST_GIT_UPLOAD_ENABLED=false` turned it off.
    @Test func deepens_once_and_asks_again_with_the_ancestors_when_the_server_doesnt_know_the_history() async throws {
        givenPullRequestCheckout()
        final class Requests {
            var count = 0
        }
        let requests = Requests()
        given(resolveBaselineService).resolveTestImpactBaseline(
            fullHandle: .any, serverURL: .any, commitSHA: .any, parentSHAs: .any, ancestorSHAs: .any,
            platform: .any, scheme: .any, testPlan: .any, destination: .any
        ).willProduce { _, _, _, _, _, _, _, _, _ in
            requests.count += 1
            return requests.count == 1 ? .unavailable(.historyUnknown) : .baseline(sha: "baseline", diffCached: false)
        }
        given(gitController)
            .changedFiles(workingDirectory: .any, since: .any, deepening: .any, limits: .any)
            .willReturn(.changed(GitChangedFiles(files: [], dirty: false)))
        given(createRunService).createTestImpactRun(fullHandle: .any, serverURL: .any, request: .any)
            .willReturn(.fallback(runID: "run", reason: .trackedFileChanged, matchedPath: "Package.resolved"))

        _ = await subject.decide(modules: ["CoreTests"], skippedModules: [], platform: "ios") { _ in [] }

        verify(gitController)
            .deepenShallowClone(workingDirectory: .value(repository), refs: .value(["refs/pull/7/merge", "main"]), limits: .any)
            .called(1)
        verify(gitController).ancestorSHAs(workingDirectory: .value(repository), limit: .value(200)).called(1)
        verify(resolveBaselineService).resolveTestImpactBaseline(
            fullHandle: .any, serverURL: .any, commitSHA: .any, parentSHAs: .any, ancestorSHAs: .value([]),
            platform: .any, scheme: .any, testPlan: .any, destination: .any
        ).called(1)
        verify(resolveBaselineService).resolveTestImpactBaseline(
            fullHandle: .any, serverURL: .any, commitSHA: .any, parentSHAs: .any, ancestorSHAs: .value(["parent", "grandparent"]),
            platform: .any, scheme: .any, testPlan: .any, destination: .any
        ).called(1)
        // The clone was already deepened once, so the diff doesn't deepen again.
        verify(gitController)
            .changedFiles(workingDirectory: .any, since: .value("baseline"), deepening: .value([]), limits: .any)
            .called(1)
        verify(createRunService).createTestImpactRun(
            fullHandle: .any,
            serverURL: .any,
            request: .matching {
                $0.basis == .baseline(sha: "baseline", changedFiles: [], dirty: false) && $0.ancestorSHAs == [
                    "parent",
                    "grandparent",
                ]
            }
        ).called(1)
    }

    @Test(.withMockedEnvironment())
    func reads_nothing_from_the_remote_when_unshallowing_is_off() async throws {
        Environment.mocked?.variables["TUIST_GIT_UNSHALLOW_ENABLED"] = "false"
        givenPullRequestCheckout()
        givenBaseline(.unavailable(.historyUnknown))
        given(createRunService).createTestImpactRun(fullHandle: .any, serverURL: .any, request: .any)
            .willReturn(.fallback(runID: "run", reason: .historyUnknown, matchedPath: nil))

        _ = await subject.decide(modules: ["CoreTests"], skippedModules: [], platform: "ios") { _ in [] }

        verify(gitController)
            .deepenShallowClone(workingDirectory: .any, refs: .any, limits: .matching { $0.remoteAccess == .none })
            .called(1)
    }

    @Test func falls_back_when_the_server_still_doesnt_know_the_history() async throws {
        givenPullRequestCheckout()
        givenBaseline(.unavailable(.historyUnknown))
        given(createRunService).createTestImpactRun(fullHandle: .any, serverURL: .any, request: .any)
            .willReturn(.fallback(runID: "run", reason: .historyUnknown, matchedPath: nil))

        _ = await subject.decide(modules: ["CoreTests"], skippedModules: [], platform: "ios") { _ in [] }

        verify(gitController).deepenShallowClone(workingDirectory: .any, refs: .any, limits: .any).called(1)
        verify(resolveBaselineService).resolveTestImpactBaseline(
            fullHandle: .any, serverURL: .any, commitSHA: .any, parentSHAs: .any, ancestorSHAs: .any,
            platform: .any, scheme: .any, testPlan: .any, destination: .any
        ).called(2)
        verify(gitController).changedFiles(workingDirectory: .any, since: .any, deepening: .any, limits: .any).called(0)
        verify(createRunService).createTestImpactRun(
            fullHandle: .any,
            serverURL: .any,
            request: .matching { $0.basis == .fallback(.historyUnknown) && $0.ancestorSHAs == ["parent", "grandparent"] }
        ).called(1)
    }

    @Test func does_nothing_more_when_selection_is_not_enabled() async throws {
        givenPullRequestCheckout()
        givenBaseline(.notEnabled)

        let decision = await subject.decide(modules: ["CoreTests"], skippedModules: [], platform: "ios") { _ in [] }

        #expect(decision.isEmpty)
        #expect(await subject.outcome == nil)
        verify(gitController).changedFiles(workingDirectory: .any, since: .any, deepening: .any, limits: .any).called(0)
        verify(createRunService).createTestImpactRun(fullHandle: .any, serverURL: .any, request: .any).called(0)
    }

    @Test func records_a_missing_baseline_and_runs_what_hashing_left() async throws {
        givenPullRequestCheckout()
        givenBaseline(.unavailable(.noBaseline))
        given(createRunService).createTestImpactRun(fullHandle: .any, serverURL: .any, request: .any)
            .willReturn(.fallback(runID: "run", reason: .noBaseline, matchedPath: nil))

        let decision = await subject.decide(modules: ["CoreTests"], skippedModules: [], platform: "ios") { _ in [] }

        #expect(decision.isEmpty)
        #expect(await subject.outcome == .fallback(runID: "run", reason: .noBaseline, matchedPath: nil))
        verify(createRunService).createTestImpactRun(
            fullHandle: .any,
            serverURL: .any,
            request: .matching { $0.basis == .fallback(.noBaseline) }
        ).called(1)
    }

    @Test func records_history_unavailable_when_deepening_falls_short() async throws {
        givenPullRequestCheckout()
        givenBaseline(.baseline(sha: "baseline", diffCached: false))
        given(gitController)
            .changedFiles(workingDirectory: .any, since: .any, deepening: .any, limits: .any)
            .willReturn(.historyUnavailable("shallow clone"))
        given(createRunService).createTestImpactRun(fullHandle: .any, serverURL: .any, request: .any)
            .willReturn(.fallback(runID: "run", reason: .historyUnavailable, matchedPath: nil))

        let decision = await subject.decide(modules: ["CoreTests"], skippedModules: [], platform: "ios") { _ in [] }

        #expect(decision.isEmpty)
        verify(createRunService).createTestImpactRun(
            fullHandle: .any,
            serverURL: .any,
            request: .matching { $0.basis == .fallback(.historyUnavailable) }
        ).called(1)
    }

    @Test func keeps_default_selective_testing_when_the_run_request_fails() async throws {
        givenPullRequestCheckout()
        givenBaseline(.baseline(sha: "baseline", diffCached: true))
        given(createRunService).createTestImpactRun(fullHandle: .any, serverURL: .any, request: .any)
            .willReturn(.failed("timed out"))

        let decision = await subject.decide(modules: ["CoreTests"], skippedModules: [], platform: "ios") { _ in [] }

        #expect(decision.isEmpty)
        #expect(await subject.outcome == nil)
    }

    @Test func makes_no_call_without_test_modules_in_scope() async throws {
        givenPullRequestCheckout()

        let decision = await subject.decide(modules: [], skippedModules: [], platform: "ios") { _ in [] }

        #expect(decision.isEmpty)
        verify(resolveBaselineService).resolveTestImpactBaseline(
            fullHandle: .any, serverURL: .any, commitSHA: .any, parentSHAs: .any, ancestorSHAs: .any,
            platform: .any, scheme: .any, testPlan: .any, destination: .any
        ).called(0)
        verify(createRunService).createTestImpactRun(fullHandle: .any, serverURL: .any, request: .any).called(0)
    }

    @Test func records_what_hashing_skipped_without_a_diff_when_every_target_matched() async throws {
        givenPullRequestCheckout()
        givenBaseline(.baseline(sha: "baseline", diffCached: false))
        given(createRunService).createTestImpactRun(fullHandle: .any, serverURL: .any, request: .any)
            .willReturn(.selected(TestImpactSelection(runID: "run", requested: 0, selected: 0, skipped: 0, skippedTests: [])))

        let decision = await subject.decide(modules: [], skippedModules: ["CoreTests"], platform: "ios") { _ in [] }

        #expect(decision.isEmpty)
        #expect(await subject.outcome == .selected(
            TestImpactSelection(runID: "run", requested: 0, selected: 0, skipped: 0, skippedTests: []),
            skippedModules: []
        ))
        verify(gitController).changedFiles(workingDirectory: .any, since: .any, deepening: .any, limits: .any).called(0)
        verify(createRunService).createTestImpactRun(
            fullHandle: .any,
            serverURL: .any,
            request: .matching {
                $0.modules == [] && $0.skippedModules == ["CoreTests"]
                    && $0.basis == .baseline(sha: "baseline", changedFiles: nil, dirty: false)
            }
        ).called(1)
    }

    @Test func records_one_run_per_invocation_when_every_target_matched() async throws {
        givenPullRequestCheckout()
        givenBaseline(.baseline(sha: "baseline", diffCached: false))
        given(createRunService).createTestImpactRun(fullHandle: .any, serverURL: .any, request: .any)
            .willReturn(.selected(TestImpactSelection(runID: "run", requested: 0, selected: 0, skipped: 0, skippedTests: [])))

        _ = await subject.decide(modules: [], skippedModules: ["CoreTests"], platform: "ios") { _ in [] }
        let decision = await subject.decide(modules: [], skippedModules: ["CoreTests"], platform: "ios") { _ in [] }

        #expect(decision.isEmpty)
        verify(createRunService).createTestImpactRun(fullHandle: .any, serverURL: .any, request: .any).called(1)
    }

    @Test func runs_nothing_more_than_hashing_on_a_fallback_when_every_target_matched() async throws {
        givenPullRequestCheckout()
        givenBaseline(.unavailable(.noBaseline))
        given(createRunService).createTestImpactRun(fullHandle: .any, serverURL: .any, request: .any)
            .willReturn(.fallback(runID: "run", reason: .noBaseline, matchedPath: nil))

        let decision = await subject.decide(modules: [], skippedModules: ["CoreTests"], platform: "ios") { _ in [] }

        #expect(decision.isEmpty)
        #expect(await subject.outcome == .fallback(runID: "run", reason: .noBaseline, matchedPath: nil))
        verify(createRunService).createTestImpactRun(
            fullHandle: .any,
            serverURL: .any,
            request: .matching { $0.basis == .fallback(.noBaseline) && $0.modules == [] && $0.skippedModules == ["CoreTests"] }
        ).called(1)
    }

    @Test func deepens_and_asks_again_when_every_target_matched_and_the_server_doesnt_know_the_history() async throws {
        givenPullRequestCheckout()
        givenBaseline(.unavailable(.historyUnknown))
        given(createRunService).createTestImpactRun(fullHandle: .any, serverURL: .any, request: .any)
            .willReturn(.failed("timed out"))

        let decision = await subject.decide(modules: [], skippedModules: ["CoreTests"], platform: "ios") { _ in [] }

        #expect(decision.isEmpty)
        #expect(await subject.outcome == nil)
        verify(gitController).deepenShallowClone(workingDirectory: .any, refs: .any, limits: .any).called(1)
        verify(resolveBaselineService).resolveTestImpactBaseline(
            fullHandle: .any, serverURL: .any, commitSHA: .any, parentSHAs: .any, ancestorSHAs: .value(["parent", "grandparent"]),
            platform: .any, scheme: .any, testPlan: .any, destination: .any
        ).called(1)
        verify(createRunService).createTestImpactRun(
            fullHandle: .any,
            serverURL: .any,
            request: .matching { $0.basis == .fallback(.historyUnknown) && $0.modules == [] }
        ).called(1)
    }

    @Test func keeps_hashing_alone_when_the_baseline_request_fails_and_every_target_matched() async throws {
        givenPullRequestCheckout()
        givenBaseline(.failed("timed out"))

        let decision = await subject.decide(modules: [], skippedModules: ["CoreTests"], platform: "ios") { _ in [] }

        #expect(decision.isEmpty)
        #expect(await subject.outcome == nil)
        verify(createRunService).createTestImpactRun(fullHandle: .any, serverURL: .any, request: .any).called(0)
    }

    @Test func selects_on_a_branch_push_and_records_the_branch() async throws {
        givenBranchCheckout()
        givenBaseline(.baseline(sha: "older", diffCached: true))
        given(createRunService).createTestImpactRun(fullHandle: .any, serverURL: .any, request: .any)
            .willReturn(.fallback(runID: "run", reason: .trackedFileChanged, matchedPath: "Package.resolved"))

        let decision = await subject.decide(modules: ["CoreTests"], skippedModules: [], platform: "ios") { _ in [] }

        #expect(decision.isEmpty)
        verify(createRunService).createTestImpactRun(
            fullHandle: .any,
            serverURL: .any,
            request: .matching {
                $0.basis == .baseline(sha: "older", changedFiles: nil, dirty: false) && $0.commitSHA == nil
                    && $0.parentSHAs == ["main-parent"] && $0.gitBranch == "main"
            }
        ).called(1)
    }

    @Test func reads_the_platform_off_an_xcodebuild_destination() {
        #expect(XcodeGraph.Platform(xcodebuildDestination: "platform=iOS Simulator,name=iPhone 17") == .iOS)
        #expect(XcodeGraph.Platform(xcodebuildDestination: "generic/platform=tvOS") == .tvOS)
        #expect(XcodeGraph.Platform(xcodebuildDestination: "platform=macOS,arch=arm64") == .macOS)
        #expect(XcodeGraph.Platform(xcodebuildDestination: "id=1234") == nil)
    }

    @Test(arguments: [
        (CommitFilesStatus.stored, TestImpactFallbackReason?.none),
        (CommitFilesStatus.pending, TestImpactFallbackReason.commitFilesPending),
        (CommitFilesStatus.failed("no remote"), TestImpactFallbackReason.commitFilesUnavailable),
    ])
    func lets_the_server_resolve_the_baseline_once_it_was_offered_the_commits_files(
        status: CommitFilesStatus,
        reason: TestImpactFallbackReason?
    ) async throws {
        givenPullRequestCheckout()
        gitHistoryService.reset()
        given(gitHistoryService)
            .sync(gitInfo: .any, workingDirectory: .any, fullHandle: .any, serverURL: .any, coverage: .any)
            .willReturn(nil)
        given(gitHistoryService)
            .storeCommitFiles(
                sha: .any, parentSHAs: .any, repositoryURL: .any, workingDirectory: .any, fullHandle: .any, serverURL: .any
            )
            .willReturn(status)
        given(createRunService).createTestImpactRun(fullHandle: .any, serverURL: .any, request: .any)
            .willReturn(.fallback(runID: "run", reason: .noBaseline, matchedPath: nil))

        _ = await subject.decide(modules: ["CoreTests"], skippedModules: [], platform: "ios") { _ in [] }

        // The history went up before the files, and nothing is diffed or resolved on the client.
        verify(gitHistoryService)
            .sync(gitInfo: .any, workingDirectory: .any, fullHandle: .any, serverURL: .any, coverage: .any)
            .called(1)
        verify(gitHistoryService)
            .storeCommitFiles(
                sha: .value("merge"), parentSHAs: .value(["main-tip", "head"]), repositoryURL: .any,
                workingDirectory: .value(repository), fullHandle: .value("acme/shop"), serverURL: .value(serverURL)
            )
            .called(1)
        verify(resolveBaselineService).resolveTestImpactBaseline(
            fullHandle: .any, serverURL: .any, commitSHA: .any, parentSHAs: .any, ancestorSHAs: .any,
            platform: .any, scheme: .any, testPlan: .any, destination: .any
        ).called(0)
        verify(gitController)
            .changedFiles(workingDirectory: .any, since: .any, deepening: .any, limits: .any)
            .called(0)
        verify(createRunService).createTestImpactRun(
            fullHandle: .any,
            serverURL: .any,
            request: .matching {
                $0.basis == .serverResolved(fallbackReason: reason, dirty: false) && $0.uncommittedFiles.isEmpty
            }
        ).called(1)
    }

    @Test func sends_a_dirty_checkouts_uncommitted_files_and_names_them_on_a_fallback() async throws {
        trackedChanges.paths = ["Core/Discount.swift", "Core/Gone.swift"]
        gitController.reset()
        given(gitController).isInGitRepository(workingDirectory: .any).willReturn(true)
        given(gitController).topLevelGitDirectory(workingDirectory: .any).willReturn(repository)
        given(gitController).uncommittedTrackedFiles(workingDirectory: .any).willReturn(trackedChanges.paths)
        givenPullRequestCheckout()
        given(gitController).uncommittedFiles(workingDirectory: .any).willReturn([
            GitUncommittedFile(path: "Core/Discount.swift", status: "M", blobId: "new", headBlobId: "old"),
            GitUncommittedFile(path: "Core/Gone.swift", status: "D", blobId: nil, headBlobId: "gone"),
        ])
        gitHistoryService.reset()
        given(gitHistoryService)
            .sync(gitInfo: .any, workingDirectory: .any, fullHandle: .any, serverURL: .any, coverage: .any)
            .willReturn(nil)
        given(gitHistoryService)
            .storeCommitFiles(
                sha: .any, parentSHAs: .any, repositoryURL: .any, workingDirectory: .any, fullHandle: .any, serverURL: .any
            )
            .willReturn(.stored)
        given(createRunService).createTestImpactRun(fullHandle: .any, serverURL: .any, request: .any)
            .willReturn(.fallback(runID: "run", reason: .dirtyCheckout, matchedPath: nil))

        _ = await subject.decide(modules: ["CoreTests"], skippedModules: [], platform: "ios") { _ in [] }

        verify(createRunService).createTestImpactRun(
            fullHandle: .any,
            serverURL: .any,
            request: .matching {
                $0.basis == .serverResolved(fallbackReason: nil, dirty: true) && $0.uncommittedFiles == [
                    TestImpactUncommittedFile(path: "Core/Discount.swift", status: "M", blob: "new", headBlob: "old"),
                    TestImpactUncommittedFile(path: "Core/Gone.swift", status: "D", blob: nil, headBlob: "gone"),
                ]
            }
        ).called(1)
        #expect(await subject.outcome == .fallback(
            runID: "run",
            reason: .dirtyCheckout,
            matchedPath: nil,
            dirtyPaths: ["Core/Discount.swift", "Core/Gone.swift"]
        ))
    }

    // swiftlint:disable:next function_parameter_count
    private static func selector(
        gitController: MockGitControlling,
        resolveBaselineService: MockResolveTestImpactBaselineServicing,
        createRunService: MockCreateTestImpactRunServicing,
        gitHistoryService: MockGitHistoryServicing,
        repository: AbsolutePath,
        serverURL: URL,
        reportsWithoutCredentials: Bool,
        coveragePaths: [String] = []
    ) -> TestImpactSelector {
        TestImpactSelector(
            invocation: TestImpactSelector.Invocation(
                fullHandle: "acme/shop",
                serverURL: serverURL,
                path: repository.appending(component: "App"),
                scheme: "Shop",
                testPlan: nil,
                destination: "platform=iOS Simulator,name=iPhone 17",
                platform: .iOS,
                coverage: true,
                coveragePaths: coveragePaths
            ),
            gitController: gitController,
            resolveBaselineService: resolveBaselineService,
            createRunService: createRunService,
            gitHistoryService: gitHistoryService,
            reportsWithoutCredentials: { _ in reportsWithoutCredentials }
        )
    }

    /// A pull request's merge commit, as GitHub Actions checks it out.
    private func givenPullRequestCheckout() {
        given(gitController).gitInfo(workingDirectory: .any).willReturn(.test(
            ref: "refs/pull/7/merge",
            branch: "feature",
            sha: "merge",
            baseBranch: "main",
            pullRequestNumber: 7
        ))
        given(gitController).checkedOutCommit(workingDirectory: .any)
            .willReturn(GitCheckedOutCommit(sha: "merge", parentSHAs: ["main-tip", "head"]))
    }

    private func givenBranchCheckout() {
        given(gitController).gitInfo(workingDirectory: .any)
            .willReturn(.test(ref: "refs/heads/main", branch: "main", sha: "main-tip"))
        given(gitController).checkedOutCommit(workingDirectory: .any)
            .willReturn(GitCheckedOutCommit(sha: "main-tip", parentSHAs: ["main-parent"]))
    }

    private func givenBaseline(_ resolution: TestImpactBaselineResolution) {
        given(resolveBaselineService).resolveTestImpactBaseline(
            fullHandle: .any, serverURL: .any, commitSHA: .any, parentSHAs: .any, ancestorSHAs: .any,
            platform: .any, scheme: .any, testPlan: .any, destination: .any
        ).willReturn(resolution)
    }

    @Test func sends_the_coverage_paths_relative_to_the_repository_with_the_local_packages() async throws {
        let subject = Self.selector(
            gitController: gitController,
            resolveBaselineService: resolveBaselineService,
            createRunService: createRunService,
            gitHistoryService: gitHistoryService,
            repository: repository,
            serverURL: serverURL,
            reportsWithoutCredentials: false,
            coveragePaths: [repository.pathString + "/App/**", "!" + repository.pathString + "/App/Legacy/**"]
        )
        givenPullRequestCheckout()
        givenBaseline(.baseline(sha: "baseline", diffCached: true))
        given(createRunService).createTestImpactRun(fullHandle: .any, serverURL: .any, request: .any)
            .willReturn(.fallback(runID: "run", reason: nil, matchedPath: nil))

        _ = await subject.decide(
            modules: ["CoreTests"],
            skippedModules: [],
            platform: "ios",
            // A package outside the repository isn't the repository's code.
            packageDirectories: [
                repository.appending(components: "Packages", "Money"),
                try AbsolutePath(validating: "/elsewhere/Pkg"),
            ]
        ) { _ in [] }

        verify(createRunService).createTestImpactRun(
            fullHandle: .any,
            serverURL: .any,
            request: .matching { $0.paths == ["App/**", "!App/Legacy/**", "Packages/Money/**"] }
        ).called(1)
    }

    @Test func sends_the_tracked_files_relative_to_the_repository() throws {
        let repository = try AbsolutePath(validating: "/private/var/repo")
        // `Tuist.swift`'s patterns arrive absolute, with or without macOS's `/private`; one outside
        // the repository can't match a changed file.
        #expect(TestImpactSelector.repositoryRelative(
            ["/var/repo/App/Fixtures/**", "!/private/var/repo/App/Docs/*.md", "/elsewhere/**"],
            repository: repository
        ) == ["App/Fixtures/**", "!App/Docs/*.md"])
    }
}

/// The files Git tracks that the checkout changed, which a test sets before deciding.
private final class TrackedChanges: @unchecked Sendable {
    var paths: [String] = []
}
