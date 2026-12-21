import Foundation
import Noora
import Path
import TuistConfigLoader
import TuistEnvironment
import TuistNooraExtension
import TuistServer
import TuistSupport

enum CoverageReadCommandServiceError: Equatable, LocalizedError {
    case missingFullHandle

    var errorDescription: String? {
        switch self {
        case .missingFullHandle:
            return "The project's full handle is missing. Pass --full-handle or run the command from a Tuist project."
        }
    }
}

struct CoverageReadContext {
    let fullHandle: String
    let serverURL: URL

    static func resolve(
        path: String?,
        fullHandle: String?,
        configLoader: ConfigLoading,
        serverEnvironmentService: ServerEnvironmentServicing
    ) async throws -> CoverageReadContext {
        let directoryPath: AbsolutePath = try await Environment.current.pathRelativeToWorkingDirectory(path)
        var config = try await configLoader.loadConfig(path: directoryPath)
        // A Cargo workspace can keep its Tuist configuration in Cargo.toml, where `tuist cargo` reads it.
        if config.fullHandle == nil, let cargoConfig = try? await configLoader.loadCargoConfig(path: directoryPath) {
            config = cargoConfig
        }
        guard let fullHandle = fullHandle ?? config.fullHandle else {
            throw CoverageReadCommandServiceError.missingFullHandle
        }
        return CoverageReadContext(
            fullHandle: fullHandle,
            serverURL: try serverEnvironmentService.url(configServerURL: config.url)
        )
    }

    /// The commit to read: the given one, otherwise the branch's latest complete commit.
    func commitSHA(commit: String?, branch: String?, coverageService: CoverageServicing) async throws -> String {
        if let commit, !commit.isEmpty { return commit }
        return try await coverageService.getBranchCoverage(fullHandle: fullHandle, serverURL: serverURL, branch: branch)
            .git_commit_sha
    }

    static func percentage(_ value: Double) -> String {
        String(format: "%.1f%%", value)
    }

    /// One cursor page as a table, followed by the options that read the pages around it.
    static func cursorTable(
        headers: [String],
        rows: [[String]],
        olderCursor: String?,
        newerCursor: String?
    ) async throws {
        try await Noora.current.paginatedTable(
            headers: headers,
            pageSize: max(rows.count, 1),
            totalPages: 1,
            startPage: 0,
            loadPage: { _ in rows }
        )
        var hints: [String] = []
        if let olderCursor { hints.append("Older: --after \(olderCursor)") }
        if let newerCursor { hints.append("Newer: --before \(newerCursor)") }
        if !hints.isEmpty { Noora.current.passthrough("\(hints.joined(separator: "\n"))\n") }
    }
}

struct CoverageShowCommandService {
    private let coverageService: CoverageServicing
    private let serverEnvironmentService: ServerEnvironmentServicing
    private let configLoader: ConfigLoading

    init(
        coverageService: CoverageServicing = CoverageService(),
        serverEnvironmentService: ServerEnvironmentServicing = ServerEnvironmentService(),
        configLoader: ConfigLoading = ConfigLoader()
    ) {
        self.coverageService = coverageService
        self.serverEnvironmentService = serverEnvironmentService
        self.configLoader = configLoader
    }

    func run(path: String?, fullHandle: String?, branch: String?, commit: String?, json: Bool) async throws {
        let context = try await CoverageReadContext.resolve(
            path: path,
            fullHandle: fullHandle,
            configLoader: configLoader,
            serverEnvironmentService: serverEnvironmentService
        )

        if let commit, !commit.isEmpty {
            let coverage = try await coverageService.getCommitCoverage(
                fullHandle: context.fullHandle,
                serverURL: context.serverURL,
                commitSHA: commit
            )
            if json { return try Noora.current.json(coverage) }
            return render(Self.summary(of: coverage))
        }

        let coverage = try await coverageService.getBranchCoverage(
            fullHandle: context.fullHandle,
            serverURL: context.serverURL,
            branch: branch
        )
        if json { return try Noora.current.json(coverage) }
        render(Self.summary(of: coverage))
    }

    private static func summary(of coverage: Operations.getCommitCoverage.Output.Ok.Body.jsonPayload) -> Summary {
        let figure = coverage.reported
        return Summary(
            branch: nil,
            gitCommitSHA: coverage.git_commit_sha,
            coverage: figure?.coverage ?? coverage.coverage,
            coveredLines: figure?.covered_lines ?? coverage.covered_lines,
            executableLines: figure?.executable_lines ?? coverage.executable_lines,
            measuredFilesCount: coverage.measured_files_count,
            complete: coverage.complete,
            incomplete: figure?.kind == .partial,
            carriedFrom: figure?.carried_from ?? [],
            gapReasons: figure?.gap_reasons ?? [],
            schemes: coverage.schemes,
            targets: coverage.targets.map {
                Target(name: $0.name, coverage: $0.coverage, coveredLines: $0.covered_lines, executableLines: $0.executable_lines)
            }
        )
    }

    private static func summary(of coverage: Operations.getBranchCoverage.Output.Ok.Body.jsonPayload) -> Summary {
        let figure = coverage.reported
        return Summary(
            branch: coverage.branch,
            gitCommitSHA: coverage.git_commit_sha,
            coverage: figure?.coverage ?? coverage.coverage,
            coveredLines: figure?.covered_lines ?? coverage.covered_lines,
            executableLines: figure?.executable_lines ?? coverage.executable_lines,
            measuredFilesCount: coverage.measured_files_count,
            complete: coverage.complete,
            incomplete: figure?.kind == .partial,
            carriedFrom: figure?.carried_from ?? [],
            gapReasons: figure?.gap_reasons ?? [],
            schemes: coverage.schemes,
            targets: coverage.targets.map {
                Target(name: $0.name, coverage: $0.coverage, coveredLines: $0.covered_lines, executableLines: $0.executable_lines)
            }
        )
    }

    private struct Target {
        let name: String
        let coverage: Double
        let coveredLines: Int
        let executableLines: Int
    }

    private struct Summary {
        let branch: String?
        let gitCommitSHA: String
        let coverage: Double
        let coveredLines: Int
        let executableLines: Int
        let measuredFilesCount: Int
        let complete: Bool
        let incomplete: Bool
        let carriedFrom: [String]
        let gapReasons: [String]
        let schemes: [String]
        let targets: [Target]
    }

    private func render(_ summary: Summary) {
        let targets = summary.targets
        let completeStatus = if !summary.complete {
            "No"
        } else if summary.incomplete {
            "Incomplete"
        } else {
            "Yes"
        }
        var info = ["Coverage".bold()] + (summary.branch.map { ["Branch: \($0)"] } ?? []) + [
            "Commit: \(summary.gitCommitSHA)",
            "Coverage: \(CoverageReadContext.percentage(summary.coverage)) (\(summary.coveredLines) of \(summary.executableLines) lines)",
            "Measured Files: \(summary.measuredFilesCount)",
            "Complete: \(completeStatus)",
        ]
        if !summary.carriedFrom.isEmpty {
            info.append("Carried From: \(summary.carriedFrom.joined(separator: ", "))")
        }
        if summary.incomplete, !summary.gapReasons.isEmpty {
            info.append("Gap Reasons: \(summary.gapReasons.joined(separator: ", "))")
        }
        let schemes = summary.schemes.filter { !$0.isEmpty }
        if !schemes.isEmpty { info.append("Schemes: \(schemes.joined(separator: ", "))") }

        if !targets.isEmpty {
            info.append("")
            info.append("Targets".bold())
            for target in targets {
                info.append(
                    "\(target.name): \(CoverageReadContext.percentage(target.coverage)) (\(target.coveredLines) of \(target.executableLines) lines)"
                )
            }
        }
        Noora.current.passthrough("\(info.joined(separator: "\n"))")
    }
}

struct CoverageFilesCommandService {
    private let coverageService: CoverageServicing
    private let serverEnvironmentService: ServerEnvironmentServicing
    private let configLoader: ConfigLoading

    init(
        coverageService: CoverageServicing = CoverageService(),
        serverEnvironmentService: ServerEnvironmentServicing = ServerEnvironmentService(),
        configLoader: ConfigLoading = ConfigLoader()
    ) {
        self.coverageService = coverageService
        self.serverEnvironmentService = serverEnvironmentService
        self.configLoader = configLoader
    }

    func run(
        path: String?,
        fullHandle: String?,
        branch: String?,
        commit: String?,
        search: String?,
        sortBy: String?,
        sortOrder: String?,
        page: Int?,
        pageSize: Int?,
        json: Bool
    ) async throws {
        let context = try await CoverageReadContext.resolve(
            path: path,
            fullHandle: fullHandle,
            configLoader: configLoader,
            serverEnvironmentService: serverEnvironmentService
        )
        let sha = try await context.commitSHA(commit: commit, branch: branch, coverageService: coverageService)
        let startPage = (page ?? 1) - 1
        let pageSize = pageSize ?? 20

        let fetch = { (pageIndex: Int) in
            try await coverageService.listCoverageFiles(
                fullHandle: context.fullHandle,
                serverURL: context.serverURL,
                commitSHA: sha,
                search: search,
                sortBy: sortBy,
                sortOrder: sortOrder,
                page: pageIndex + 1,
                pageSize: pageSize
            )
        }

        let initialPage = try await fetch(startPage)

        if json {
            try Noora.current.json(initialPage)
            return
        }

        if initialPage.files.isEmpty {
            Noora.current.passthrough("No file coverage found for commit \(sha).")
            return
        }

        try await Noora.current.paginatedTable(
            headers: ["Path", "Coverage", "Covered Lines", "Executable Lines"],
            pageSize: pageSize,
            totalPages: initialPage.pagination_metadata.total_pages ?? 1,
            startPage: startPage,
            loadPage: { pageIndex in
                let page = pageIndex == startPage ? initialPage : try await fetch(pageIndex)
                return page.files.map { file in
                    [
                        file.path,
                        CoverageReadContext.percentage(file.coverage),
                        "\(file.covered_lines)",
                        "\(file.executable_lines)",
                    ]
                }
            }
        )
    }
}

struct CoverageFileCommandService {
    private let coverageService: CoverageServicing
    private let serverEnvironmentService: ServerEnvironmentServicing
    private let configLoader: ConfigLoading

    init(
        coverageService: CoverageServicing = CoverageService(),
        serverEnvironmentService: ServerEnvironmentServicing = ServerEnvironmentService(),
        configLoader: ConfigLoading = ConfigLoader()
    ) {
        self.coverageService = coverageService
        self.serverEnvironmentService = serverEnvironmentService
        self.configLoader = configLoader
    }

    func run(
        path: String?,
        fullHandle: String?,
        branch: String?,
        commit: String?,
        filePath: String,
        includeLines: Bool,
        json: Bool
    ) async throws {
        let context = try await CoverageReadContext.resolve(
            path: path,
            fullHandle: fullHandle,
            configLoader: configLoader,
            serverEnvironmentService: serverEnvironmentService
        )
        let sha = try await context.commitSHA(commit: commit, branch: branch, coverageService: coverageService)
        let file = try await coverageService.getCoverageFile(
            fullHandle: context.fullHandle,
            serverURL: context.serverURL,
            commitSHA: sha,
            path: filePath,
            includeLines: includeLines
        )

        if json {
            try Noora.current.json(file)
            return
        }

        var info = [
            file.path.bold(),
            "Commit: \(file.git_commit_sha)",
            "Coverage: \(CoverageReadContext.percentage(file.coverage)) (\(file.covered_lines) of \(file.executable_lines) lines)",
        ]
        if !file.targets.isEmpty { info.append("Targets: \(file.targets.joined(separator: ", "))") }

        if let lines = file.lines {
            let uncovered = lines.filter { $0.count == 0 }.map(\.line)
            info.append("Uncovered Lines: \(uncovered.isEmpty ? "none" : Self.ranges(uncovered))")
        }

        if !file.functions.isEmpty {
            info.append("")
            info.append("Functions".bold())
            for function in file.functions {
                let times = function.execution_count == 1 ? "1 time" : "\(function.execution_count) times"
                info.append("\(function.name) (line \(function.line_number)): called \(times)")
            }
        }
        Noora.current.passthrough("\(info.joined(separator: "\n"))")
    }

    /// Collapses sorted line numbers into ranges, such as `3-5, 9`.
    static func ranges(_ lines: [Int]) -> String {
        var ranges: [String] = []
        var start: Int?
        var previous: Int?
        for line in lines.sorted() {
            if let current = previous, line == current + 1 {
                previous = line
                continue
            }
            if let start, let previous { ranges.append(start == previous ? "\(start)" : "\(start)-\(previous)") }
            start = line
            previous = line
        }
        if let start, let previous { ranges.append(start == previous ? "\(start)" : "\(start)-\(previous)") }
        return ranges.joined(separator: ", ")
    }
}

struct CoverageTargetsCommandService {
    private let coverageService: CoverageServicing
    private let serverEnvironmentService: ServerEnvironmentServicing
    private let configLoader: ConfigLoading

    init(
        coverageService: CoverageServicing = CoverageService(),
        serverEnvironmentService: ServerEnvironmentServicing = ServerEnvironmentService(),
        configLoader: ConfigLoading = ConfigLoader()
    ) {
        self.coverageService = coverageService
        self.serverEnvironmentService = serverEnvironmentService
        self.configLoader = configLoader
    }

    func run(
        path: String?,
        fullHandle: String?,
        branch: String?,
        commit: String?,
        search: String?,
        sortBy: String?,
        sortOrder: String?,
        page: Int?,
        pageSize: Int?,
        json: Bool
    ) async throws {
        let context = try await CoverageReadContext.resolve(
            path: path,
            fullHandle: fullHandle,
            configLoader: configLoader,
            serverEnvironmentService: serverEnvironmentService
        )
        let sha = try await context.commitSHA(commit: commit, branch: branch, coverageService: coverageService)
        let startPage = (page ?? 1) - 1
        let pageSize = pageSize ?? 20

        let fetch = { (pageIndex: Int) in
            try await coverageService.listCoverageTargets(
                fullHandle: context.fullHandle,
                serverURL: context.serverURL,
                commitSHA: sha,
                search: search,
                sortBy: sortBy,
                sortOrder: sortOrder,
                page: pageIndex + 1,
                pageSize: pageSize
            )
        }

        let initialPage = try await fetch(startPage)

        if json {
            try Noora.current.json(initialPage)
            return
        }

        if initialPage.targets.isEmpty {
            Noora.current.passthrough("No target coverage found for commit \(sha).")
            return
        }

        try await Noora.current.paginatedTable(
            headers: ["Target", "Coverage", "Files", "Covered Lines", "Executable Lines"],
            pageSize: pageSize,
            totalPages: initialPage.pagination_metadata.total_pages ?? 1,
            startPage: startPage,
            loadPage: { pageIndex in
                let page = pageIndex == startPage ? initialPage : try await fetch(pageIndex)
                return page.targets.map { target in
                    guard target.measured else {
                        return [target.name, "Not measured", "-", "-", "-"]
                    }
                    return [
                        target.name,
                        target.coverage.map(CoverageReadContext.percentage) ?? "-",
                        "\(target.files_count)",
                        "\(target.covered_lines)",
                        "\(target.executable_lines)",
                    ]
                }
            }
        )
        if initialPage.targets.contains(where: { !$0.measured }) {
            Noora.current.passthrough(
                "A target not measured came from the binary cache without coverage counters, so its runs measured none of its code.\n"
            )
        }
    }
}

struct CoverageCommitsCommandService {
    private let coverageService: CoverageServicing
    private let serverEnvironmentService: ServerEnvironmentServicing
    private let configLoader: ConfigLoading

    init(
        coverageService: CoverageServicing = CoverageService(),
        serverEnvironmentService: ServerEnvironmentServicing = ServerEnvironmentService(),
        configLoader: ConfigLoading = ConfigLoader()
    ) {
        self.coverageService = coverageService
        self.serverEnvironmentService = serverEnvironmentService
        self.configLoader = configLoader
    }

    func run(
        path: String?,
        fullHandle: String?,
        branch: String?,
        status: String?,
        search: String?,
        after: String?,
        before: String?,
        pageSize: Int?,
        json: Bool
    ) async throws {
        let context = try await CoverageReadContext.resolve(
            path: path,
            fullHandle: fullHandle,
            configLoader: configLoader,
            serverEnvironmentService: serverEnvironmentService
        )
        let page = try await coverageService.listCoverageCommits(
            fullHandle: context.fullHandle,
            serverURL: context.serverURL,
            branch: branch,
            status: status,
            search: search,
            after: after,
            before: before,
            pageSize: pageSize
        )

        if json {
            try Noora.current.json(page)
            return
        }

        if page.commits.isEmpty {
            Noora.current.passthrough("No commits with coverage found on \(page.branch).")
            return
        }

        let rows = page.commits.map { commit in
            [
                commit.git_commit_sha,
                commit.status.replacingOccurrences(of: "_", with: " "),
                commit.coverage.map(CoverageReadContext.percentage) ?? "-",
                commit.change.map { String(format: "%+.1f pp", $0) } ?? "-",
                commit.committed_at.map { Formatters.formatDate($0) } ?? "-",
            ]
        }
        try await CoverageReadContext.cursorTable(
            headers: ["Commit", "Status", "Coverage", "Change", "Committed At"],
            rows: rows,
            olderCursor: page.pagination.has_next_page ? page.pagination.end_cursor : nil,
            newerCursor: page.pagination.has_previous_page ? page.pagination.start_cursor : nil
        )
    }
}

struct CoverageRunsCommandService {
    private let coverageService: CoverageServicing
    private let serverEnvironmentService: ServerEnvironmentServicing
    private let configLoader: ConfigLoading

    init(
        coverageService: CoverageServicing = CoverageService(),
        serverEnvironmentService: ServerEnvironmentServicing = ServerEnvironmentService(),
        configLoader: ConfigLoading = ConfigLoader()
    ) {
        self.coverageService = coverageService
        self.serverEnvironmentService = serverEnvironmentService
        self.configLoader = configLoader
    }

    func run(
        path: String?,
        fullHandle: String?,
        branch: String?,
        commit: String?,
        scheme: String?,
        after: String?,
        before: String?,
        pageSize: Int?,
        json: Bool
    ) async throws {
        let context = try await CoverageReadContext.resolve(
            path: path,
            fullHandle: fullHandle,
            configLoader: configLoader,
            serverEnvironmentService: serverEnvironmentService
        )
        let page = try await coverageService.listCoverageRuns(
            fullHandle: context.fullHandle,
            serverURL: context.serverURL,
            commitSHA: commit,
            branch: branch,
            scheme: scheme,
            after: after,
            before: before,
            pageSize: pageSize
        )

        if json {
            try Noora.current.json(page)
            return
        }

        if page.runs.isEmpty {
            Noora.current.passthrough("No test runs with coverage found.")
            return
        }

        let rows = page.runs.map { run in
            [
                run.test_run_id,
                run.git_commit_sha,
                run.scheme.isEmpty ? "-" : run.scheme,
                run.status,
                CoverageReadContext.percentage(run.coverage),
                run.ran_at.map { Formatters.formatDate($0) } ?? "-",
            ]
        }
        try await CoverageReadContext.cursorTable(
            headers: ["Test Run", "Commit", "Scheme", "Status", "Coverage", "Ran At"],
            rows: rows,
            olderCursor: page.pagination.has_next_page ? page.pagination.end_cursor : nil,
            newerCursor: page.pagination.has_previous_page ? page.pagination.start_cursor : nil
        )
        if page.runs.contains(where: { $0.status != "full" }) {
            Noora.current.passthrough(
                "A partial run skipped tests on purpose, so it measured only what it ran. A discarded run ran from a dirty checkout, so its coverage doesn't join its commit's.\n"
            )
        }
    }
}

struct CoverageBranchesCommandService {
    private let coverageService: CoverageServicing
    private let serverEnvironmentService: ServerEnvironmentServicing
    private let configLoader: ConfigLoading

    init(
        coverageService: CoverageServicing = CoverageService(),
        serverEnvironmentService: ServerEnvironmentServicing = ServerEnvironmentService(),
        configLoader: ConfigLoading = ConfigLoader()
    ) {
        self.coverageService = coverageService
        self.serverEnvironmentService = serverEnvironmentService
        self.configLoader = configLoader
    }

    func run(path: String?, fullHandle: String?, json: Bool) async throws {
        let context = try await CoverageReadContext.resolve(
            path: path,
            fullHandle: fullHandle,
            configLoader: configLoader,
            serverEnvironmentService: serverEnvironmentService
        )
        let branches = try await coverageService.listCoverageBranches(
            fullHandle: context.fullHandle,
            serverURL: context.serverURL
        )

        if json {
            try Noora.current.json(branches)
            return
        }

        if branches.branches.isEmpty {
            Noora.current.passthrough("No branch has coverage yet.")
            return
        }

        let lines = branches.branches.map { $0 == branches.default_branch ? "\($0) (default)" : $0 }
        Noora.current.passthrough("\(lines.joined(separator: "\n"))")
    }
}
