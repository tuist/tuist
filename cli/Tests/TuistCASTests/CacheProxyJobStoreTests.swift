#if os(macOS)
    import FileSystem
    import FileSystemTesting
    import Foundation
    import Path
    import Testing
    import TuistEnvironment
    import TuistEnvironmentTesting

    import TestCoverageAttribution
    @testable import TuistCAS

    @Suite(.coverageAttribution)
    struct CacheProxyJobStoreTests {
        @Test(.inTemporaryDirectory, .withMockedEnvironment())
        func record_keepsRunningJobsAndDropsEndedOnes() async throws {
            let fileSystem = FileSystem()
            let subject = CacheProxyJobStore(fileSystem: fileSystem)
            try await fileSystem.makeDirectory(at: Environment.current.casProxySocketPath().parentDirectory)
            let sleep = Process()
            sleep.executableURL = URL(fileURLWithPath: "/bin/sleep")
            sleep.arguments = ["60"]
            try sleep.run()
            defer { sleep.terminate() }
            let running = CacheProxyJob(
                processIdentifier: sleep.processIdentifier,
                startedAt: try #require(CacheProxyJobStore.startedAt(processIdentifier: sleep.processIdentifier))
            )
            let reused = CacheProxyJob(processIdentifier: sleep.processIdentifier, startedAt: running.startedAt - 1)
            let current = CacheProxyJob(processIdentifier: 1, startedAt: 2)

            _ = try await subject.record(reused, launchAgent: "/agent.plist")
            _ = try await subject.record(running, launchAgent: "/agent.plist")
            _ = try await subject.record(current, launchAgent: "/agent.plist")
            let path = try await subject.record(current, launchAgent: "/agent.plist")

            // The names `job_end.rs` in cas-plugin reads.
            let contents = try JSONSerialization.jsonObject(with: try await fileSystem.readFile(at: path)) as? NSDictionary
            #expect(contents == [
                "launchAgent": "/agent.plist",
                "jobs": [
                    ["processIdentifier": Int(running.processIdentifier), "startedAt": Int(running.startedAt)],
                    ["processIdentifier": 1, "startedAt": 2],
                ],
            ])
        }
    }
#endif
