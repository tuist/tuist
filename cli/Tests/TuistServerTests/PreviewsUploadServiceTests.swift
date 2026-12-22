import CryptoKit
import FileSystem
import FileSystemTesting
import Foundation
import Mockable
import Path
import Testing
import TuistAndroid
import TuistCore
import TuistProcess
import TuistServer
import TuistSupport
import TuistTesting

import TestCoverageAttribution
@testable import TuistServer

@Suite(.coverageAttribution)
struct PreviewsUploadServiceTests {
    private let subject: PreviewsUploadService

    private let fileSystem = FileSystem()
    private let fileArchiver = MockFileArchiving()
    private let fileUnarchiver = MockFileUnarchiving()
    private let multipartUploadStartPreviewsService = MockMultipartUploadStartPreviewsServicing()
    private let multipartUploadGenerateURLPreviewsService =
        MockMultipartUploadGenerateURLPreviewsServicing()
    private let multipartUploadArtifactService = MockMultipartUploadArtifactServicing()
    private let multipartUploadCompletePreviewsService =
        MockMultipartUploadCompletePreviewsServicing()
    private let uploadPreviewIconService = MockUploadPreviewIconServicing()
    private let commandRunner = MockCommandRunning()
    private let precompiledMetadataProvider = MockPrecompiledMetadataProvider()

    private let serverURL: URL = .test()
    private let shareURL: URL = .test()

    init() {
        let fileArchiverFactory = MockFileArchivingFactorying()

        subject = PreviewsUploadService(
            fileSystem: fileSystem,
            fileArchiver: fileArchiverFactory,
            multipartUploadStartPreviewsService: multipartUploadStartPreviewsService,
            multipartUploadGenerateURLPreviewsService: multipartUploadGenerateURLPreviewsService,
            multipartUploadArtifactService: multipartUploadArtifactService,
            multipartUploadCompletePreviewsService: multipartUploadCompletePreviewsService,
            uploadPreviewIconService: uploadPreviewIconService,
            commandRunner: commandRunner,
            precompiledMetadataProvider: precompiledMetadataProvider
        )

        given(fileArchiverFactory)
            .makeFileArchiver(for: .any)
            .willReturn(fileArchiver)

        given(fileArchiverFactory)
            .makeFileUnarchiver(for: .any)
            .willReturn(fileUnarchiver)

        given(multipartUploadCompletePreviewsService)
            .completePreviewUpload(
                .value("app-build-id"),
                uploadId: .value("upload-id"),
                parts: .matching { parts in
                    parts.map(\.etag) == ["etag"] && parts.map(\.partNumber) == [1]
                },
                fullHandle: .value("tuist/tuist"),
                serverURL: .value(serverURL)
            )
            .willReturn(.test(url: shareURL))

        given(multipartUploadGenerateURLPreviewsService)
            .uploadPreview(
                .value("app-build-id"),
                partNumber: .value(1),
                uploadId: .value("upload-id"),
                fullHandle: .value("tuist/tuist"),
                serverURL: .value(serverURL),
                contentLength: .value(20)
            )
            .willReturn("https://tuist.dev/upload-url")

        given(multipartUploadStartPreviewsService)
            .startPreviewsMultipartUpload(
                type: .any,
                displayName: .any,
                version: .any,
                buildVersion: .any,
                bundleIdentifier: .any,
                supportedPlatforms: .any,
                supportedArchitectures: .any,
                gitBranch: .any,
                gitCommitSHA: .any,
                gitRef: .any,
                binaryId: .any,
                fullHandle: .any,
                serverURL: .any,
                track: .any,
                releaseNotes: .any
            )
            .willReturn(
                AppBuildUpload(appBuildId: "app-build-id", uploadId: "upload-id")
            )
    }

    @Test(.inTemporaryDirectory, arguments: [nil, UInt16(62), UInt16(183)])
    func uploads_a_distribution_with_its_entry_point_resources_target_and_icon(machine: UInt16?) async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let distribution = directory.appending(component: "Tool Distribution")
        let entryPoint = try RelativePath(validating: "bin/tool")
        let executable = distribution.appending(entryPoint)
        try await fileSystem.makeDirectory(at: executable.parentDirectory)
        var contents = Data("#!/bin/sh\nexit 0\n".utf8)
        if let machine {
            contents = Data(repeating: 0, count: 64)
            contents.replaceSubrange(0 ..< 6, with: [0x7F, 0x45, 0x4C, 0x46, 2, 1])
            contents[18] = UInt8(machine)
        }
        try contents.write(to: executable.url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.pathString)
        try await fileSystem.writeText("bundled resource", at: distribution.appending(component: "resource.txt"))
        try FileManager.default.createSymbolicLink(
            atPath: distribution.appending(components: "bin", "resource-link").pathString, withDestinationPath: "../resource.txt"
        )
        let archiverFactory = FileArchivingFactory()
        let subject = PreviewsUploadService(
            fileSystem: fileSystem,
            fileArchiver: archiverFactory,
            multipartUploadStartPreviewsService: multipartUploadStartPreviewsService,
            multipartUploadGenerateURLPreviewsService: multipartUploadGenerateURLPreviewsService,
            multipartUploadArtifactService: multipartUploadArtifactService,
            multipartUploadCompletePreviewsService: multipartUploadCompletePreviewsService,
            uploadPreviewIconService: uploadPreviewIconService,
            commandRunner: commandRunner,
            precompiledMetadataProvider: precompiledMetadataProvider
        )
        let uploadedArchive = directory.appending(component: "uploaded.zip")
        let icon = machine.map { _ in directory.appending(component: "icon.png") }
        given(uploadPreviewIconService)
            .uploadPreviewIcon(.any, previewId: .any, serverURL: .any, fullHandle: .any)
            .willReturn()
        given(multipartUploadArtifactService)
            .multipartUploadArtifact(artifactPath: .any, generateUploadURL: .any, updateProgress: .any)
            .willProduce { archive, _, _ in
                try FileManager.default.copyItem(at: archive.url, to: uploadedArchive.url)
                return [(etag: "etag", partNumber: 1)]
            }

        let preview = try await subject.uploadPreview(
            .executable(path: distribution, entryPoint: entryPoint, icon: icon),
            fullHandle: "tuist/tuist", serverURL: serverURL,
            gitBranch: nil, gitCommitSHA: nil, gitRef: nil, track: nil, updateProgress: { _ in }
        )
        #expect(preview.url == shareURL.absoluteString)
        verify(uploadPreviewIconService)
            .uploadPreviewIcon(
                icon.map { .value($0) } ?? .any, previewId: .value(preview.id),
                serverURL: .value(serverURL), fullHandle: .value("tuist/tuist")
            )
            .called(icon == nil ? 0 : 1)
        let architectures = machine.map { $0 == 62 ? ["x86_64"] : ["arm64"] } ?? []
        verify(multipartUploadStartPreviewsService)
            .startPreviewsMultipartUpload(
                type: .value(.executable), displayName: .value("tool"), version: .any, buildVersion: .any,
                bundleIdentifier: .any,
                supportedPlatforms: .value(machine == nil ? [.macos] : [.linux]),
                supportedArchitectures: .value(architectures),
                gitBranch: .any, gitCommitSHA: .any, gitRef: .any, binaryId: .any,
                fullHandle: .value("tuist/tuist"), serverURL: .value(serverURL), track: .any, releaseNotes: .any
            )
            .called(1)
        let unarchiver = try FileUnarchiver(path: uploadedArchive)
        let unpacked = try await unarchiver.unzipSelfContained()
        let manifest: ExecutablePreviewManifest = try await fileSystem.readJSONFile(
            at: unpacked.appending(component: ExecutablePreviewManifest.filename)
        )
        #expect(try manifest.executable == RelativePath(validating: "Tool Distribution/bin/tool"))
        let uploadedExecutable = unpacked.appending(manifest.executable)
        #expect(FileManager.default.isExecutableFile(atPath: uploadedExecutable.pathString))
        #expect(try Data(contentsOf: uploadedExecutable.url) == contents)
        let resourceLink = unpacked.appending(components: "Tool Distribution", "bin", "resource-link")
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: resourceLink.pathString) == "../resource.txt")
        #expect(try await fileSystem.readTextFile(at: resourceLink) == "bundled resource")
        try await unarchiver.delete()
    }

    @Test func upload_single_app_bundle() async throws {
        try await fileSystem.runInTemporaryDirectory(prefix: UUID().uuidString) {
            temporaryDirectory in
            // Given
            let preview = temporaryDirectory.appending(component: "App.app")
            try await fileSystem.makeDirectory(at: preview)

            given(fileArchiver)
                .zip(name: .any, compressed: .value(true))
                .willReturn(temporaryDirectory.appending(component: "App.zip"))

            precompiledMetadataProvider.uuidsStub = { _ in [UUID()] }

            var multipartUploadCapturedGenerateUploadURLCallback:
                ((MultipartUploadArtifactPart) async throws -> String)!
            given(multipartUploadArtifactService)
                .multipartUploadArtifact(
                    artifactPath: .value(temporaryDirectory.appending(component: "App.zip")),
                    generateUploadURL: .matching { callback in
                        multipartUploadCapturedGenerateUploadURLCallback = callback
                        return true
                    },
                    updateProgress: .any
                )
                .willReturn([(etag: "etag", partNumber: 1)])

            let shareURL = URL.test()

            // When
            let got = try await subject.uploadPreview(
                .appBundles([.test(path: preview)]),
                fullHandle: "tuist/tuist",
                serverURL: serverURL,
                gitBranch: nil,
                gitCommitSHA: nil,
                gitRef: nil,
                track: nil,
                updateProgress: { _ in }
            )

            // Then
            #expect(
                got == .test(
                    id: "preview-id",
                    url: shareURL
                )
            )
            let gotMultipartUploadURL = try await multipartUploadCapturedGenerateUploadURLCallback(
                MultipartUploadArtifactPart(
                    number: 1,
                    contentLength: 20
                )
            )
            #expect(
                gotMultipartUploadURL == "https://tuist.dev/upload-url"
            )
            verify(multipartUploadStartPreviewsService)
                .startPreviewsMultipartUpload(
                    type: .any,
                    displayName: .value("App"),
                    version: .any,
                    buildVersion: .any,
                    bundleIdentifier: .any,
                    supportedPlatforms: .value([.ios_simulator]),
                    supportedArchitectures: .value([]),
                    gitBranch: .any,
                    gitCommitSHA: .any,
                    gitRef: .any,
                    binaryId: .any,
                    fullHandle: .value("tuist/tuist"),
                    serverURL: .value(serverURL),
                    track: .value(nil),
                    releaseNotes: .value(nil)
                )
                .called(1)
        }
    }

    @Test func upload_multiple_app_bundles_individually() async throws {
        try await fileSystem.runInTemporaryDirectory(prefix: UUID().uuidString) {
            temporaryDirectory in
            // Given
            let preview1 = temporaryDirectory.appending(component: "App1.app")
            let preview2 = temporaryDirectory.appending(component: "App2.app")
            try await fileSystem.makeDirectory(at: preview1)
            try await fileSystem.makeDirectory(at: preview2)

            let app1ArchivePath = temporaryDirectory.appending(component: "App1.zip")
            let app2ArchivePath = temporaryDirectory.appending(component: "App2.zip")

            given(fileArchiver)
                .zip(name: .value("App1.app"), compressed: .value(true))
                .willReturn(app1ArchivePath)
            given(fileArchiver)
                .zip(name: .value("App2.app"), compressed: .value(true))
                .willReturn(app2ArchivePath)

            precompiledMetadataProvider.uuidsStub = { _ in [UUID()] }

            given(multipartUploadArtifactService)
                .multipartUploadArtifact(
                    artifactPath: .any,
                    generateUploadURL: .any,
                    updateProgress: .any
                )
                .willReturn([(etag: "etag", partNumber: 1)])

            given(multipartUploadStartPreviewsService)
                .startPreviewsMultipartUpload(
                    type: .any,
                    displayName: .any,
                    version: .any,
                    buildVersion: .any,
                    bundleIdentifier: .any,
                    supportedPlatforms: .any,
                    supportedArchitectures: .value([]),
                    gitBranch: .any,
                    gitCommitSHA: .any,
                    gitRef: .any,
                    binaryId: .any,
                    fullHandle: .any,
                    serverURL: .any,
                    track: .any,
                    releaseNotes: .any
                )
                .willReturn(AppBuildUpload(appBuildId: "app-build-id", uploadId: "upload-id"))

            given(multipartUploadCompletePreviewsService)
                .completePreviewUpload(
                    .any,
                    uploadId: .any,
                    parts: .any,
                    fullHandle: .any,
                    serverURL: .any
                )
                .willReturn(.test(id: "app-build-id", url: shareURL))

            // When
            _ = try await subject.uploadPreview(
                .appBundles([.test(path: preview1), .test(path: preview2)]),
                fullHandle: "tuist/tuist",
                serverURL: serverURL,
                gitBranch: nil,
                gitCommitSHA: nil,
                gitRef: nil,
                track: nil,
                updateProgress: { _ in }
            )

            // Then
            verify(multipartUploadStartPreviewsService)
                .startPreviewsMultipartUpload(
                    type: .any,
                    displayName: .any,
                    version: .any,
                    buildVersion: .any,
                    bundleIdentifier: .any,
                    supportedPlatforms: .any,
                    supportedArchitectures: .value([]),
                    gitBranch: .any,
                    gitCommitSHA: .any,
                    gitRef: .any,
                    binaryId: .any,
                    fullHandle: .any,
                    serverURL: .any,
                    track: .any,
                    releaseNotes: .any
                )
                .called(2)

            verify(multipartUploadArtifactService)
                .multipartUploadArtifact(
                    artifactPath: .value(app1ArchivePath),
                    generateUploadURL: .any,
                    updateProgress: .any
                )
                .called(1)

            verify(multipartUploadArtifactService)
                .multipartUploadArtifact(
                    artifactPath: .value(app2ArchivePath),
                    generateUploadURL: .any,
                    updateProgress: .any
                )
                .called(1)
        }
    }

    @Test func upload_ipa() async throws {
        try await fileSystem.runInTemporaryDirectory(prefix: UUID().uuidString) {
            temporaryDirectory in
            // Given
            let preview = temporaryDirectory.appending(component: "App.ipa")
            try await fileSystem.makeDirectory(at: preview)

            let unzippedPath = temporaryDirectory.appending(component: "unzipped")
            let appPath = unzippedPath.appending(components: ["Payload", "App.app"])
            try await fileSystem.makeDirectory(at: appPath)
            let iconPath = appPath.appending(component: "AppIcon60x60@2x.png")
            try await fileSystem.touch(iconPath)

            given(fileUnarchiver)
                .unzip()
                .willReturn(unzippedPath)

            precompiledMetadataProvider.uuidsStub = { _ in [UUID()] }

            var multipartUploadCapturedGenerateUploadURLCallback:
                ((MultipartUploadArtifactPart) async throws -> String)!
            given(multipartUploadArtifactService)
                .multipartUploadArtifact(
                    artifactPath: .any,
                    generateUploadURL: .matching { callback in
                        multipartUploadCapturedGenerateUploadURLCallback = callback
                        return true
                    },
                    updateProgress: .any
                )
                .willReturn([(etag: "etag", partNumber: 1)])

            let shareURL = URL.test()

            let icon = temporaryDirectory.appending(component: "AppIcon60x60@2x.png")
            try await fileSystem.touch(icon)

            given(uploadPreviewIconService)
                .uploadPreviewIcon(.any, previewId: .any, serverURL: .any, fullHandle: .any)
                .willReturn()

            given(commandRunner)
                .run(
                    arguments: .any,
                    environment: .any,
                    workingDirectory: .any
                )
                .willReturn(
                    .init(
                        unfolding: {
                            nil
                        }
                    )
                )

            // When
            let got = try await subject.uploadPreview(
                .ipa(
                    .test(
                        path: preview,
                        infoPlist: .test(
                            supportedPlatforms: [.device(.iOS)],
                            bundleIcons: .test(
                                primaryIcon: .test(
                                    iconFiles: [
                                        "AppIcon60x60",
                                    ]
                                )
                            )
                        )
                    )
                ),
                fullHandle: "tuist/tuist",
                serverURL: serverURL,
                gitBranch: "main",
                gitCommitSHA: "commit-sha",
                gitRef: "git-ref",
                track: nil,
                updateProgress: { _ in }
            )

            // Then
            #expect(
                got == .test(
                    id: "preview-id",
                    url: shareURL
                )
            )
            let gotMultipartUploadURL = try await multipartUploadCapturedGenerateUploadURLCallback(
                MultipartUploadArtifactPart(
                    number: 1,
                    contentLength: 20
                )
            )
            #expect(
                gotMultipartUploadURL == "https://tuist.dev/upload-url"
            )

            verify(multipartUploadStartPreviewsService)
                .startPreviewsMultipartUpload(
                    type: .value(.ipa),
                    displayName: .value("App"),
                    version: .value("1.0"),
                    buildVersion: .value("1"),
                    bundleIdentifier: .value("dev.tuist.App"),
                    supportedPlatforms: .value([.ios]),
                    supportedArchitectures: .value([]),
                    gitBranch: .value("main"),
                    gitCommitSHA: .value("commit-sha"),
                    gitRef: .value("git-ref"),
                    binaryId: .any,
                    fullHandle: .value("tuist/tuist"),
                    serverURL: .value(serverURL),
                    track: .value(nil),
                    releaseNotes: .value(nil)
                )
                .called(1)

            verify(uploadPreviewIconService)
                .uploadPreviewIcon(
                    .any,
                    previewId: .any,
                    serverURL: .any,
                    fullHandle: .any
                )
                .called(1)
        }
    }

    @Test(.inTemporaryDirectory) func upload_app_bundle_extracts_binary_id() async throws {
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)

        // Given
        let appName = "TestApp"
        let preview = temporaryDirectory.appending(component: "\(appName).app")
        try await fileSystem.makeDirectory(at: preview)

        let expectedUUID = UUID()

        given(fileArchiver)
            .zip(name: .any, compressed: .value(true))
            .willReturn(temporaryDirectory.appending(component: "\(appName).zip"))

        precompiledMetadataProvider.uuidsStub = { path in
            if path == preview.appending(component: appName) {
                return [expectedUUID]
            }
            return []
        }

        given(multipartUploadArtifactService)
            .multipartUploadArtifact(
                artifactPath: .any,
                generateUploadURL: .any,
                updateProgress: .any
            )
            .willReturn([(etag: "etag", partNumber: 1)])

        // When
        _ = try await subject.uploadPreview(
            .appBundles([.test(path: preview, infoPlist: .test(name: appName, executableName: appName))]),
            fullHandle: "tuist/tuist",
            serverURL: serverURL,
            gitBranch: nil,
            gitCommitSHA: nil,
            gitRef: nil,
            track: nil,
            updateProgress: { _ in }
        )

        // Then
        verify(multipartUploadStartPreviewsService)
            .startPreviewsMultipartUpload(
                type: .any,
                displayName: .any,
                version: .any,
                buildVersion: .any,
                bundleIdentifier: .any,
                supportedPlatforms: .any,
                supportedArchitectures: .value([]),
                gitBranch: .any,
                gitCommitSHA: .any,
                gitRef: .any,
                binaryId: .value(expectedUUID.uuidString),
                fullHandle: .any,
                serverURL: .any,
                track: .any,
                releaseNotes: .any
            )
            .called(1)
    }

    @Test(.inTemporaryDirectory) func upload_app_bundle_takes_binary_id_from_debug_dylib() async throws {
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)

        // Given
        let appName = "TestApp"
        let preview = temporaryDirectory.appending(component: "\(appName).app")
        try await fileSystem.makeDirectory(at: preview)
        let debugDylib = preview.appending(component: "\(appName).debug.dylib")
        try await fileSystem.touch(debugDylib)

        let stubUUID = UUID()
        let debugDylibUUID = UUID()

        given(fileArchiver)
            .zip(name: .any, compressed: .value(true))
            .willReturn(temporaryDirectory.appending(component: "\(appName).zip"))

        precompiledMetadataProvider.uuidsStub = { path in
            switch path {
            case preview.appending(component: appName): return [stubUUID]
            case debugDylib: return [debugDylibUUID]
            default: return []
            }
        }

        given(multipartUploadArtifactService)
            .multipartUploadArtifact(
                artifactPath: .any,
                generateUploadURL: .any,
                updateProgress: .any
            )
            .willReturn([(etag: "etag", partNumber: 1)])

        // When
        _ = try await subject.uploadPreview(
            .appBundles([.test(path: preview, infoPlist: .test(name: appName, executableName: appName))]),
            fullHandle: "tuist/tuist",
            serverURL: serverURL,
            gitBranch: nil,
            gitCommitSHA: nil,
            gitRef: nil,
            track: nil,
            updateProgress: { _ in }
        )

        // Then
        verify(multipartUploadStartPreviewsService)
            .startPreviewsMultipartUpload(
                type: .any,
                displayName: .any,
                version: .any,
                buildVersion: .any,
                bundleIdentifier: .any,
                supportedPlatforms: .any,
                supportedArchitectures: .any,
                gitBranch: .any,
                gitCommitSHA: .any,
                gitRef: .any,
                binaryId: .value(debugDylibUUID.uuidString),
                fullHandle: .any,
                serverURL: .any,
                track: .any,
                releaseNotes: .any
            )
            .called(1)
    }

    @Test(.inTemporaryDirectory) func upload_app_bundle_uses_executable_name_not_bundle_name() async throws {
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)

        // Given: CFBundleName differs from CFBundleExecutable
        let executableName = "myapp"
        let bundleName = "My App"
        let preview = temporaryDirectory.appending(component: "\(executableName).app")
        try await fileSystem.makeDirectory(at: preview)

        let expectedUUID = UUID()

        given(fileArchiver)
            .zip(name: .any, compressed: .value(true))
            .willReturn(temporaryDirectory.appending(component: "\(executableName).zip"))

        precompiledMetadataProvider.uuidsStub = { path in
            if path == preview.appending(component: executableName) {
                return [expectedUUID]
            }
            return []
        }

        given(multipartUploadArtifactService)
            .multipartUploadArtifact(
                artifactPath: .any,
                generateUploadURL: .any,
                updateProgress: .any
            )
            .willReturn([(etag: "etag", partNumber: 1)])

        // When
        _ = try await subject.uploadPreview(
            .appBundles([
                .test(
                    path: preview,
                    infoPlist: .test(name: bundleName, executableName: executableName)
                ),
            ]),
            fullHandle: "tuist/tuist",
            serverURL: serverURL,
            gitBranch: nil,
            gitCommitSHA: nil,
            gitRef: nil,
            track: nil,
            updateProgress: { _ in }
        )

        // Then
        verify(multipartUploadStartPreviewsService)
            .startPreviewsMultipartUpload(
                type: .any,
                displayName: .value(bundleName),
                version: .any,
                buildVersion: .any,
                bundleIdentifier: .any,
                supportedPlatforms: .any,
                supportedArchitectures: .value([]),
                gitBranch: .any,
                gitCommitSHA: .any,
                gitRef: .any,
                binaryId: .value(expectedUUID.uuidString),
                fullHandle: .any,
                serverURL: .any,
                track: .any,
                releaseNotes: .any
            )
            .called(1)
    }

    @Test(.inTemporaryDirectory) func upload_macos_app_bundle_extracts_binary_id_and_architecture() async throws {
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)

        // Given: macOS bundle with Contents/MacOS/ layout
        let appName = "MacApp"
        let preview = temporaryDirectory.appending(component: "\(appName).app")
        let contentsDir = preview.appending(component: "Contents")
        try await fileSystem.makeDirectory(at: contentsDir.appending(component: "MacOS"))
        try Data([0xCF, 0xFA, 0xED, 0xFE, 7, 0, 0, 1, 0, 0, 0, 0, 2, 0, 0, 0])
            .write(to: contentsDir.appending(components: "MacOS", appName).url)
        let icns = contentsDir.appending(components: "Resources", "AppIcon.icns")
        try await fileSystem.makeDirectory(at: icns.parentDirectory)
        try await fileSystem.touch(icns)

        let expectedUUID = UUID()

        given(commandRunner)
            .run(arguments: .any, environment: .any, workingDirectory: .any)
            .willProduce { arguments, _, _ in
                // Like sips, write the converted PNG to the --out path.
                if let index = arguments.firstIndex(of: "--out") {
                    FileManager.default.createFile(atPath: arguments[index + 1], contents: Data("png".utf8))
                }
                return .init(unfolding: { nil })
            }
        given(uploadPreviewIconService)
            .uploadPreviewIcon(.any, previewId: .any, serverURL: .any, fullHandle: .any)
            .willReturn()

        given(fileArchiver)
            .zip(name: .any, compressed: .value(true))
            .willReturn(temporaryDirectory.appending(component: "\(appName).zip"))

        precompiledMetadataProvider.uuidsStub = { path in
            if path == contentsDir.appending(components: "MacOS", appName) {
                return [expectedUUID]
            }
            return []
        }

        given(multipartUploadArtifactService)
            .multipartUploadArtifact(
                artifactPath: .any,
                generateUploadURL: .any,
                updateProgress: .any
            )
            .willReturn([(etag: "etag", partNumber: 1)])

        // When
        _ = try await subject.uploadPreview(
            .appBundles([.test(
                path: preview,
                infoPlist: .test(
                    name: appName,
                    executableName: appName,
                    supportedPlatforms: [.device(.macOS)],
                    iconFile: "AppIcon"
                )
            )]),
            fullHandle: "tuist/tuist",
            serverURL: serverURL,
            gitBranch: nil,
            gitCommitSHA: nil,
            gitRef: nil,
            track: nil,
            updateProgress: { _ in }
        )

        // Then
        verify(multipartUploadStartPreviewsService)
            .startPreviewsMultipartUpload(
                type: .any,
                displayName: .any,
                version: .any,
                buildVersion: .any,
                bundleIdentifier: .any,
                supportedPlatforms: .value([.macos]),
                supportedArchitectures: .value(["x86_64"]),
                gitBranch: .any,
                gitCommitSHA: .any,
                gitRef: .any,
                binaryId: .value(expectedUUID.uuidString),
                fullHandle: .any,
                serverURL: .any,
                track: .any,
                releaseNotes: .any
            )
            .called(1)
        verify(commandRunner)
            .run(
                arguments: .matching { $0.first == "/usr/bin/sips" && $0.contains(icns.pathString) },
                environment: .any,
                workingDirectory: .any
            )
            .called(1)
        verify(uploadPreviewIconService)
            .uploadPreviewIcon(
                .matching { $0.extension == "png" && !$0.pathString.hasPrefix(preview.pathString) },
                previewId: .any,
                serverURL: .any,
                fullHandle: .any
            )
            .called(1)
    }

    @Test(.inTemporaryDirectory, arguments: [true, false])
    func upload_macos_app_bundle_succeeds_without_icon_when_conversion_fails(sipsThrows: Bool) async throws {
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let appName = "MacApp"
        let preview = temporaryDirectory.appending(component: "\(appName).app")
        let contentsDir = preview.appending(component: "Contents")
        try await fileSystem.makeDirectory(at: contentsDir.appending(component: "MacOS"))
        try await fileSystem.makeDirectory(at: contentsDir.appending(component: "Resources"))
        try await fileSystem.touch(contentsDir.appending(components: "Resources", "AppIcon.icns"))
        try Data([0xCF, 0xFA, 0xED, 0xFE, 7, 0, 0, 1, 0, 0, 0, 0, 2, 0, 0, 0])
            .write(to: contentsDir.appending(components: "MacOS", appName).url)
        precompiledMetadataProvider.uuidsStub = { _ in [UUID()] }
        given(commandRunner)
            .run(arguments: .any, environment: .any, workingDirectory: .any)
            // Real sips exits 0 without writing the PNG when it cannot read the icon.
            .willReturn(.init(unfolding: {
                if sipsThrows { throw CocoaError(.fileReadCorruptFile) }
                return nil
            }))
        given(fileArchiver)
            .zip(name: .any, compressed: .value(true))
            .willReturn(temporaryDirectory.appending(component: "\(appName).zip"))
        given(multipartUploadArtifactService)
            .multipartUploadArtifact(artifactPath: .any, generateUploadURL: .any, updateProgress: .any)
            .willReturn([(etag: "etag", partNumber: 1)])

        _ = try await subject.uploadPreview(
            .appBundles([.test(
                path: preview,
                infoPlist: .test(
                    name: appName,
                    executableName: appName,
                    supportedPlatforms: [.device(.macOS)],
                    iconFile: "AppIcon"
                )
            )]),
            fullHandle: "tuist/tuist",
            serverURL: serverURL,
            gitBranch: nil,
            gitCommitSHA: nil,
            gitRef: nil,
            track: nil,
            updateProgress: { _ in }
        )

        verify(uploadPreviewIconService)
            .uploadPreviewIcon(.any, previewId: .any, serverURL: .any, fullHandle: .any)
            .called(0)
    }

    @Test(.inTemporaryDirectory) func upload_app_bundle_throws_when_uuid_not_found() async throws {
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)

        // Given
        let appName = "TestApp"
        let preview = temporaryDirectory.appending(component: "\(appName).app")
        try await fileSystem.makeDirectory(at: preview)

        given(fileArchiver)
            .zip(name: .any, compressed: .value(true))
            .willReturn(temporaryDirectory.appending(component: "\(appName).zip"))

        precompiledMetadataProvider.uuidsStub = { _ in [] }

        // When / Then
        await #expect(throws: PreviewsUploadServiceError.binaryIdNotFound(preview.appending(component: appName))) {
            try await subject.uploadPreview(
                .appBundles([.test(path: preview, infoPlist: .test(name: appName, executableName: appName))]),
                fullHandle: "tuist/tuist",
                serverURL: serverURL,
                gitBranch: nil,
                gitCommitSHA: nil,
                gitRef: nil,
                track: nil,
                updateProgress: { _ in }
            )
        }
    }

    @Test(.inTemporaryDirectory) func upload_ipa_extracts_binary_id() async throws {
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)

        // Given
        let preview = temporaryDirectory.appending(component: "App.ipa")
        try await fileSystem.makeDirectory(at: preview)

        let unzippedPath = temporaryDirectory.appending(component: "unzipped")
        let appPath = unzippedPath.appending(components: ["Payload", "App.app"])
        try await fileSystem.makeDirectory(at: appPath)

        let expectedUUID = UUID()

        given(fileUnarchiver)
            .unzip()
            .willReturn(unzippedPath)

        precompiledMetadataProvider.uuidsStub = { path in
            if path == appPath.appending(component: "App") {
                return [expectedUUID]
            }
            return []
        }

        given(multipartUploadArtifactService)
            .multipartUploadArtifact(
                artifactPath: .any,
                generateUploadURL: .any,
                updateProgress: .any
            )
            .willReturn([(etag: "etag", partNumber: 1)])

        // When
        _ = try await subject.uploadPreview(
            .ipa(.test(path: preview, infoPlist: .test(name: "App"))),
            fullHandle: "tuist/tuist",
            serverURL: serverURL,
            gitBranch: nil,
            gitCommitSHA: nil,
            gitRef: nil,
            track: nil,
            updateProgress: { _ in }
        )

        // Then
        verify(multipartUploadStartPreviewsService)
            .startPreviewsMultipartUpload(
                type: .value(.ipa),
                displayName: .any,
                version: .any,
                buildVersion: .any,
                bundleIdentifier: .any,
                supportedPlatforms: .any,
                supportedArchitectures: .value([]),
                gitBranch: .any,
                gitCommitSHA: .any,
                gitRef: .any,
                binaryId: .value(expectedUUID.uuidString),
                fullHandle: .any,
                serverURL: .any,
                track: .any,
                releaseNotes: .any
            )
            .called(1)
    }

    @Test(.inTemporaryDirectory) func upload_apk() async throws {
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)

        // Given
        let apkPath = temporaryDirectory.appending(component: "app.apk")
        let apkContent = Data("fake-apk-content".utf8)
        try apkContent.write(to: URL(fileURLWithPath: apkPath.pathString))

        let unzippedPath = temporaryDirectory.appending(component: "unzipped-apk")
        let iconPath = unzippedPath.appending(
            components: ["res", "mipmap-xxxhdpi-v4", "ic_launcher.png"]
        )
        try await fileSystem.makeDirectory(at: iconPath.parentDirectory)
        try await fileSystem.touch(iconPath)

        given(fileUnarchiver)
            .unzip()
            .willReturn(unzippedPath)

        given(uploadPreviewIconService)
            .uploadPreviewIcon(.any, previewId: .any, serverURL: .any, fullHandle: .any)
            .willReturn()

        var multipartUploadCapturedGenerateUploadURLCallback:
            ((MultipartUploadArtifactPart) async throws -> String)!
        given(multipartUploadArtifactService)
            .multipartUploadArtifact(
                artifactPath: .value(apkPath),
                generateUploadURL: .matching { callback in
                    multipartUploadCapturedGenerateUploadURLCallback = callback
                    return true
                },
                updateProgress: .any
            )
            .willReturn([(etag: "etag", partNumber: 1)])

        let metadata = APKMetadata(
            packageName: "com.example.app",
            versionName: "1.0.0",
            versionCode: "42",
            displayName: "Example App",
            iconPath: try RelativePath(validating: "res/mipmap-xxxhdpi-v4/ic_launcher.png")
        )

        // When
        let got = try await subject.uploadPreview(
            .apk(path: apkPath, metadata: metadata),
            fullHandle: "tuist/tuist",
            serverURL: serverURL,
            gitBranch: "main",
            gitCommitSHA: "abc123",
            gitRef: "refs/heads/main",
            track: "beta",
            releaseNotes: "Fix the sign-in flow",
            updateProgress: { _ in }
        )

        // Then
        #expect(
            got == .test(
                id: "preview-id",
                url: shareURL
            )
        )

        let gotMultipartUploadURL = try await multipartUploadCapturedGenerateUploadURLCallback(
            MultipartUploadArtifactPart(
                number: 1,
                contentLength: 20
            )
        )
        #expect(
            gotMultipartUploadURL == "https://tuist.dev/upload-url"
        )

        verify(multipartUploadStartPreviewsService)
            .startPreviewsMultipartUpload(
                type: .value(.apk),
                displayName: .value("Example App"),
                version: .value("1.0.0"),
                buildVersion: .value("42"),
                bundleIdentifier: .value("com.example.app"),
                supportedPlatforms: .value([.android]),
                supportedArchitectures: .value([]),
                gitBranch: .value("main"),
                gitCommitSHA: .value("abc123"),
                gitRef: .value("refs/heads/main"),
                binaryId: .any,
                fullHandle: .value("tuist/tuist"),
                serverURL: .value(serverURL),
                track: .value("beta"),
                releaseNotes: .value("Fix the sign-in flow")
            )
            .called(1)

        verify(uploadPreviewIconService)
            .uploadPreviewIcon(
                .any,
                previewId: .value("preview-id"),
                serverURL: .value(serverURL),
                fullHandle: .value("tuist/tuist")
            )
            .called(1)
    }

    @Test(.inTemporaryDirectory) func upload_apk_without_icon() async throws {
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)

        // Given
        let apkPath = temporaryDirectory.appending(component: "app.apk")
        let apkContent = Data("fake-apk-content".utf8)
        try apkContent.write(to: URL(fileURLWithPath: apkPath.pathString))

        given(multipartUploadArtifactService)
            .multipartUploadArtifact(
                artifactPath: .value(apkPath),
                generateUploadURL: .any,
                updateProgress: .any
            )
            .willReturn([(etag: "etag", partNumber: 1)])

        let metadata = APKMetadata(
            packageName: "com.example.app",
            versionName: "1.0.0",
            versionCode: "42",
            displayName: "Example App"
        )

        // When
        _ = try await subject.uploadPreview(
            .apk(path: apkPath, metadata: metadata),
            fullHandle: "tuist/tuist",
            serverURL: serverURL,
            gitBranch: "main",
            gitCommitSHA: "abc123",
            gitRef: "refs/heads/main",
            track: "beta",
            updateProgress: { _ in }
        )

        // Then
        verify(uploadPreviewIconService)
            .uploadPreviewIcon(
                .any,
                previewId: .any,
                serverURL: .any,
                fullHandle: .any
            )
            .called(0)
    }

    @Test(.inTemporaryDirectory) func upload_apk_computes_sha256_binary_id() async throws {
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)

        // Given
        let apkPath = temporaryDirectory.appending(component: "app.apk")
        let apkContent = Data("deterministic-content".utf8)
        try apkContent.write(to: URL(fileURLWithPath: apkPath.pathString))

        given(multipartUploadArtifactService)
            .multipartUploadArtifact(
                artifactPath: .any,
                generateUploadURL: .any,
                updateProgress: .any
            )
            .willReturn([(etag: "etag", partNumber: 1)])

        let metadata = APKMetadata(
            packageName: "com.example.app",
            versionName: "1.0.0",
            versionCode: "1",
            displayName: "App"
        )

        // When
        _ = try await subject.uploadPreview(
            .apk(path: apkPath, metadata: metadata),
            fullHandle: "tuist/tuist",
            serverURL: serverURL,
            gitBranch: nil,
            gitCommitSHA: nil,
            gitRef: nil,
            track: nil,
            updateProgress: { _ in }
        )

        // Then: verify binaryId is a valid SHA256 hex string (64 chars)
        verify(multipartUploadStartPreviewsService)
            .startPreviewsMultipartUpload(
                type: .value(.apk),
                displayName: .any,
                version: .any,
                buildVersion: .any,
                bundleIdentifier: .any,
                supportedPlatforms: .any,
                supportedArchitectures: .value([]),
                gitBranch: .any,
                gitCommitSHA: .any,
                gitRef: .any,
                binaryId: .matching { binaryId in
                    guard let binaryId else { return false }
                    return binaryId.count == 64 && binaryId.allSatisfy(\.isHexDigit)
                },
                fullHandle: .any,
                serverURL: .any,
                track: .any,
                releaseNotes: .any
            )
            .called(1)
    }

    @Test(.inTemporaryDirectory) func upload_ipa_throws_when_app_bundle_not_found() async throws {
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)

        // Given
        let preview = temporaryDirectory.appending(component: "App.ipa")
        try await fileSystem.makeDirectory(at: preview)

        let unzippedPath = temporaryDirectory.appending(component: "unzipped")
        try await fileSystem.makeDirectory(at: unzippedPath)

        given(fileUnarchiver)
            .unzip()
            .willReturn(unzippedPath)

        // When / Then
        await #expect(throws: PreviewsUploadServiceError.appBundleNotFound(preview)) {
            try await subject.uploadPreview(
                .ipa(.test(path: preview, infoPlist: .test(name: "App"))),
                fullHandle: "tuist/tuist",
                serverURL: serverURL,
                gitBranch: nil,
                gitCommitSHA: nil,
                gitRef: nil,
                track: nil,
                updateProgress: { _ in }
            )
        }
    }
}
