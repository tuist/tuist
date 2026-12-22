import Foundation
import Path

/// The checked-out commit and its parents, which let the server place a commit its history doesn't
/// have yet: a new commit, or a pull request's merge commit, which exists only in the checkout.
public struct GitCheckedOutCommit: Equatable, Sendable {
    public let sha: String
    /// On a pull request's merge commit, the base branch's tip and the pull request's head.
    public let parentSHAs: [String]

    public init(sha: String, parentSHAs: [String]) {
        self.sha = sha
        self.parentSHAs = parentSHAs
    }
}

/// A file that differs between a baseline and the working tree.
public struct GitChangedFile: Equatable, Sendable {
    /// Relative to the repository's top level.
    public let path: String
    /// `A`, `M`, `D` or `T`, as `git diff --raw` reports it against the baseline.
    public let status: String
    /// The file's blob in the working tree, nil when it's deleted.
    public let blobId: String?
    /// Whether the working tree has the file differing from HEAD, as `git diff HEAD` reports it,
    /// rather than only the commits since the baseline changing it.
    public let dirty: Bool

    public init(path: String, status: String, blobId: String?, dirty: Bool = false) {
        self.path = path
        self.status = status
        self.blobId = blobId
        self.dirty = dirty
    }
}

/// The files that differ between a baseline and the working tree, in path order, and whether the
/// working tree changed files Git tracks, which makes the diff the checkout's alone. Untracked files
/// are neither listed nor make it dirty, as with a coverage run's `git_dirty`.
public struct GitChangedFiles: Equatable, Sendable {
    public let files: [GitChangedFile]
    public let dirty: Bool

    public init(files: [GitChangedFile], dirty: Bool) {
        self.files = files
        self.dirty = dirty
    }
}

public enum GitChangedFilesResult: Equatable, Sendable {
    case changed(GitChangedFiles)
    /// The baseline isn't in the checkout and deepening didn't reach it, for the reason given.
    case historyUnavailable(String)
}

extension GitController {
    /// How many commits coverage-based test selection deepens a shallow clone by. It deepens at most
    /// once per invocation, so this is as far back as it looks beyond the checkout.
    public static let testImpactDeepenCommits = 100

    public func deepenShallowClone(workingDirectory: AbsolutePath, refs: [String], limits: GitHistoryLimits) async -> Bool {
        await deepenOnce(
            git: ["git", "-C", workingDirectory.pathString], workingDirectory: workingDirectory, refs: refs, limits: limits
        ) == .deepened
    }

    public func ancestorSHAs(workingDirectory: AbsolutePath, limit: Int) async -> [String] {
        guard limit > 0 else { return [] }
        let output = try? await capture(
            arguments: ["git", "-C", workingDirectory.pathString, "rev-list", "--topo-order", "--max-count=\(limit + 1)", "HEAD"]
        )
        return Array((output ?? "").split(whereSeparator: \.isNewline).map(String.init).dropFirst())
    }

    public func checkedOutCommit(workingDirectory: AbsolutePath) async throws -> GitCheckedOutCommit {
        let head = try await currentCommitSHA(workingDirectory: workingDirectory)
        // A depth-1 checkout grafts the parents away; the raw format reads them from the commit object.
        let raw = try? await capture(
            arguments: ["git", "-C", workingDirectory.pathString, "log", "--no-walk", "--no-decorate", "--format=raw", head]
        )
        return GitCheckedOutCommit(sha: head, parentSHAs: raw.map(GitHistoryParser.parseRawParents)?[head] ?? [])
    }

    public func changedFiles(
        workingDirectory: AbsolutePath,
        since baselineSHA: String,
        deepening refs: [String],
        limits: GitHistoryLimits
    ) async throws -> GitChangedFilesResult {
        let git = ["git", "-C", workingDirectory.pathString]
        if await !hasCommit(git: git, sha: baselineSHA),
           let reason = await deepen(
               git: git, workingDirectory: workingDirectory, toReach: baselineSHA, refs: refs, limits: limits
           )
        {
            return .historyUnavailable(reason)
        }

        // `--no-renames` keeps git from reading blobs to pair renames; dirty submodule checkouts
        // aren't changes of this repository.
        let rawDiff = git + ["diff", "--raw", "-z", "--no-renames", "--no-abbrev", "--ignore-submodules=dirty"]
        let committed = GitHistoryParser.parseRawDiff(try await capture(arguments: rawDiff + [baselineSHA, "HEAD"]))
        // Untracked files are left out, as the coverage dirty check leaves them out: they're mostly
        // what the CI job wrote, such as build outputs.
        let workingTree = GitHistoryParser.parseRawDiff(try await capture(arguments: rawDiff + ["HEAD"]))

        let changes = Self.workingTreeChanges(committed: committed, workingTree: workingTree)
        let hashed = try await hashObjects(git: git, paths: changes.filter(\.needsHash).map(\.path))
        return .changed(GitChangedFiles(
            files: Self.changedFiles(committed: committed, workingTreeChanges: changes, hashed: hashed),
            dirty: !workingTree.isEmpty
        ))
    }

    /// How many of the bases the server offers are compared: each is one `git diff --name-only`
    /// over two trees.
    static let commitFilesUploadBases = 4

    public func commitFilesUpload(
        workingDirectory: AbsolutePath,
        sha: String,
        bases: [String],
        limits: GitHistoryLimits
    ) async throws -> GitCommitFilesUpload {
        let git = ["git", "-C", workingDirectory.pathString]
        var local: [String] = []
        for base in bases where await hasCommit(git: git, sha: base) {
            local.append(base)
        }
        if local.isEmpty, let base = await fetchBase(git: git, bases: bases, limits: limits) {
            local = [base]
        }

        var nearest: (base: String, paths: Int)?
        for base in local.prefix(Self.commitFilesUploadBases) {
            guard let names = try? await captureData(
                arguments: git + ["diff", "--name-only", "-z", "--no-renames", base, sha]
            ) else { continue }
            let paths = names.reduce(0) { $1 == 0 ? $0 + 1 : $0 }
            if nearest == nil || paths < nearest!.paths { nearest = (base, paths) }
        }

        // Git's own bytes, not a string: a path that isn't UTF-8 has to reach the server as Git
        // wrote it.
        if let nearest {
            return GitCommitFilesUpload(
                base: nearest.base,
                output: try await captureData(
                    arguments: git + ["diff", "--raw", "-z", "--no-renames", "--no-abbrev", nearest.base, sha]
                )
            )
        }
        return GitCommitFilesUpload(
            base: nil,
            output: try await captureData(arguments: git + ["ls-tree", "-r", "-z", "--full-tree", sha])
        )
    }

    /// Fetches the nearest base's commit and trees into a shallow clone that has none of the bases,
    /// within the budget: a diff from it is a fraction of the tree. Only with `.history` access, which
    /// callers allow only on CI, since the fetch makes the clone a partial one. `--refmap=` keeps the
    /// checkout's remote-tracking refs where they are.
    private func fetchBase(git: [String], bases: [String], limits: GitHistoryLimits) async -> String? {
        guard let base = bases.first, limits.remoteAccess == .history else { return nil }
        let shallow = (try? await capture(arguments: git + ["rev-parse", "--is-shallow-repository"]))?
            .trimmingCharacters(in: .whitespacesAndNewlines) == "true"
        guard shallow else { return nil }
        let deadline = Date().addingTimeInterval(TimeInterval(limits.deepenBudgetSeconds))
        let fetch = git + ["fetch", "--quiet", "--no-tags", "--refmap=", "--depth=1", "--filter=blob:none", "origin", base]
        guard await self.fetch(arguments: fetch, deadline: deadline) == .succeeded,
              await hasCommit(git: git, sha: base)
        else { return nil }
        return base
    }

    public func uncommittedFiles(workingDirectory: AbsolutePath) async throws -> [GitUncommittedFile] {
        let git = ["git", "-C", workingDirectory.pathString]
        let changes = GitHistoryParser.parseRawDiff(
            try await capture(arguments: git + [
                "diff",
                "--raw",
                "-z",
                "--no-renames",
                "--no-abbrev",
                "--ignore-submodules=dirty",
                "HEAD",
            ])
        )
        // `git diff HEAD` names no blob for a working-tree change that isn't staged.
        let hashed = try await hashObjects(
            git: git,
            paths: changes.filter { $0.status != "D" && $0.dstBlob == nil }.map(\.path)
        )
        return changes.map { change in
            GitUncommittedFile(
                path: change.path,
                status: change.status,
                blobId: change.status == "D" ? nil : change.dstBlob ?? hashed[change.path],
                headBlobId: change.srcBlob
            )
        }
        .sorted { $0.path < $1.path }
    }

    /// The command's standard output as bytes. Fails when it exits unsuccessfully.
    private func captureData(arguments: [String]) async throws -> Data {
        var bytes: [UInt8] = []
        for try await event in runInOwnProcessGroup(arguments: arguments) {
            if case let .standardOutput(chunk) = event { bytes += chunk }
        }
        return Data(bytes)
    }

    private struct WorkingTreeChange {
        let path: String
        let baselineBlob: String?
        let blob: String?
        let needsHash: Bool
        let typeChanged: Bool
    }

    /// A working-tree change is compared with the baseline's blob, so a file the working tree
    /// reverts drops out. The baseline's blob is the committed change's source, or HEAD's when the
    /// commits didn't change the file.
    private static func workingTreeChanges(
        committed: [GitHistoryParser.RawChange],
        workingTree: [GitHistoryParser.RawChange]
    ) -> [WorkingTreeChange] {
        let committedChanges = Dictionary(committed.map { ($0.path, $0) }) { _, last in last }
        func baselineBlob(_ path: String, head: String?) -> String? {
            if let change = committedChanges[path] { return change.srcBlob }
            return head
        }
        return workingTree.map { change in
            WorkingTreeChange(
                path: change.path,
                baselineBlob: baselineBlob(change.path, head: change.srcBlob),
                blob: change.status == "D" ? nil : change.dstBlob,
                needsHash: change.status != "D" && change.dstBlob == nil,
                typeChanged: change.status == "T" || committedChanges[change.path]?.status == "T"
            )
        }
    }

    private static func changedFiles(
        committed: [GitHistoryParser.RawChange],
        workingTreeChanges: [WorkingTreeChange],
        hashed: [String: String]
    ) -> [GitChangedFile] {
        var files: [String: GitChangedFile] = [:]
        for change in committed {
            files[change.path] = GitChangedFile(path: change.path, status: change.status, blobId: change.dstBlob)
        }
        for change in workingTreeChanges {
            let blob = change.needsHash ? hashed[change.path] : change.blob
            if blob == change.baselineBlob {
                files[change.path] = nil
                continue
            }
            let status = change.baselineBlob == nil ? "A" : blob == nil ? "D" : change.typeChanged ? "T" : "M"
            files[change.path] = GitChangedFile(path: change.path, status: status, blobId: blob, dirty: true)
        }
        return files.values.sorted { $0.path < $1.path }
    }

    /// Whether the commit is in the checkout. A partial clone would otherwise fetch a missing commit
    /// on its own, and then its trees one by one as the diff reads them, with no budget.
    private func hasCommit(git: [String], sha: String) async -> Bool {
        (try? await capture(arguments: git + ["cat-file", "-e", "\(sha)^{commit}"], environment: ["GIT_NO_LAZY_FETCH": "1"])) !=
            nil
    }

    /// Deepens a shallow clone once through `refs` to reach the commit. Returns why the commit wasn't
    /// reached, nil when it was.
    private func deepen(
        git: [String],
        workingDirectory: AbsolutePath,
        toReach sha: String,
        refs: [String],
        limits: GitHistoryLimits
    ) async -> String? {
        let baseline = sha.prefix(12)
        switch await deepenOnce(git: git, workingDirectory: workingDirectory, refs: refs, limits: limits) {
        case .notShallow:
            return "the baseline \(baseline) is not in the checkout's history"
        case .notAllowed:
            return "shallow clone: the baseline \(baseline) is not in the checkout"
        case .failed:
            return "shallow clone: the baseline \(baseline) is not in the checkout and deepening failed"
        case .timedOut:
            return "shallow clone: the baseline \(baseline) was not reached within \(limits.deepenBudgetSeconds)s"
        case .deepened:
            return await hasCommit(git: git, sha: sha)
                ? nil
                : "shallow clone: the baseline \(baseline) is more than \(Self.testImpactDeepenCommits) commits beyond the checkout"
        }
    }

    private enum DeepenOutcome {
        case deepened, notShallow, notAllowed, failed, timedOut
    }

    /// Fetches `testImpactDeepenCommits` more commits into a shallow clone through `refs`.
    private func deepenOnce(
        git: [String],
        workingDirectory: AbsolutePath,
        refs: [String],
        limits: GitHistoryLimits
    ) async -> DeepenOutcome {
        let shallow = (try? await capture(arguments: git + ["rev-parse", "--is-shallow-repository"]))?
            .trimmingCharacters(in: .whitespacesAndNewlines) == "true"
        guard shallow else { return .notShallow }
        guard limits.remoteAccess == .history, !refs.isEmpty else { return .notAllowed }
        // Blobs are most of what a fetch carries, and the diff reads only trees. Named refs keep
        // the fetch from bringing every branch the checkout's config lists.
        let deadline = Date().addingTimeInterval(TimeInterval(limits.deepenBudgetSeconds))
        let deepen = git + ["fetch", "--no-tags", "--filter=blob:none", "--deepen=\(Self.testImpactDeepenCommits)", "origin"]
        var outcome = await fetch(arguments: deepen + refs, deadline: deadline)
        // A pull request ref named after a provider's pull request number exists only on GitHub, and
        // one missing ref fails the whole fetch, so the other refs are fetched without it.
        let otherRefs = refs.filter { !$0.hasPrefix("refs/pull/") }
        if outcome == .failed, !otherRefs.isEmpty, otherRefs.count < refs.count {
            outcome = await fetch(arguments: deepen + otherRefs, deadline: deadline)
        }
        // A checked-out commit no ref of the remote reaches anymore, a pull request's merge commit
        // whose merge ref the provider recomputed, stays at the boundary: it's fetched by itself.
        if outcome == .succeeded,
           let head = (try? await capture(arguments: git + ["rev-parse", "HEAD"]))?
           .trimmingCharacters(in: .whitespacesAndNewlines)
        {
            _ = await fetchStuckHeads(
                git: git,
                workingDirectory: workingDirectory,
                heads: [head],
                options: [],
                by: Self.testImpactDeepenCommits,
                deadline: deadline
            )
        }
        switch outcome {
        case .succeeded: return .deepened
        case .failed: return .failed
        case .timedOut: return .timedOut
        }
    }

    /// The blob ids of the working tree's files, batched so a large change set never exceeds the
    /// argument list limit.
    private func hashObjects(git: [String], paths: [String]) async throws -> [String: String] {
        var blobIds: [String: String] = [:]
        for start in stride(from: 0, to: paths.count, by: 500) {
            let batch = Array(paths[start ..< min(start + 500, paths.count)])
            let ids = try await capture(arguments: git + ["hash-object", "--"] + batch).split(whereSeparator: \.isNewline)
            for (path, id) in zip(batch, ids) {
                blobIds[path] = String(id)
            }
        }
        return blobIds
    }
}
