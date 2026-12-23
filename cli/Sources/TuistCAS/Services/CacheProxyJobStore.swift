#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif
import FileSystem
import Foundation
import Mockable
import Path
import TuistEnvironment

/// The runner process of a CI job, which exists for exactly as long as the job.
public struct CacheProxyJob: Codable, Equatable, Sendable {
    public let processIdentifier: Int32
    /// Microseconds since the Unix epoch. macOS reuses process identifiers, so
    /// the identifier alone could name a later process.
    public let startedAt: UInt64

    public init(processIdentifier: Int32, startedAt: UInt64) {
        self.processIdentifier = processIdentifier
        self.startedAt = startedAt
    }
}

@Mockable
public protocol CacheProxyJobStoring: Sendable {
    /// The GitHub Actions job this process runs in, or `nil` when none of its ancestors is a runner's job process.
    func currentJob() -> CacheProxyJob?
    /// Adds the job to those the cache proxy waits for and returns the file that lists them.
    /// The caller holds `cas-setup.lock`, which the proxy takes before it acts on the list.
    func record(_ job: CacheProxyJob, launchAgent: AbsolutePath) async throws -> AbsolutePath
}

/// Tells the cache proxy which CI jobs use it, so it can stop once they have all ended (`job_end.rs` in cas-plugin).
public struct CacheProxyJobStore: CacheProxyJobStoring {
    private struct Jobs: Codable {
        let launchAgent: String
        let jobs: [CacheProxyJob]
    }

    private struct ProcessDetails {
        let name: String
        let parent: Int32
        let startedAt: UInt64
    }

    private let fileSystem: FileSysteming

    public init(fileSystem: FileSysteming = FileSystem()) {
        self.fileSystem = fileSystem
    }

    public func currentJob() -> CacheProxyJob? {
        var processIdentifier = getppid()
        while processIdentifier > 1, let details = Self.details(of: processIdentifier) {
            // The runner starts one of these for each job and runs every step under it.
            if details.name == "Runner.Worker" {
                return CacheProxyJob(processIdentifier: processIdentifier, startedAt: details.startedAt)
            }
            processIdentifier = details.parent
        }
        return nil
    }

    public func record(_ job: CacheProxyJob, launchAgent: AbsolutePath) async throws -> AbsolutePath {
        let path = Environment.current.casProxySocketPath().parentDirectory.appending(component: "cas-jobs.json")
        var running: [CacheProxyJob] = []
        // A list that cannot be read is replaced: failing would fail every later setup on the machine.
        if let contents = try? await fileSystem.readFile(at: path),
           let recorded = try? JSONDecoder().decode(Jobs.self, from: contents)
        {
            running = recorded.jobs.filter {
                $0 != job && Self.startedAt(processIdentifier: $0.processIdentifier) == $0.startedAt
            }
        }
        let data = try JSONEncoder().encode(Jobs(launchAgent: launchAgent.pathString, jobs: running + [job]))
        try data.write(to: URL(fileURLWithPath: path.pathString), options: .atomic)
        return path
    }

    static func startedAt(processIdentifier: Int32) -> UInt64? {
        details(of: processIdentifier)?.startedAt
    }

    private static func details(of processIdentifier: Int32) -> ProcessDetails? {
        #if os(macOS)
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard proc_pidinfo(processIdentifier, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
            let name = withUnsafeBytes(of: info.pbi_name) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            return ProcessDetails(
                name: name,
                parent: Int32(bitPattern: info.pbi_ppid),
                startedAt: info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec
            )
        #else
            return nil
        #endif
    }
}
