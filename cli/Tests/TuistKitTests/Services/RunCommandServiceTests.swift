import ArgumentParser
import FileSystem
import FileSystemTesting
import Foundation
import Mockable
import Path
import Testing
import TuistAndroid
import TuistAutomation
import TuistConfigLoader
import TuistCore
import TuistEnvironmentTesting
import TuistGenerator
import TuistLoader
import TuistServer
import TuistSupport
import TuistXcodeBuildProducts
import XcodeGraph

import struct TSCUtility.Version

import TestCoverageAttribution
import TuistKit
@testable import TuistRunCommand
@testable import TuistTesting

@Suite(.coverageAttribution)
struct RunCommandServiceErrorTests {
    @Test
    func test_description() {
        #expect(
            RunCommandServiceError.schemeNotFound(scheme: "Scheme", existing: ["A", "B"])
                .errorDescription == "Couldn't find scheme Scheme. The available schemes are: A, B."
        )
        #expect(
            RunCommandServiceError.schemeWithoutRunnableTarget(scheme: "Scheme").errorDescription
                == "The scheme Scheme cannot be run because it contains no runnable target."
        )
        #expect(
            RunCommandServiceError.invalidVersion("1.0.0").errorDescription
                == "The version 1.0.0 is not a valid version specifier."
        )
    }
}

@Suite(.coverageAttribution)
struct RunCommandServiceTests {
    private let generator = MockGenerating()
    private let generatorFactory = MockGeneratorFactorying()
    private let buildGraphInspector = MockBuildGraphInspecting()
    private let targetBuilder = MockTargetBuilder()
    private let targetRunner = MockTargetRunner()
    private let configLoader = MockConfigLoading()
    private let getPreviewService = MockGetPreviewServicing()
    private let listPreviewsService = MockListPreviewsServicing()
    private let remoteArtifactDownloader = MockRemoteArtifactDownloading()
    private let appBundleLoader = MockAppBundleLoading()
    private let fileArchiverFactory = MockFileArchivingFactorying()
    private let fileSystem = FileSystem()
    private let deviceController = MockDeviceControlling()
    private let simulatorController = MockSimulatorControlling()
    private let adbController = MockAdbControlling()
    private let subject: RunCommandService

    private struct TestError: Equatable, Error {}
    init() {
        given(generatorFactory)
            .defaultGenerator(config: .any, includedTargets: .any, coverage: .any)
            .willReturn(generator)
        given(deviceController)
            .findAvailableDevices()
            .willReturn(
                [.test()]
            )
        given(deviceController)
            .installApp(at: .any, device: .any)
            .willReturn()
        given(deviceController)
            .launchApp(bundleId: .any, device: .any)
            .willReturn()
        given(simulatorController)
            .devicesAndRuntimes()
            .willReturn(
                [.test(device: .test(name: "iPhone 15 Pro"))]
            )
        given(simulatorController)
            .installApp(at: .any, device: .any)
            .willReturn()
        given(simulatorController)
            .launchApp(bundleId: .any, device: .any, arguments: .any)
            .willReturn()
        given(simulatorController)
            .booted(device: .any)
            .willProduce { $0 }
        subject = RunCommandService(
            configLoader: configLoader,
            getPreviewService: getPreviewService,
            fileSystem: FileSystem(),
            remoteArtifactDownloader: remoteArtifactDownloader,
            fileArchiverFactory: fileArchiverFactory,
            adbController: adbController,
            generatorFactory: generatorFactory,
            buildGraphInspector: buildGraphInspector,
            targetBuilder: targetBuilder,
            targetRunner: targetRunner,
            listPreviewsService: listPreviewsService,
            appBundleLoader: appBundleLoader,
            deviceController: deviceController,
            simulatorController: simulatorController,
            execute: { executable, arguments in
                let process = Process()
                process.executableURL = executable.url
                process.arguments = arguments
                try process.run()
                process.waitUntilExit()
                let code = process.terminationReason == .uncaughtSignal ? 128 + process.terminationStatus : process
                    .terminationStatus
                if code != 0 { throw ExitCode(code) }
            }
        )
    }

    @Test(.inTemporaryDirectory, .withMockedEnvironment(), arguments: [Int32(0), Int32(42), Int32(143)])
    func runs_executable_preview_with_resources_arguments_and_exit_status(exitStatus: Int32) async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let distribution = directory.appending(component: "distribution")
        let tool = distribution.appending(components: "libexec", "main")
        try await fileSystem.makeDirectory(at: tool.parentDirectory)
        try Data("""
        #!/bin/sh
        printf '%s\\n' "$PWD" "$2" "$(basename "$0")" > "$1"
        cat "$(dirname "$0")/resource.txt" >> "$1"
        if [ "$3" = 143 ]; then kill -TERM $$; fi
        exit "$3"
        """.utf8).write(to: tool.url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.pathString)
        try FileManager.default.createSymbolicLink(
            atPath: distribution.appending(component: "tool").pathString, withDestinationPath: "libexec/main"
        )
        try Data("bundled resource".utf8).write(to: distribution.appending(component: "resource.txt").url)
        let manifestPath = directory.appending(component: ExecutablePreviewManifest.filename)
        try JSONEncoder().encode(ExecutablePreviewManifest(
            executable: RelativePath(validating: "distribution/tool")
        ))
        .write(to: manifestPath.url)
        let archive = try await FileArchivingFactory().makeFileArchiver(for: [distribution, manifestPath]).zip(name: "preview")
        given(remoteArtifactDownloader).download(url: .any).willReturn(archive)
        given(getPreviewService).getPreview(.any, fullHandle: .any, serverURL: .any).willReturn(.test(
            builds: [.test(supportedPlatforms: [.macos], type: .executable)],
            supportedPlatforms: [.macos]
        ))
        let output = directory.appending(component: "output.txt")
        let arguments = [
            "--",
            output.pathString,
            "argument with spaces; $(not-a-command)",
            String(exitStatus),
            "-destination",
            "child",
        ]
        let runnable = Runnable.url(URL(string: "https://tuist.dev/tuist/tuist/previews/preview-id")!)
        if exitStatus == 0 {
            try await subject.run(runnable: runnable, arguments: arguments)
        } else {
            await #expect(throws: ExitCode(exitStatus)) {
                try await subject.run(runnable: runnable, arguments: arguments)
            }
        }
        let result = try String(contentsOf: output.url, encoding: .utf8)
        #expect(result ==
            "\(FileManager.default.currentDirectoryPath)\nargument with spaces; $(not-a-command)\ntool\nbundled resource")
        #expect(try await !fileSystem.exists(archive))
        if exitStatus == 0 {
            // The downloaded ZIP is gone, but generated projects can still invoke the cached tool.
            try await subject.run(runnable: runnable, arguments: arguments)
            #expect(try String(contentsOf: output.url, encoding: .utf8) == result)
        }
    }

    @Test(.inTemporaryDirectory, .withMockedEnvironment(), arguments: [
        (nil, false), ([], false), (ExecutablePreviewTarget.host.architectures, false),
        (["arm64", "x86_64"], false), (ExecutablePreviewTarget.host.architectures, true),
    ] as [([String]?, Bool)])
    func selectsCompatiblePlatformAndArchitectureBeforeDownloadingBuild(
        architectures: [String]?, mismatchedMetadata: Bool
    ) async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let wrongTool = directory.appending(component: "wrong-tool")
        #if arch(arm64)
            let cpu: UInt8 = 7
            let wrongArchitecture = "x86_64"
        #else
            let cpu: UInt8 = 12
            let wrongArchitecture = "arm64"
        #endif
        try Data([0xCF, 0xFA, 0xED, 0xFE, cpu, 0, 0, 1, 0, 0, 0, 0, 2, 0, 0, 0]).write(to: wrongTool.url)
        let tool = directory.appending(component: "tool")
        try Data("#!/bin/sh\nprintf 'right build' > \"$1\"\n".utf8).write(to: tool.url)
        for executable in [wrongTool, tool] {
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.pathString)
        }
        let manifest = directory.appending(component: ExecutablePreviewManifest.filename)
        let linuxURL = URL(string: "https://tuist.dev/linux.zip")!
        given(remoteArtifactDownloader).download(url: .value(linuxURL)).willThrow(TestError())
        var builds: [Components.Schemas.AppBuild] = [
            .test(id: "linux-build", supportedPlatforms: [.linux], type: .executable, url: linuxURL),
        ]
        for executable in [wrongTool, tool] {
            try JSONEncoder().encode(ExecutablePreviewManifest(
                executable: RelativePath(validating: executable.basename)
            ))
            .write(to: manifest.url)
            let archive = try await FileArchivingFactory().makeFileArchiver(for: [executable, manifest])
                .zip(name: executable.basename)
            let url = URL(string: "https://tuist.dev/\(executable.basename).zip")!
            let isKnownIncompatible = executable == wrongTool && !(architectures ?? []).isEmpty && !mismatchedMetadata
            if isKnownIncompatible {
                given(remoteArtifactDownloader).download(url: .value(url)).willThrow(TestError())
            } else {
                given(remoteArtifactDownloader).download(url: .value(url)).willReturn(archive)
            }
            builds.append(.test(
                id: executable.basename,
                supportedArchitectures: isKnownIncompatible ? [wrongArchitecture] : architectures,
                supportedPlatforms: [.macos], type: .executable, url: url
            ))
        }
        given(getPreviewService).getPreview(.any, fullHandle: .any, serverURL: .any).willReturn(.test(
            builds: builds, supportedPlatforms: [.linux, .macos]
        ))
        let output = directory.appending(component: "output.txt")
        try await subject.run(
            runnable: .url(URL(string: "https://tuist.dev/tuist/tuist/previews/id")!), arguments: [output.pathString]
        )
        #expect(try String(contentsOf: output.url, encoding: .utf8) == "right build")
    }

    @Test(.inTemporaryDirectory, .withMockedEnvironment())
    func rejectsUnavailableArchitectureWithoutDownloading() async throws {
        #if arch(arm64)
            let architectures = ["x86_64"]
        #else
            let architectures = ["arm64"]
        #endif
        given(remoteArtifactDownloader).download(url: .any).willThrow(TestError())
        given(getPreviewService).getPreview(.any, fullHandle: .any, serverURL: .any).willReturn(.test(
            builds: [.test(supportedArchitectures: architectures, supportedPlatforms: [.macos], type: .executable)],
            supportedPlatforms: [.macos]
        ))
        await #expect(throws: RunCommandServiceError.incompatibleDesktopPreview) {
            try await subject.run(runnable: .url(URL(string: "https://tuist.dev/tuist/tuist/previews/id")!))
        }
    }

    @Test(.inTemporaryDirectory, .withMockedEnvironment(), arguments: [
        "../outside", "/bin/sh", "tool-link", "sibling/tool", "ancestor/tool", "chain/tool",
    ])
    func rejects_executable_entry_points_outside_the_archive(entryPoint: String) async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let unpacked = directory.appending(component: "unpacked")
        try await fileSystem.makeDirectory(at: unpacked)
        let manifest = ["executable": entryPoint]
        try JSONSerialization.data(withJSONObject: manifest)
            .write(to: unpacked.appending(component: ExecutablePreviewManifest.filename).url)
        let sibling = directory.appending(component: "unpacked-sibling")
        try await fileSystem.makeDirectory(at: sibling)
        try FileManager.default.copyItem(atPath: "/bin/sh", toPath: sibling.appending(component: "tool").pathString)
        let links: [(String, String)]
        switch entryPoint {
        case "tool-link": links = [("tool-link", "/bin/sh")]
        case "sibling/tool": links = [("sibling", "../unpacked-sibling")]
        case "ancestor/tool": links = [("ancestor", sibling.pathString)]
        case "chain/tool": links = [("chain", "ancestor"), ("ancestor", sibling.pathString)]
        default: links = []
        }
        for (name, destination) in links {
            try FileManager.default.createSymbolicLink(
                atPath: unpacked.appending(component: name).pathString, withDestinationPath: destination
            )
        }
        let contents = try FileManager.default.contentsOfDirectory(atPath: unpacked.pathString)
            .map { unpacked.appending(component: $0) }
        let archive = try await FileArchivingFactory().makeFileArchiver(for: contents).zip(name: "preview")
        given(remoteArtifactDownloader).download(url: .any).willReturn(archive)
        given(getPreviewService).getPreview(.any, fullHandle: .any, serverURL: .any).willReturn(.test(
            builds: [.test(supportedPlatforms: [.macos], type: .executable)],
            supportedPlatforms: [.macos]
        ))
        await #expect(throws: (any Error).self) {
            try await subject.run(runnable: .url(URL(string: "https://tuist.dev/tuist/tuist/previews/preview-id")!))
        }
    }

    @Test
    func run_generates_when_generateIsTrue() async throws {
        // Given
        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test())
        let projectPath = try AbsolutePath(validating: "/path/to")
        let runnableScheme = Scheme.test(
            name: "App",
            runAction: .test(executable: TargetReference(projectPath: projectPath, name: "App"))
        )
        let graph = Graph.test(
            projects: [
                projectPath: .test(
                    targets: [
                        .test(name: "App", product: .app),
                    ],
                    schemes: [
                        runnableScheme,
                    ]
                ),
            ]
        )
        given(generator)
            .generateWithGraph(path: .any, options: .any)
            .willReturn(
                (
                    try AbsolutePath(validating: "/path/to/project.xcworkspace"), graph,
                    MapperEnvironment()
                )
            )
        given(buildGraphInspector)
            .workspacePath(directory: .any)
            .willReturn(try! AbsolutePath(validating: "/path/to/project.xcworkspace"))
        given(buildGraphInspector)
            .runnableSchemes(graphTraverser: .any)
            .willReturn([runnableScheme])

        try await subject.run(runnable: .scheme("App"), generate: true)
    }

    @Test
    func run_generates_when_workspaceNotFound() async throws {
        try await fileSystem.runInTemporaryDirectory(prefix: UUID().uuidString) {
            temporaryDirectory in
            // Given
            let workspacePath = temporaryDirectory.appending(component: "App.xcworkspace")
            let projectPath = try AbsolutePath(validating: "/path/to")
            let runnableScheme = Scheme.test(
                name: "App",
                runAction: .test(executable: TargetReference(projectPath: projectPath, name: "App"))
            )
            let graph = Graph.test(
                projects: [
                    projectPath: .test(
                        targets: [
                            .test(name: "App", product: .app),
                        ],
                        schemes: [
                            runnableScheme,
                        ]
                    ),
                ]
            )
            given(generator)
                .generateWithGraph(path: .any, options: .any)
                .willReturn((workspacePath, graph, MapperEnvironment()))
            given(configLoader)
                .loadConfig(path: .any)
                .willReturn(.test())
            given(generator)
                .load(path: .any, options: .any)
                .willReturn(graph)
            given(buildGraphInspector)
                .workspacePath(directory: .any)
                .willReturn(workspacePath)
            given(buildGraphInspector)
                .runnableSchemes(graphTraverser: .any)
                .willReturn([runnableScheme])

            // When
            try await subject.run(runnable: .scheme("App"))
        }
    }

    @Test
    func run_buildsTarget() async throws {
        try await fileSystem.runInTemporaryDirectory(prefix: UUID().uuidString) {
            temporaryDirectory in
            // Given
            let workspacePath = temporaryDirectory.appending(component: "App.xcworkspace")
            let schemeName = "AScheme"
            let clean = true
            let configuration = "Test"
            let projectPath = try AbsolutePath(validating: "/path/to")
            let runnableScheme = Scheme.test(
                name: schemeName,
                runAction: .test(executable: TargetReference(projectPath: projectPath, name: "App"))
            )
            let graph = Graph.test(
                projects: [
                    projectPath: .test(
                        targets: [
                            .test(name: "App", product: .app),
                        ],
                        schemes: [
                            runnableScheme,
                        ]
                    ),
                ]
            )
            targetBuilder
                .buildTargetStub = {
                    _, _workspacePath, _scheme, _clean, _configuration, _, _, _, _, _, _, _ in
                    // Then
                    #expect(_workspacePath == workspacePath)
                    #expect(_scheme.name == schemeName)
                    #expect(_clean == clean)
                    #expect(_configuration == configuration)
                }
            given(generator)
                .load(path: .any, options: .any)
                .willReturn(graph)
            given(configLoader)
                .loadConfig(path: .any)
                .willReturn(.test())
            targetRunner.assertCanRunTargetStub = { _ in }
            given(buildGraphInspector)
                .workspacePath(directory: .any)
                .willReturn(workspacePath)
            given(buildGraphInspector)
                .runnableSchemes(graphTraverser: .any)
                .willReturn([runnableScheme])

            // When
            try await subject.run(
                runnable: .scheme(schemeName),
                clean: clean,
                configuration: configuration
            )
        }
    }

    @Test
    func run_runsTarget() async throws {
        // Given
        let workspacePath = try AbsolutePath(validating: "/path/to/project.xcworkspace")
        let schemeName = "AScheme"
        let configuration = "Test"
        let minVersion = Target.test().deploymentTargets.configuredVersions.first?.versionString
            .version()
        let version = Version("15.0.0")
        let deviceName = "iPhone 11"
        let arguments = ["-arg1", "--arg2", "SomeArgument"]

        let projectPath = try AbsolutePath(validating: "/path/to")
        let runnableScheme = Scheme.test(
            name: schemeName,
            runAction: .test(executable: TargetReference(projectPath: projectPath, name: "App"))
        )
        let graph = Graph.test(
            projects: [
                projectPath: .test(
                    targets: [
                        .test(name: "App", product: .app),
                    ],
                    schemes: [
                        runnableScheme,
                    ]
                ),
            ]
        )

        targetRunner
            .runTargetStub = {
                _, _workspacePath, _schemeName, _configuration, _minVersion, _version, _deviceName,
                    _arguments in
                // Then
                #expect(_workspacePath == workspacePath)
                #expect(_schemeName == schemeName)
                #expect(_configuration == configuration)
                #expect(_minVersion == minVersion)
                #expect(_version == version)
                #expect(_deviceName == deviceName)
                #expect(_arguments == arguments)
            }
        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test())
        given(generator)
            .load(path: .any, options: .any)
            .willReturn(graph)
        targetRunner.assertCanRunTargetStub = { _ in }
        given(buildGraphInspector)
            .workspacePath(directory: .any)
            .willReturn(workspacePath)
        given(buildGraphInspector)
            .runnableSchemes(graphTraverser: .any)
            .willReturn([runnableScheme])

        // When
        try await subject.run(
            runnable: .scheme(schemeName),
            configuration: configuration,
            device: deviceName,
            osVersion: version.description,
            arguments: arguments
        )
    }

    @Test(
        .withMockedDependencies(),
        .inTemporaryDirectory
    )
    func run_throws_beforeBuilding_if_cantRunTarget() async throws {
        // Given
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let workspacePath = temporaryDirectory.appending(component: "App.xcworkspace")
        let projectPath = try AbsolutePath(validating: "/path/to")
        let runnableScheme = Scheme.test(
            name: "App",
            runAction: .test(executable: TargetReference(projectPath: projectPath, name: "App"))
        )
        let graph = Graph.test(
            projects: [
                projectPath: .test(
                    targets: [
                        .test(name: "App", product: .app),
                    ],
                    schemes: [
                        runnableScheme,
                    ]
                ),
            ]
        )

        given(generator)
            .load(path: .any, options: .any)
            .willReturn(graph)
        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test())
        given(buildGraphInspector)
            .workspacePath(directory: .any)
            .willReturn(workspacePath)
        given(buildGraphInspector)
            .runnableSchemes(graphTraverser: .any)
            .willReturn([runnableScheme])

        targetBuilder.buildTargetStub = { _, _, _, _, _, _, _, _, _, _, _, _ in }
        targetRunner.assertCanRunTargetStub = { _ in throw TestError() }

        // Then
        await #expect(
            throws: TestError.self
        ) { try await subject.run(runnable: .scheme("App")) }
    }

    @Test
    func run_share_link_when_app_build_artifact_not_found() async throws {
        // Given
        given(getPreviewService)
            .getPreview(
                .any,
                fullHandle: .any,
                serverURL: .any
            )
            .willReturn(.test(url: .test()))

        given(remoteArtifactDownloader)
            .download(url: .any)
            .willReturn(nil)

        // When / Then
        await #expect(
            throws: RunCommandServiceError.appNotFound(
                "https://tuist.io/tuist/tuist/preview/some-id"
            )
        ) {
            try await subject.run(
                runnable: .url(URL(string: "https://tuist.io/tuist/tuist/preview/some-id")!),
                device: "iPhone 15 Pro"
            )
        }
    }

    @Test(
        .withMockedDependencies()
    )
    func run_share_link_when_version_is_invalid() async throws {
        // When / Then
        await #expect(
            throws: RunCommandServiceError.invalidVersion("invalid-version")
        ) {
            try await subject.run(
                runnable: .url(URL(string: "https://tuist.io/tuist/tuist/preview/some-id")!),
                osVersion: "invalid-version"
            )
        }
    }

    @Test(
        .withMockedDependencies(),
        .inTemporaryDirectory
    )
    func run_share_link_runs_app() async throws {
        // Given
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        given(getPreviewService)
            .getPreview(
                .any,
                fullHandle: .any,
                serverURL: .any
            )
            .willReturn(.test())

        let downloadedArchive = temporaryDirectory.appending(component: "archive")

        given(remoteArtifactDownloader)
            .download(url: .any)
            .willReturn(downloadedArchive)

        let fileUnarchiver = MockFileUnarchiving()
        given(fileArchiverFactory)
            .makeFileUnarchiver(for: .any)
            .willReturn(fileUnarchiver)

        let unarchivedPath = temporaryDirectory.appending(component: "unarchived")

        given(fileUnarchiver)
            .unzip()
            .willReturn(unarchivedPath)

        try await fileSystem.makeDirectory(at: unarchivedPath.appending(component: "App.app"))

        let appBundle: AppBundle = .test()
        given(appBundleLoader)
            .load(.any)
            .willReturn(appBundle)

        // When
        try await subject.run(
            runnable: .url(URL(string: "https://tuist.io/tuist/tuist/preview/some-id")!),
            device: "iPhone 15 Pro"
        )

        // Then
        verify(simulatorController)
            .launchApp(
                bundleId: .value(appBundle.infoPlist.bundleId),
                device: .value(.test(name: "iPhone 15 Pro")),
                arguments: .any
            )
            .called(1)
    }

    @Test(
        .withMockedDependencies(),
        .inTemporaryDirectory
    )
    func run_preview_with_specifier_runs_app() async throws {
        // Given
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        given(getPreviewService)
            .getPreview(
                .any,
                fullHandle: .any,
                serverURL: .any
            )
            .willReturn(.test())

        let downloadedArchive = temporaryDirectory.appending(component: "archive")

        given(remoteArtifactDownloader)
            .download(url: .any)
            .willReturn(downloadedArchive)

        let fileUnarchiver = MockFileUnarchiving()
        given(fileArchiverFactory)
            .makeFileUnarchiver(for: .any)
            .willReturn(fileUnarchiver)

        let unarchivedPath = temporaryDirectory.appending(component: "unarchived")

        given(fileUnarchiver)
            .unzip()
            .willReturn(unarchivedPath)

        try await fileSystem.makeDirectory(at: unarchivedPath)
        try await fileSystem.touch(unarchivedPath.appending(component: "App.app"))

        let appBundle: AppBundle = .test()
        given(appBundleLoader)
            .load(.any)
            .willReturn(appBundle)

        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(fullHandle: "tuist/tuist"))

        given(deviceController)
            .launchApp(bundleId: .any, device: .any)
            .willReturn()

        given(listPreviewsService)
            .listPreviews(
                displayName: .value("App"),
                specifier: .value("latest"),
                track: .value(nil),
                supportedPlatforms: .any,
                page: .value(1),
                pageSize: .value(1),
                distinctField: .any,
                fullHandle: .any,
                serverURL: .any
            )
            .willReturn(.test())

        // When
        try await subject.run(
            runnable: .specifier(displayName: "App", specifier: "latest"),
            device: "iPhone 15 Pro"
        )

        // Then
        verify(simulatorController)
            .launchApp(
                bundleId: .value(appBundle.infoPlist.bundleId),
                device: .value(.test(name: "iPhone 15 Pro")),
                arguments: .any
            )
            .called(1)
    }

    @Test
    func run_preview_with_specifier_when_full_handle_is_missing() async throws {
        // Given
        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(fullHandle: nil))

        // When / Then
        await #expect(
            throws: RunCommandServiceError.missingFullHandle(
                displayName: "App", specifier: "latest"
            )
        ) {
            try await subject.run(runnable: .specifier(displayName: "App", specifier: "latest"))
        }
    }

    func test_run_preview_with_specifier_when_preview_is_not_found() async throws {
        // Given
        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(fullHandle: "tuist/tuist"))

        given(listPreviewsService)
            .listPreviews(
                displayName: .value("App"),
                specifier: .value("latest"),
                track: .value(nil),
                supportedPlatforms: .any,
                page: .value(1),
                pageSize: .value(1),
                distinctField: .any,
                fullHandle: .any,
                serverURL: .any
            )
            .willReturn(.test(previews: []))

        // When / Then
        await #expect(
            throws: RunCommandServiceError.previewNotFound(displayName: "App", specifier: "latest")
        ) {
            try await subject.run(runnable: .specifier(displayName: "app", specifier: "latest"))
        }
    }

    @Test(
        .withMockedDependencies(),
        .inTemporaryDirectory
    )
    func run_share_link_runs_ipa() async throws {
        // Given
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        given(getPreviewService)
            .getPreview(
                .any,
                fullHandle: .any,
                serverURL: .any
            )
            .willReturn(.test())

        let downloadedArchive = temporaryDirectory.appending(component: "archive")

        given(remoteArtifactDownloader)
            .download(url: .any)
            .willReturn(downloadedArchive)

        let fileUnarchiver = MockFileUnarchiving()
        given(fileArchiverFactory)
            .makeFileUnarchiver(for: .any)
            .willReturn(fileUnarchiver)

        let unarchivedPath = temporaryDirectory.appending(component: "unarchived")

        given(fileUnarchiver)
            .unzip()
            .willReturn(unarchivedPath)

        try await fileSystem.makeDirectory(at: unarchivedPath)
        // The `.app` bundle is nested in an `Payload` directory in the `.ipa` archive
        try await fileSystem.makeDirectory(
            at: unarchivedPath.appending(components: "Payload", "App.app")
        )

        let appBundle: AppBundle = .test()
        given(appBundleLoader)
            .load(.any)
            .willReturn(appBundle)

        // When
        try await subject.run(
            runnable: .url(URL(string: "https://tuist.io/tuist/tuist/preview/some-id")!),
            device: "My iPhone"
        )

        // Then
        verify(deviceController)
            .launchApp(
                bundleId: .value(appBundle.infoPlist.bundleId),
                device: .value(.test(name: "My iPhone"))
            )
            .called(1)
    }

    @Test(
        .withMockedDependencies(),
        .inTemporaryDirectory,
        arguments: [false, true]
    )
    func run_preview_link_android_app(rawAPK: Bool) async throws {
        // Given
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let androidDevice = AndroidDevice(id: "emulator-5554", name: "Pixel_6", type: .emulator)
        var futureBuild = Components.Schemas.AppBuild.test(supportedPlatforms: [.macos, .android, .ios_simulator])
        futureBuild._type = "future_format"
        futureBuild.url = "https://tuist.dev/future-format.zip"
        let apkURL = URL(string: "https://tuist.dev/app.apk")!

        given(getPreviewService)
            .getPreview(
                .any,
                fullHandle: .any,
                serverURL: .any
            )
            .willReturn(.test(
                builds: [futureBuild, .test(
                    supportedPlatforms: [.android],
                    type: .apk,
                    url: apkURL
                )],
                bundleIdentifier: "com.example.app",
                supportedPlatforms: [.android, .ios_simulator]
            ))

        given(adbController)
            .findAvailableDevices()
            .willReturn([androidDevice])

        let downloadedArchive = temporaryDirectory.appending(component: "archive")
        let apkBytes = Data("signed APK payload".utf8)
        try apkBytes.write(to: URL(fileURLWithPath: downloadedArchive.pathString))
        given(remoteArtifactDownloader)
            .download(url: .value(apkURL))
            .willReturn(downloadedArchive)

        let fileUnarchiver = MockFileUnarchiving()
        given(fileArchiverFactory)
            .makeFileUnarchiver(for: .any)
            .willReturn(fileUnarchiver)

        let unarchivedPath = temporaryDirectory.appending(component: "unarchived")
        given(fileUnarchiver)
            .unzip()
            .willReturn(unarchivedPath)

        try await fileSystem.makeDirectory(at: unarchivedPath)
        let installedAPK = unarchivedPath.appending(component: rawAPK ? "application.apk" : "app.apk")
        if rawAPK {
            try await fileSystem.touch(unarchivedPath.appending(component: "AndroidManifest.xml"))
        } else {
            try apkBytes.write(to: URL(fileURLWithPath: installedAPK.pathString))
        }

        given(adbController)
            .installApp(at: .value(installedAPK), device: .value(androidDevice))
            .willProduce { path, _ in
                let installedBytes = try Data(contentsOf: URL(fileURLWithPath: path.pathString))
                #expect(installedBytes == apkBytes)
            }

        given(adbController)
            .launchApp(packageName: .value("com.example.app"), device: .value(androidDevice))
            .willReturn()

        // When
        try await subject.run(
            runnable: .url(URL(string: "https://tuist.io/tuist/tuist/preview/some-id")!),
            device: "Pixel_6"
        )

        // Then
        verify(adbController)
            .installApp(at: .value(installedAPK), device: .value(androidDevice))
            .called(1)

        verify(adbController)
            .launchApp(packageName: .value("com.example.app"), device: .value(androidDevice))
            .called(1)
        #expect(try await !fileSystem.exists(downloadedArchive))
        #expect(try await !fileSystem.exists(unarchivedPath))
    }

    @Test(.withMockedDependencies(), arguments: [false, true])
    func run_preview_link_unavailable_formats_do_not_offer_apple_destinations(futureFormat: Bool) async throws {
        var futureBuild = Components.Schemas.AppBuild.test(supportedPlatforms: [.ios_simulator])
        futureBuild._type = futureFormat ? "future_format" : "app_bundle"
        given(getPreviewService)
            .getPreview(.any, fullHandle: .any, serverURL: .any)
            .willReturn(.test(
                builds: [futureBuild, .test(supportedPlatforms: [.android], type: .apk)],
                supportedPlatforms: futureFormat ? [.ios_simulator, .android] : [.android]
            ))
        given(adbController)
            .findAvailableDevices()
            .willReturn([AndroidDevice(id: "emulator-5554", name: "Pixel_6", type: .emulator)])

        await #expect(throws: RunCommandServiceError.deviceNotFound("iPhone 15 Pro")) {
            try await subject.run(
                runnable: .url(URL(string: "https://tuist.io/tuist/tuist/preview/some-id")!),
                device: "iPhone 15 Pro"
            )
        }
    }

    @Test(
        .withMockedDependencies(),
        .inTemporaryDirectory
    )
    func run_preview_link_android_app_no_package_name() async throws {
        // Given
        given(getPreviewService)
            .getPreview(
                .any,
                fullHandle: .any,
                serverURL: .any
            )
            .willReturn(.test(
                builds: [.test(
                    supportedPlatforms: [.android],
                    type: .apk
                )],
                bundleIdentifier: nil,
                supportedPlatforms: [.android]
            ))

        let androidDevice = AndroidDevice(id: "emulator-5554", name: "Pixel_6", type: .emulator)
        given(adbController)
            .findAvailableDevices()
            .willReturn([androidDevice])

        let downloadedArchive = try AbsolutePath(validating: "/tmp/archive")
        given(remoteArtifactDownloader)
            .download(url: .any)
            .willReturn(downloadedArchive)

        let fileUnarchiver = MockFileUnarchiving()
        given(fileArchiverFactory)
            .makeFileUnarchiver(for: .any)
            .willReturn(fileUnarchiver)

        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let unarchivedPath = temporaryDirectory.appending(component: "unarchived")
        given(fileUnarchiver)
            .unzip()
            .willReturn(unarchivedPath)

        try await fileSystem.makeDirectory(at: unarchivedPath)
        try await fileSystem.touch(unarchivedPath.appending(component: "app.apk"))

        // When / Then
        await #expect(
            throws: RunCommandServiceError.missingPackageName
        ) {
            try await subject.run(
                runnable: .url(URL(string: "https://tuist.io/tuist/tuist/preview/some-id")!),
                device: "Pixel_6"
            )
        }
    }

    @Test(
        .withMockedDependencies(),
        .inTemporaryDirectory
    )
    func run_preview_link_android_app_rejects_invalid_package_name_before_downloading() async throws {
        // Given
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let androidDevice = AndroidDevice(id: "emulator-5554", name: "Pixel_6", type: .emulator)
        given(getPreviewService)
            .getPreview(.any, fullHandle: .any, serverURL: .any)
            .willReturn(.test(
                builds: [.test(supportedPlatforms: [.android], type: .apk)],
                bundleIdentifier: "com.example.app;reboot",
                supportedPlatforms: [.android]
            ))
        given(adbController).findAvailableDevices().willReturn([androidDevice])

        let downloadedArchive = temporaryDirectory.appending(component: "archive")
        try await fileSystem.touch(downloadedArchive)
        given(remoteArtifactDownloader).download(url: .any).willReturn(downloadedArchive)
        let fileUnarchiver = MockFileUnarchiving()
        given(fileArchiverFactory).makeFileUnarchiver(for: .any).willReturn(fileUnarchiver)
        let unarchivedPath = temporaryDirectory.appending(component: "unarchived")
        given(fileUnarchiver).unzip().willReturn(unarchivedPath)
        try await fileSystem.makeDirectory(at: unarchivedPath)
        try await fileSystem.touch(unarchivedPath.appending(component: "app.apk"))
        given(adbController).installApp(at: .any, device: .any).willReturn()
        given(adbController).launchApp(packageName: .any, device: .any).willReturn()

        // When / Then
        await #expect(throws: AdbControllerError.invalidPackageName("com.example.app;reboot")) {
            try await subject.run(
                runnable: .url(URL(string: "https://tuist.io/tuist/tuist/preview/some-id")!),
                device: "Pixel_6"
            )
        }
        verify(remoteArtifactDownloader).download(url: .any).called(0)
        verify(adbController).installApp(at: .any, device: .any).called(0)
    }

    @Test(
        .withMockedDependencies(),
        .inTemporaryDirectory
    )
    func run_preview_link_android_apk_not_in_archive() async throws {
        // Given
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let androidDevice = AndroidDevice(id: "emulator-5554", name: "Pixel_6", type: .emulator)

        given(getPreviewService)
            .getPreview(
                .any,
                fullHandle: .any,
                serverURL: .any
            )
            .willReturn(.test(
                builds: [.test(
                    supportedPlatforms: [.android],
                    type: .apk
                )],
                bundleIdentifier: "com.example.app",
                supportedPlatforms: [.android]
            ))

        given(adbController)
            .findAvailableDevices()
            .willReturn([androidDevice])

        let downloadedArchive = temporaryDirectory.appending(component: "archive")
        given(remoteArtifactDownloader)
            .download(url: .any)
            .willReturn(downloadedArchive)

        let fileUnarchiver = MockFileUnarchiving()
        given(fileArchiverFactory)
            .makeFileUnarchiver(for: .any)
            .willReturn(fileUnarchiver)

        let unarchivedPath = temporaryDirectory.appending(component: "unarchived-empty")
        given(fileUnarchiver)
            .unzip()
            .willReturn(unarchivedPath)

        try await fileSystem.makeDirectory(at: unarchivedPath)

        // When / Then
        await #expect(
            throws: RunCommandServiceError.apkNotFoundInArchive
        ) {
            try await subject.run(
                runnable: .url(URL(string: "https://tuist.io/tuist/tuist/preview/some-id")!),
                device: "Pixel_6"
            )
        }
    }

    @Test
    func run_preview_link_android_device_not_found() async throws {
        // Given
        given(getPreviewService)
            .getPreview(
                .any,
                fullHandle: .any,
                serverURL: .any
            )
            .willReturn(.test(
                builds: [.test(
                    supportedPlatforms: [.android],
                    type: .apk
                )],
                supportedPlatforms: [.android]
            ))

        given(adbController)
            .findAvailableDevices()
            .willReturn([
                AndroidDevice(id: "emulator-5554", name: "Pixel_6", type: .emulator),
            ])

        // When / Then
        await #expect(
            throws: RunCommandServiceError.deviceNotFound("NonExistentDevice")
        ) {
            try await subject.run(
                runnable: .url(URL(string: "https://tuist.io/tuist/tuist/preview/some-id")!),
                device: "NonExistentDevice"
            )
        }
    }

    @Test
    func run_preview_link_android_no_devices() async throws {
        // Given
        given(getPreviewService)
            .getPreview(
                .any,
                fullHandle: .any,
                serverURL: .any
            )
            .willReturn(.test(
                builds: [.test(
                    supportedPlatforms: [.android],
                    type: .apk
                )],
                supportedPlatforms: [.android]
            ))

        given(adbController)
            .findAvailableDevices()
            .willReturn([])

        // When / Then
        await #expect(
            throws: RunCommandServiceError.noDevicesFound
        ) {
            try await subject.run(
                runnable: .url(URL(string: "https://tuist.io/tuist/tuist/preview/some-id")!)
            )
        }
    }

    @Test(
        .withMockedDependencies(),
        .inTemporaryDirectory
    )
    func run_share_link_runs_with_destination_and_version() async throws {
        // Given
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        given(getPreviewService)
            .getPreview(
                .any,
                fullHandle: .any,
                serverURL: .any
            )
            .willReturn(.test(
                builds: [.test(supportedPlatforms: [.macos]), .test(supportedPlatforms: [.ios_simulator])],
                supportedPlatforms: [.macos, .ios_simulator]
            ))

        let downloadedArchive = temporaryDirectory.appending(component: "archive")

        given(remoteArtifactDownloader)
            .download(url: .any)
            .willReturn(downloadedArchive)

        let fileUnarchiver = MockFileUnarchiving()
        given(fileArchiverFactory)
            .makeFileUnarchiver(for: .any)
            .willReturn(fileUnarchiver)

        let unarchivedPath = temporaryDirectory.appending(component: "unarchived")

        given(fileUnarchiver)
            .unzip()
            .willReturn(unarchivedPath)

        try await fileSystem.makeDirectory(at: unarchivedPath.appending(component: "App.app"))

        let appBundle: AppBundle = .test()
        given(appBundleLoader)
            .load(.any)
            .willReturn(appBundle)

        given(deviceController)
            .findAvailableDevices()
            .willReturn([])

        // When
        try await subject.run(
            runnable: .url(URL(string: "https://tuist.io/tuist/tuist/preview/some-id")!),
            osVersion: "18.0",
            arguments: ["-destination", "iPhone 15 Pro"]
        )

        // Then
        verify(simulatorController)
            .launchApp(
                bundleId: .value(appBundle.infoPlist.bundleId),
                device: .value(.test(name: "iPhone 15 Pro")),
                arguments: .value([])
            )
            .called(1)
    }
}

extension RunCommandService {
    fileprivate func run(
        runnable: Runnable = .scheme(Scheme.test().name),
        generate: Bool = false,
        clean: Bool = false,
        configuration: String? = nil,
        device: String? = nil,
        osVersion: String? = nil,
        rosetta: Bool = false,
        arguments: [String] = []
    ) async throws {
        try await run(
            path: nil,
            runnable: runnable,
            generate: generate,
            clean: clean,
            configuration: configuration,
            device: device,
            osVersion: osVersion,
            rosetta: rosetta,
            arguments: arguments
        )
    }
}
