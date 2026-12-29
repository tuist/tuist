import FileSystem
import FileSystemTesting
import Foundation
import Path
import TestCoverageAttribution
import Testing
import TuistEnvironment
import TuistProcess
@testable import TuistGit
@testable import TuistTesting

/// Coverage-based test selection reads the diff between the baseline and the checkout from git,
/// so these run against real repositories rather than stubbed output.
@Suite(.coverageAttribution)
struct GitControllerTestImpactTests {
    @Test(.inTemporaryDirectory) func changedFiles_lists_what_the_commits_changed_since_the_baseline() async throws {
        let path = try #require(FileSystem.temporaryTestDirectory)
        let repository = try await makeRepository(at: path)
        try write("money v1", to: "Core/Money.swift", in: repository)
        try write("discount v1", to: "Core/Discount.swift", in: repository)
        try write("models v1", to: "Core/Models.swift", in: repository)
        let baseline = try commit("baseline", in: repository)
        try write("money v2", to: "Core/Money.swift", in: repository)
        try write("search v1", to: "Catalog/Search.swift", in: repository)
        try git(["rm", "-q", "Core/Models.swift"], in: repository)
        _ = try commit("change", in: repository)

        let result = try await GitController().changedFiles(
            workingDirectory: repository, since: baseline, deepening: [], limits: GitHistoryLimits()
        )

        #expect(result == .changed(GitChangedFiles(
            files: [
                GitChangedFile(path: "Catalog/Search.swift", status: "A", blobId: try blob("search v1")),
                GitChangedFile(path: "Core/Models.swift", status: "D", blobId: nil),
                GitChangedFile(path: "Core/Money.swift", status: "M", blobId: try blob("money v2")),
            ],
            dirty: false
        )))
    }

    @Test(.inTemporaryDirectory) func changedFiles_adds_working_tree_changes_to_files_git_tracks() async throws {
        let path = try #require(FileSystem.temporaryTestDirectory)
        let repository = try await makeRepository(at: path)
        try write("money v1", to: "Core/Money.swift", in: repository)
        try write("discount v1", to: "Core/Discount.swift", in: repository)
        try write("models v1", to: "Core/Models.swift", in: repository)
        try write("notes v1", to: "docs/notes.md", in: repository)
        try write("search v1", to: "Catalog/Search.swift", in: repository)
        let baseline = try commit("baseline", in: repository)
        try write("money v2", to: "Core/Money.swift", in: repository)
        try write("search v2", to: "Catalog/Search.swift", in: repository)
        try write("tax v1", to: "Core/Tax.swift", in: repository)
        _ = try commit("change", in: repository)
        // The working tree reverts the committed change, edits another file, stages a third,
        // deletes a fourth and edits a committed change further. The untracked file is left out,
        // and the file only the commits changed isn't dirty.
        try write("search v3", to: "Catalog/Search.swift", in: repository)
        try write("money v1", to: "Core/Money.swift", in: repository)
        try write("discount v2", to: "Core/Discount.swift", in: repository)
        try write("notes v2", to: "docs/notes.md", in: repository)
        try git(["add", "docs/notes.md"], in: repository)
        try FileManager.default.removeItem(atPath: repository.appending(components: "Core", "Models.swift").pathString)
        try write("featured v1", to: "Catalog/Featured.swift", in: repository)

        let result = try await GitController().changedFiles(
            workingDirectory: repository, since: baseline, deepening: [], limits: GitHistoryLimits()
        )

        #expect(result == .changed(GitChangedFiles(
            files: [
                GitChangedFile(path: "Catalog/Search.swift", status: "M", blobId: try blob("search v3"), dirty: true),
                GitChangedFile(path: "Core/Discount.swift", status: "M", blobId: try blob("discount v2"), dirty: true),
                GitChangedFile(path: "Core/Models.swift", status: "D", blobId: nil, dirty: true),
                GitChangedFile(path: "Core/Tax.swift", status: "A", blobId: try blob("tax v1")),
                GitChangedFile(path: "docs/notes.md", status: "M", blobId: try blob("notes v2"), dirty: true),
            ],
            dirty: true
        )))
    }

    /// Untracked files, such as what a CI job writes next to the checkout, don't make a coverage
    /// run dirty, so they don't make the diff the checkout's either.
    @Test(.inTemporaryDirectory) func changedFiles_leaves_untracked_files_out_and_the_checkout_clean() async throws {
        let path = try #require(FileSystem.temporaryTestDirectory)
        let repository = try await makeRepository(at: path)
        try write("money v1", to: "Core/Money.swift", in: repository)
        let baseline = try commit("baseline", in: repository)
        try write("money v2", to: "Core/Money.swift", in: repository)
        _ = try commit("change", in: repository)
        try write("generated", to: "Tuist/.build/output.json", in: repository)
        try write("featured v1", to: "Catalog/Featured.swift", in: repository)

        let result = try await GitController().changedFiles(
            workingDirectory: repository, since: baseline, deepening: [], limits: GitHistoryLimits()
        )

        #expect(result == .changed(GitChangedFiles(
            files: [GitChangedFile(path: "Core/Money.swift", status: "M", blobId: try blob("money v2"))],
            dirty: false
        )))
    }

    @Test(.inTemporaryDirectory) func changedFiles_deepens_a_shallow_clone_to_the_baseline() async throws {
        let path = try #require(FileSystem.temporaryTestDirectory)
        let origin = try await makeRepository(at: path.appending(component: "origin"))
        try write("money v1", to: "Core/Money.swift", in: origin)
        let baseline = try commit("baseline", in: origin)
        for index in 1 ... 60 {
            try write("money v\(index + 1)", to: "Core/Money.swift", in: origin)
            _ = try commit("change \(index)", in: origin)
        }
        let clone = path.appending(component: "clone")
        try git(["clone", "-q", "--depth=1", "--branch=main", "file://\(origin.pathString)", clone.pathString], in: path)

        let result = try await GitController().changedFiles(
            workingDirectory: clone, since: baseline, deepening: ["main"], limits: GitHistoryLimits(deepenBudgetSeconds: 30)
        )

        #expect(result == .changed(GitChangedFiles(
            files: [GitChangedFile(path: "Core/Money.swift", status: "M", blobId: try blob("money v61"))],
            dirty: false
        )))
    }

    @Test(.inTemporaryDirectory) func changedFiles_deepens_without_a_pull_request_ref_the_remote_lacks() async throws {
        let path = try #require(FileSystem.temporaryTestDirectory)
        let origin = try await makeRepository(at: path.appending(component: "origin"))
        try write("money v1", to: "Core/Money.swift", in: origin)
        let baseline = try commit("baseline", in: origin)
        for index in 1 ... 5 {
            try write("money v\(index + 1)", to: "Core/Money.swift", in: origin)
            _ = try commit("change \(index)", in: origin)
        }
        let clone = path.appending(component: "clone")
        try git(["clone", "-q", "--depth=1", "--branch=main", "file://\(origin.pathString)", clone.pathString], in: path)

        // Providers that only name a pull request get `refs/pull/<n>/merge`, which only GitHub has.
        let result = try await GitController().changedFiles(
            workingDirectory: clone,
            since: baseline,
            deepening: ["refs/pull/42/merge", "main"],
            limits: GitHistoryLimits(deepenBudgetSeconds: 30)
        )

        #expect(result == .changed(GitChangedFiles(
            files: [GitChangedFile(path: "Core/Money.swift", status: "M", blobId: try blob("money v6"))],
            dirty: false
        )))
    }

    @Test(.inTemporaryDirectory) func changedFiles_deepens_only_once() async throws {
        let path = try #require(FileSystem.temporaryTestDirectory)
        let origin = try await makeRepository(at: path.appending(component: "origin"))
        try write("money v1", to: "Core/Money.swift", in: origin)
        let baseline = try commit("baseline", in: origin)
        for index in 1 ... 120 {
            try write("money v\(index + 1)", to: "Core/Money.swift", in: origin)
            _ = try commit("change \(index)", in: origin)
        }
        let clone = path.appending(component: "clone")
        try git(["clone", "-q", "--depth=1", "--branch=main", "file://\(origin.pathString)", clone.pathString], in: path)

        let result = try await GitController().changedFiles(
            workingDirectory: clone, since: baseline, deepening: ["main"], limits: GitHistoryLimits(deepenBudgetSeconds: 30)
        )

        #expect(result == .historyUnavailable(
            "shallow clone: the baseline \(baseline.prefix(12)) is more than 100 commits beyond the checkout"
        ))
        #expect(try git(["rev-list", "--count", "HEAD"], in: clone) == "101")
    }

    @Test(.inTemporaryDirectory) func deepenShallowClone_fetches_100_more_commits() async throws {
        let path = try #require(FileSystem.temporaryTestDirectory)
        let origin = try await makeRepository(at: path.appending(component: "origin"))
        for index in 0 ... 120 {
            try write("money v\(index)", to: "Core/Money.swift", in: origin)
            _ = try commit("change \(index)", in: origin)
        }
        let clone = path.appending(component: "clone")
        try git(["clone", "-q", "--depth=1", "--branch=main", "file://\(origin.pathString)", clone.pathString], in: path)

        let deepened = await GitController().deepenShallowClone(
            workingDirectory: clone,
            refs: ["main"],
            limits: GitHistoryLimits()
        )
        let deepenedFullClone = await GitController().deepenShallowClone(
            workingDirectory: origin, refs: ["main"], limits: GitHistoryLimits()
        )

        #expect(deepened)
        #expect(try git(["rev-list", "--count", "HEAD"], in: clone) == "101")
        #expect(!deepenedFullClone)
    }

    @Test(.inTemporaryDirectory) func gitHistory_finds_the_merge_base_of_a_merge_commit_no_remote_ref_reaches() async throws {
        let path = try #require(FileSystem.temporaryTestDirectory)
        let pullRequest = try await makeSupersededPullRequestCheckout(at: path)

        let history = try await GitController().gitHistory(
            workingDirectory: pullRequest.clone,
            headSHA: pullRequest.mergeCommit,
            baseBranch: "main",
            limits: GitHistoryLimits(deepenBudgetSeconds: 30)
        )

        #expect(history.mergeBaseSHA == pullRequest.baseTip)
        #expect(history.fallbackReason == nil)
    }

    @Test(.inTemporaryDirectory) func connectedGitHistory_connects_a_merge_commit_no_remote_ref_reaches() async throws {
        let path = try #require(FileSystem.temporaryTestDirectory)
        let pullRequest = try await makeSupersededPullRequestCheckout(at: path)
        let controller = GitController()
        let history = try await controller.gitHistory(
            workingDirectory: pullRequest.clone,
            headSHA: pullRequest.mergeCommit,
            baseBranch: nil,
            limits: GitHistoryLimits(deepenBudgetSeconds: 30)
        )
        let known = pullRequest.baseline

        let connected = await controller.connectedGitHistory(
            history,
            workingDirectory: pullRequest.clone,
            refs: ["refs/heads/main"],
            limits: GitHistoryLimits(deepenBudgetSeconds: 30),
            unknown: { shas in shas.filter { $0 != known } }
        )

        // The merge commit's first parent, which the server needs to place it, with its own parents.
        #expect(connected.commits.first { $0.sha == pullRequest.baseTip }?.parents == [pullRequest.baseline])
    }

    @Test(.inTemporaryDirectory) func deepenShallowClone_deepens_a_merge_commit_no_remote_ref_reaches() async throws {
        let path = try #require(FileSystem.temporaryTestDirectory)
        let pullRequest = try await makeSupersededPullRequestCheckout(at: path)

        let deepened = await GitController().deepenShallowClone(
            workingDirectory: pullRequest.clone,
            refs: ["refs/pull/1/merge", "main"],
            limits: GitHistoryLimits()
        )

        #expect(deepened)
        // The merge commit, both main commits and the five the pull request had when it was checked out.
        #expect(try git(["rev-list", "--count", "HEAD"], in: pullRequest.clone) == "8")
    }

    @Test(.inTemporaryDirectory) func changedFiles_never_reaches_the_remote_without_a_ref_to_deepen() async throws {
        let path = try #require(FileSystem.temporaryTestDirectory)
        let origin = try await makeRepository(at: path.appending(component: "origin"))
        try write("money v1", to: "Core/Money.swift", in: origin)
        let baseline = try commit("baseline", in: origin)
        try write("money v2", to: "Core/Money.swift", in: origin)
        _ = try commit("change", in: origin)
        let clone = path.appending(component: "clone")
        try git(["clone", "-q", "--depth=1", "--branch=main", "file://\(origin.pathString)", clone.pathString], in: path)

        let result = try await GitController().changedFiles(
            workingDirectory: clone, since: baseline, deepening: [], limits: GitHistoryLimits()
        )

        #expect(result == .historyUnavailable("shallow clone: the baseline \(baseline.prefix(12)) is not in the checkout"))
    }

    @Test(.inTemporaryDirectory) func changedFiles_reports_a_baseline_a_full_clone_lacks() async throws {
        let path = try #require(FileSystem.temporaryTestDirectory)
        let repository = try await makeRepository(at: path)
        try write("money v1", to: "Core/Money.swift", in: repository)
        _ = try commit("baseline", in: repository)
        let unknown = String(repeating: "a", count: 40)

        let result = try await GitController().changedFiles(
            workingDirectory: repository, since: unknown, deepening: ["main"], limits: GitHistoryLimits()
        )

        #expect(result == .historyUnavailable("the baseline aaaaaaaaaaaa is not in the checkout's history"))
    }

    @Test(.inTemporaryDirectory, .withMockedEnvironment())
    func checkedOutCommit_reads_a_pull_request_merge_commits_parents_in_a_depth_one_clone() async throws {
        let path = try #require(FileSystem.temporaryTestDirectory)
        let origin = try await makeRepository(at: path.appending(component: "origin"))
        try write("money v1", to: "Core/Money.swift", in: origin)
        _ = try commit("baseline", in: origin)
        try git(["checkout", "-q", "-b", "feature"], in: origin)
        try write("discount v1", to: "Core/Discount.swift", in: origin)
        let pullRequestHead = try commit("feature", in: origin)
        try git(["checkout", "-q", "main"], in: origin)
        try write("catalog v1", to: "Catalog/Catalog.swift", in: origin)
        let baseTip = try commit("main", in: origin)
        try git(["merge", "-q", "--no-ff", "-m", "merge", "feature"], in: origin)
        let mergeCommit = try git(["rev-parse", "HEAD"], in: origin)
        let clone = path.appending(component: "clone")
        try git(["clone", "-q", "--depth=1", "--branch=main", "file://\(origin.pathString)", clone.pathString], in: path)
        try #require(Environment.mocked).variables = gitEnvironment.merging([
            "GITHUB_REF": "refs/pull/1/merge",
            "GITHUB_SHA": mergeCommit,
        ]) { _, new in new }

        let checkedOut = try await GitController(commandRunner: CommandRunner()).checkedOutCommit(workingDirectory: clone)

        #expect(checkedOut == GitCheckedOutCommit(sha: mergeCommit, parentSHAs: [baseTip, pullRequestHead]))
    }

    @Test(.inTemporaryDirectory, .withMockedEnvironment())
    func checkedOutCommit_reads_the_parents_outside_a_pull_request_merge_checkout() async throws {
        let path = try #require(FileSystem.temporaryTestDirectory)
        let repository = try await makeRepository(at: path)
        try write("money v1", to: "Core/Money.swift", in: repository)
        _ = try commit("baseline", in: repository)
        try git(["checkout", "-q", "-b", "feature"], in: repository)
        try write("discount v1", to: "Core/Discount.swift", in: repository)
        _ = try commit("feature", in: repository)
        try git(["checkout", "-q", "main"], in: repository)
        try git(["merge", "-q", "--no-ff", "-m", "merge", "feature"], in: repository)
        let head = try git(["rev-parse", "HEAD"], in: repository)
        let parents = try git(["rev-parse", "HEAD^1", "HEAD^2"], in: repository).split(separator: "\n").map(String.init)
        // A workflow that checked out another commit than GitHub's merge commit.
        try #require(Environment.mocked).variables = gitEnvironment.merging([
            "GITHUB_REF": "refs/pull/1/merge",
            "GITHUB_SHA": String(repeating: "b", count: 40),
        ]) { _, new in new }

        let checkedOut = try await GitController(commandRunner: CommandRunner()).checkedOutCommit(workingDirectory: repository)

        #expect(checkedOut == GitCheckedOutCommit(sha: head, parentSHAs: parents))
    }

    @Test(.inTemporaryDirectory, .withMockedEnvironment())
    func checkedOutCommit_reads_a_new_commits_parent() async throws {
        let path = try #require(FileSystem.temporaryTestDirectory)
        let repository = try await makeRepository(at: path)
        try write("money v1", to: "Core/Money.swift", in: repository)
        let parent = try commit("baseline", in: repository)
        try write("money v2", to: "Core/Money.swift", in: repository)
        let head = try commit("change", in: repository)
        try #require(Environment.mocked).variables = gitEnvironment

        let checkedOut = try await GitController(commandRunner: CommandRunner()).checkedOutCommit(workingDirectory: repository)

        #expect(checkedOut == GitCheckedOutCommit(sha: head, parentSHAs: [parent]))
    }

    @Test(.inTemporaryDirectory) func ancestorSHAs_lists_the_ancestors_nearest_first_without_the_checkout() async throws {
        let path = try #require(FileSystem.temporaryTestDirectory)
        let repository = try await makeRepository(at: path)
        var commits: [String] = []
        for index in 0 ..< 4 {
            try write("money v\(index)", to: "Core/Money.swift", in: repository)
            commits.append(try commit("change \(index)", in: repository))
        }

        let ancestors = await GitController().ancestorSHAs(workingDirectory: repository, limit: 2)

        #expect(ancestors == [commits[2], commits[1]])
    }

    @Test func parseRawDiff_reads_statuses_and_blobs() {
        let zero = String(repeating: "0", count: 40)
        let output = [
            ":100644 100644 aaa bbb M", "Core/Money.swift",
            ":000000 100644 \(zero) ccc A", "Catalog/Search.swift",
            ":100644 000000 ddd \(zero) D", "Core/Models.swift",
            ":100644 100644 eee \(zero) M", "with\ttab and space.swift",
        ].joined(separator: "\0") + "\0"

        #expect(GitHistoryParser.parseRawDiff(output) == [
            .init(path: "Core/Money.swift", status: "M", srcBlob: "aaa", dstBlob: "bbb"),
            .init(path: "Catalog/Search.swift", status: "A", srcBlob: nil, dstBlob: "ccc"),
            .init(path: "Core/Models.swift", status: "D", srcBlob: "ddd", dstBlob: nil),
            .init(path: "with\ttab and space.swift", status: "M", srcBlob: "eee", dstBlob: nil),
        ])
    }

    // MARK: - Helpers

    /// Commits need an identity, and the user's configuration (signing, hooks) must not apply.
    private var gitEnvironment: [String: String] {
        [
            "PATH": ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin",
            "GIT_CONFIG_GLOBAL": "/dev/null",
            "GIT_CONFIG_NOSYSTEM": "1",
            "GIT_AUTHOR_NAME": "Tuist",
            "GIT_AUTHOR_EMAIL": "tests@tuist.dev",
            "GIT_COMMITTER_NAME": "Tuist",
            "GIT_COMMITTER_EMAIL": "tests@tuist.dev",
        ]
    }

    @Test(.inTemporaryDirectory) func connectedGitHistory_deepens_a_depth_one_clone_to_what_the_server_has() async throws {
        // A push's checkout holds its commit alone, and the server has the branch's first five.
        let path = try #require(FileSystem.temporaryTestDirectory)
        let origin = try await makeRepository(at: path.appending(component: "origin"))
        var commits: [String] = []
        for index in 1 ... 60 {
            try write("money v\(index)", to: "Core/Money.swift", in: origin)
            commits.append(try commit("change \(index)", in: origin))
        }
        let clone = path.appending(component: "clone")
        try git(["clone", "-q", "--depth=1", "--branch=main", "file://\(origin.pathString)", clone.pathString], in: path)
        // The branch moves on before the run reports.
        try write("money v61", to: "Core/Money.swift", in: origin)
        _ = try commit("change 61", in: origin)
        let limits = GitHistoryLimits(deepenBudgetSeconds: 30)
        let collected = try await GitController().gitHistory(
            workingDirectory: clone, headSHA: nil, baseBranch: nil, limits: limits
        )
        let known = Set(commits.prefix(5))
        nonisolated(unsafe) var asked: [[String]] = []

        let history = await GitController().connectedGitHistory(
            collected, workingDirectory: clone, refs: ["refs/heads/main"], limits: limits,
            unknown: { shas in
                asked.append(shas)
                return shas.filter { !known.contains($0) }
            }
        )

        #expect(collected.commits.map(\.sha) == [commits[59]])
        // 50 commits, then 100 more, which reaches the root: nothing is left to ask about.
        #expect(asked == [[commits[58]], [commits[8]]])
        #expect(Set(history.commits.map(\.sha)) == Set(commits))
        #expect(history.commits.first { $0.sha == commits[59] }?.parents == [commits[58]])
        #expect(history.commits.first { $0.sha == commits[0] }?.parents == [])
        // The checkout's own branch stays where the job's later steps expect it.
        #expect(try git(["rev-parse", "origin/main"], in: clone) == commits[59])
    }

    @Test(.inTemporaryDirectory) func connectedGitHistory_fetches_a_commit_the_remote_rewrote_its_branch_away_from(
    ) async throws {
        // A force-push between the checkout and the report: the remote's branch no longer leads
        // to the run's commit, but the remote still has it, so naming it brings its parents, as
        // far as one step; no branch of the remote leads past them.
        let path = try #require(FileSystem.temporaryTestDirectory)
        let origin = try await makeRepository(at: path.appending(component: "origin"))
        var commits: [String] = []
        for index in 1 ... 120 {
            try write("money v\(index)", to: "Core/Money.swift", in: origin)
            commits.append(try commit("change \(index)", in: origin))
        }
        let clone = path.appending(component: "clone")
        try git(["clone", "-q", "--depth=1", "--branch=main", "file://\(origin.pathString)", clone.pathString], in: path)
        try git(["reset", "-q", "--hard", commits[59]], in: origin)
        try write("rewritten", to: "Core/Money.swift", in: origin)
        _ = try commit("rewritten", in: origin)
        let limits = GitHistoryLimits(deepenBudgetSeconds: 30)
        let collected = try await GitController().gitHistory(
            workingDirectory: clone, headSHA: nil, baseBranch: nil, limits: limits
        )

        let history = await GitController().connectedGitHistory(
            collected, workingDirectory: clone, refs: ["refs/heads/main"], limits: limits, unknown: { $0 }
        )

        #expect(history.commits.first { $0.sha == commits[118] }?.parents == [commits[117]])
    }

    @Test(.inTemporaryDirectory) func connectedGitHistory_stops_at_a_branch_the_remote_rewrote() async throws {
        // A force-push between the checkout and the report, against a remote that refuses commits it
        // doesn't advertise: the remote's branch no longer leads to the run's commit, so no fetch
        // through it brings the commit's parent.
        let path = try #require(FileSystem.temporaryTestDirectory)
        let origin = try await makeRepository(at: path.appending(component: "origin"))
        var commits: [String] = []
        for index in 1 ... 120 {
            try write("money v\(index)", to: "Core/Money.swift", in: origin)
            commits.append(try commit("change \(index)", in: origin))
        }
        let clone = path.appending(component: "clone")
        try git(["clone", "-q", "--depth=1", "--branch=main", "file://\(origin.pathString)", clone.pathString], in: path)
        try git(["config", "protocol.version", "0"], in: clone)
        try git(["reset", "-q", "--hard", commits[59]], in: origin)
        try write("rewritten", to: "Core/Money.swift", in: origin)
        _ = try commit("rewritten", in: origin)
        let limits = GitHistoryLimits(deepenBudgetSeconds: 30)
        let collected = try await GitController().gitHistory(
            workingDirectory: clone, headSHA: nil, baseBranch: nil, limits: limits
        )
        nonisolated(unsafe) var asked: [[String]] = []

        let history = await GitController().connectedGitHistory(
            collected, workingDirectory: clone, refs: ["refs/heads/main"], limits: limits,
            unknown: { shas in
                asked.append(shas)
                return shas
            }
        )

        #expect(asked == [[commits[118]]])
        #expect(history.commits.map(\.sha) == [commits[119]])
    }

    @Test(.inTemporaryDirectory)
    func uncommittedTrackedFiles_lists_changed_tracked_files_and_leaves_out_untracked_ones() async throws {
        let path = try #require(FileSystem.temporaryTestDirectory)
        let repository = try await makeRepository(at: path)
        try write("money v1", to: "Core/Money.swift", in: repository)
        try write("discount v1", to: "Core/Discount.swift", in: repository)
        try write("models v1", to: "Core/Models.swift", in: repository)
        try write("search v1", to: "Catalog/Search.swift", in: repository)
        _ = try commit("baseline", in: repository)
        // What a CI job writes into the checkout, which leaves the commit's code as it is.
        try write("generated", to: "Project.xcodeproj/project.pbxproj", in: repository)
        try write("SF:Core/Money.swift", to: "coverage.lcov", in: repository)

        #expect(try await GitController().uncommittedTrackedFiles(workingDirectory: repository) == [])

        try write("money v2", to: "Core/Money.swift", in: repository)
        try write("discount v2", to: "Core/Discount.swift", in: repository)
        try git(["add", "Core/Discount.swift"], in: repository)
        try git(["mv", "Catalog/Search.swift", "Catalog/Finder with spaces.swift"], in: repository)
        try FileManager.default.removeItem(atPath: repository.appending(components: "Core", "Models.swift").pathString)

        #expect(try await Set(GitController().uncommittedTrackedFiles(workingDirectory: repository)) == [
            "Catalog/Finder with spaces.swift",
            "Core/Discount.swift",
            "Core/Models.swift",
            "Core/Money.swift",
        ])
    }

    /// A pull request's merge commit checked out at depth 1, as `actions/checkout` does, which no
    /// ref of the remote reaches anymore: the pull request got another push and the provider
    /// recomputed its merge ref, and the base branch moved on too.
    private func makeSupersededPullRequestCheckout(
        at path: AbsolutePath
    ) async throws -> (clone: AbsolutePath, mergeCommit: String, baseTip: String, baseline: String) {
        let origin = try await makeRepository(at: path.appending(component: "origin"))
        try write("money v1", to: "Core/Money.swift", in: origin)
        let baseline = try commit("baseline", in: origin)
        try git(["checkout", "-q", "-b", "feature"], in: origin)
        for index in 1 ... 5 {
            try write("discount v\(index)", to: "Core/Discount.swift", in: origin)
            _ = try commit("feature \(index)", in: origin)
        }
        try git(["checkout", "-q", "main"], in: origin)
        try write("catalog v1", to: "Catalog/Catalog.swift", in: origin)
        let baseTip = try commit("main", in: origin)
        try git(["checkout", "-q", "--detach"], in: origin)
        try git(["merge", "-q", "--no-ff", "-m", "merge", "feature"], in: origin)
        let mergeCommit = try git(["rev-parse", "HEAD"], in: origin)
        try git(["update-ref", "refs/pull/1/merge", mergeCommit], in: origin)
        let clone = path.appending(component: "clone")
        try await FileSystem().makeDirectory(at: clone)
        try git(["init", "-q"], in: clone)
        try git(["remote", "add", "origin", "file://\(origin.pathString)"], in: clone)
        try git(["fetch", "-q", "--no-tags", "--depth=1", "origin", mergeCommit], in: clone)
        try git(["checkout", "-q", "--detach", mergeCommit], in: clone)
        try git(["checkout", "-q", "feature"], in: origin)
        try write("discount v6", to: "Core/Discount.swift", in: origin)
        _ = try commit("feature 6", in: origin)
        try git(["checkout", "-q", "--detach", "main"], in: origin)
        try git(["merge", "-q", "--no-ff", "-m", "merge again", "feature"], in: origin)
        try git(["update-ref", "refs/pull/1/merge", "HEAD"], in: origin)
        try git(["checkout", "-q", "main"], in: origin)
        try write("catalog v2", to: "Catalog/Catalog.swift", in: origin)
        _ = try commit("main again", in: origin)
        return (clone, mergeCommit, baseTip, baseline)
    }

    private func makeRepository(at path: AbsolutePath) async throws -> AbsolutePath {
        try await FileSystem().makeDirectory(at: path)
        try git(["init", "-q", "--initial-branch=main"], in: path)
        try git(["config", "uploadpack.allowFilter", "true"], in: path)
        return path
    }

    private func write(_ contents: String, to relativePath: String, in repository: AbsolutePath) throws {
        let path = try repository.appending(RelativePath(validating: relativePath))
        try FileManager.default.createDirectory(atPath: path.parentDirectory.pathString, withIntermediateDirectories: true)
        try contents.write(toFile: path.pathString, atomically: true, encoding: .utf8)
    }

    private func commit(_ message: String, in repository: AbsolutePath) throws -> String {
        try git(["add", "-A"], in: repository)
        try git(["commit", "-q", "-m", message], in: repository)
        return try git(["rev-parse", "HEAD"], in: repository)
    }

    private func blob(_ contents: String) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["git", "hash-object", "--stdin"]
        process.environment = gitEnvironment
        let input = Pipe()
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        try process.run()
        input.fileHandleForWriting.write(Data(contents.utf8))
        try input.fileHandleForWriting.close()
        process.waitUntilExit()
        return String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @discardableResult
    private func git(_ arguments: [String], in directory: AbsolutePath) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["git", "-C", directory.pathString] + arguments
        process.environment = gitEnvironment
        let output = Pipe()
        process.standardOutput = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw GitTestError.failed(arguments.joined(separator: " "))
        }
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private enum GitTestError: Error {
        case failed(String)
    }
}
