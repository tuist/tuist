import ArgumentParser
import Foundation
import TuistConfigLoader
import TuistHTTP
import TuistServer

public struct RunnerJobCommand: AsyncParsableCommand {
    public init() {}

    public static let configuration = CommandConfiguration(
        commandName: "job",
        abstract: "Follow and cancel runner jobs, such as remote builds.",
        subcommands: [RunnerJobShowCommand.self, RunnerJobLogsCommand.self, RunnerJobCancelCommand.self]
    )
}

struct RunnerJobOptions: ParsableArguments {
    @Argument(help: "The job's ID.")
    var job: Int

    @Option(name: .long, help: "The account. Defaults to the project's.")
    var account: String?

    @Option(name: .long, help: "The directory with the project's configuration.")
    var path: String?

    func resolve() async throws -> (String, URL) {
        try await RunnerAccount.resolve(
            account: account,
            path: path,
            configLoader: ConfigLoader(),
            serverEnvironmentService: ServerEnvironmentService(),
            fullHandleService: FullHandleService()
        )
    }
}

struct RunnerJobShowCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "show", abstract: "Show a runner job.")

    @OptionGroup var options: RunnerJobOptions

    func run() async throws {
        let (account, serverURL) = try await options.resolve()
        let service = RemoteBuildsService()
        let job = try await service.getRunnerJob(accountHandle: account, serverURL: serverURL, jobID: options.job)
        print("Job        \(job.workflow_job_id) \(job.job_name)")
        print("Status     \(job.status == "completed" ? job.conclusion : job.status)")
        if let remoteBuild = try? await service.getRemoteBuild(accountHandle: account, serverURL: serverURL, jobID: options.job) {
            if let previewURL = remoteBuild.preview_url { print("Preview    \(previewURL)") }
            print("Dashboard  \(remoteBuild.job_url)")
        }
    }
}

struct RunnerJobLogsCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "logs", abstract: "Print a runner job's log.")

    @OptionGroup var options: RunnerJobOptions

    @Flag(name: .long, help: "Keep printing until the job completes. Ctrl-C stops following and leaves the job running.")
    var follow = false

    func run() async throws {
        let (account, serverURL) = try await options.resolve()
        let service = RemoteBuildsService()
        if follow {
            let conclusion = try await RemoteJobFollower(
                remoteBuildsService: service,
                accountHandle: account,
                serverURL: serverURL,
                jobID: options.job
            ).follow(cancelOnInterrupt: false)
            guard conclusion == "success" else { throw RemoteXcodeBuildError.jobFailed(conclusion: conclusion) }
            return
        }
        var offset = 0
        while true {
            let lines = try await service.listRunnerJobLogs(
                accountHandle: account,
                serverURL: serverURL,
                jobID: options.job,
                offset: offset
            )
            lines.forEach { print($0.message) }
            offset += lines.count
            if lines.count < 500 { return }
        }
    }
}

struct RunnerJobCancelCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "cancel", abstract: "Cancel a runner job.")

    @OptionGroup var options: RunnerJobOptions

    func run() async throws {
        let (account, serverURL) = try await options.resolve()
        try await RemoteBuildsService().cancelRunnerJob(accountHandle: account, serverURL: serverURL, jobID: options.job)
        print("Cancelled job \(options.job)")
    }
}
