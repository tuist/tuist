import FileSystem
import FileSystemTesting
import Foundation
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif
import TestCoverageAttribution
import Testing
@testable import TuistServer

@Suite(.coverageAttribution)
struct BuildDependencyInventoryTests {
    private func rows(_ inventory: BuildDependencyInventory) throws -> [[String: String]] {
        let body = try #require(inventory.body)
        #expect(body.count <= 1024 * 1024)
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        return try #require(json["dependencies"] as? [[String: String]])
    }

    @Test(.inTemporaryDirectory) func mergesPinsWithoutLocationsOrDuplicateIdentities() throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let root = URL(fileURLWithPath: directory.pathString)
        let workspace = root.appendingPathComponent("App.xcworkspace")
        let pins = workspace.appendingPathComponent("xcshareddata/swiftpm/Package.resolved")
        try FileManager.default.createDirectory(at: pins.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"pins":[{"identity":"foo","location":"https://private","state":{"version":"1.2"}}]}"#.utf8).write(to: pins)
        try Data("""
        {"object":{"pins":[{"package":"foo","repositoryURL":"https://private","state":{"version":"1.2"}},
        {"package":"example","repositoryURL":"git@github.com:Org/Example.git","state":{"version":"1.0.0"}},
        {"package":"example","repositoryURL":"https://github.com/org/example","state":{"version":"1.0.0"}},
        {"package":"bar","state":{"branch":"private/name","revision":"abc"}},
        {"package":"/private/path","state":{"version":"2"}}]}}
        """.utf8).write(to: root.appendingPathComponent("Package.resolved"))
        let inventory = BuildDependencyInventory.swiftPM(workspace: workspace)
        #expect(try rows(inventory) == [
            ["namespace": "swiftpm.other", "name": "foo", "version": "1.2"],
            [
                "namespace": "swiftpm.github:c7092b128ef18910da5a1eace9015bdc75953afed4e402e6603c624a59b85c6d",
                "name": "example", "version": "1.0.0",
            ],
            ["namespace": "swiftpm", "name": "bar", "version": "", "revision": "abc"],
        ])
    }

    @Test(.inTemporaryDirectory) func selectedBazelSourcesExcludeVersionsOnlyConsultedDuringResolution() throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let lock = URL(fileURLWithPath: directory.pathString).appendingPathComponent("MODULE.bazel.lock")
        try Data("""
        {"registryFileHashes":{"https://private/modules/foo/1/MODULE.bazel":"hash",
        "https://bcr.bazel.build/modules/foo/2/source.json":"hash",
        "https://private/modules/foo/2/source.json":"hash","https://private/modules/bar/1/source.json":"not found"}}
        """.utf8).write(to: lock)
        #expect(try rows(.bzlmod(lockfile: lock)) == [
            ["namespace": "bzlmod.public", "name": "foo", "version": "2"],
            ["namespace": "bzlmod.other", "name": "foo", "version": "2"],
        ])
    }

    @Test(arguments: [true, false]) func waitsForMatchingBazelReportBeforeDiscovery(accepted: Bool) async throws {
        let url = try #require(URL(string: "https://example.test"))
        var inventory = BuildDependencyInventory(.bzlmod)
        inventory.add(name: "foo", version: "1")
        var paths: [String] = []
        await inventory.upload(fullHandle: "a/p", serverURL: url, buildID: "id", token: "token") { request in
            paths.append(try #require(request.url).path)
            if paths.count == 1 {
                return (200, Data((accepted ? #"{"invocation_id":"id"}"# : #"{"invocation_id":"other"}"#).utf8))
            }
            return (200, Data(#"{"version":1}"#.utf8))
        }
        var expected = ["/api/projects/a/p/bazel/invocations/id"]
        if accepted {
            expected += ["/api/projects/a/p/dependencies/capabilities", "/api/projects/a/p/dependencies/bazel/id"]
        }
        #expect(paths == expected)
    }

    @Test func limitsRowsAndWireSizeAndRejectsPathsInEveryField() throws {
        var inventory = BuildDependencyInventory(.cargo)
        for invalid in ["a/b", "C:\\src", "https://private", String(repeating: "a", count: 513)] {
            inventory.add(name: invalid, version: "1")
            inventory.add(name: "foo", version: invalid)
            inventory.add(name: "foo", version: "", revision: invalid)
        }
        #expect(inventory.body == nil)
        var large = BuildDependencyInventory(.cargo)
        let version = String(repeating: "a", count: 512)
        for index in 0 ... 5000 {
            inventory.add(name: "p\(index)", version: "1")
            large.add(name: "p\(index)", version: version)
        }
        #expect(try rows(inventory).count == 5000)
        #expect(try rows(large).count < 5000)
    }

    @Test func requiresCredentialsAndVersionOneAndDoesNotRetryFailures() async throws {
        var inventory = BuildDependencyInventory(.swiftpm)
        inventory.add(name: "foo", version: "1.2")
        let url = try #require(URL(string: "https://example.test"))
        for (token, status, json, count) in [
            (" ", 200, "{}", 0), ("token", 404, #"{"version":1}"#, 1), ("token", 200, "invalid", 1),
            ("token", 200, #"{"version":true}"#, 1), ("token", 200, #"{"version":2}"#, 1),
            ("token", 200, #"{"version":1}"#, 2),
        ] {
            var requests: [URLRequest] = []
            await inventory.upload(fullHandle: "a/p", serverURL: url, buildID: "id", token: token) { request in
                requests.append(request)
                #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer token")
                if request.httpMethod == "PUT" { throw URLError(.timedOut) }
                return (status, Data(json.utf8))
            }
            #expect(requests.count == count)
            if let first = requests.first {
                #expect(first.httpMethod == "GET")
                #expect(first.url?.path == "/api/projects/a/p/dependencies/capabilities")
            }
            if requests.count == 2 {
                #expect(requests.last?.url?.path == "/api/projects/a/p/dependencies/xcode/id")
                #expect(requests.last?.httpMethod == "PUT")
                #expect(requests.last?.httpBody == inventory.body)
            }
        }
    }
}
