import ArgumentParser
import TestCoverageAttribution
import Testing
@testable import TuistBuildCommand

@Suite(.coverageAttribution)
struct BuildReleaseCommandTests {
    @Test func parsesVersionAsReleaseOption() throws {
        let command = try BuildCommand.parseAsRoot([
            "release", "build-1", "--version", "1.2.0", "--channel", "beta",
            "--released-at", "2026-01-02T12:00:00Z", "--project", "acme/app", "--json",
        ])
        let release = try #require(command as? BuildReleaseCommand)
        #expect(release.buildId == "build-1")
        #expect(release.version == "1.2.0")
        #expect(release.channel == "beta")
        #expect(release.releasedAt == "2026-01-02T12:00:00Z")
        #expect(release.project == "acme/app")
        #expect(release.json)
    }

    @Test func leavesReleaseDefaultsToServer() throws {
        let command = try BuildCommand.parseAsRoot(["release", "build-1", "--version", "1.2.0"])
        let release = try #require(command as? BuildReleaseCommand)
        #expect(release.channel == nil)
        #expect(release.releasedAt == nil)
        #expect(!release.json)
    }

    @Test func requiresVersion() {
        #expect(throws: (any Error).self) {
            try BuildCommand.parseAsRoot(["release", "build-1"])
        }
    }
}
