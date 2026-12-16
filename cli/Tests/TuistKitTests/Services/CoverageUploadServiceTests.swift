import FileSystem
import FileSystemTesting
import Foundation
import Mockable
import Path
import TestCoverageAttribution
import Testing
import TuistCore
import TuistServer
import TuistTesting
import TuistXCResultService
import XCResultParser
@testable import TuistKit

@Suite(.coverageAttribution)
struct CoverageUploadServiceTests {
    private let xcResultService = MockXCResultServicing()
    private let settingsService = MockGetCoverageSettingsServicing()
    private let createUploadService = MockCreateCoverageUploadServicing()
    private let uploader = MockCoverageFileUploading()
    private let subject: CoverageUploadService
    private let manifest = XcodeCoverageManifest(rootDirectories: ["/repo"], partial: true, files: [])
    private let serverURL = URL(string: "https://tuist.dev")!

    init() {
        subject = CoverageUploadService(
            xcResultService: xcResultService,
            settingsService: settingsService,
            createUploadService: createUploadService,
            uploader: uploader
        )
    }

    private func stubParser(files: Int) {
        given(xcResultService)
            .parseCoverage(path: .any, manifest: .any, into: .any)
            .willProduce { _, manifest, output in
                let lines = (0 ..< files).map { index in
                    """
                    {"path":"Sources/File\(
                        index
                    ).swift","targets":["A"],"is_test":false,"covered_lines":1,"executable_lines":2,"line_numbers":[1,2],"execution_counts":[1,0],"functions":[]}
                    """
                }
                try (lines.joined(separator: "\n") + "\n").write(toFile: output.pathString, atomically: true, encoding: .utf8)
                return XcodeCoverageSummary(partial: manifest.partial, fileCount: files)
            }
    }

    @Test(.withMockedDependencies()) func sendsSmallCoverageInline() async throws {
        stubParser(files: 3)
        given(settingsService).inlineThresholdBytes(fullHandle: .any, serverURL: .any).willReturn(5_000_000)

        let prepared = try #require(await subject.prepare(
            resultBundlePath: try AbsolutePath(validating: "/run.xcresult"),
            manifest: manifest,
            fullHandle: "tuist/tuist",
            serverURL: serverURL
        ))

        #expect(prepared.coverage.tool == "xccov")
        #expect(prepared.coverage.partial == true)
        #expect(prepared.coverage.files?.map(\.path) == ["Sources/File0.swift", "Sources/File1.swift", "Sources/File2.swift"])
        #expect(prepared.coverage.storageKey == nil)
        #expect(prepared.coverage.platform == nil)
        #expect(prepared.testRunId == nil)
        verify(uploader).upload(file: .any, to: .any).called(0)
    }

    @Test(.withMockedDependencies()) func leavesOutTheFilesOutsideTheCoveragePaths() async throws {
        stubParser(files: 3)
        given(settingsService).inlineThresholdBytes(fullHandle: .any, serverURL: .any).willReturn(5_000_000)

        let prepared = try #require(await subject.prepare(
            resultBundlePath: try AbsolutePath(validating: "/run.xcresult"),
            manifest: manifest,
            fullHandle: "tuist/tuist",
            serverURL: serverURL,
            paths: ["Sources/**", "!Sources/File1.swift"]
        ))

        #expect(prepared.coverage.files?.map(\.path) == ["Sources/File0.swift", "Sources/File2.swift"])
        #expect(prepared.coverage.paths == ["Sources/**", "!Sources/File1.swift"])
    }

    @Test(.withMockedDependencies()) func recordsThePlatformTheTestsRanOn() async throws {
        stubParser(files: 1)
        given(settingsService).inlineThresholdBytes(fullHandle: .any, serverURL: .any).willReturn(5_000_000)
        let storage = RunMetadataStorage()
        await storage.update(testPlatform: .iOS)

        let prepared = try await RunMetadataStorage.$current.withValue(storage) {
            try #require(await subject.prepare(
                resultBundlePath: try AbsolutePath(validating: "/run.xcresult"),
                manifest: manifest,
                fullHandle: "tuist/tuist",
                serverURL: serverURL
            ))
        }

        #expect(prepared.coverage.platform == "ios")
    }

    @Test(.withMockedDependencies(), .inTemporaryDirectory) func tiesTheRunsExportInsteadOfReadingTheBundle() async throws {
        let bundle = try #require(FileSystem.temporaryTestDirectory).appending(component: "run.xcresult")
        try FileManager.default.createDirectory(atPath: bundle.pathString, withIntermediateDirectories: true)
        let export = bundle.appending(component: CoverageExport.fileName)
        try """
        {"path":"/repo/Sources/A.swift","targets":["A.framework"],"is_test":false,"covered_lines":1,"executable_lines":2,"line_numbers":[1,2],"execution_counts":[1,0],"functions":[]}
        {"path":"/elsewhere/B.swift","targets":[],"is_test":false,"covered_lines":1,"executable_lines":1,"line_numbers":[1],"execution_counts":[1],"functions":[]}

        """.write(toFile: export.pathString, atomically: true, encoding: .utf8)
        given(settingsService).inlineThresholdBytes(fullHandle: .any, serverURL: .any).willReturn(5_000_000)

        let prepared = try #require(await subject.prepare(
            resultBundlePath: bundle,
            manifest: XcodeCoverageManifest(
                rootDirectories: ["/repo"],
                partial: false,
                files: [XcodeCoverageSourceFile(path: "Sources/A.swift", gitBlobId: "aaa")]
            ),
            fullHandle: "tuist/tuist",
            serverURL: serverURL
        ))

        #expect(prepared.coverage.tool == "llvm-cov")
        #expect(prepared.coverage.files?.map(\.path) == ["Sources/A.swift"])
        #expect(prepared.coverage.files?.first?.gitBlobId == "aaa")
        #expect(!FileManager.default.fileExists(atPath: export.pathString))
        verify(xcResultService).parseCoverage(path: .any, manifest: .any, into: .any).called(0)
    }

    @Test(.withMockedDependencies(), .inTemporaryDirectory) func writesTheTiedCoverageAsLCOVToTheOutputPath() async throws {
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let bundle = temporaryDirectory.appending(component: "shard-1.xcresult")
        try FileManager.default.createDirectory(atPath: bundle.pathString, withIntermediateDirectories: true)
        try """
        {"path":"/repo/Sources/A.swift","targets":["A"],"is_test":false,"covered_lines":2,"executable_lines":3,"line_numbers":[1,2,3],"execution_counts":[3,0,2],"functions":[{"name":"A.run()","line_number":1,"execution_count":3,"covered_lines":1,"executable_lines":1},{"name":"A.load(_:)","line_number":2,"execution_count":0,"covered_lines":0,"executable_lines":1},{"name":"A.load(_:)","line_number":3,"execution_count":2,"covered_lines":1,"executable_lines":1}]}
        {"path":"/repo/Tests/ATests.swift","targets":["ATests"],"is_test":true,"covered_lines":1,"executable_lines":1,"line_numbers":[],"execution_counts":[],"functions":[]}

        """.write(toFile: bundle.appending(component: CoverageExport.fileName).pathString, atomically: true, encoding: .utf8)
        let outputDirectory = temporaryDirectory.appending(component: "coverage")
        let storage = RunMetadataStorage()
        await storage.update(coverageOutputPath: outputDirectory)
        given(settingsService).inlineThresholdBytes(fullHandle: .any, serverURL: .any).willReturn(5_000_000)

        _ = try await RunMetadataStorage.$current.withValue(storage) {
            try #require(await subject.prepare(
                resultBundlePath: bundle,
                manifest: XcodeCoverageManifest(
                    rootDirectories: ["/repo"],
                    partial: false,
                    files: [
                        XcodeCoverageSourceFile(path: "Sources/A.swift", gitBlobId: "aaa"),
                        XcodeCoverageSourceFile(path: "Tests/ATests.swift", gitBlobId: "bbb"),
                    ]
                ),
                fullHandle: "tuist/tuist",
                serverURL: serverURL
            ))
        }

        let lcov = try String(contentsOfFile: outputDirectory.appending(component: "shard-1.lcov").pathString, encoding: .utf8)
        #expect(lcov == """
        SF:Sources/A.swift
        FN:1,A.run()
        FNDA:3,A.run()
        FN:2,A.load(_:) (line 2)
        FNDA:0,A.load(_:) (line 2)
        FN:3,A.load(_:) (line 3)
        FNDA:2,A.load(_:) (line 3)
        FNF:3
        FNH:2
        DA:1,3
        DA:2,0
        DA:3,2
        LF:3
        LH:2
        end_of_record

        """)
    }

    @Test(.withMockedDependencies(), .inTemporaryDirectory) func sendsTheCoverageWhenItCannotBeWritten() async throws {
        stubParser(files: 1)
        let blocked = try #require(FileSystem.temporaryTestDirectory).appending(component: "not-a-directory")
        try "".write(toFile: blocked.pathString, atomically: true, encoding: .utf8)
        let storage = RunMetadataStorage()
        await storage.update(coverageOutputPath: blocked)
        given(settingsService).inlineThresholdBytes(fullHandle: .any, serverURL: .any).willReturn(5_000_000)

        let prepared = try await RunMetadataStorage.$current.withValue(storage) {
            try #require(await subject.prepare(
                resultBundlePath: try AbsolutePath(validating: "/run.xcresult"),
                manifest: manifest,
                fullHandle: "tuist/tuist",
                serverURL: serverURL
            ))
        }

        #expect(prepared.coverage.files?.count == 1)
    }

    @Test(.withMockedDependencies()) func uploadsLargeCoverageUnderTheGivenOrAFreshRunId() async throws {
        stubParser(files: 3)
        given(settingsService).inlineThresholdBytes(fullHandle: .any, serverURL: .any).willReturn(0)
        given(createUploadService)
            .createCoverageUpload(fullHandle: .value("tuist/tuist"), serverURL: .any, testRunId: .any)
            .willProduce { _, _, testRunId in
                (
                    storageKey: "tuist/tuist/runs/\(testRunId)/coverage.ndjson.deflate",
                    uploadURL: URL(string: "https://storage/put")!
                )
            }
        given(uploader).upload(file: .any, to: .value(URL(string: "https://storage/put")!)).willReturn()

        let prepared = try #require(await subject.prepare(
            resultBundlePath: try AbsolutePath(validating: "/run.xcresult"),
            manifest: manifest,
            fullHandle: "tuist/tuist",
            serverURL: serverURL
        ))

        #expect(prepared.coverage.files == nil)
        let testRunId = try #require(prepared.testRunId)
        #expect(prepared.coverage == TestRunCoverage(
            tool: "xccov",
            partial: true,
            storageKey: "tuist/tuist/runs/\(testRunId)/coverage.ndjson.deflate"
        ))
        verify(uploader).upload(file: .any, to: .any).called(1)

        let given = try #require(await subject.prepare(
            resultBundlePath: try AbsolutePath(validating: "/run.xcresult"),
            manifest: manifest,
            fullHandle: "tuist/tuist",
            serverURL: serverURL,
            testRunId: "run-1"
        ))
        #expect(given.testRunId == "run-1")
        #expect(given.coverage.storageKey == "tuist/tuist/runs/run-1/coverage.ndjson.deflate")
    }

    @Test(.withMockedDependencies()) func uploadsCoverageThatCompressesUnderTheThresholdButInflatesPastIt() async throws {
        // About 300 KB of NDJSON that DEFLATE shrinks well below 100 KB: inline, the server would
        // inflate the run's body past the limit the threshold is meant to stay under.
        stubParser(files: 2000)
        given(settingsService).inlineThresholdBytes(fullHandle: .any, serverURL: .any).willReturn(100_000)
        given(createUploadService)
            .createCoverageUpload(fullHandle: .any, serverURL: .any, testRunId: .any)
            .willReturn((
                storageKey: "tuist/tuist/runs/run-1/coverage.ndjson.deflate",
                uploadURL: URL(string: "https://storage/put")!
            ))
        given(uploader).upload(file: .any, to: .any).willReturn()

        let prepared = try #require(await subject.prepare(
            resultBundlePath: try AbsolutePath(validating: "/run.xcresult"),
            manifest: manifest,
            fullHandle: "tuist/tuist",
            serverURL: serverURL,
            testRunId: "run-1"
        ))

        #expect(prepared.coverage.files == nil)
        #expect(prepared.coverage.storageKey == "tuist/tuist/runs/run-1/coverage.ndjson.deflate")
        verify(uploader).upload(file: .any, to: .any).called(1)
    }

    @Test(.withMockedDependencies()) func fallsBackToTheDefaultThresholdAndNeverFailsTheRun() async throws {
        stubParser(files: 1)
        given(settingsService)
            .inlineThresholdBytes(fullHandle: .any, serverURL: .any)
            .willThrow(TestError("offline"))

        let prepared = try #require(await subject.prepare(
            resultBundlePath: try AbsolutePath(validating: "/run.xcresult"),
            manifest: manifest,
            fullHandle: "tuist/tuist",
            serverURL: serverURL
        ))

        #expect(prepared.coverage.files?.count == 1)
    }

    private let evidence = TestCoverageEvidence(
        paths: ["Sources/A.swift", "Sources/B.swift"],
        scopes: [
            .init(kind: .test, module: "AppTests", suite: "ATests", name: "testA()", files: [0, 1], lines: [[1, 3], [7, 7]]),
            .init(kind: .suite, module: "AppTests", suite: "ATests", name: "", files: [1]),
        ],
        status: .collected
    )

    @Test(.withMockedDependencies()) func uploadsEvidencePastTheThresholdAsNDJSONNamingFilesByPath() async throws {
        given(settingsService).inlineThresholdBytes(fullHandle: .any, serverURL: .any).willReturn(10)
        given(createUploadService)
            .createEvidenceUpload(fullHandle: .value("tuist/tuist"), serverURL: .any, testRunId: .value("run-1"))
            .willReturn((storageKey: "evidence-key", uploadURL: URL(string: "https://storage/evidence")!))
        final class Uploaded: @unchecked Sendable { var data = Data() }
        let uploaded = Uploaded()
        given(uploader).upload(file: .any, to: .value(URL(string: "https://storage/evidence")!)).willProduce { file, _ in
            uploaded.data = try Data(contentsOf: URL(fileURLWithPath: file.pathString))
        }

        let key = await subject.uploadEvidence(
            evidence, fullHandle: "tuist/tuist", serverURL: serverURL, testRunId: "run-1", budget: 50_000_000
        )

        #expect(key == "evidence-key")
        let inflated = try (uploaded.data as NSData).decompressed(using: .zlib) as Data
        #expect(String(decoding: inflated, as: UTF8.self) == """
        {"files":["Sources/A.swift","Sources/B.swift"],"kind":"test","lines":[[1,3],[7,7]],"module":"AppTests","name":"testA()","suite":"ATests"}
        {"files":["Sources/B.swift"],"kind":"suite","module":"AppTests","name":"","suite":"ATests"}

        """)
    }

    @Test(.withMockedDependencies()) func uploadsEvidenceTheBodyLimitHasNoRoomForEvenUnderTheThreshold() async throws {
        given(settingsService).inlineThresholdBytes(fullHandle: .any, serverURL: .any).willReturn(5_000_000)
        given(createUploadService)
            .createEvidenceUpload(fullHandle: .any, serverURL: .any, testRunId: .any)
            .willReturn((storageKey: "evidence-key", uploadURL: URL(string: "https://storage/evidence")!))
        given(uploader).upload(file: .any, to: .any).willReturn()

        let key = await subject.uploadEvidence(
            evidence,
            fullHandle: "tuist/tuist",
            serverURL: serverURL,
            testRunId: "run-1",
            budget: 10
        )

        #expect(key == "evidence-key")
    }

    @Test(.withMockedDependencies()) func keepsEvidenceInlineWhenSmallOrTheServerTakesNoUploads() async throws {
        given(settingsService).inlineThresholdBytes(fullHandle: .any, serverURL: .any).willReturn(5_000_000)

        let small = await subject.uploadEvidence(
            evidence, fullHandle: "tuist/tuist", serverURL: serverURL, testRunId: "run-1", budget: 50_000_000
        )
        #expect(small == nil)
        verify(createUploadService).createEvidenceUpload(fullHandle: .any, serverURL: .any, testRunId: .any).called(0)

        settingsService.reset()
        given(settingsService).inlineThresholdBytes(fullHandle: .any, serverURL: .any).willReturn(10)
        given(createUploadService)
            .createEvidenceUpload(fullHandle: .any, serverURL: .any, testRunId: .any)
            .willReturn(nil)
        let olderServer = await subject.uploadEvidence(
            evidence, fullHandle: "tuist/tuist", serverURL: serverURL, testRunId: "run-1", budget: 50_000_000
        )
        #expect(olderServer == nil)
        verify(uploader).upload(file: .any, to: .any).called(0)
    }

    @Test func deflateRoundTrips() async throws {
        let directory = try AbsolutePath(validating: NSTemporaryDirectory()).appending(component: UUID().uuidString)
        try FileManager.default.createDirectory(atPath: directory.pathString, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: directory.pathString) }
        let source = directory.appending(component: "in.ndjson")
        let destination = directory.appending(component: "out.deflate")
        let content = String(repeating: "{\"path\":\"Sources/A.swift\"}\n", count: 10000)
        try content.write(toFile: source.pathString, atomically: true, encoding: .utf8)

        try CoverageUploadService.deflate(source, to: destination)

        let compressed = try Data(contentsOf: URL(fileURLWithPath: destination.pathString))
        #expect(compressed.count < content.utf8.count / 10)
        let inflated = try (compressed as NSData).decompressed(using: .zlib) as Data
        #expect(String(decoding: inflated, as: UTF8.self) == content)
    }
}
