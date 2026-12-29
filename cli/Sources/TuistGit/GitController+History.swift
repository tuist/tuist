import Foundation
import Path
import TuistProcess

extension GitController {
    public func uncommittedTrackedFiles(workingDirectory: AbsolutePath) async throws -> [String] {
        // `XY <path>`, NUL-terminated so no path is quoted; a rename or copy is followed by the
        // path it came from, which is not listed.
        let output = try await capture(
            arguments: ["git", "-C", workingDirectory.pathString, "status", "--porcelain", "-z", "--untracked-files=no"]
        )
        var entries = output.split(separator: "\0").makeIterator()
        var paths: [String] = []
        while let entry = entries.next() {
            guard entry.count > 3 else { continue }
            paths.append(String(entry.dropFirst(3)))
            if entry.prefix(2).contains(where: { $0 == "R" || $0 == "C" }) { _ = entries.next() }
        }
        return paths
    }

    public func commitFiles(workingDirectory: AbsolutePath, sha: String, limit: Int) async throws -> GitCommitFiles {
        guard limit > 0 else { return GitCommitFiles(files: [], truncated: true) }
        // The commit's tree rather than the index, which is the checkout's and need not be the
        // reported commit's.
        let output = try await capture(
            arguments: ["git", "-C", workingDirectory.pathString, "ls-tree", "-r", "-z", "--full-tree", sha]
        )
        let files = GitHistoryParser.parseCommitFiles(output)
        return GitCommitFiles(files: Array(files.prefix(limit)), truncated: files.count > limit)
    }

    public func gitHistory(
        workingDirectory: AbsolutePath,
        headSHA: String?,
        baseBranch: String?,
        limits: GitHistoryLimits
    ) async throws -> GitHistory {
        let git = ["git", "-C", workingDirectory.pathString]
        let objectFormat = (try? await capture(arguments: git + ["rev-parse", "--show-object-format"]))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let head: String
        if let headSHA {
            head = headSHA
        } else {
            head = try await capture(arguments: git + ["rev-parse", "HEAD"]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var reasons: [String] = []

        var mergeBase: String?
        var baseHead: String?
        var localBaseHead: String?
        if let baseBranch {
            let resolved = await resolveMergeBase(
                git: git, workingDirectory: workingDirectory, head: head, baseBranch: baseBranch, limits: limits
            )
            mergeBase = resolved.sha
            reasons = resolved.reasons
            // Read after any deepening, which fetches the base branch again and can move it.
            if let ref = resolved.ref {
                localBaseHead = await commitSHA(git: git, ref: ref)
                baseHead = localBaseHead
            } else if limits.remoteAccess == .baseHead {
                baseHead = await remoteBranchHead(git: git, branch: baseBranch, budgetSeconds: limits.deepenBudgetSeconds)
            }
        } else {
            reasons.append("no base branch is known")
        }

        let commits = try await windowCommits(
            git: git,
            workingDirectory: workingDirectory,
            heads: [head] + [localBaseHead].compactMap { $0 }.filter { $0 != head },
            limits: limits
        )

        return GitHistory(
            objectFormat: objectFormat.flatMap { $0.isEmpty ? nil : $0 } ?? "sha1",
            headSHA: head,
            baseBranch: baseBranch,
            mergeBaseSHA: mergeBase,
            baseHeadSHA: baseHead,
            commits: commits,
            fallbackReason: reasons.isEmpty ? nil : reasons.joined(separator: "; ")
        )
    }

    private func commitSHA(git: [String], ref: String) async -> String? {
        let sha = (try? await capture(arguments: git + ["rev-parse", "--verify", "--quiet", "\(ref)^{commit}"]))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (sha?.isEmpty ?? true) ? nil : sha
    }

    /// The commits reachable from the heads within the window. `git log` lists a shallow clone's
    /// boundary commits (its `shallow` file) without parents, so theirs are read from the commit
    /// objects, which the raw format prints regardless of the shallow grafts. In a depth-1 clone
    /// the head is such a commit. When they cannot be read, the boundary commits are left out
    /// rather than stored as roots.
    private func windowCommits(
        git: [String],
        workingDirectory: AbsolutePath,
        heads: [String],
        limits: GitHistoryLimits
    ) async throws -> [GitHistoryCommit] {
        let output = try await capture(
            arguments: git + [
                "log", "--format=%H %P %ct", "--max-count=\(limits.windowCommits)",
                "--since=\(limits.windowDays).days.ago",
            ] + heads
        )
        let boundarySHAs = await shallowBoundary(git: git, workingDirectory: workingDirectory)
        let commits = GitHistoryParser.parseCommits(output)
        let windowBoundary = commits.map(\.sha).filter(boundarySHAs.contains)
        guard !windowBoundary.isEmpty else { return commits }

        let raw = try? await capture(arguments: git + ["log", "--no-walk", "--no-decorate", "--format=raw"] + windowBoundary)
        let parents = raw.map(GitHistoryParser.parseRawParents) ?? [:]
        return commits.compactMap { commit in
            guard boundarySHAs.contains(commit.sha) else { return commit }
            guard let real = parents[commit.sha] else { return nil }
            return GitHistoryCommit(sha: commit.sha, parents: real, committedAt: commit.committedAt)
        }
    }

    /// The commits a shallow clone's history stops at (its `shallow` file); none in a full clone.
    private func shallowBoundary(git: [String], workingDirectory: AbsolutePath) async -> Set<String> {
        guard let shallowFile = try? await capture(arguments: git + ["rev-parse", "--git-path", "shallow"]),
              let path = try? AbsolutePath(
                  validating: shallowFile.trimmingCharacters(in: .whitespacesAndNewlines),
                  relativeTo: workingDirectory
              ),
              let boundary = try? String(contentsOfFile: path.pathString, encoding: .utf8)
        else { return [] }
        return Set(boundary.split(whereSeparator: \.isNewline).map(String.init))
    }

    public func connectedGitHistory(
        _ history: GitHistory,
        workingDirectory: AbsolutePath,
        refs: [String],
        limits: GitHistoryLimits,
        unknown: @escaping ([String]) async -> [String]
    ) async -> GitHistory {
        let git = ["git", "-C", workingDirectory.pathString]
        let heads = [history.headSHA] + [history.baseHeadSHA].compactMap { $0 }.filter { $0 != history.headSHA }
        guard limits.remoteAccess == .history, !refs.isEmpty else { return history }
        var commits = history.commits
        var parents = await boundaryFirstParents(git: git, workingDirectory: workingDirectory, commits: commits, heads: heads)
        var unreachable: Set<String> = []

        // The bounds the merge base's deepening has: the steps add up, stay within the history
        // window together, share one budget, and stop at a fetch that failed.
        let deadline = Date().addingTimeInterval(TimeInterval(limits.deepenBudgetSeconds))
        let maxDepth = max(limits.windowCommits, 50)
        var depth = 0
        var step = 50
        while !parents.isEmpty, Date() < deadline, depth < maxDepth, await !unknown(parents).isEmpty {
            step = min(step, maxDepth - depth)
            // Deepening is relative to every commit the clone stops at that a ref of the remote
            // reaches, so naming one branch also deepens a head that is not on it, a pull request's
            // merge commit, while its merge ref still leads to it; a head no ref leads to anymore is
            // fetched by itself. The empty refmap keeps the checkout's own `origin/<branch>` where
            // the job's later steps expect it.
            let deepen = git + ["fetch", "--no-tags", "--refmap=", "--filter=blob:none", "--deepen=\(step)", "origin"] + refs
            guard await fetch(arguments: deepen, deadline: deadline) == .succeeded else { break }
            _ = await fetchStuckHeads(
                git: git, workingDirectory: workingDirectory, heads: heads, options: ["--refmap="], by: step, deadline: deadline
            )
            guard let deepened = try? await windowCommits(
                git: git, workingDirectory: workingDirectory, heads: heads, limits: limits
            )
            else { break }
            commits = deepened
            // A parent the fetch left out of reach is not where the remote's branch leads, as
            // after a force-push: a deeper fetch would bring more of that branch, never the parent.
            let reached = await boundaryFirstParents(git: git, workingDirectory: workingDirectory, commits: commits, heads: heads)
            unreachable.formUnion(reached.filter(parents.contains))
            parents = reached.filter { !unreachable.contains($0) }
            depth += step
            step *= 2
        }
        return GitHistory(
            objectFormat: history.objectFormat,
            headSHA: history.headSHA,
            baseBranch: history.baseBranch,
            mergeBaseSHA: history.mergeBaseSHA,
            baseHeadSHA: history.baseHeadSHA,
            commits: commits,
            fallbackReason: history.fallbackReason
        )
    }

    /// The first parents the checkout lacks: where each head's first-parent chain reaches a commit
    /// the shallow clone stops at. A chain that ends at a root, or at the history window, has none.
    private func boundaryFirstParents(
        git: [String],
        workingDirectory: AbsolutePath,
        commits: [GitHistoryCommit],
        heads: [String]
    ) async -> [String] {
        let boundary = await shallowBoundary(git: git, workingDirectory: workingDirectory)
        guard !boundary.isEmpty else { return [] }
        let bySHA = Dictionary(commits.map { ($0.sha, $0) }, uniquingKeysWith: { first, _ in first })
        var parents: [String] = []
        for head in heads {
            var commit = bySHA[head]
            var walked: Set<String> = []
            while let current = commit, walked.insert(current.sha).inserted {
                guard let parent = current.parents.first else { break }
                commit = bySHA[parent]
                if commit == nil, boundary.contains(current.sha), !parents.contains(parent) { parents.append(parent) }
            }
        }
        return parents
    }

    /// The merge base between the head and the base branch, fetching the base ref when the
    /// checkout lacks it and deepening a shallow clone in growing steps until the budget runs out.
    private func resolveMergeBase(
        git: [String],
        workingDirectory: AbsolutePath,
        head: String,
        baseBranch: String,
        limits: GitHistoryLimits
    ) async -> MergeBaseResolution {
        let deadline = Date().addingTimeInterval(TimeInterval(limits.deepenBudgetSeconds))
        let shallow = (try? await capture(arguments: git + ["rev-parse", "--is-shallow-repository"]))?
            .trimmingCharacters(in: .whitespacesAndNewlines) == "true"

        func baseRef() async -> String? {
            for candidate in ["origin/\(baseBranch)", baseBranch] {
                let verified = try? await capture(arguments: git + ["rev-parse", "--verify", "--quiet", "\(candidate)^{commit}"])
                guard verified != nil else { continue }
                return candidate
            }
            return nil
        }

        func resolve(_ ref: String) async -> String? {
            let sha = (try? await capture(arguments: git + ["merge-base", ref, head]))?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return (sha?.isEmpty ?? true) ? nil : sha
        }

        // Only commits and trees place the merge base, and blobs are most of what a fetch carries.
        // `--filter=tree:0` would leave the trees out too, but Git 2.50 aborts deepening with it
        // (`BUG: should_include_obj should only be called on existing objects`). A server without
        // filters ignores the option with a warning and sends everything.
        let baseRefspec = "+\(baseBranch):refs/remotes/origin/\(baseBranch)"
        var ref = await baseRef()
        if ref == nil, limits.remoteAccess != .history {
            return MergeBaseResolution(sha: nil, ref: nil, reasons: ["the base branch \(baseBranch) is not in the checkout"])
        }
        if ref == nil {
            var fetch = git + ["fetch", "--no-tags", "--filter=blob:none"]
            if shallow { fetch.append("--depth=1") }
            fetch += ["origin", baseRefspec]
            if await self.fetch(arguments: fetch, deadline: deadline) == .timedOut {
                return MergeBaseResolution(sha: nil, ref: nil, reasons: [
                    "the base branch \(baseBranch) is not in the checkout and could not be fetched within \(limits.deepenBudgetSeconds)s",
                ])
            }
            ref = await baseRef()
        }
        guard let ref else {
            return MergeBaseResolution(
                sha: nil,
                ref: nil,
                reasons: ["the base branch \(baseBranch) is not in the checkout and could not be fetched"]
            )
        }

        if let sha = await resolve(ref) { return MergeBaseResolution(sha: sha, ref: ref, reasons: []) }
        guard shallow else {
            return MergeBaseResolution(
                sha: nil,
                ref: ref,
                reasons: ["\(head.prefix(12)) and \(baseBranch) share no history in the checkout"]
            )
        }
        guard limits.remoteAccess == .history else {
            return MergeBaseResolution(
                sha: nil,
                ref: ref,
                reasons: ["shallow clone: the merge base with \(baseBranch) is not in the checkout"]
            )
        }

        // The base branch is named on every deepen: without a refspec git fetches what the
        // checkout's config says, which for `actions/checkout` is every branch of the repository,
        // with however much history each has (0.8-1.1 GiB per run on tuist/tuist, measured).
        // Deepening is relative to the current boundary, so the steps add up, and together they
        // stay within the history window. Never past a fetch that failed either: a deepen that
        // fails immediately, offline or against a remote that refuses it, returns before the
        // budget is spent and would otherwise be retried until the budget ran out. A head the
        // deepen left at the boundary, which no ref of the remote reaches, is fetched by itself.
        let maxDepth = max(limits.windowCommits, 50)
        var depth = 0
        var step = 50
        while Date() < deadline, depth < maxDepth {
            step = min(step, maxDepth - depth)
            let deepen = git + ["fetch", "--no-tags", "--filter=blob:none", "--deepen=\(step)", "origin", baseRefspec]
            guard await fetch(arguments: deepen, deadline: deadline) == .succeeded else { break }
            _ = await fetchStuckHeads(
                git: git, workingDirectory: workingDirectory, heads: [head], options: [], by: step, deadline: deadline
            )
            if let sha = await resolve(ref) { return MergeBaseResolution(sha: sha, ref: ref, reasons: []) }
            depth += step
            step *= 2
        }
        return MergeBaseResolution(
            sha: nil,
            ref: ref,
            reasons: ["shallow clone: the merge base with \(baseBranch) was not found within \(limits.deepenBudgetSeconds)s"]
        )
    }

    /// The merge base, the base branch's ref it was resolved against, and why either is missing.
    private struct MergeBaseResolution {
        let sha: String?
        let ref: String?
        let reasons: [String]
    }

    enum FetchOutcome {
        case succeeded, failed, timedOut
    }

    /// Fetches the heads a `--deepen` through the remote's refs left where they were: still at the
    /// clone's boundary, because `--deepen` deepens only the boundaries the remote's refs reach. A
    /// pull request's merge commit is such a head once the provider recomputes the merge ref (a
    /// push to the branch, to the base, or to a stacked pull request below it), and so is a commit
    /// a force-push left behind. They're named by SHA, which only an absolute `--depth` deepens.
    /// That depth cuts every history passing the boundary it sets, other refs' included, so it
    /// starts past every commit the checkout has (`rev-list --count --all`). Nil, without a fetch,
    /// when no head is stuck or the checkout can't be counted; a remote that refuses the commits
    /// (protocol v0 without `uploadpack.allowAnySHA1InWant`) fails the fetch and the deepening goes
    /// on as before. Once fetched, the heads' history is on the remote's branches, so the `--deepen`
    /// steps after it deepen it too.
    func fetchStuckHeads(
        git: [String],
        workingDirectory: AbsolutePath,
        heads: [String],
        options: [String],
        by step: Int,
        deadline: Date
    ) async -> FetchOutcome? {
        let boundary = await shallowBoundary(git: git, workingDirectory: workingDirectory)
        let stuck = heads.filter(boundary.contains)
        guard !stuck.isEmpty,
              let reach = (try? await capture(arguments: git + ["rev-list", "--count", "--all"]))
              .flatMap({ Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) })
        else { return nil }
        return await fetch(
            arguments: git + ["fetch", "--no-tags"] + options + ["--filter=blob:none", "--depth=\(reach + step)", "origin"] +
                stuck,
            deadline: deadline
        )
    }

    /// The branch's latest commit as the remote has it: one `git ls-remote`, which transfers no
    /// objects, torn down like a fetch when it outlasts the budget.
    private func remoteBranchHead(git: [String], branch: String, budgetSeconds: Int) async -> String? {
        let arguments = git + ["ls-remote", "origin", "refs/heads/\(branch)"]
        let output = await withTaskGroup(of: String?.self) { group in
            group.addTask {
                var bytes: [UInt8] = []
                do {
                    for try await event in runInOwnProcessGroup(arguments: arguments) {
                        if case let .standardOutput(chunk) = event { bytes += chunk }
                    }
                } catch {
                    return nil
                }
                return Task.isCancelled ? nil : String(bytes: bytes, encoding: .utf8)
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(budgetSeconds))
                return nil
            }
            let output = await group.next() ?? nil
            group.cancelAll()
            return output
        }
        return output?.split(whereSeparator: \.isWhitespace).first.map(String.init)
    }

    /// Runs the fetch until it exits or the deadline passes, whichever comes first. A fetch still
    /// running at the deadline is torn down together with the processes it started
    /// (`git-remote-https`, `ssh`, `index-pack`), which a stalled remote would otherwise keep alive.
    func fetch(arguments: [String], deadline: Date) async -> FetchOutcome {
        let remaining = deadline.timeIntervalSinceNow
        guard remaining > 0 else { return .timedOut }
        return await withTaskGroup(of: FetchOutcome?.self) { group in
            group.addTask {
                do {
                    try await runInOwnProcessGroup(arguments: arguments).awaitCompletion()
                } catch {
                    return .failed
                }
                // A cancelled run's stream ends without an error, so it would read as a success.
                return Task.isCancelled ? nil : .succeeded
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(remaining))
                return Task.isCancelled ? nil : .timedOut
            }
            let outcome = await group.next() ?? nil
            group.cancelAll()
            return outcome ?? .timedOut
        }
    }
}
