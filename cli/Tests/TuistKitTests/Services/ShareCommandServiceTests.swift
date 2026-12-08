import FileSystem
import FileSystemTesting
import Foundation
import Mockable
import Path
import SnapshotTesting
import Testing
import TuistAndroid
import TuistAutomation
import TuistConfigLoader
import TuistConstants
import TuistCore
import TuistGit
import TuistKit
import TuistNooraTesting
import TuistProcess
import TuistServer
import TuistSupport
import TuistTesting
import TuistTestSupport
import TuistXcodeBuildProducts
import XcodeGraph

import TestCoverageAttribution
@testable import TuistShareCommand

@Suite(.snapshots, .coverageAttribution)
struct ShareCommandServiceTests {
    private let subject: ShareCommandService
    private let buildProductService: MockBuildProductServicing
    private let buildGraphInspector: MockBuildGraphInspecting
    private let previewsUploadService: MockPreviewsUploadServicing
    private let configLoader: MockConfigLoading
    private let serverEnvironmentService: MockServerEnvironmentServicing
    private let appBundleTargetResolver: MockAppBundleTargetResolving
    private let appBundleLoader: MockAppBundleLoading
    private let fileUnarchiver: MockFileUnarchiving
    private let fileArchiverFactory: MockFileArchivingFactorying
    private let apkMetadataService: MockAPKMetadataServicing
    private let gitController: MockGitControlling
    private let fileSystem = FileSystem()
    private let shareURL: URL = .test()

    init() {
        buildProductService = .init()
        buildGraphInspector = .init()
        previewsUploadService = .init()
        configLoader = .init()
        serverEnvironmentService = .init()
        appBundleTargetResolver = .init()
        appBundleLoader = .init()
        fileUnarchiver = .init()
        fileArchiverFactory = MockFileArchivingFactorying()
        apkMetadataService = .init()
        gitController = .init()

        given(fileArchiverFactory)
            .makeFileUnarchiver(for: .any)
            .willReturn(fileUnarchiver)

        given(gitController)
            .gitInfo(workingDirectory: .any)
            .willReturn(GitInfo(ref: nil, branch: nil, sha: nil, remoteURLOrigin: nil))

        subject = ShareCommandService(
            fileSystem: fileSystem,
            configLoader: configLoader,
            serverEnvironmentService: serverEnvironmentService,
            previewsUploadService: previewsUploadService,
            apkMetadataService: apkMetadataService,
            fileArchiverFactory: fileArchiverFactory,
            gitController: gitController,
            buildProductService: buildProductService,
            buildGraphInspector: buildGraphInspector,
            appBundleTargetResolver: appBundleTargetResolver,
            appBundleLoader: appBundleLoader
        )

        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(fullHandle: "tuist/tuist"))

        given(serverEnvironmentService)
            .url(configServerURL: .any)
            .willReturn(Constants.URLs.production)

        given(previewsUploadService)
            .uploadPreview(
                .any,
                fullHandle: .any,
                serverURL: .any,
                gitBranch: .any,
                gitCommitSHA: .any,
                gitRef: .any,
                track: .any,
                releaseNotes: .any,
                updateProgress: .any
            )
            .willReturn(.test(url: shareURL))
    }

    @Test(.withMockedDependencies(), .inTemporaryDirectory)
    func shares_a_distribution_with_a_symlinked_entry_point_and_an_icon() async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let distribution = directory.appending(components: "releases", "v1")
        let executable = distribution.appending(components: "libexec", "main")
        try await fileSystem.makeDirectory(at: executable.parentDirectory)
        try await fileSystem.makeDirectory(at: distribution.appending(component: "bin"))
        try await fileSystem.writeText("#!/bin/sh\nexit 0\n", at: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.pathString)
        try FileManager.default.createSymbolicLink(
            atPath: distribution.appending(components: "bin", "tool").pathString,
            withDestinationPath: "../libexec/main"
        )
        let current = directory.appending(component: "current")
        try FileManager.default.createSymbolicLink(at: current.url, withDestinationURL: distribution.url)
        let resolvedDistribution = try AbsolutePath(validating: distribution.url.resolvingSymlinksInPath().path)
        let icon = directory.appending(component: "icon.png")
        try Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00]).write(to: icon.url)

        gitController.reset()
        given(gitController)
            .gitInfo(workingDirectory: .value(directory))
            .willReturn(GitInfo(
                ref: "refs/pull/123/merge", branch: "feature/cli", sha: "preview-commit", remoteURLOrigin: nil
            ))
        previewsUploadService.reset()
        given(previewsUploadService)
            .uploadPreview(
                .value(.executable(path: resolvedDistribution, entryPoint: try RelativePath(validating: "bin/tool"), icon: icon)),
                fullHandle: .value("tuist/tuist"),
                serverURL: .value(Constants.URLs.production),
                gitBranch: .value("feature/cli"),
                gitCommitSHA: .value("preview-commit"),
                gitRef: .value("refs/pull/123/merge"),
                track: .value("pr-123"),
                releaseNotes: .value("Try the CLI changes"),
                updateProgress: .any
            )
            .willReturn(.test(url: shareURL))

        try await subject.run(
            path: directory.pathString,
            apps: [current.pathString],
            configuration: nil,
            platforms: [],
            derivedDataPath: nil,
            json: false,
            track: "pr-123",
            releaseNotes: "Try the CLI changes",
            executable: "bin/tool",
            icon: "icon.png"
        )

        #expect(ui().contains(shareURL.absoluteString))
    }

    @Test(.withMockedDependencies(), .inTemporaryDirectory)
    func rejects_an_executable_icon_that_is_not_a_png() async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let executable = directory.appending(component: "tool")
        try await fileSystem.writeText("#!/bin/sh\nexit 0\n", at: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.pathString)
        let icon = directory.appending(component: "icon.svg")
        try await fileSystem.writeText("<svg/>", at: icon)

        await #expect(throws: ShareCommandServiceError.invalidIcon(icon)) {
            try await subject.run(
                path: directory.pathString,
                apps: [executable.pathString],
                configuration: nil,
                platforms: [],
                derivedDataPath: nil,
                json: false,
                track: nil,
                icon: icon.pathString
            )
        }
        verify(previewsUploadService)
            .uploadPreview(
                .any, fullHandle: .any, serverURL: .any, gitBranch: .any, gitCommitSHA: .any,
                gitRef: .any, track: .any, releaseNotes: .any, updateProgress: .any
            )
            .called(0)
    }

    @Test func share_tuist_project_when_multiple_apps_specified() async throws {
        // Given
        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(fullHandle: "tuist/tuist"))

        // When / Then
        await #expect(
            throws: ShareCommandServiceError.multipleAppsSpecified(["AppOne", "AppTwo"])
        ) {
            try await subject.run(
                path: nil,
                apps: ["AppOne", "AppTwo"],
                configuration: nil,
                platforms: [],
                derivedDataPath: nil,
                json: false,
                track: nil
            )
        }
    }

    @Test(.withMockedDependencies(), .inTemporaryDirectory)
    func share_tuist_project() async throws {
        // Given
        let projectPath = try #require(FileSystem.temporaryTestDirectory)
        let workspacePath = projectPath.appending(component: "App.xcworkspace")

        given(appBundleTargetResolver)
            .resolve(
                app: .any,
                path: .any,
                configuration: .any,
                platforms: .any,
                derivedDataPath: .any
            )
            .willReturn(ResolvedAppBundleTarget(
                app: "App",
                workspacePath: workspacePath,
                configuration: "Debug",
                platforms: [.iOS, .visionOS],
                derivedDataPath: nil
            ))

        let iosSimulatorAppPath = projectPath.appending(components: "ios-simulator", "App.app")
        let iosDeviceAppPath = projectPath.appending(components: "iphoneos", "App.app")
        let visionOSSimulatorAppPath = projectPath.appending(components: "visionos-simulator", "App.app")
        try await fileSystem.makeDirectory(at: iosSimulatorAppPath)
        try await fileSystem.makeDirectory(at: iosDeviceAppPath)
        try await fileSystem.makeDirectory(at: visionOSSimulatorAppPath)

        given(buildProductService)
            .appBundles(app: .any, projectPath: .any, derivedDataPath: .any, configuration: .any, platforms: .any)
            .willReturn([
                AppBundle.test(path: iosSimulatorAppPath, destinationType: .simulator(.iOS)),
                AppBundle.test(path: iosDeviceAppPath, destinationType: .device(.iOS)),
                AppBundle.test(path: visionOSSimulatorAppPath, destinationType: .simulator(.visionOS)),
            ])

        given(appBundleLoader)
            .load(.any)
            .willReturn(.test())

        // When
        try await subject.run(
            path: nil,
            apps: [],
            configuration: nil,
            platforms: [],
            derivedDataPath: nil,
            json: false,
            track: nil
        )

        // Then
        verify(previewsUploadService)
            .uploadPreview(
                .any,
                fullHandle: .value("tuist/tuist"),
                serverURL: .value(Constants.URLs.production),
                gitBranch: .any,
                gitCommitSHA: .any,
                gitRef: .any,
                track: .value(nil),
                releaseNotes: .value(nil),
                updateProgress: .any
            )
            .called(1)

        assertRepositorySnapshot(of: ui(), as: .lines)
    }

    @Test(.inTemporaryDirectory)
    func share_tuist_project_when_no_app_found() async throws {
        // Given
        let projectPath = try #require(FileSystem.temporaryTestDirectory)
        let workspacePath = projectPath.appending(component: "App.xcworkspace")

        given(appBundleTargetResolver)
            .resolve(
                app: .any,
                path: .any,
                configuration: .any,
                platforms: .any,
                derivedDataPath: .any
            )
            .willReturn(ResolvedAppBundleTarget(
                app: "App",
                workspacePath: workspacePath,
                configuration: "Debug",
                platforms: [.iOS],
                derivedDataPath: nil
            ))

        given(buildProductService)
            .appBundles(app: .any, projectPath: .any, derivedDataPath: .any, configuration: .any, platforms: .any)
            .willReturn([])

        given(appBundleLoader)
            .load(.any)
            .willReturn(.test())

        // When / Then
        await #expect(
            throws: AppBundleTargetResolverError.noAppsFound(app: "App", configuration: "Debug")
        ) {
            try await subject.run(
                path: nil,
                apps: [],
                configuration: nil,
                platforms: [],
                derivedDataPath: nil,
                json: false,
                track: nil
            )
        }
    }

    @Test(.withMockedDependencies(), .inTemporaryDirectory)
    func share_tuist_project_with_a_specified_app() async throws {
        // Given
        let projectPath = try #require(FileSystem.temporaryTestDirectory)
        let workspacePath = projectPath.appending(component: "App.xcworkspace")

        given(appBundleTargetResolver)
            .resolve(
                app: .value("AppTwo"),
                path: .any,
                configuration: .any,
                platforms: .any,
                derivedDataPath: .any
            )
            .willReturn(ResolvedAppBundleTarget(
                app: "AppTwo",
                workspacePath: workspacePath,
                configuration: "Debug",
                platforms: [.iOS],
                derivedDataPath: nil
            ))

        let iosSimulatorAppPath = projectPath.appending(components: "ios-simulator", "AppTwo.app")
        try await fileSystem.makeDirectory(at: iosSimulatorAppPath)

        given(buildProductService)
            .appBundles(app: .any, projectPath: .any, derivedDataPath: .any, configuration: .any, platforms: .any)
            .willReturn([
                AppBundle.test(path: iosSimulatorAppPath, destinationType: .simulator(.iOS)),
            ])

        given(appBundleLoader)
            .load(.any)
            .willReturn(
                .test(
                    infoPlist: .test(
                        version: "1.0.0",
                        bundleId: "dev.tuist.app",
                        supportedPlatforms: [.simulator(.iOS)]
                    )
                )
            )

        // When
        try await subject.run(
            path: nil,
            apps: ["AppTwo"],
            configuration: nil,
            platforms: [],
            derivedDataPath: nil,
            json: false,
            track: nil
        )

        // Then
        verify(previewsUploadService)
            .uploadPreview(
                .any,
                fullHandle: .value("tuist/tuist"),
                serverURL: .value(Constants.URLs.production),
                gitBranch: .any,
                gitCommitSHA: .any,
                gitRef: .any,
                track: .value(nil),
                releaseNotes: .value(nil),
                updateProgress: .any
            )
            .called(1)

        assertRepositorySnapshot(of: ui(), as: .lines)
    }

    @Test(.withMockedDependencies(), .inTemporaryDirectory)
    func share_tuist_project_with_a_specified_app_and_json_flag() async throws {
        // Given
        let projectPath = try #require(FileSystem.temporaryTestDirectory)
        let workspacePath = projectPath.appending(component: "App.xcworkspace")

        given(appBundleTargetResolver)
            .resolve(
                app: .any,
                path: .any,
                configuration: .any,
                platforms: .any,
                derivedDataPath: .any
            )
            .willReturn(ResolvedAppBundleTarget(
                app: "App",
                workspacePath: workspacePath,
                configuration: "Debug",
                platforms: [.iOS],
                derivedDataPath: nil
            ))

        given(appBundleLoader)
            .load(.any)
            .willReturn(.test())

        let iosSimulatorAppPath = projectPath.appending(components: "ios-simulator", "App.app")
        try await fileSystem.makeDirectory(at: iosSimulatorAppPath)

        given(buildProductService)
            .appBundles(app: .any, projectPath: .any, derivedDataPath: .any, configuration: .any, platforms: .any)
            .willReturn([
                AppBundle.test(path: iosSimulatorAppPath, destinationType: .simulator(.iOS)),
            ])

        // When
        try await subject.run(
            path: nil,
            apps: ["AppTwo"],
            configuration: nil,
            platforms: [],
            derivedDataPath: nil,
            json: true,
            track: nil
        )

        TuistTest.expectLogs(#""bundle_identifier": "dev.tuist.app""#)
        TuistTest.expectLogs(#""display_name": "App""#)
    }

    @Test(.withMockedDependencies(), .inTemporaryDirectory)
    func share_tuist_project_with_a_specified_appclip() async throws {
        // Given
        let projectPath = try #require(FileSystem.temporaryTestDirectory)
        let workspacePath = projectPath.appending(component: "App.xcworkspace")

        given(appBundleTargetResolver)
            .resolve(
                app: .value("AppClip"),
                path: .any,
                configuration: .any,
                platforms: .any,
                derivedDataPath: .any
            )
            .willReturn(ResolvedAppBundleTarget(
                app: "AppClip",
                workspacePath: workspacePath,
                configuration: "Debug",
                platforms: [.iOS],
                derivedDataPath: nil
            ))

        let iosSimulatorAppPath = projectPath.appending(components: "ios-simulator", "AppClip.app")
        try await fileSystem.makeDirectory(at: iosSimulatorAppPath)

        given(buildProductService)
            .appBundles(app: .any, projectPath: .any, derivedDataPath: .any, configuration: .any, platforms: .any)
            .willReturn([
                AppBundle.test(path: iosSimulatorAppPath, destinationType: .simulator(.iOS)),
            ])

        given(appBundleLoader)
            .load(.any)
            .willReturn(.test())

        // When
        try await subject.run(
            path: nil,
            apps: ["AppClip"],
            configuration: nil,
            platforms: [],
            derivedDataPath: nil,
            json: false,
            track: nil
        )

        // Then
        assertRepositorySnapshot(of: ui(), as: .lines)
    }

    @Test func share_xcode_app_when_no_app_specified() async throws {
        // Given
        given(appBundleTargetResolver)
            .resolve(
                app: .value(nil),
                path: .any,
                configuration: .any,
                platforms: .any,
                derivedDataPath: .any
            )
            .willThrow(AppBundleTargetResolverError.appNotSpecified)

        // When / Then
        await #expect(
            throws: AppBundleTargetResolverError.appNotSpecified
        ) {
            try await subject.run(
                path: nil,
                apps: [],
                configuration: nil,
                platforms: [],
                derivedDataPath: nil,
                json: false,
                track: nil
            )
        }
    }

    @Test func share_xcode_app_when_multiple_apps_specified() async throws {
        // Given
        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(fullHandle: "tuist/tuist"))

        // When / Then
        await #expect(
            throws: ShareCommandServiceError.multipleAppsSpecified(["AppOne", "AppTwo"])
        ) {
            try await subject.run(
                path: nil,
                apps: ["AppOne", "AppTwo"],
                configuration: nil,
                platforms: [],
                derivedDataPath: nil,
                json: false,
                track: nil
            )
        }
    }

    @Test func share_xcode_app_when_no_platforms_specified() async throws {
        // Given
        given(appBundleTargetResolver)
            .resolve(
                app: .value("App"),
                path: .any,
                configuration: .any,
                platforms: .any,
                derivedDataPath: .any
            )
            .willThrow(AppBundleTargetResolverError.platformsNotSpecified)

        // When / Then
        await #expect(
            throws: AppBundleTargetResolverError.platformsNotSpecified
        ) {
            try await subject.run(
                path: nil,
                apps: ["App"],
                configuration: nil,
                platforms: [],
                derivedDataPath: nil,
                json: false,
                track: nil
            )
        }
    }

    @Test(.inTemporaryDirectory)
    func share_xcode_app_when_no_project_or_workspace_not_found() async throws {
        // Given
        let path = try #require(FileSystem.temporaryTestDirectory)

        given(appBundleTargetResolver)
            .resolve(
                app: .value("App"),
                path: .any,
                configuration: .any,
                platforms: .any,
                derivedDataPath: .any
            )
            .willThrow(AppBundleTargetResolverError.projectOrWorkspaceNotFound(path: path.pathString))

        // When / Then
        await #expect(
            throws: AppBundleTargetResolverError.projectOrWorkspaceNotFound(path: path.pathString)
        ) {
            try await subject.run(
                path: path.pathString,
                apps: ["App"],
                configuration: nil,
                platforms: [.iOS],
                derivedDataPath: nil,
                json: false,
                track: nil
            )
        }
    }

    @Test(.withMockedDependencies(), .inTemporaryDirectory)
    func share_xcode_app() async throws {
        // Given
        let path = try #require(FileSystem.temporaryTestDirectory)
        let xcodeprojPath = path.appending(component: "App.xcodeproj")

        given(appBundleTargetResolver)
            .resolve(
                app: .value("App"),
                path: .any,
                configuration: .any,
                platforms: .any,
                derivedDataPath: .any
            )
            .willReturn(ResolvedAppBundleTarget(
                app: "App",
                workspacePath: xcodeprojPath,
                configuration: "Debug",
                platforms: [.iOS],
                derivedDataPath: nil
            ))

        let iosSimulatorAppPath = path.appending(components: "ios-simulator", "App.app")
        try await fileSystem.makeDirectory(at: iosSimulatorAppPath)

        given(buildProductService)
            .appBundles(app: .any, projectPath: .any, derivedDataPath: .any, configuration: .any, platforms: .any)
            .willReturn([
                AppBundle.test(path: iosSimulatorAppPath, destinationType: .simulator(.iOS)),
            ])

        given(appBundleLoader)
            .load(.any)
            .willReturn(.test())

        // When
        try await subject.run(
            path: path.pathString,
            apps: ["App"],
            configuration: nil,
            platforms: [.iOS],
            derivedDataPath: nil,
            json: false,
            track: nil
        )

        // Then
        verify(previewsUploadService)
            .uploadPreview(
                .any,
                fullHandle: .value("tuist/tuist"),
                serverURL: .value(Constants.URLs.production),
                gitBranch: .any,
                gitCommitSHA: .any,
                gitRef: .any,
                track: .value(nil),
                releaseNotes: .value(nil),
                updateProgress: .any
            )
            .called(1)
        assertRepositorySnapshot(of: ui(), as: .lines)
    }

    @Test(.inTemporaryDirectory)
    func share_different_apps() async throws {
        // Given
        let tempPath = try #require(FileSystem.temporaryTestDirectory)

        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(fullHandle: "tuist/tuist"))

        let appOne = tempPath.appending(component: "AppOne.app")
        let appTwo = tempPath.appending(component: "AppTwo.app")
        try await fileSystem.makeDirectory(at: appOne)
        try await fileSystem.makeDirectory(at: appTwo)

        given(appBundleLoader)
            .load(.value(appOne))
            .willReturn(.test(infoPlist: .test(name: "AppOne")))

        given(appBundleLoader)
            .load(.value(appTwo))
            .willReturn(.test(infoPlist: .test(name: "AppTwo")))

        // When / Then
        await #expect(
            throws: ShareCommandServiceError.multipleAppsSpecified(["AppOne", "AppTwo"])
        ) {
            try await subject.run(
                path: nil,
                apps: [
                    appOne.pathString,
                    appTwo.pathString,
                ],
                configuration: nil,
                platforms: [],
                derivedDataPath: nil,
                json: false,
                track: nil
            )
        }
    }

    @Test(.inTemporaryDirectory)
    func share_ipa_and_app_target_name() async throws {
        // Given
        let currentPath = try #require(FileSystem.temporaryTestDirectory)

        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(fullHandle: "tuist/tuist"))

        let ipaPath = currentPath.appending(component: "App.ipa")
        try await fileSystem.makeDirectory(at: ipaPath)

        // When / Then
        await #expect(
            throws: ShareCommandServiceError.multipleAppsSpecified([
                ipaPath.pathString,
                currentPath.appending(component: "AppTarget").pathString,
            ])
        ) {
            try await subject.run(
                path: currentPath.pathString,
                apps: [
                    ipaPath.pathString,
                    "AppTarget",
                ],
                configuration: nil,
                platforms: [],
                derivedDataPath: nil,
                json: false,
                track: nil
            )
        }
    }

    @Test(.withMockedDependencies(), .inTemporaryDirectory)
    func share_app_bundles() async throws {
        // Given
        let tempPath = try #require(FileSystem.temporaryTestDirectory)

        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(fullHandle: "tuist/tuist"))

        let iosApp = tempPath.appending(components: "iOS", "App.app")
        let visionOSApp = tempPath.appending(components: "visionOs", "App.app")
        try await fileSystem.makeDirectory(at: iosApp)
        let iosIconPath = iosApp.appending(component: "AppIcon60x60@2x.png")
        try await fileSystem.touch(iosIconPath)
        try await fileSystem.makeDirectory(at: visionOSApp)

        given(appBundleLoader)
            .load(.value(iosApp))
            .willReturn(
                .test(
                    path: iosApp,
                    infoPlist: .test(
                        name: "App",
                        bundleIcons: .test(
                            primaryIcon: .test(
                                iconFiles: [
                                    "AppIcon60x60",
                                ]
                            )
                        )
                    )
                )
            )

        given(appBundleLoader)
            .load(.value(visionOSApp))
            .willReturn(.test(infoPlist: .test(name: "App")))

        // When
        try await subject.run(
            path: nil,
            apps: [
                iosApp.pathString,
                visionOSApp.pathString,
            ],
            configuration: nil,
            platforms: [],
            derivedDataPath: nil,
            json: false,
            track: nil
        )

        // Then
        verify(previewsUploadService)
            .uploadPreview(
                .matching {
                    switch $0 {
                    case let .appBundles(appBundles):
                        return appBundles.count == 2
                    default:
                        return false
                    }
                },
                fullHandle: .value("tuist/tuist"),
                serverURL: .value(Constants.URLs.production),
                gitBranch: .any,
                gitCommitSHA: .any,
                gitRef: .any,
                track: .value(nil),
                releaseNotes: .value(nil),
                updateProgress: .any
            )
            .called(1)

        assertRepositorySnapshot(of: ui(), as: .lines)
    }

    @Test(.withMockedDependencies(), .inTemporaryDirectory)
    func share_ipa() async throws {
        // Given
        let tempPath = try #require(FileSystem.temporaryTestDirectory)

        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(fullHandle: "tuist/tuist"))

        let ipaPath = tempPath.appending(components: "App.ipa")
        try await fileSystem.touch(ipaPath)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: ipaPath.pathString)

        given(appBundleLoader)
            .load(ipa: .value(ipaPath))
            .willReturn(
                .test(
                    path: ipaPath,
                    infoPlist: .test(
                        version: "1.0.0",
                        name: "App",
                        bundleId: "dev.tuist.app",
                        bundleIcons: .test(
                            primaryIcon: .test(
                                iconFiles: [
                                    "AppIcon60x60",
                                ]
                            )
                        )
                    )
                )
            )

        // When
        try await subject.run(
            path: nil,
            apps: [
                ipaPath.pathString,
            ],
            configuration: nil,
            platforms: [],
            derivedDataPath: nil,
            json: false,
            track: nil
        )

        // Then
        verify(previewsUploadService)
            .uploadPreview(
                .matching {
                    switch $0 {
                    case .ipa:
                        return true
                    default:
                        return false
                    }
                },
                fullHandle: .value("tuist/tuist"),
                serverURL: .value(Constants.URLs.production),
                gitBranch: .any,
                gitCommitSHA: .any,
                gitRef: .any,
                track: .value(nil),
                releaseNotes: .value(nil),
                updateProgress: .any
            )
            .called(1)

        assertRepositorySnapshot(of: ui(), as: .lines)
    }

    @Test(.inTemporaryDirectory)
    func share_multiple_ipas() async throws {
        // Given
        let tempPath = try #require(FileSystem.temporaryTestDirectory)

        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(fullHandle: "tuist/tuist"))

        let ipaPath = tempPath.appending(components: "App.ipa")
        let watchOSIpaPath = tempPath.appending(component: "WatchOSApp.ipa")
        try await fileSystem.makeDirectory(at: ipaPath)
        try await fileSystem.makeDirectory(at: watchOSIpaPath)

        // When / Then
        await #expect(
            throws: ShareCommandServiceError.multipleAppsSpecified([
                ipaPath.pathString, watchOSIpaPath.pathString,
            ])
        ) {
            try await subject.run(
                path: nil,
                apps: [
                    ipaPath.pathString,
                    watchOSIpaPath.pathString,
                ],
                configuration: nil,
                platforms: [],
                derivedDataPath: nil,
                json: false,
                track: nil
            )
        }
    }

    @Test(.withMockedDependencies(), .inTemporaryDirectory)
    func share_with_track() async throws {
        // Given
        let tempPath = try #require(FileSystem.temporaryTestDirectory)

        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(fullHandle: "tuist/tuist"))

        let iosApp = tempPath.appending(components: "iOS", "App.app")
        try await fileSystem.makeDirectory(at: iosApp)

        given(appBundleLoader)
            .load(.value(iosApp))
            .willReturn(
                .test(
                    path: iosApp,
                    infoPlist: .test(name: "App")
                )
            )

        // When
        try await subject.run(
            path: nil,
            apps: [iosApp.pathString],
            configuration: nil,
            platforms: [],
            derivedDataPath: nil,
            json: false,
            track: "beta",
            releaseNotes: "Verify the sign-in fix"
        )

        // Then
        verify(previewsUploadService)
            .uploadPreview(
                .any,
                fullHandle: .value("tuist/tuist"),
                serverURL: .value(Constants.URLs.production),
                gitBranch: .any,
                gitCommitSHA: .any,
                gitRef: .any,
                track: .value("beta"),
                releaseNotes: .value("Verify the sign-in fix"),
                updateProgress: .any
            )
            .called(1)

        assertRepositorySnapshot(of: ui(), as: .lines)
    }

    @Test(.withMockedDependencies(), .inTemporaryDirectory)
    func share_ipa_with_track() async throws {
        // Given
        let tempPath = try #require(FileSystem.temporaryTestDirectory)

        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(fullHandle: "tuist/tuist"))

        let ipaPath = tempPath.appending(components: "App.ipa")
        try await fileSystem.touch(ipaPath)

        given(appBundleLoader)
            .load(ipa: .value(ipaPath))
            .willReturn(
                .test(
                    path: ipaPath,
                    infoPlist: .test(
                        version: "1.0.0",
                        name: "App",
                        bundleId: "dev.tuist.app"
                    )
                )
            )

        // When
        try await subject.run(
            path: nil,
            apps: [ipaPath.pathString],
            configuration: nil,
            platforms: [],
            derivedDataPath: nil,
            json: false,
            track: "nightly"
        )

        // Then
        verify(previewsUploadService)
            .uploadPreview(
                .matching {
                    switch $0 {
                    case .ipa:
                        return true
                    default:
                        return false
                    }
                },
                fullHandle: .value("tuist/tuist"),
                serverURL: .value(Constants.URLs.production),
                gitBranch: .any,
                gitCommitSHA: .any,
                gitRef: .any,
                track: .value("nightly"),
                releaseNotes: .value(nil),
                updateProgress: .any
            )
            .called(1)

        assertRepositorySnapshot(of: ui(), as: .lines)
    }

    @Test(.withMockedDependencies(), .inTemporaryDirectory)
    func share_apk() async throws {
        // Given
        let tempPath = try #require(FileSystem.temporaryTestDirectory)

        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(fullHandle: "tuist/tuist"))

        let apkPath = tempPath.appending(component: "app.apk")
        try await fileSystem.touch(apkPath)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: apkPath.pathString)

        let metadata = APKMetadata(
            packageName: "com.example.app",
            versionName: "1.0.0",
            versionCode: "42",
            displayName: "Example App",
            iconPath: try RelativePath(validating: "res/mipmap-xxxhdpi-v4/ic_launcher.png")
        )
        given(apkMetadataService)
            .parseMetadata(at: .value(apkPath))
            .willReturn(metadata)

        // When
        try await subject.run(
            path: nil,
            apps: [apkPath.pathString],
            configuration: nil,
            platforms: [],
            derivedDataPath: nil,
            json: false,
            track: nil
        )

        // Then
        verify(previewsUploadService)
            .uploadPreview(
                .matching {
                    switch $0 {
                    case let .apk(path, apkMetadata):
                        return path == apkPath && apkMetadata == metadata
                    default:
                        return false
                    }
                },
                fullHandle: .value("tuist/tuist"),
                serverURL: .value(Constants.URLs.production),
                gitBranch: .any,
                gitCommitSHA: .any,
                gitRef: .any,
                track: .value(nil),
                releaseNotes: .value(nil),
                updateProgress: .any
            )
            .called(1)

        assertRepositorySnapshot(of: ui(), as: .lines)
    }

    @Test(.withMockedDependencies(), .inTemporaryDirectory)
    func share_apk_with_track() async throws {
        // Given
        let tempPath = try #require(FileSystem.temporaryTestDirectory)

        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(fullHandle: "tuist/tuist"))

        let apkPath = tempPath.appending(component: "app.apk")
        try await fileSystem.touch(apkPath)

        given(apkMetadataService)
            .parseMetadata(at: .value(apkPath))
            .willReturn(
                APKMetadata(
                    packageName: "com.example.app",
                    versionName: "2.0.0",
                    versionCode: "100",
                    displayName: "My App"
                )
            )

        // When
        try await subject.run(
            path: nil,
            apps: [apkPath.pathString],
            configuration: nil,
            platforms: [],
            derivedDataPath: nil,
            json: false,
            track: "beta"
        )

        // Then
        verify(previewsUploadService)
            .uploadPreview(
                .matching {
                    if case .apk = $0 { return true }
                    return false
                },
                fullHandle: .value("tuist/tuist"),
                serverURL: .value(Constants.URLs.production),
                gitBranch: .any,
                gitCommitSHA: .any,
                gitRef: .any,
                track: .value("beta"),
                releaseNotes: .value(nil),
                updateProgress: .any
            )
            .called(1)

        assertRepositorySnapshot(of: ui(), as: .lines)
    }

    @Test(.inTemporaryDirectory)
    func share_multiple_apks() async throws {
        // Given
        let tempPath = try #require(FileSystem.temporaryTestDirectory)

        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(fullHandle: "tuist/tuist"))

        let apkPath1 = tempPath.appending(component: "app1.apk")
        let apkPath2 = tempPath.appending(component: "app2.apk")
        try await fileSystem.touch(apkPath1)
        try await fileSystem.touch(apkPath2)

        // When / Then
        await #expect(
            throws: ShareCommandServiceError.multipleAppsSpecified([
                apkPath1.pathString, apkPath2.pathString,
            ])
        ) {
            try await subject.run(
                path: nil,
                apps: [
                    apkPath1.pathString,
                    apkPath2.pathString,
                ],
                configuration: nil,
                platforms: [],
                derivedDataPath: nil,
                json: false,
                track: nil
            )
        }
    }

    @Test(.withMockedDependencies(), .inTemporaryDirectory)
    func share_apk_with_git_info() async throws {
        // Given
        let tempPath = try #require(FileSystem.temporaryTestDirectory)

        given(configLoader)
            .loadConfig(path: .any)
            .willReturn(.test(fullHandle: "tuist/tuist"))

        let apkPath = tempPath.appending(component: "app.apk")
        try await fileSystem.touch(apkPath)

        given(apkMetadataService)
            .parseMetadata(at: .value(apkPath))
            .willReturn(
                APKMetadata(
                    packageName: "com.example.app",
                    versionName: "1.0.0",
                    versionCode: "1",
                    displayName: "App",
                    iconPath: try RelativePath(validating: "res/mipmap-xxxhdpi-v4/ic_launcher.png")
                )
            )

        gitController.reset()
        given(gitController)
            .gitInfo(workingDirectory: .any)
            .willReturn(
                GitInfo(
                    ref: "refs/heads/feat/android",
                    branch: "feat/android",
                    sha: "abc123def456",
                    remoteURLOrigin: "https://github.com/tuist/tuist.git"
                )
            )

        // When
        try await subject.run(
            path: nil,
            apps: [apkPath.pathString],
            configuration: nil,
            platforms: [],
            derivedDataPath: nil,
            json: false,
            track: nil
        )

        // Then
        verify(previewsUploadService)
            .uploadPreview(
                .any,
                fullHandle: .value("tuist/tuist"),
                serverURL: .value(Constants.URLs.production),
                gitBranch: .value("feat/android"),
                gitCommitSHA: .value("abc123def456"),
                gitRef: .value("refs/heads/feat/android"),
                track: .value(nil),
                releaseNotes: .value(nil),
                updateProgress: .any
            )
            .called(1)
    }
}
