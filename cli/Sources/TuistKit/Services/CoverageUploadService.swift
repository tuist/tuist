import Compression
import FileSystem
import Foundation
import Mockable
import Path
import TuistAlert
import TuistCore
import TuistLogging
import TuistServer
import TuistXCResultService
import XCResultParser

/// A run's coverage, ready to send: inline with the run when small, or already in object
/// storage (under a run id the client chose, or the caller's) when large.
public struct PreparedCoverage: Equatable {
    public let coverage: TestRunCoverage
    /// The run id the upload was made for; the run must be created with it.
    public let testRunId: String?

    public init(coverage: TestRunCoverage, testRunId: String?) {
        self.coverage = coverage
        self.testRunId = testRunId
    }
}

/// Ties a run's coverage to the repository and decides how it travels to the server:
/// DEFLATE-compressed, anything whose uncompressed size is within the server's inline threshold
/// goes in the run's request; anything larger is PUT to a signed URL first and the run references
/// it. Both keep memory flat in the coverage's size. The coverage is the `llvm-cov` export the
/// run wrote into its bundle (`CoverageExport`), or, without one, the bundle's `xccov` report read
/// through the streaming parser. Failures cost the run its coverage, never the run.
///
/// With a coverage output path in the run's metadata (`tuist test --coverage-output-path`), the
/// tied report is also written there as `<result bundle name>.lcov`, for teams that merge a
/// sharded run's coverage themselves.
@Mockable
public protocol CoverageUploadServicing {
    /// `testRunId` is the id the run will be created with, for an upload that must be made under
    /// it; nil lets the service choose one, which the caller then has to use. `paths` are the
    /// project's coverage paths (`CoveragePaths`): files outside them are left out, and the
    /// coverage carries them for the server to store the run under.
    func prepare(
        resultBundlePath: AbsolutePath,
        manifest: XcodeCoverageManifest,
        fullHandle: String,
        serverURL: URL,
        testRunId: String?,
        paths: [String]
    ) async -> PreparedCoverage?

    /// Uploads the run's per-test coverage evidence when its uncompressed size is past the
    /// server's inline threshold or past `budget`, what the run's body limit leaves once the
    /// coverage is in: DEFLATE-compressed NDJSON, one scope per line naming its files by path.
    /// Returns the storage key the run names, nil when the evidence stays inline (small enough,
    /// a server that predates evidence uploads, or a failed upload).
    func uploadEvidence(
        _ evidence: TestCoverageEvidence,
        fullHandle: String,
        serverURL: URL,
        testRunId: String,
        budget: Int
    ) async -> String?
}

public struct CoverageUploadService: CoverageUploadServicing {
    private let fileSystem: FileSysteming
    private let xcResultService: XCResultServicing
    private let settingsService: GetCoverageSettingsServicing
    private let createUploadService: CreateCoverageUploadServicing
    private let uploader: CoverageFileUploading

    public init(
        fileSystem: FileSysteming = FileSystem(),
        xcResultService: XCResultServicing = XCResultService(),
        settingsService: GetCoverageSettingsServicing = GetCoverageSettingsService(),
        createUploadService: CreateCoverageUploadServicing = CreateCoverageUploadService(),
        uploader: CoverageFileUploading = CoverageFileUploader()
    ) {
        self.fileSystem = fileSystem
        self.xcResultService = xcResultService
        self.settingsService = settingsService
        self.createUploadService = createUploadService
        self.uploader = uploader
    }

    static let defaultInlineThresholdBytes = 5_000_000

    public func prepare(
        resultBundlePath: AbsolutePath,
        manifest: XcodeCoverageManifest,
        fullHandle: String,
        serverURL: URL,
        testRunId: String? = nil,
        paths: [String] = []
    ) async -> PreparedCoverage? {
        do {
            return try await fileSystem.runInTemporaryDirectory(prefix: "tuist-coverage") { directory -> PreparedCoverage? in
                let ndjson = directory.appending(component: "coverage.ndjson")
                let tool: String
                let summary: XcodeCoverageSummary
                let export = resultBundlePath.appending(component: CoverageExport.fileName)
                if try await fileSystem.exists(export) {
                    tool = "llvm-cov"
                    // The export is the run's intermediate, not part of the bundle, whatever the tie does.
                    let tied = Result { try CoverageExport.tie(export: export, manifest: manifest, into: ndjson) }
                    try await fileSystem.remove(export)
                    summary = try tied.get()
                } else {
                    tool = "xccov"
                    guard let parsed = try await xcResultService.parseCoverage(
                        path: resultBundlePath,
                        manifest: manifest,
                        into: ndjson
                    ) else { return nil }
                    summary = parsed
                }
                // The server drops files outside the paths too; dropping them here saves sending them.
                try Self.scope(ndjson, to: CoveragePaths(patterns: paths), in: directory)
                await keep(ndjson, of: resultBundlePath)
                let platform = await RunMetadataStorage.current.testPlatform?.rawValue

                let deflated = directory.appending(component: "coverage.ndjson.deflate")
                try Self.deflate(ndjson, to: deflated)
                let size = try FileManager.default.attributesOfItem(atPath: deflated.pathString)[.size] as? Int ?? 0
                // The server holds an inline run to its body limit after inflating it, and coverage
                // compresses tenfold or more, so the inline decision reads the uncompressed size.
                let inflatedSize = try FileManager.default.attributesOfItem(atPath: ndjson.pathString)[.size] as? Int ?? 0

                let threshold: Int
                do {
                    threshold = try await settingsService.inlineThresholdBytes(fullHandle: fullHandle, serverURL: serverURL)
                } catch {
                    Logger.current.debug("Using the default coverage inline threshold: \(error.localizedDescription)")
                    threshold = Self.defaultInlineThresholdBytes
                }

                if inflatedSize <= threshold {
                    let files = try XcodeCoverageParser.readFiles(at: ndjson).sorted { $0.path < $1.path }
                    return PreparedCoverage(
                        coverage: TestRunCoverage(
                            tool: tool,
                            partial: summary.partial,
                            files: files,
                            platform: platform,
                            paths: paths
                        ),
                        testRunId: testRunId
                    )
                }

                let testRunId = testRunId ?? UUID().uuidString.lowercased()
                let upload = try await createUploadService.createCoverageUpload(
                    fullHandle: fullHandle,
                    serverURL: serverURL,
                    testRunId: testRunId
                )
                try await uploader.upload(file: deflated, to: upload.uploadURL)
                Logger.current.debug("Uploaded \(size) bytes of coverage for \(summary.fileCount) files as \(upload.storageKey)")
                return PreparedCoverage(
                    coverage: TestRunCoverage(
                        tool: tool,
                        partial: summary.partial,
                        storageKey: upload.storageKey,
                        platform: platform,
                        paths: paths
                    ),
                    testRunId: testRunId
                )
            }
        } catch {
            AlertController.current.warning(
                .alert("Failed to send the code coverage of \(resultBundlePath.pathString): \(error.localizedDescription)")
            )
            return nil
        }
    }

    public func uploadEvidence(
        _ evidence: TestCoverageEvidence,
        fullHandle: String,
        serverURL: URL,
        testRunId: String,
        budget: Int
    ) async -> String? {
        guard !evidence.scopes.isEmpty else { return nil }
        do {
            return try await fileSystem.runInTemporaryDirectory(prefix: "tuist-coverage-evidence") { directory -> String? in
                let ndjson = directory.appending(component: "coverage_evidence.ndjson")
                let size = try Self.writeEvidence(evidence, to: ndjson)
                let threshold = await (try? settingsService.inlineThresholdBytes(fullHandle: fullHandle, serverURL: serverURL))
                    ?? Self.defaultInlineThresholdBytes
                guard size > min(threshold, budget) else { return nil }
                guard let upload = try await createUploadService.createEvidenceUpload(
                    fullHandle: fullHandle,
                    serverURL: serverURL,
                    testRunId: testRunId
                ) else { return nil }
                let deflated = directory.appending(component: "coverage_evidence.ndjson.deflate")
                try Self.deflate(ndjson, to: deflated)
                try await uploader.upload(file: deflated, to: upload.uploadURL)
                Logger.current.debug(
                    "Uploaded the coverage evidence of \(evidence.scopes.count) scopes (\(size) bytes) as \(upload.storageKey)"
                )
                return upload.storageKey
            }
        } catch {
            AlertController.current.warning(
                .alert("Failed to upload the run's coverage evidence, so it's sent with the run: \(error.localizedDescription)")
            )
            return nil
        }
    }

    /// The evidence as the server reads an upload: one scope per line, its `files` the paths.
    /// Returns the bytes written.
    static func writeEvidence(_ evidence: TestCoverageEvidence, to path: AbsolutePath) throws -> Int {
        struct Line: Encodable {
            let kind: String
            let module: String
            let suite: String
            let name: String
            let files: [String]
            let lines: [[Int]]?
            let evidence: String?
        }
        guard FileManager.default.createFile(atPath: path.pathString, contents: nil) else {
            throw CoverageUploadError.cannotWrite(path)
        }
        let output = try FileHandle(forWritingTo: URL(fileURLWithPath: path.pathString))
        defer { try? output.close() }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var size = 0
        for scope in evidence.scopes {
            try autoreleasepool {
                let line = Line(
                    kind: scope.kind.rawValue,
                    module: scope.module,
                    suite: scope.suite,
                    name: scope.name,
                    files: scope.files.compactMap { $0 < evidence.paths.count ? evidence.paths[$0] : nil },
                    lines: scope.lines,
                    evidence: scope.evidence?.rawValue
                )
                let data = try encoder.encode(line) + Data([UInt8(ascii: "\n")])
                size += data.count
                try output.write(contentsOf: data)
            }
        }
        return size
    }

    private func keep(_ ndjson: AbsolutePath, of resultBundlePath: AbsolutePath) async {
        guard let directory = await RunMetadataStorage.current.coverageOutputPath else { return }
        do {
            if !(try await fileSystem.exists(directory)) { try await fileSystem.makeDirectory(at: directory) }
            let destination = directory.appending(component: "\(resultBundlePath.basenameWithoutExt).lcov")
            try Self.writeLCOV(from: ndjson, to: destination)
            Logger.current.debug("Wrote the code coverage of \(resultBundlePath.pathString) to \(destination.pathString)")
        } catch {
            AlertController.current.warning(
                .alert(
                    "Failed to write the code coverage of \(resultBundlePath.pathString) to \(directory.pathString): \(error.localizedDescription)"
                )
            )
        }
    }

    /// Rewrites a tied report with only the files inside `paths`, unchanged when there are none.
    static func scope(_ ndjson: AbsolutePath, to paths: CoveragePaths, in directory: AbsolutePath) throws {
        guard !paths.isEmpty else { return }
        struct File: Decodable { let path: String }
        let matcher = CoveragePaths.Matcher(paths.patterns)
        let scoped = directory.appending(component: "coverage.scoped.ndjson")
        guard FileManager.default.createFile(atPath: scoped.pathString, contents: nil) else {
            throw CoverageUploadError.cannotWrite(scoped)
        }
        let output = try FileHandle(forWritingTo: URL(fileURLWithPath: scoped.pathString))
        let decoder = JSONDecoder()
        try CoverageExport.forEachLine(of: ndjson) { line in
            guard !line.isEmpty else { return }
            try autoreleasepool {
                let data = Data(line.utf8)
                guard matcher.contains(try decoder.decode(File.self, from: data).path) else { return }
                try output.write(contentsOf: data + Data([UInt8(ascii: "\n")]))
            }
        }
        try output.close()
        try FileManager.default.removeItem(atPath: ndjson.pathString)
        try FileManager.default.moveItem(atPath: scoped.pathString, toPath: ndjson.pathString)
    }

    /// The product files of a tied report as LCOV sections, with repository-relative paths. Test
    /// files carry no lines in the report, so they are left out.
    static func writeLCOV(from ndjson: AbsolutePath, to destination: AbsolutePath) throws {
        guard FileManager.default.createFile(atPath: destination.pathString, contents: nil) else {
            throw CoverageUploadError.cannotWrite(destination)
        }
        let output = try FileHandle(forWritingTo: URL(fileURLWithPath: destination.pathString))
        defer { try? output.close() }
        let decoder = JSONDecoder()
        try CoverageExport.forEachLine(of: ndjson) { line in
            guard !line.isEmpty else { return }
            try autoreleasepool {
                let file = try decoder.decode(XcodeCoverageFile.self, from: Data(line.utf8))
                guard !file.isTest else { return }
                // LCOV keys a function by name, and overloads demangle to the same one.
                let overloaded = Set(Dictionary(grouping: file.functions, by: \.name).filter { $0.value.count > 1 }.keys)
                var section = "SF:\(file.path)\n"
                for function in file.functions {
                    let name = overloaded.contains(function.name)
                        ? "\(function.name) (line \(function.lineNumber))"
                        : function.name
                    section += "FN:\(function.lineNumber),\(name)\n"
                    section += "FNDA:\(function.executionCount),\(name)\n"
                }
                section += "FNF:\(file.functions.count)\n"
                section += "FNH:\(file.functions.filter { $0.executionCount > 0 }.count)\n"
                for (number, count) in zip(file.lineNumbers, file.executionCounts) {
                    section += "DA:\(number),\(count)\n"
                }
                section += "LF:\(file.lineNumbers.count)\n"
                section += "LH:\(file.executionCounts.filter { $0 > 0 }.count)\n"
                section += "end_of_record\n"
                try output.write(contentsOf: Data(section.utf8))
            }
        }
    }

    /// Raw DEFLATE, the encoding the server inflates for inline bodies and uploads alike,
    /// streamed through the Compression framework so the file never sits in memory whole.
    static func deflate(_ source: AbsolutePath, to destination: AbsolutePath) throws {
        let input = try FileHandle(forReadingFrom: URL(fileURLWithPath: source.pathString))
        defer { try? input.close() }
        guard FileManager.default.createFile(atPath: destination.pathString, contents: nil) else {
            throw CoverageUploadError.cannotWrite(destination)
        }
        let output = try FileHandle(forWritingTo: URL(fileURLWithPath: destination.pathString))
        defer { try? output.close() }

        let filter = try OutputFilter(.compress, using: .zlib) { data in
            if let data { try output.write(contentsOf: data) }
        }
        while true {
            let chunk = try autoreleasepool { try input.read(upToCount: 1 << 20).map { Data($0) } }
            guard let chunk, !chunk.isEmpty else { break }
            try filter.write(chunk)
        }
        try filter.finalize()
    }
}

enum CoverageUploadError: LocalizedError {
    case cannotWrite(AbsolutePath)

    var errorDescription: String? {
        switch self {
        case let .cannotWrite(path): "Could not write the coverage to \(path.pathString)"
        }
    }
}
