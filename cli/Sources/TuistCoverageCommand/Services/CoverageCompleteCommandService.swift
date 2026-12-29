import Foundation
import Mockable
import Noora
import Path
import TuistAlert
import TuistConfigLoader
import TuistEnvironment
import TuistGit
import TuistServer
import TuistSupport

@Mockable
protocol CoverageCompleteCommandServicing {
    func run(path: String?, fullHandle: String?, commit: String?, json: Bool) async throws
}

enum CoverageCompleteCommandServiceError: Equatable, LocalizedError {
    case missingCommit

    var errorDescription: String? {
        switch self {
        case .missingCommit:
            return "We couldn't tell which commit's coverage pipeline finished. Pass --commit, or run it from a Git checkout."
        }
    }
}

struct CoverageCompleteCommandService: CoverageCompleteCommandServicing {
    private let completeCommitCoverageService: CompleteCommitCoverageServicing
    private let serverEnvironmentService: ServerEnvironmentServicing
    private let configLoader: ConfigLoading
    private let gitController: GitControlling
    /// The command line the user ran, which the takeaways repeat: `tuist cargo coverage-complete` is an alias that
    /// also passes `TUIST_PROJECT` on, so a Cargo setup is told to run it again rather than the command it rewrites to.
    private let commandName: String

    init(
        completeCommitCoverageService: CompleteCommitCoverageServicing = CompleteCommitCoverageService(),
        serverEnvironmentService: ServerEnvironmentServicing = ServerEnvironmentService(),
        configLoader: ConfigLoading = ConfigLoader(),
        gitController: GitControlling = GitController(),
        commandName: String = "tuist coverage complete"
    ) {
        self.completeCommitCoverageService = completeCommitCoverageService
        self.serverEnvironmentService = serverEnvironmentService
        self.configLoader = configLoader
        self.gitController = gitController
        self.commandName = commandName
    }

    func run(path: String?, fullHandle: String?, commit: String?, json: Bool) async throws {
        let directoryPath: AbsolutePath = try await Environment.current.pathRelativeToWorkingDirectory(path)
        let context = try await CoverageReadContext.resolve(
            path: path,
            fullHandle: fullHandle,
            configLoader: configLoader,
            serverEnvironmentService: serverEnvironmentService
        )
        let fullHandle = context.fullHandle
        let serverURL = context.serverURL

        var sha = commit
        if sha == nil {
            sha = try? await gitController.gitInfo(workingDirectory: directoryPath).sha
        }
        guard let sha, !sha.isEmpty else {
            throw CoverageCompleteCommandServiceError.missingCommit
        }

        let completion = try await completeCommitCoverageService.completeCommitCoverage(
            fullHandle: fullHandle,
            serverURL: serverURL,
            gitCommitSHA: sha
        )

        // Raw URLs rather than link components, so CI logs, which aren't terminals, show them.
        let commits = serverURL.appendingPathComponent(fullHandle).appendingPathComponent("tests/coverage/commits")

        guard case let .complete(coverage) = completion else {
            if json {
                try Noora.current.json(CoverageCompletePendingOutput(gitCommitSHA: sha, complete: false, pending: true))
            } else {
                // Usually the runs are still being processed, but a signal kept for a commit the
                // runs didn't report never applies, so name the commit and how to signal another.
                let resolved = commit == nil ? ", the checkout's HEAD," : ""
                AlertController.current.success(
                    .alert(
                        "No run of commit \(sha.prefix(7))\(resolved) has reported coverage yet. That's expected while its runs are still being processed: the signal is kept, and the commit's coverage is marked complete once one is.",
                        takeaways: [
                            "If your test runs reported another commit, signal that one with \(.command("\(commandName) --commit <sha>"))",
                            // The commit's own page is a 404 until one of its runs is processed.
                            "See the commits your runs reported coverage for at \(commits.absoluteString)",
                        ]
                    )
                )
            }
            return
        }

        if json {
            try Noora.current.json(
                CoverageCompleteOutput(
                    gitCommitSHA: coverage.gitCommitSHA,
                    coverage: coverage.coverage,
                    coveredLines: coverage.coveredLines,
                    executableLines: coverage.executableLines,
                    schemes: coverage.schemes,
                    partialSchemes: coverage.partialSchemes,
                    complete: coverage.complete,
                    incomplete: coverage.incomplete,
                    gapReasons: coverage.gapReasons
                )
            )
            return
        }

        // Build systems without schemes, such as Mix, report an empty one.
        let schemes = coverage.schemes.filter { !$0.isEmpty }
        let partialSchemes = coverage.partialSchemes.filter { !$0.isEmpty }
        let over = schemes.isEmpty ? "" : " over \(schemes.joined(separator: ", "))"
        // A scheme whose runs all skipped tests is a gap only when their coverage couldn't be carried.
        let partial = coverage.incomplete && !partialSchemes.isEmpty
            ? " (partial: \(partialSchemes.joined(separator: ", ")))" : ""
        let incomplete = if coverage.excludesDirtyRuns {
            " Some runs came from a checkout with uncommitted changes and don't count, because they measured code that isn't the commit's, so the actual coverage may be higher."
        } else if coverage.incomplete {
            " The figure is incomplete, so the actual coverage may be higher."
        } else {
            ""
        }
        let dirtyTakeaways: [TerminalText] = coverage.excludesDirtyRuns ? [
            "Keep the checkout clean while the tests run, or keep the files the CI job writes out of it",
            "See which runs count with \(.command("tuist coverage runs --commit \(coverage.gitCommitSHA)"))",
        ] : []

        AlertController.current.success(
            .alert(
                "Coverage of commit \(coverage.gitCommitSHA.prefix(7)) is complete: \(coverage.coverage)%\(over)\(partial).\(incomplete)",
                takeaways: dirtyTakeaways + ["See the commit's coverage at \(commits.appendingPathComponent(sha).absoluteString)"]
            )
        )
    }
}

private struct CoverageCompletePendingOutput: Codable {
    let gitCommitSHA: String
    let complete: Bool
    let pending: Bool

    enum CodingKeys: String, CodingKey {
        case gitCommitSHA = "git_commit_sha"
        case complete
        case pending
    }
}

private struct CoverageCompleteOutput: Codable {
    let gitCommitSHA: String
    let coverage: Double
    let coveredLines: Int
    let executableLines: Int
    let schemes: [String]
    let partialSchemes: [String]
    let complete: Bool
    let incomplete: Bool
    let gapReasons: [String]

    enum CodingKeys: String, CodingKey {
        case gitCommitSHA = "git_commit_sha"
        case coverage
        case coveredLines = "covered_lines"
        case executableLines = "executable_lines"
        case schemes
        case partialSchemes = "partial_schemes"
        case complete
        case incomplete
        case gapReasons = "gap_reasons"
    }
}
