import FileSystem
import FileSystemTesting
import Foundation
import TestCoverageAttribution
import Testing
@testable import TuistCargoCommand
@testable import TuistServer

@Suite(.coverageAttribution)
struct CargoDependencyInventoryTests {
    @Test(.inTemporaryDirectory) func readsWorkspaceLockAndOmitsLocalPackagesAndGitLocations() throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let root = URL(fileURLWithPath: directory.pathString)
        try Data("[workspace]".utf8).write(to: root.appendingPathComponent("Cargo.toml"))
        let revision = String(repeating: "a", count: 40)
        try Data("""
        version = 4
        [[package]]
        name = "local"
        version = "1.0.0"
        [[package]]
        name = "foo"
        version = "1.2.0"
        source = "git+https://private/owner/foo#\(revision)"
        [[package]]
        name = "bar"
        version = "1.0.0"
        source = "registry+https://private"
        [[package]]
        name = "bar"
        version = "1.0.0"
        source = "registry+https://github.com/rust-lang/crates.io-index"
        """.utf8).write(to: root.appendingPathComponent("Cargo.lock"))
        let inventory = try #require(CargoReporting.dependencies(from: root.appendingPathComponent("member")))
        let data = try #require(inventory.body)
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["dependencies"] as? [[String: String]] == [
            ["namespace": "cargo.other", "name": "foo", "version": "1.2.0", "revision": revision],
            ["namespace": "cargo.other", "name": "bar", "version": "1.0.0"],
            ["namespace": "cargo.public", "name": "bar", "version": "1.0.0"],
        ])
    }
}
