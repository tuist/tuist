import ArgumentParser
import Foundation
import Mockable
import TestCoverageAttribution
import Testing
import TuistConfig
import TuistConfigLoader
import TuistEnvironmentTesting
import TuistNooraTesting
import TuistServer
@testable import TuistBuildCommand

@Suite(.coverageAttribution)
struct DependenciesCommandTests {
    @Test func defaultsToProjectBuildSystem() throws {
        let command = try DependenciesCommand.parseAsRoot(["list", "run-1", "--project", "team/app"])
        let list = try #require(command as? DependenciesListCommand)
        #expect(list.buildSystem == nil)
    }

    @Test func parsesList() throws {
        let command = try DependenciesCommand.parseAsRoot(["list", "run-1", "--build-system", "once", "-P", "team/app", "--json"])
        let list = try #require(command as? DependenciesListCommand)
        #expect(list.buildId == "run-1")
        #expect(list.buildSystem == "once")
        #expect(list.project == "team/app")
        #expect(list.page == 1)
        #expect(list.json)
    }

    @Test(arguments: ["0", "100001"]) func rejectsInvalidPage(page: String) {
        #expect(throws: (any Error).self) {
            try DependenciesCommand.parseAsRoot(["list", "run-1", "--page", page])
        }
    }

    @Test(.withMockedEnvironment(), .withMockedNoora, arguments: ["struo", "once"])
    func printsPartialInventoryAndNextPage(buildSystem: String) async throws {
        try await run(buildSystem: buildSystem, json: false)

        let output = ui()
        #expect(output.contains("partial"))
        #expect(output.contains("[app] acme/lib 1.0 (abc)"))
        #expect(output.contains("--page 3"))
    }

    @Test(.withMockedEnvironment(arguments: ["--json"]), .withMockedNoora)
    func preservesInventoryEnvelopeInJSON() async throws {
        try await run(buildSystem: "once", json: true)

        let output = ui()
        #expect(output.contains("\"build_id\" : \"run-1\""))
        #expect(output.contains("\"status\" : \"partial\""))
        #expect(output.contains("\"has_more\" : true"))
        #expect(output.contains("\"revision\" : \"abc\""))
        #expect(!output.contains("--page"))
    }

    private func run(buildSystem: String, json: Bool) async throws {
        let configLoader = MockConfigLoading()
        let serverEnvironmentService = MockServerEnvironmentServicing()
        let service = MockListDependenciesServicing()
        let url = URL(string: "https://tuist.dev")!
        let inventory = try JSONDecoder().decode(ServerDependencyInventory.self, from: Data("""
        {
          "build_system": "once", "build_id": "run-1", "status": "partial", "has_more": true,
          "dependencies": [{"scope":"app", "namespace":"acme", "name":"lib", "version":"1.0", "revision":"abc"}]
        }
        """.utf8))
        given(configLoader).loadConfig(path: .any).willReturn(Tuist.test(fullHandle: "team/app"))
        given(serverEnvironmentService).url(configServerURL: .any).willReturn(url)
        given(service).listDependencies(
            fullHandle: .value("team/app"),
            serverURL: .value(url),
            buildSystem: .value("once"),
            buildId: .value("run-1"),
            page: .value(2)
        ).willReturn(inventory)

        try await DependenciesListCommandService(
            listDependenciesService: service,
            serverEnvironmentService: serverEnvironmentService,
            configLoader: configLoader
        ).run(fullHandle: nil, path: nil, buildSystem: buildSystem, buildId: "run-1", page: 2, json: json)
    }
}
