import FileSystem
import FileSystemTesting
import Foundation
import GRPCCore
import GRPCNIOTransportHTTP2
import Path
import SwiftProtobuf
import Synchronization
import TestCoverageAttribution
import Testing
import TuistCache
import TuistCore
import TuistEnvironment
import TuistEnvironmentTesting
import TuistServer
@testable import TuistCacheEE
@testable import TuistREAPI

@Suite(.coverageAttribution)
struct REAPICacheClientTests {
    @Test(.inTemporaryDirectory, .withMockedEnvironment(), arguments: ["pem", "der", "bundle"])
    func loadsCustomCertificateThroughFileSystem(format: String) async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let path = directory.appending(component: "ca")
        let data: Data
        if format == "der" {
            let base64 = Self.caPEM.components(separatedBy: .newlines).filter { !$0.hasPrefix("-----") }.joined()
            data = try #require(Data(base64Encoded: base64))
        } else {
            data = Data((format == "bundle" ? Self.caPEM + "\n" + Self.caPEM : Self.caPEM).utf8)
        }
        try data.write(to: path.url)
        let environment = try #require(Environment.mocked)
        environment.variables["TUIST_CA_CERTIFICATE"] = path.pathString
        _ = try await REAPITransport.make(
            endpoint: .init(host: "cache.example.com", explicitPort: 443, isTLS: true),
            fileSystem: FileSystem()
        )
    }

    @Test(.inTemporaryDirectory, .withMockedEnvironment(), arguments: [false, true])
    func rejectsMissingOrInvalidCertificate(invalid: Bool) async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let path = directory.appending(component: "ca")
        if invalid { try await FileSystem().writeText("not a certificate", at: path) }
        let environment = try #require(Environment.mocked)
        environment.variables["TUIST_CA_CERTIFICATE"] = path.pathString
        await #expect(throws: (any Error).self) {
            _ = try await REAPITransport.make(endpoint: .init(host: "cache.example.com", explicitPort: 443, isTLS: true))
        }
    }

    @Test func baseConfigEnablesHTTP2KeepaliveToDetectWedgedConnections() throws {
        let config = REAPITransport.baseConfig(authority: "cache.example.com:443")
        let keepalive = try #require(config.connection.keepalive)
        #expect(keepalive.time == .seconds(60))
        #expect(keepalive.timeout == .seconds(20))
        #expect(keepalive.allowWithoutCalls == false)
        #expect(config.http2.authority == "cache.example.com:443")
        #expect(config.http2.targetWindowSize == 32 * 1024 * 1024)
    }

    @Test func proxySelectionHonorsBypassAndExplicitDisable() throws {
        let endpoint = GRPCEndpoint(host: "cache.example.com", explicitPort: 443, isTLS: true)
        #expect(try REAPITransport.proxyURL(
            endpoint: endpoint,
            variables: ["HTTPS_PROXY": "http://user:pass@proxy:8080"],
            enabled: true
        )?.port == 8080)
        #expect(try REAPITransport.proxyURL(endpoint: endpoint, variables: ["https_proxy": "https://proxy:8443"], enabled: true)?
            .scheme == "https")
        #expect(try REAPITransport.proxyURL(endpoint: endpoint, variables: ["HTTPS_PROXY": "invalid"], enabled: false) == nil)
        #expect(try REAPITransport.proxyURL(
            endpoint: endpoint,
            variables: ["HTTPS_PROXY": "invalid", "NO_PROXY": ".example.com"],
            enabled: true
        ) == nil)
        #expect(throws: REAPICacheError.unsupportedProxy) {
            try REAPITransport.proxyURL(endpoint: endpoint, variables: ["HTTPS_PROXY": "socks5://proxy:1080"], enabled: true)
        }
    }

    @Test(.inTemporaryDirectory) func largerServerLimitsStillUseBoundedBatchesAndPropagateCancellation() async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let state = WireCache()
        let transport: HTTP2ServerTransport.Posix = .http2NIOPosix(
            address: .ipv4(host: "127.0.0.1", port: 0), transportSecurity: .plaintext
        )
        let server = GRPCServer(transport: transport, services: [
            WireCAS(state: state, compressReads: false), WireBytes(state: state),
            WireCapabilities(maximumBatchBytes: 2 * 1024 * 1024 * 1024),
        ])
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { try await server.serve() }
            defer { server.beginGracefulShutdown() }
            let address = try await transport.listeningAddress
            let client = try await REAPICacheClient(
                endpoint: .init(host: "127.0.0.1", explicitPort: #require(address.ipv4?.port), isTLS: false),
                accountHandle: "account", instanceName: "project"
            ) { "token" }
            try await client.validateCapabilities()
            let data = Data(repeating: 42, count: 2 * 1024 * 1024)
            let digest = REAPI.digest(data)
            let source = directory.appending(component: "source").url
            try data.write(to: source)
            try await client.uploadBlobs([digest: source])
            #expect(await state.updateCalls == 1)
            #expect(await state.streamWriteBytes == 0)
            let destination = directory.appending(component: "output").url
            let downloaded = try await client.downloadAvailableBlobs(
                [digest: destination], orderedDigests: [REAPI.digest(Data()), digest, digest], onDownloaded: { _ in }
            )
            #expect(downloaded == [digest])
            #expect(try REAPI.digest(file: destination) == digest)
            #expect(await state.readCalls == 1)
            await #expect(throws: CancellationError.self) {
                try await client.downloadAvailableBlobs([digest: destination]) { _ in throw CancellationError() }
            }
        }
    }

    /// The cache never stored the empty blob (it reports it present instead), so reading it would miss.
    @Test(.inTemporaryDirectory) func synthesizesTheEmptyBlobInsteadOfReadingIt() async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let state = WireCache()
        let transport: HTTP2ServerTransport.Posix = .http2NIOPosix(
            address: .ipv4(host: "127.0.0.1", port: 0), transportSecurity: .plaintext
        )
        let server = GRPCServer(transport: transport, services: [
            WireCAS(state: state), WireBytes(state: state), WireCapabilities(),
        ])
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { try await server.serve() }
            defer { server.beginGracefulShutdown() }
            let address = try await transport.listeningAddress
            let client = try await REAPICacheClient(
                endpoint: .init(host: "127.0.0.1", explicitPort: #require(address.ipv4?.port), isTLS: false),
                accountHandle: "account", instanceName: "project"
            ) { "token" }
            try await client.validateCapabilities()
            let batched = directory.appending(component: "batched").url
            try Data("stale".utf8).write(to: batched)
            let published = Mutex<[REAPI.Digest]>([])
            let downloaded = try await client.downloadAvailableBlobs([REAPI.emptyBlob: batched]) { digest in
                published.withLock { $0.append(digest) }
            }
            #expect(downloaded == [REAPI.emptyBlob])
            #expect(published.withLock { $0 } == [REAPI.emptyBlob])
            #expect(try Data(contentsOf: batched).isEmpty)
            let streamed = directory.appending(component: "streamed").url
            try await client.downloadBlob(REAPI.emptyBlob, to: streamed)
            #expect(try Data(contentsOf: streamed).isEmpty)
            #expect(await state.readCalls == 0)
            #expect(await state.readOffsets.isEmpty)
        }
    }

    @Test(.inTemporaryDirectory) func restoresAnOutputWithAnEmptyFileTheCacheNeverStored() async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let state = WireCache()
        let transport: HTTP2ServerTransport.Posix = .http2NIOPosix(
            address: .ipv4(host: "127.0.0.1", port: 0), transportSecurity: .plaintext
        )
        let server = GRPCServer(transport: transport, services: [
            WireActions(state: state), WireCAS(state: state, reportsEmptyBlobWithoutStoringIt: true),
            WireBytes(state: state), WireCapabilities(),
        ])
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { try await server.serve() }
            defer { server.beginGracefulShutdown() }
            let address = try await transport.listeningAddress
            let client = try await REAPICacheClient(
                endpoint: .init(host: "127.0.0.1", explicitPort: #require(address.ipv4?.port), isTLS: false),
                accountHandle: "account", instanceName: "project"
            ) { "token" }
            try await client.validateCapabilities()
            func storage(_ name: String) -> BinaryCacheStorage {
                BinaryCacheStorage(
                    selectiveTestsStorage: NoBinaryFallback(),
                    local: BinaryCacheLocalStore(directory: directory.appending(components: name, "Binaries")),
                    remote: client
                )
            }
            let bundle = directory.appending(component: "Shared.bundle")
            try await FileSystem().makeDirectory(at: bundle)
            try Data().write(to: bundle.appending(component: "empty.txt").url)
            let target = CacheStorableItem(name: "Shared", hash: "exact")
            _ = try await storage("producer").store([target: [bundle]], cacheCategory: .binaries)
            #expect(await state.blobs[REAPI.emptyBlob] == nil)

            let restored = try #require(try await storage("reader").fetch([target], cacheCategory: .binaries).values.first)
            #expect(try Data(contentsOf: restored.appending(component: "empty.txt").url).isEmpty)
        }
    }

    @Test(.inTemporaryDirectory) func streamsBlobsAndUsesStandardActionCacheRPCs() async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let state = WireCache()
        let transport: HTTP2ServerTransport.Posix = .http2NIOPosix(
            address: .ipv4(host: "127.0.0.1", port: 0),
            transportSecurity: .plaintext
        )
        let server = GRPCServer(
            transport: transport,
            services: [WireActions(state: state), WireCAS(state: state), WireBytes(state: state), WireCapabilities()]
        )
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { try await server.serve() }
            defer { server.beginGracefulShutdown() }
            let address = try await transport.listeningAddress
            let port = try #require(address.ipv4?.port)
            let client = try await REAPICacheClient(
                endpoint: .init(host: "127.0.0.1", explicitPort: port, isTLS: false),
                accountHandle: "account",
                instanceName: "project"
            ) { "token" }
            try await client.validateCapabilities()
            let storage = BinaryCacheStorage(
                selectiveTestsStorage: NoBinaryFallback(),
                local: BinaryCacheLocalStore(
                    directory: directory.appending(component: "Binaries")
                ),
                remote: client
            )
            let coldTargets = Set((0 ..< 1000).map {
                CacheStorableItem(
                    name: "Shared",
                    hash: "target-\($0)",
                    metadata: .init(binaryCacheFingerprints: ["ios-device": "sdk-\($0)"])
                )
            })
            let start = ContinuousClock.now
            #expect(try await storage.fetch(coldTargets, cacheCategory: .binaries).isEmpty)
            print("1000 targets / 2000 real gRPC misses at 50 ms simulated service latency: \(start.duration(to: .now))")
            #expect(await state.actionQueries.count == 2000)
            #expect(await state.actionQueries.values.allSatisfy { $0 == 1 })
            #expect(await state.peakActionQueries > 1)
            #expect(await state.peakActionQueries <= 100)
            var inputs: [REAPI.Digest: URL] = [:]
            for index in 0 ..< 300 {
                let file = directory.appending(component: "small-\(index)").url
                let body = Data(repeating: UInt8(index % 256), count: 1024 + index)
                try body.write(to: file)
                inputs[REAPI.digest(body)] = file
            }
            await state.failNextBatches()
            let upload = try await client.uploadAvailableBlobs(inputs)
            #expect(upload.available.count == 300)
            #expect(upload.uploaded == Set(inputs.keys))
            #expect(await state.missingQueries == 1)
            #expect(await state.updateCalls > 1)
            #expect(await state.updateCalls < 20)
            #expect(await state.largestBatch <= 32 * 1024)
            // Replacing an all-zero blob with zeros is not corruption.
            let corrupt = try REAPI.digest(file: directory.appending(component: "small-0").url)
            await state.corrupt(corrupt)
            var destinations = Dictionary(uniqueKeysWithValues: inputs.keys.map {
                ($0, directory.appending(component: "download-" + $0.hash).url)
            })
            let missing = REAPI.digest(Data("missing".utf8))
            destinations[missing] = directory.appending(component: "missing").url
            let rejected = try #require(inputs.keys.first { $0 != corrupt })
            let published = Mutex<Set<REAPI.Digest>>([])
            let downloadPaths = destinations
            let downloaded = try await client.downloadAvailableBlobs(destinations) { digest in
                #expect(try REAPI.digest(file: downloadPaths[digest]!) == digest)
                if digest == rejected { throw REAPICacheError.insufficientSpace }
                try await FileSystem().move(
                    from: AbsolutePath(validating: downloadPaths[digest]!.path),
                    to: directory.appending(component: "published-" + digest.hash)
                )
                #expect(published.withLock { $0.insert(digest).inserted })
            }
            #expect(downloaded == Set(inputs.keys).subtracting([corrupt, rejected]))
            #expect(published.withLock { $0 } == downloaded)
            #expect(await state.readCalls > 1)
            #expect(await state.readCalls < 20)
            #expect(try await !FileSystem().exists(AbsolutePath(validating: destinations[corrupt]!.path)))
            #expect(try await !FileSystem().exists(AbsolutePath(validating: destinations[missing]!.path)))
            let path = directory.appending(component: "blob").url
            let data = Data(repeating: 42, count: 2 * 1024 * 1024 + 17)
            try data.write(to: path)
            let digest = REAPI.digest(data)
            let empty = directory.appending(component: "empty").url
            try await FileSystem().touch(AbsolutePath(validating: empty.path))
            let emptyDigest = REAPI.digest(Data())
            try await client.uploadBlobs([digest: path, emptyDigest: empty])
            try await client.uploadBlobs([digest: path, emptyDigest: empty])
            #expect(await state.writes == 302)
            let output = directory.appending(component: "download").url
            let streamed = try await client.downloadAvailableBlobs([digest: output]) { completed in
                #expect(completed == digest)
                let actual = try REAPI.digest(file: output)
                #expect(actual == digest)
            }
            #expect(streamed == [digest])
            #expect(try await FileSystem().readFile(at: AbsolutePath(validating: output.path)) == data)
            #expect(try await client.actionResult(for: digest) == nil)
            #expect(try await !client.containsActionResult(for: digest))
            let result = REAPI.ActionResult.with { $0.outputFiles = [.with { $0.path = "output"; $0.digest = digest }] }
            try await client.storeActionResult(result, for: digest)
            let found = try await client.actionResult(for: digest)

            #expect(found == result)
            #expect(try await client.containsActionResult(for: digest))
            #expect(await state.lookupKinds.suffix(4) == [nil, "presence", nil, "presence"])
            await state.corrupt(digest)
            await #expect(throws: REAPICacheError.self) {
                try await client.downloadBlob(digest, to: directory.appending(component: "bad").url)
            }
            #expect(try await !FileSystem().exists(directory.appending(component: "bad")))
        }
    }

    /// A ByteStream write is only answered once its last byte arrives, so on a slow link it outlives the response
    /// timeout of proxies such as CDNs. Splicing keeps every request to the size of a batch.
    @Test(.inTemporaryDirectory) func splicesLargeBlobsFromBatchedChunksInsteadOfStreamingThem() async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let state = WireCache()
        let transport: HTTP2ServerTransport.Posix = .http2NIOPosix(
            address: .ipv4(host: "127.0.0.1", port: 0), transportSecurity: .plaintext
        )
        let server = GRPCServer(transport: transport, services: [
            WireCAS(state: state, splices: true), WireBytes(state: state),
            WireCapabilities(
                streamCompression: true, maximumBatchBytes: 2 * 1024 * 1024, splicingAverageChunkBytes: 512 * 1024
            ),
        ])
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { try await server.serve() }
            defer { server.beginGracefulShutdown() }
            let address = try await transport.listeningAddress
            let client = try await REAPICacheClient(
                endpoint: .init(host: "127.0.0.1", explicitPort: #require(address.ipv4?.port), isTLS: false),
                accountHandle: "account", instanceName: "project"
            ) { "token" }
            try await client.validateCapabilities()
            let original = Data.splitMix(count: 6 * 1024 * 1024, seed: 1)
            let edited = original.prefix(3 * 1024 * 1024) + Data("an edit".utf8) + original.suffix(from: 3 * 1024 * 1024)
            var uploadedBytes: [Int] = []
            for (name, data) in [("original", original), ("edited", edited)] {
                let source = directory.appending(component: name).url
                try data.write(to: source)
                let digest = REAPI.digest(data)
                let before = await state.updateBytes
                let upload = try await client.uploadAvailableBlobs([digest: source])
                #expect(upload.available == [digest])
                #expect(upload.uploaded == nil)
                #expect(await state.blobs[digest] == data)
                uploadedBytes.append(await state.updateBytes - before)
            }
            #expect(uploadedBytes[0] == original.count)
            // Content-defined boundaries realign after the edit, so the chunks around it are the only new ones.
            #expect(uploadedBytes[1] < edited.count / 3)
            #expect(await state.splices == 2)
            #expect(await state.writeAttempts == 0)
            #expect(await state.largestBatch <= 2 * 1024 * 1024)

            // Like Kura, the cache does not serve a chunked blob through a compressed ByteStream read.
            let restored = directory.appending(component: "restored").url
            let digest = REAPI.digest(edited)
            #expect(try await client.downloadAvailableBlobs([digest: restored]) { _ in } == [digest])
            #expect(try Data(contentsOf: restored) == edited)
            #expect(await state.splitCalls == 1)
            #expect(await state.readOffsets[digest] == nil)
            let streamed = directory.appending(component: "streamed").url
            try await client.downloadBlob(digest, to: streamed)
            #expect(try Data(contentsOf: streamed) == edited)
            #expect(await state.readOffsets[digest] == [0, 0])
        }
    }

    /// A split read's chunk batches share the download's limit with batch reads of small blobs and ByteStream reads.
    @Test(.inTemporaryDirectory) func keepsEveryReadRequestWithinTheDownloadLimit() async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let state = WireCache()
        let transport: HTTP2ServerTransport.Posix = .http2NIOPosix(
            address: .ipv4(host: "127.0.0.1", port: 0), transportSecurity: .plaintext
        )
        let server = GRPCServer(transport: transport, services: [
            WireCAS(state: state, readDelay: .milliseconds(50), splices: true),
            WireBytes(state: state, readDelay: .milliseconds(50)),
            WireCapabilities(maximumBatchBytes: 2 * 1024 * 1024, splicingAverageChunkBytes: 512 * 1024),
        ])
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { try await server.serve() }
            defer { server.beginGracefulShutdown() }
            let address = try await transport.listeningAddress
            var guards = REAPICacheClient.TransferGuards()
            guards.downloadConcurrency = 2
            let client = try await REAPICacheClient(
                endpoint: .init(host: "127.0.0.1", explicitPort: #require(address.ipv4?.port), isTLS: false),
                accountHandle: "account", instanceName: "project", guards: guards
            ) { "token" }
            try await client.validateCapabilities()
            let spliced = Data.splitMix(count: 6 * 1024 * 1024, seed: 9)
            let source = directory.appending(component: "spliced").url
            try spliced.write(to: source)
            try await client.uploadBlobs([REAPI.digest(spliced): source])
            var expected = [REAPI.digest(spliced): spliced]
            for (seed, size) in [(UInt64(10), 3 * 1024 * 1024), (11, 1_500_000), (12, 1_500_000), (13, 1_500_000)] {
                let data = Data.splitMix(count: size, seed: seed)
                await state.put(data, digest: REAPI.digest(data))
                expected[REAPI.digest(data)] = data
            }
            let destinations = Dictionary(uniqueKeysWithValues: expected.keys.map {
                ($0, directory.appending(component: "download-\($0.hash)").url)
            })
            // The split blob goes first, so its chunk batches overlap the reads of the other blobs.
            #expect(
                try await client.downloadAvailableBlobs(destinations, orderedDigests: [REAPI.digest(spliced)]) { _ in }
                    == Set(expected.keys)
            )
            for (digest, data) in expected {
                #expect(try Data(contentsOf: destinations[digest]!) == data)
            }
            #expect(state.readActivity.withLock { $0.peak } <= 2)
        }
    }

    @Test(.inTemporaryDirectory) func stopsReadingChunksOnceTheBlobCannotBeRestored() async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let state = WireCache()
        let transport: HTTP2ServerTransport.Posix = .http2NIOPosix(
            address: .ipv4(host: "127.0.0.1", port: 0), transportSecurity: .plaintext
        )
        let server = GRPCServer(transport: transport, services: [
            WireCAS(state: state, splices: true), WireBytes(state: state),
            WireCapabilities(maximumBatchBytes: 2 * 1024 * 1024, splicingAverageChunkBytes: 512 * 1024),
        ])
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { try await server.serve() }
            defer { server.beginGracefulShutdown() }
            let address = try await transport.listeningAddress
            var guards = REAPICacheClient.TransferGuards()
            guards.downloadConcurrency = 1
            let client = try await REAPICacheClient(
                endpoint: .init(host: "127.0.0.1", explicitPort: #require(address.ipv4?.port), isTLS: false),
                accountHandle: "account", instanceName: "project", guards: guards
            ) { "token" }
            try await client.validateCapabilities()
            let data = Data.splitMix(count: 8 * 1024 * 1024, seed: 14)
            let digest = REAPI.digest(data)
            let source = directory.appending(component: "blob").url
            try data.write(to: source)
            try await client.uploadBlobs([digest: source])
            let chunks = try #require(await state.recipes[digest])
            #expect(chunks.count > 4)
            await state.drop(chunks)
            let destination = directory.appending(component: "download").url
            #expect(try await client.downloadAvailableBlobs([digest: destination]) { _ in }.isEmpty)
            #expect(await state.readCalls == 1)
            #expect(try await !FileSystem().exists(AbsolutePath(validating: destination.path)))
        }
    }

    @Test(.inTemporaryDirectory) func streamsLargeBlobsTheCacheStoresWhole() async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let state = WireCache()
        let transport: HTTP2ServerTransport.Posix = .http2NIOPosix(
            address: .ipv4(host: "127.0.0.1", port: 0), transportSecurity: .plaintext
        )
        let server = GRPCServer(transport: transport, services: [
            WireCAS(state: state, splices: true), WireBytes(state: state),
            WireCapabilities(
                streamCompression: true, maximumBatchBytes: 2 * 1024 * 1024, splicingAverageChunkBytes: 512 * 1024
            ),
        ])
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { try await server.serve() }
            defer { server.beginGracefulShutdown() }
            let address = try await transport.listeningAddress
            let client = try await REAPICacheClient(
                endpoint: .init(host: "127.0.0.1", explicitPort: #require(address.ipv4?.port), isTLS: false),
                accountHandle: "account", instanceName: "project"
            ) { "token" }
            try await client.validateCapabilities()
            let data = Data.splitMix(count: 3 * 1024 * 1024, seed: 6)
            let digest = REAPI.digest(data)
            await state.put(data, digest: digest)
            let destination = directory.appending(component: "blob").url
            #expect(try await client.downloadAvailableBlobs([digest: destination]) { _ in } == [digest])
            #expect(try Data(contentsOf: destination) == data)
            #expect(await state.splitCalls == 1)
            #expect(await state.compressedReads == 1)
        }
    }

    /// The cache verifies a splice by reading the blob back, so a blob is spliced as soon as its chunks are in rather
    /// than after every other upload of the operation.
    @Test(.inTemporaryDirectory) func splicesEachBlobAsSoonAsItsChunksAreUploaded() async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let state = WireCache()
        let transport: HTTP2ServerTransport.Posix = .http2NIOPosix(
            address: .ipv4(host: "127.0.0.1", port: 0), transportSecurity: .plaintext
        )
        let server = GRPCServer(transport: transport, services: [
            WireCAS(state: state, splices: true), WireBytes(state: state),
            WireCapabilities(maximumBatchBytes: 2 * 1024 * 1024, splicingAverageChunkBytes: 512 * 1024),
        ])
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { try await server.serve() }
            defer { server.beginGracefulShutdown() }
            let address = try await transport.listeningAddress
            var guards = REAPICacheClient.TransferGuards()
            guards.uploadConcurrency = 1
            let client = try await REAPICacheClient(
                endpoint: .init(host: "127.0.0.1", explicitPort: #require(address.ipv4?.port), isTLS: false),
                accountHandle: "account", instanceName: "project", guards: guards
            ) { "token" }
            try await client.validateCapabilities()
            var blobs: [REAPI.Digest: URL] = [:]
            for (seed, size) in [(UInt64(7), 6 * 1024 * 1024), (8, 3 * 1024 * 1024)] {
                let data = Data.splitMix(count: size, seed: seed)
                let source = directory.appending(component: "\(seed)").url
                try data.write(to: source)
                blobs[REAPI.digest(data)] = source
            }
            #expect(try await client.uploadAvailableBlobs(blobs).available == Set(blobs.keys))
            let events = await state.events
            #expect(events.filter { $0 == "splice" }.count == 2)
            #expect(try #require(events.firstIndex(of: "splice")) < #require(events.lastIndex(of: "update")))
        }
    }

    @Test(.inTemporaryDirectory) func uploadsAChunkAgainWhenTheCacheEvictsItBeforeTheSplice() async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let state = WireCache()
        let transport: HTTP2ServerTransport.Posix = .http2NIOPosix(
            address: .ipv4(host: "127.0.0.1", port: 0), transportSecurity: .plaintext
        )
        let server = GRPCServer(transport: transport, services: [
            WireCAS(state: state, splices: true), WireBytes(state: state),
            WireCapabilities(maximumBatchBytes: 2 * 1024 * 1024, splicingAverageChunkBytes: 512 * 1024),
        ])
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { try await server.serve() }
            defer { server.beginGracefulShutdown() }
            let address = try await transport.listeningAddress
            let client = try await REAPICacheClient(
                endpoint: .init(host: "127.0.0.1", explicitPort: #require(address.ipv4?.port), isTLS: false),
                accountHandle: "account", instanceName: "project"
            ) { "token" }
            try await client.validateCapabilities()
            let data = Data.splitMix(count: 5 * 1024 * 1024, seed: 2)
            let source = directory.appending(component: "blob").url
            try data.write(to: source)
            let digest = REAPI.digest(data)
            await state.evictAChunkBeforeTheNextSplice()
            let upload = try await client.uploadAvailableBlobs([digest: source])
            #expect(upload.available == [digest])
            #expect(upload.failures.isEmpty)
            #expect(await state.blobs[digest] == data)
            #expect(await state.splices == 2)
            #expect(await state.writeAttempts == 0)
        }
    }

    /// An ingress that does not route `SpliceBlob` answers `unimplemented` even though the cache advertises splicing.
    @Test(.inTemporaryDirectory) func uploadsWholeBlobsWhenSplicingIsNotServed() async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let state = WireCache()
        let transport: HTTP2ServerTransport.Posix = .http2NIOPosix(
            address: .ipv4(host: "127.0.0.1", port: 0), transportSecurity: .plaintext
        )
        let server = GRPCServer(transport: transport, services: [
            WireCAS(state: state), WireBytes(state: state),
            WireCapabilities(maximumBatchBytes: 2 * 1024 * 1024, splicingAverageChunkBytes: 512 * 1024),
        ])
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { try await server.serve() }
            defer { server.beginGracefulShutdown() }
            let address = try await transport.listeningAddress
            let client = try await REAPICacheClient(
                endpoint: .init(host: "127.0.0.1", explicitPort: #require(address.ipv4?.port), isTLS: false),
                accountHandle: "account", instanceName: "project"
            ) { "token" }
            try await client.validateCapabilities()
            for seed in [UInt64(3), 4] {
                let data = Data.splitMix(count: 3 * 1024 * 1024, seed: seed)
                let source = directory.appending(component: "\(seed)").url
                try data.write(to: source)
                let digest = REAPI.digest(data)
                #expect(try await client.uploadAvailableBlobs([digest: source]).available == [digest])
                #expect(await state.blobs[digest] == data)
            }
            #expect(await state.writeAttempts == 2)
            // Only the first upload sent chunks before learning that splicing is not served.
            #expect(await state.updateBytes == 3 * 1024 * 1024)
        }
    }

    @Test(.inTemporaryDirectory) func streamsLargeBlobsWhenTheServerChunksWithOtherParameters() async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let state = WireCache()
        let transport: HTTP2ServerTransport.Posix = .http2NIOPosix(
            address: .ipv4(host: "127.0.0.1", port: 0), transportSecurity: .plaintext
        )
        let server = GRPCServer(transport: transport, services: [
            WireCAS(state: state, splices: true), WireBytes(state: state),
            WireCapabilities(maximumBatchBytes: 2 * 1024 * 1024, splicingAverageChunkBytes: 256 * 1024),
        ])
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { try await server.serve() }
            defer { server.beginGracefulShutdown() }
            let address = try await transport.listeningAddress
            let client = try await REAPICacheClient(
                endpoint: .init(host: "127.0.0.1", explicitPort: #require(address.ipv4?.port), isTLS: false),
                accountHandle: "account", instanceName: "project"
            ) { "token" }
            try await client.validateCapabilities()
            let data = Data.splitMix(count: 3 * 1024 * 1024, seed: 5)
            let source = directory.appending(component: "blob").url
            try data.write(to: source)
            let digest = REAPI.digest(data)
            #expect(try await client.uploadAvailableBlobs([digest: source]).available == [digest])
            #expect(await state.writeAttempts == 1)
            #expect(await state.splices == 0)
            #expect(await state.updateCalls == 0)
        }
    }

    @Test(.inTemporaryDirectory, arguments: [false, true])
    func negotiatesCompressedTransfers(batchCompression: Bool) async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let state = WireCache()
        let transport: HTTP2ServerTransport.Posix = .http2NIOPosix(
            address: .ipv4(host: "127.0.0.1", port: 0), transportSecurity: .plaintext
        )
        let server = GRPCServer(transport: transport, services: [
            WireCAS(state: state), WireBytes(state: state),
            WireCapabilities(streamCompression: true, batchCompression: batchCompression),
        ])
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { try await server.serve() }
            defer { server.beginGracefulShutdown() }
            let address = try await transport.listeningAddress
            let client = try await REAPICacheClient(
                endpoint: .init(host: "127.0.0.1", explicitPort: #require(address.ipv4?.port), isTLS: false),
                accountHandle: "account", instanceName: "project"
            ) { "token" }
            try await client.validateCapabilities()
            var inputs: [REAPI.Digest: URL] = [:]
            for size in [0, 64, 4096, 2 * 1024 * 1024 + 17] {
                let body = Data(repeating: 42, count: size)
                let path = directory.appending(component: "input-\(size)")
                try body.write(to: path.url)
                inputs[REAPI.digest(body)] = path.url
            }
            try await client.uploadBlobs(inputs)
            #expect(await state.compressedUpdates == (batchCompression ? 1 : 0))
            #expect(await state.compressedWrites == 1)
            #expect(await state.streamWriteBytes < 1024)
            let destinations = Dictionary(uniqueKeysWithValues: inputs.keys.map {
                ($0, directory.appending(component: "output-\($0.hash)").url)
            })
            #expect(try await client.downloadAvailableBlobs(destinations) == Set(inputs.keys))
            for (digest, path) in destinations {
                #expect(try REAPI.digest(file: path) == digest)
            }
            #expect(await state.compressedReads == 1)
            // The second push must find every blob despite the different wire encoding.
            try await client.uploadBlobs(inputs)
            #expect(await state.writes == inputs.count)
            let large = try #require(inputs.keys.first { $0.sizeBytes > 32768 })
            await state.corrupt(large)
            let bad = directory.appending(component: "bad-compressed")
            await #expect(throws: REAPICacheError.self) { try await client.downloadBlob(large, to: bad.url) }
            #expect(try await !FileSystem().exists(bad))
        }
    }

    @Test(arguments: [RPCError.Code.unavailable, .internalError, .unknown, .cancelled, .permissionDenied])
    func retriesPreserveTheServerError(code: RPCError.Code) async throws {
        let state = WireCache()
        let transport: HTTP2ServerTransport.Posix = .http2NIOPosix(
            address: .ipv4(host: "127.0.0.1", port: 0), transportSecurity: .plaintext
        )
        let server = GRPCServer(transport: transport, services: [
            WireActions(state: state, failure: RPCError(code: code, message: "Injected server failure")),
        ])
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { try await server.serve() }
            defer { server.beginGracefulShutdown() }
            let address = try await transport.listeningAddress
            let client = try await REAPICacheClient(
                endpoint: .init(host: "127.0.0.1", explicitPort: #require(address.ipv4?.port), isTLS: false),
                accountHandle: "account", instanceName: "project"
            ) { "token" }
            let digest = REAPI.digest(Data("action".utf8))
            let error = await #expect(throws: RPCError.self) { try await client.actionResult(for: digest) }
            #expect(error?.code == code)
            #expect(error?.message == "Injected server failure")
            #expect(await state.actionQueries[digest] == (code == .permissionDenied ? 1 : 3))
        }
    }

    @Test(.inTemporaryDirectory, arguments: [RPCError.Code.internalError, .unknown, .cancelled])
    func retriesAPresenceCheckThatFailsInTransit(code: RPCError.Code) async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let state = WireCache()
        await state.planMissingFailures([RPCError(code: code, message: "Injected stream failure")])
        let transport: HTTP2ServerTransport.Posix = .http2NIOPosix(
            address: .ipv4(host: "127.0.0.1", port: 0), transportSecurity: .plaintext
        )
        let server = GRPCServer(transport: transport, services: [WireCAS(state: state), WireCapabilities()])
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { try await server.serve() }
            defer { server.beginGracefulShutdown() }
            let address = try await transport.listeningAddress
            let client = try await REAPICacheClient(
                endpoint: .init(host: "127.0.0.1", explicitPort: #require(address.ipv4?.port), isTLS: false),
                accountHandle: "account", instanceName: "project"
            ) { "token" }
            let data = Data("blob".utf8)
            let path = directory.appending(component: "blob").url
            try data.write(to: path)

            let upload = try await client.uploadAvailableBlobs([REAPI.digest(data): path])

            #expect(upload.available == [REAPI.digest(data)])
            #expect(upload.failures.isEmpty)
            #expect(await state.missingQueries == 2)
        }
    }

    @Test func doesNotRetryALookupTheCallerCancelled() async throws {
        let state = WireCache()
        let transport: HTTP2ServerTransport.Posix = .http2NIOPosix(
            address: .ipv4(host: "127.0.0.1", port: 0), transportSecurity: .plaintext
        )
        let server = GRPCServer(transport: transport, services: [WireActions(state: state, delay: .seconds(5))])
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { try await server.serve() }
            defer { server.beginGracefulShutdown() }
            let address = try await transport.listeningAddress
            let client = try await REAPICacheClient(
                endpoint: .init(host: "127.0.0.1", explicitPort: #require(address.ipv4?.port), isTLS: false),
                accountHandle: "account", instanceName: "project"
            ) { "token" }
            let lookup = Task { try await client.actionResult(for: REAPI.digest(Data("action".utf8))) }
            defer { lookup.cancel() }
            // Bounds the wait for the lookup to reach the server, which includes the connection's
            // setup, not anything the test asserts.
            let deadline = ContinuousClock.now + .seconds(15)
            while await state.lookupKinds.isEmpty {
                try #require(ContinuousClock.now < deadline)
                try await Task.sleep(for: .milliseconds(10))
            }

            let cancelledAt = ContinuousClock.now
            lookup.cancel()

            do {
                _ = try await lookup.value
                Issue.record("A cancelled lookup must not finish successfully")
            } catch {
                // The transport reports a cancelled unary call as UNKNOWN caused by the cancellation.
                #expect(error is CancellationError || (error as? RPCError)?.cause is CancellationError)
            }
            // Well short of the server's 5 s delay, which a lookup that ignored the cancellation
            // would wait out.
            #expect(ContinuousClock.now - cancelledAt < .seconds(4))
            #expect(await state.lookupKinds.count == 1)
        }
    }

    @Test(.inTemporaryDirectory)
    func uploadNamesTheByteStreamRouteAnEndpointDoesNotServe() async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let state = WireCache()
        let transport: HTTP2ServerTransport.Posix = .http2NIOPosix(
            address: .ipv4(host: "127.0.0.1", port: 0), transportSecurity: .plaintext
        )
        let server = GRPCServer(transport: transport, services: [WireCAS(state: state), WireCapabilities()])
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { try await server.serve() }
            defer { server.beginGracefulShutdown() }
            let address = try await transport.listeningAddress
            let client = try await REAPICacheClient(
                endpoint: .init(host: "127.0.0.1", explicitPort: #require(address.ipv4?.port), isTLS: false),
                accountHandle: "account", instanceName: "project"
            ) { "token" }
            let small = Data("small".utf8)
            let large = Data((0 ..< 3 * 1024 * 1024).map { UInt8(truncatingIfNeeded: $0 &* 31) })
            let smallPath = directory.appending(component: "small").url
            let largePath = directory.appending(component: "large").url
            try small.write(to: smallPath)
            try large.write(to: largePath)
            let blobs = [REAPI.digest(small): smallPath, REAPI.digest(large): largePath]

            let upload = try await client.uploadAvailableBlobs(blobs)

            #expect(upload.available == [REAPI.digest(small)])
            #expect(upload.uploaded == [REAPI.digest(small)])
            let repeated = try await client.uploadAvailableBlobs([REAPI.digest(small): smallPath])
            #expect(repeated.available == [REAPI.digest(small)])
            #expect(repeated.uploaded == [])
            let reason = try #require(upload.failures[REAPI.digest(large)])
            #expect(reason.hasPrefix("/google.bytestream.ByteStream/Write is not served by the cache endpoint"))
            #expect(reason.hasSuffix("it must route /google.bytestream.ByteStream to the cache's gRPC API"))
            let error = await #expect(throws: REAPICacheError.self) { try await client.uploadBlobs(blobs) }
            #expect(error?.localizedDescription == "The cache did not accept every blob: \(reason)")
        }
    }

    @Test func failureDescriptionKeepsTheConnectionCause() {
        let error = RPCError(
            code: .unavailable,
            message: "Could not establish a connection",
            cause: REAPICacheError.proxyConnectionFailed
        )

        #expect(REAPICall.getCapabilities.describeFailure(error) == """
        /build.bazel.remote.execution.v2.Capabilities/GetCapabilities failed with unavailable: \
        Could not establish a connection (The proxy could not establish a connection to the REAPI cache.)
        """)
    }

    @Test(.inTemporaryDirectory)
    func uploadReportsTheFailureThatEndedTheRetriesNotAnEarlierRejection() async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let state = WireCache()
        await state.planUpdates([
            .reject(status: 8),
            .fail(RPCError(code: .permissionDenied, message: "Injected denial")),
        ])
        let transport: HTTP2ServerTransport.Posix = .http2NIOPosix(
            address: .ipv4(host: "127.0.0.1", port: 0), transportSecurity: .plaintext
        )
        let server = GRPCServer(transport: transport, services: [WireCAS(state: state), WireCapabilities()])
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { try await server.serve() }
            defer { server.beginGracefulShutdown() }
            let address = try await transport.listeningAddress
            let client = try await REAPICacheClient(
                endpoint: .init(host: "127.0.0.1", explicitPort: #require(address.ipv4?.port), isTLS: false),
                accountHandle: "account", instanceName: "project"
            ) { "token" }
            let data = Data("blob".utf8)
            let path = directory.appending(component: "blob").url
            try data.write(to: path)

            let upload = try await client.uploadAvailableBlobs([REAPI.digest(data): path])

            #expect(upload.available.isEmpty)
            let reason = try #require(upload.failures[REAPI.digest(data)])
            #expect(reason.hasPrefix("/build.bazel.remote.execution.v2.ContentAddressableStorage/BatchUpdateBlobs failed with "))
            #expect(reason.hasSuffix(": Injected denial"))
            #expect(await state.updateCalls == 2)
        }
    }

    @Test(.inTemporaryDirectory)
    func uploadReportsBlobsWhosePresenceCouldNotBeChecked() async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let transport: HTTP2ServerTransport.Posix = .http2NIOPosix(
            address: .ipv4(host: "127.0.0.1", port: 0), transportSecurity: .plaintext
        )
        let server = GRPCServer(transport: transport, services: [WireCapabilities()])
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { try await server.serve() }
            defer { server.beginGracefulShutdown() }
            let address = try await transport.listeningAddress
            let client = try await REAPICacheClient(
                endpoint: .init(host: "127.0.0.1", explicitPort: #require(address.ipv4?.port), isTLS: false),
                accountHandle: "account", instanceName: "project"
            ) { "token" }
            let data = Data("blob".utf8)
            let path = directory.appending(component: "blob").url
            try data.write(to: path)

            let upload = try await client.uploadAvailableBlobs([REAPI.digest(data): path])

            #expect(upload.available.isEmpty)
            #expect(upload.failures[REAPI.digest(data)]?.hasPrefix(
                "/build.bazel.remote.execution.v2.ContentAddressableStorage/FindMissingBlobs is not served"
            ) == true)
        }
    }

    @Test(.inTemporaryDirectory, arguments: [false, true])
    func batchReadCompressionIsIndependentOfUploadAndStreamCapabilities(compressed: Bool) async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let state = WireCache()
        let data = Data(repeating: 42, count: 4096)
        let digest = REAPI.digest(data)
        await state.put(data, digest: digest)
        let transport: HTTP2ServerTransport.Posix = .http2NIOPosix(
            address: .ipv4(host: "127.0.0.1", port: 0), transportSecurity: .plaintext
        )
        let server = GRPCServer(transport: transport, services: [
            WireCAS(state: state, compressReads: compressed),
            WireCapabilities(streamCompression: false, batchCompression: false),
        ])
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { try await server.serve() }
            defer { server.beginGracefulShutdown() }
            let address = try await transport.listeningAddress
            let client = try await REAPICacheClient(
                endpoint: .init(host: "127.0.0.1", explicitPort: #require(address.ipv4?.port), isTLS: false),
                accountHandle: "account", instanceName: "project"
            ) { "token" }
            try await client.validateCapabilities()
            let output = directory.appending(component: "output")
            #expect(try await client.downloadAvailableBlobs([digest: output.url]) == [digest])
            #expect(try await FileSystem().readFile(at: output) == data)
            #expect(await state.compressedBatchReads == (compressed ? 1 : 0))
        }
    }

    @Test func rejectsMalformedCompressedBlobs() throws {
        let input = Data(repeating: 123, count: 100_000)
        let compressed = try REAPICompression.compress(input)
        #expect(throws: REAPICacheError.self) { try REAPICompression.decompress(compressed, size: 1) }
        #expect(throws: REAPICacheError.self) { try REAPICompression.decompress(compressed.dropLast(), size: 100_000) }
        #expect(throws: REAPICacheError.self) { try REAPICompression.decompress(compressed, size: 100_001) }
        #expect(throws: REAPICacheError.self) { try REAPICompression.decompress(Data([1, 2, 3]), size: 10) }
        let encoder = try REAPICompression.Encoder()
        let streamed = try encoder.encode(input, finish: true)
        let decoder = try REAPICompression.Decoder(size: Int64(input.count))
        var restored = Data()
        for byte in streamed {
            try decoder.decode(Data([byte])) { restored.append($0) }
        }
        try decoder.finish()
        #expect(restored == input)
        #expect(try REAPICompression.decompress(compressed + compressed, size: 200_000) == input + input)
    }

    /// The production guards with their seconds scaled down: a message is still allowed the time
    /// it takes at `slowestBytesPerSecond`, which is what keeps a slow transfer from being cut,
    /// but a test does not wait minutes to watch a stalled one give up.
    private static func impatientGuards(
        base: Duration = .seconds(5),
        batchBase: Duration = .milliseconds(300)
    ) -> REAPICacheClient.TransferGuards {
        var guards = REAPICacheClient.TransferGuards()
        guards.idleTimeout = .milliseconds(200)
        guards.slowestBytesPerSecond = 512 * 1024
        guards.baseAllowance = base
        guards.batchBaseAllowance = batchBase
        guards.batchSlowestBytesPerSecond = 512 * 1024
        return guards
    }

    /// Incompressible, so a plan that cuts a read after a byte count cuts both encodings.
    private static func blob(_ size: Int) -> Data {
        var generator = SystemRandomNumberGenerator()
        return Data((0 ..< size).map { _ in UInt8.random(in: 0 ... 255, using: &generator) })
    }

    @Test(.inTemporaryDirectory, arguments: [false, true])
    func resumesAReadThatBreaksPartway(compressed: Bool) async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let state = WireCache()
        let body = Self.blob(256 * 1024)
        let digest = REAPI.digest(body)
        await state.put(body, digest: digest)
        await state.plan([.cut(after: 100_000), .cut(after: 50000), .complete], for: digest)
        let transport: HTTP2ServerTransport.Posix = .http2NIOPosix(
            address: .ipv4(host: "127.0.0.1", port: 0), transportSecurity: .plaintext
        )
        let server = GRPCServer(transport: transport, services: [
            WireBytes(state: state), WireCapabilities(streamCompression: compressed),
        ])
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { try await server.serve() }
            defer { server.beginGracefulShutdown() }
            let address = try await transport.listeningAddress
            let client = try await REAPICacheClient(
                endpoint: .init(host: "127.0.0.1", explicitPort: #require(address.ipv4?.port), isTLS: false),
                accountHandle: "account", instanceName: "project"
            ) { "token" }
            try await client.validateCapabilities()
            let path = directory.appending(component: "resumed").url

            try await client.downloadBlob(digest, to: path)

            #expect(try Data(contentsOf: path) == body)
            let offsets = await state.readOffsets[digest] ?? []
            #expect(offsets.count == 3)
            #expect(offsets.first == 0)
            #expect(offsets == offsets.sorted() && Set(offsets).count == offsets.count)
            // A resumed read asks for the rest of the blob, not for all of it again.
            if !compressed { #expect(offsets == [0, 100_000, 150_000]) }
        }
    }

    @Test(.inTemporaryDirectory) func givesUpOnReadsThatNeverGetFurther() async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let state = WireCache()
        let body = Self.blob(256 * 1024)
        let digest = REAPI.digest(body)
        await state.put(body, digest: digest)
        await state.plan(
            [.cut(after: 8192), .cut(after: 0), .cut(after: 0), .cut(after: 0), .cut(after: 0), .complete],
            for: digest
        )
        let transport: HTTP2ServerTransport.Posix = .http2NIOPosix(
            address: .ipv4(host: "127.0.0.1", port: 0), transportSecurity: .plaintext
        )
        let server = GRPCServer(transport: transport, services: [WireBytes(state: state), WireCapabilities()])
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { try await server.serve() }
            defer { server.beginGracefulShutdown() }
            let address = try await transport.listeningAddress
            let client = try await REAPICacheClient(
                endpoint: .init(host: "127.0.0.1", explicitPort: #require(address.ipv4?.port), isTLS: false),
                accountHandle: "account", instanceName: "project"
            ) { "token" }
            let path = directory.appending(component: "abandoned")

            await #expect(throws: RPCError.self) { try await client.downloadBlob(digest, to: path.url) }

            #expect(await state.readOffsets[digest] == [0, 8192, 8192, 8192, 8192])
            #expect(try await !FileSystem().exists(path))
        }
    }

    @Test(.inTemporaryDirectory) func cutsAStalledReadInsteadOfWaitingForItsDeadline() async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let state = WireCache()
        let body = Self.blob(256 * 1024)
        let digest = REAPI.digest(body)
        await state.put(body, digest: digest)
        await state.plan([.hang(after: 8192), .hang(after: 8192), .complete], for: digest)
        let transport: HTTP2ServerTransport.Posix = .http2NIOPosix(
            address: .ipv4(host: "127.0.0.1", port: 0), transportSecurity: .plaintext
        )
        let server = GRPCServer(transport: transport, services: [WireBytes(state: state), WireCapabilities()])
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { try await server.serve() }
            defer { server.beginGracefulShutdown() }
            let address = try await transport.listeningAddress
            // A 30 s base puts both the call's deadline and the time resuming may take well past
            // the two cuts. With 5 s, a slow machine ran out of resuming time before the second.
            let client = try await REAPICacheClient(
                endpoint: .init(host: "127.0.0.1", explicitPort: #require(address.ipv4?.port), isTLS: false),
                accountHandle: "account", instanceName: "project",
                guards: Self.impatientGuards(base: .seconds(30))
            ) { "token" }
            let path = directory.appending(component: "stalled").url
            let start = ContinuousClock.now

            try await client.downloadBlob(digest, to: path)

            // The call's own deadline is 30 s away, so finishing this soon means the idle
            // guard cut each stall and the read resumed from the byte it had reached.
            #expect(start.duration(to: .now) < .seconds(10))
            #expect(try Data(contentsOf: path) == body)
            #expect(await state.readOffsets[digest] == [0, 8192, 16384])
        }
    }

    /// A message counts as activity only once it is whole, and Kura chunks reads at 512 KiB, so on
    /// a slow link the first message can take far longer than the idle timeout on its own.
    @Test(.inTemporaryDirectory) func waitsOutAMessageThatTakesLongerThanTheIdleTimeout() async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let state = WireCache()
        let body = Self.blob(256 * 1024)
        let digest = REAPI.digest(body)
        await state.put(body, digest: digest)
        // Longer than the 200 ms idle timeout, well inside the 8 s a 4 MiB message is allowed.
        await state.plan([.delayFirstMessage(.milliseconds(700))], for: digest)
        let transport: HTTP2ServerTransport.Posix = .http2NIOPosix(
            address: .ipv4(host: "127.0.0.1", port: 0), transportSecurity: .plaintext
        )
        let server = GRPCServer(transport: transport, services: [WireBytes(state: state), WireCapabilities()])
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { try await server.serve() }
            defer { server.beginGracefulShutdown() }
            let address = try await transport.listeningAddress
            // The 1.2 s a 512 KiB message gets left half a second over the delay, which the
            // connection's setup can take on a loaded machine.
            var guards = Self.impatientGuards()
            guards.largestExpectedMessageBytes = 4 * 1024 * 1024
            let client = try await REAPICacheClient(
                endpoint: .init(host: "127.0.0.1", explicitPort: #require(address.ipv4?.port), isTLS: false),
                accountHandle: "account", instanceName: "project",
                guards: guards
            ) { "token" }
            let path = directory.appending(component: "slow-first-message").url

            try await client.downloadBlob(digest, to: path)

            #expect(try Data(contentsOf: path) == body)
            // One read, so the slow first message was waited out rather than cut and retried.
            #expect(await state.readOffsets[digest] == [0])
        }
    }

    /// Resuming while a server hands over a chunk and stalls would otherwise run for as long as the
    /// build lets it, since progress resets the no-progress cap and each attempt gets a new deadline.
    @Test(.inTemporaryDirectory) func givesUpOnAReadThatFallsBehindTheSlowestLink() async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let state = WireCache()
        let body = Self.blob(4 * 1024 * 1024)
        let digest = REAPI.digest(body)
        await state.put(body, digest: digest)
        // Enough to finish the blob if nothing bounded the resuming, which takes far longer than
        // the bytes delivered are allowed to take.
        await state.plan(Array(repeating: .hang(after: 8192), count: 12), for: digest)
        let transport: HTTP2ServerTransport.Posix = .http2NIOPosix(
            address: .ipv4(host: "127.0.0.1", port: 0), transportSecurity: .plaintext
        )
        let server = GRPCServer(transport: transport, services: [WireBytes(state: state), WireCapabilities()])
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { try await server.serve() }
            defer { server.beginGracefulShutdown() }
            let address = try await transport.listeningAddress
            // The first message gets 4.2 s, not 1.2 s: a new connection's first message can take
            // longer than that on a loaded machine, and an attempt cut before its 8 KiB arrives has
            // nothing to show for itself, so the read gave up on stalled attempts instead.
            var guards = Self.impatientGuards(base: .milliseconds(500))
            guards.largestExpectedMessageBytes = 2 * 1024 * 1024
            let client = try await REAPICacheClient(
                endpoint: .init(host: "127.0.0.1", explicitPort: #require(address.ipv4?.port), isTLS: false),
                accountHandle: "account", instanceName: "project",
                guards: guards
            ) { "token" }
            let path = directory.appending(component: "behind")
            let start = ContinuousClock.now

            await #expect(throws: (any Error).self) { try await client.downloadBlob(digest, to: path.url) }

            #expect(start.duration(to: .now) < .seconds(8))
            #expect(await state.readOffsets[digest]?.count ?? 0 <= 4)
            #expect(try await !FileSystem().exists(path))
        }
    }

    /// Return deadline-exceeded over gRPC instead of racing a short deadline against server dispatch.
    @Test(.inTemporaryDirectory, arguments: [1, 2])
    func retriesABatchReadThatBlowsItsDeadline(failures: Int) async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let state = WireCache()
        let body = Self.blob(4096)
        let digest = REAPI.digest(body)
        await state.put(body, digest: digest)
        await state.planReadFailures(Array(
            repeating: RPCError(code: .deadlineExceeded, message: "Injected batch deadline"), count: failures
        ))
        let transport: HTTP2ServerTransport.Posix = .http2NIOPosix(
            address: .ipv4(host: "127.0.0.1", port: 0), transportSecurity: .plaintext
        )
        let server = GRPCServer(transport: transport, services: [
            WireCAS(state: state), WireBytes(state: state), WireCapabilities(),
        ])
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { try await server.serve() }
            defer { server.beginGracefulShutdown() }
            let address = try await transport.listeningAddress
            let client = try await REAPICacheClient(
                endpoint: .init(host: "127.0.0.1", explicitPort: #require(address.ipv4?.port), isTLS: false),
                accountHandle: "account", instanceName: "project"
            ) { "token" }
            let destination = directory.appending(component: "batched")

            let downloaded = try await client.downloadBlobs([digest: destination.url])

            #expect(await state.readCalls == 2)
            if failures == 1 {
                #expect(downloaded.available == [digest])
                #expect(downloaded.remoteFailures.isEmpty)
                #expect(try Data(contentsOf: destination.url) == body)
            } else {
                #expect(downloaded.available.isEmpty)
                #expect(downloaded.remoteFailures == [digest])
                #expect(try await !FileSystem().exists(destination))
            }
        }
    }

    @Test(.inTemporaryDirectory) func statsAccountForEveryDigestInABatchThatGaveUpOnRetries() async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let state = WireCache()
        var blobs: [REAPI.Digest: URL] = [:]
        for index in 0 ..< 4 {
            let body = Self.blob(1024)
            let digest = REAPI.digest(body)
            await state.put(body, digest: digest)
            blobs[digest] = directory.appending(component: "blob-\(index)").url
        }
        let transport: HTTP2ServerTransport.Posix = .http2NIOPosix(
            address: .ipv4(host: "127.0.0.1", port: 0), transportSecurity: .plaintext
        )
        let server = GRPCServer(transport: transport, services: [
            WireCAS(state: state, readDelay: .seconds(2)),
            WireBytes(state: state),
            WireCapabilities(maximumBatchBytes: 2 * 1024),
        ])
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { try await server.serve() }
            defer { server.beginGracefulShutdown() }
            let address = try await transport.listeningAddress
            let stats = REAPIStats()
            let client = try await REAPICacheClient(
                endpoint: .init(host: "127.0.0.1", explicitPort: #require(address.ipv4?.port), isTLS: false),
                accountHandle: "account", instanceName: "project",
                guards: Self.impatientGuards(batchBase: .milliseconds(100)),
                stats: stats
            ) { "token" }

            let successful = try await client.downloadAvailableBlobs(blobs)

            // Every digest the client could not serve shows up in `batchDownloadDigestsLost`,
            // not as a silent miss. Combined with `digestsNotFoundOnServerAreNotCountedAsLost`
            // below, this proves the caller can tell "fewer stalls" from "stalls turned into
            // silent misses that look like misses".
            let snapshot = stats.snapshot
            #expect(successful.isEmpty)
            #expect(snapshot.batchDownloadDigestsLost == blobs.count)
            #expect(snapshot.batchDownloadFailures >= 1)
            #expect(snapshot.streamDownloadDigestsLost == 0)
        }
    }

    @Test(.inTemporaryDirectory, arguments: [0, -1], [false, true])
    func rejectsNonPositiveTransferConcurrency(value: Int, upload: Bool) async throws {
        var guards = REAPICacheClient.TransferGuards.default
        if upload { guards.uploadConcurrency = value } else { guards.downloadConcurrency = value }
        // 0 would make `transfer` enqueue nothing and silently return an empty set (100% miss);
        // negative would trap on `0 ..< maxConcurrentTasks`. Reject at construction time so the
        // misconfiguration surfaces before any work begins.
        await #expect(throws: REAPICacheError.self) {
            _ = try await REAPICacheClient(
                endpoint: .init(host: "127.0.0.1", explicitPort: 1, isTLS: false),
                accountHandle: "account",
                instanceName: "project",
                guards: guards
            ) { "token" }
        }
    }

    @Test(.inTemporaryDirectory) func streamDownloadFailuresAreRecordedInStats() async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let state = WireCache()
        let body = Self.blob(4096)
        let digest = REAPI.digest(body)
        await state.put(body, digest: digest)
        // Stream read keeps breaking after 8 KiB with no progress; the client gives up with an
        // RPC error. The error is not `.notFound`, so the digest is accounted for in stats as
        // a stream-path network loss, matching how batch failures are accounted for.
        await state.plan(
            [.cut(after: 1024), .cut(after: 0), .cut(after: 0), .cut(after: 0), .cut(after: 0), .complete],
            for: digest
        )
        let transport: HTTP2ServerTransport.Posix = .http2NIOPosix(
            address: .ipv4(host: "127.0.0.1", port: 0), transportSecurity: .plaintext
        )
        let server = GRPCServer(transport: transport, services: [
            WireCAS(state: state), WireBytes(state: state),
            WireCapabilities(maximumBatchBytes: 2 * 1024),
        ])
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { try await server.serve() }
            defer { server.beginGracefulShutdown() }
            let address = try await transport.listeningAddress
            let stats = REAPIStats()
            let client = try await REAPICacheClient(
                endpoint: .init(host: "127.0.0.1", explicitPort: #require(address.ipv4?.port), isTLS: false),
                accountHandle: "account", instanceName: "project",
                guards: Self.impatientGuards(),
                stats: stats
            ) { "token" }
            try await client.validateCapabilities()
            let destination = directory.appending(component: "streamed").url

            #expect(try await client.downloadAvailableBlobs([digest: destination]).isEmpty)

            let snapshot = stats.snapshot
            #expect(snapshot.streamDownloadFailures == 1)
            #expect(snapshot.streamDownloadDigestsLost == 1)
            #expect(snapshot.batchDownloadDigestsLost == 0)
        }
    }

    @Test(.inTemporaryDirectory) func digestsNotFoundOnServerAreNotCountedAsLost() async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let state = WireCache()
        // Four digests; the server only has two of them, so the other two come back as
        // `NOT_FOUND` on the batch response. A NOT_FOUND is a legitimate miss, not a stall:
        // nothing is counted in `batchDownloadDigestsLost`, and `successful` names the two
        // the server did serve.
        var blobs: [REAPI.Digest: URL] = [:]
        var served: [REAPI.Digest] = []
        for index in 0 ..< 4 {
            let body = Self.blob(1024)
            let digest = REAPI.digest(body)
            if index < 2 {
                await state.put(body, digest: digest)
                served.append(digest)
            }
            blobs[digest] = directory.appending(component: "blob-\(index)").url
        }
        let transport: HTTP2ServerTransport.Posix = .http2NIOPosix(
            address: .ipv4(host: "127.0.0.1", port: 0), transportSecurity: .plaintext
        )
        let server = GRPCServer(transport: transport, services: [
            WireCAS(state: state),
            WireBytes(state: state),
            WireCapabilities(maximumBatchBytes: 2 * 1024),
        ])
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { try await server.serve() }
            defer { server.beginGracefulShutdown() }
            let address = try await transport.listeningAddress
            let stats = REAPIStats()
            let client = try await REAPICacheClient(
                endpoint: .init(host: "127.0.0.1", explicitPort: #require(address.ipv4?.port), isTLS: false),
                accountHandle: "account", instanceName: "project",
                // A 300 ms batch deadline made a slow batch read a lost one, which is what this
                // test counts.
                guards: Self.impatientGuards(batchBase: .seconds(30)),
                stats: stats
            ) { "token" }

            let successful = try await client.downloadAvailableBlobs(blobs)

            #expect(successful == Set(served))
            let snapshot = stats.snapshot
            #expect(snapshot.batchDownloadFailures == 0)
            #expect(snapshot.batchDownloadDigestsLost == 0)
            #expect(snapshot.streamDownloadDigestsLost == 0)
        }
    }

    @Test(.inTemporaryDirectory)
    func batchDeadlineFailuresKeepTheirShortRetryBudget() async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let body = Data("blob".utf8)
        let source = directory.appending(component: "upload").url
        try body.write(to: source)
        let state = WireCache()
        await state.planUpdates(Array(repeating: .reject(status: 4), count: 10))
        let transport: HTTP2ServerTransport.Posix = .http2NIOPosix(
            address: .ipv4(host: "127.0.0.1", port: 0), transportSecurity: .plaintext
        )
        let server = GRPCServer(transport: transport, services: [WireCAS(state: state)])
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { try await server.serve() }
            defer { server.beginGracefulShutdown() }
            let address = try await transport.listeningAddress
            let client = try await REAPICacheClient(
                endpoint: .init(host: "127.0.0.1", explicitPort: #require(address.ipv4?.port), isTLS: false),
                accountHandle: "account", instanceName: "project",
                backpressureRetryPolicy: .init(maximumRetryCount: 0)
            ) { "token" }
            let result = try await client.uploadAvailableBlobs([REAPI.digest(body): source])
            #expect(result.available.isEmpty)
            #expect(result.failures.count == 1)
            #expect(await state.updateCalls == 2)
        }
    }

    @Test(.inTemporaryDirectory, arguments: [true, false])
    func waitsOutAnUnavailableCacheWhileUploading(recovers: Bool) async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let body = Data("blob".utf8)
        let digest = REAPI.digest(body)
        let source = directory.appending(component: "upload").url
        try body.write(to: source)
        let state = WireCache()
        let failure = RPCError(code: .unavailable, message: "Channel isn't ready, no subchannel available.")
        await state.planMissingFailures(Array(repeating: failure, count: recovers ? 4 : 100))
        let transport: HTTP2ServerTransport.Posix = .http2NIOPosix(
            address: .ipv4(host: "127.0.0.1", port: 0), transportSecurity: .plaintext
        )
        let server = GRPCServer(transport: transport, services: [WireCAS(state: state)])
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { try await server.serve() }
            defer { server.beginGracefulShutdown() }
            let address = try await transport.listeningAddress
            let client = try await REAPICacheClient(
                endpoint: .init(host: "127.0.0.1", explicitPort: #require(address.ipv4?.port), isTLS: false),
                accountHandle: "account", instanceName: "project",
                backpressureRetryPolicy: .init(maximumRetryCount: 5, baseDelayMilliseconds: 1)
            ) { "token" }

            let upload = try await client.uploadAvailableBlobs([digest: source])

            if recovers {
                #expect(upload.available == [digest])
                #expect(await state.blobs[digest] == body)
                #expect(await state.missingQueries == 5)
            } else {
                #expect(upload.available.isEmpty)
                #expect(upload.failures[digest]?.contains("failed with unavailable: \(failure.message)") == true)
                #expect(await state.missingQueries == 6)
            }
        }
    }

    @Test(.inTemporaryDirectory, arguments: [true, false])
    func retriesUploadAdmissionBeyondTwoAttemptsAndKeepsACap(stream: Bool) async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let body = Self.blob(stream ? 3 * 1024 * 1024 : 1024)
        let digest = REAPI.digest(body)
        let source = directory.appending(component: "upload").url
        try body.write(to: source)
        let state = WireCache()
        if stream {
            await state.planWrites(Array(repeating: .reject, count: 3))
        } else {
            await state.planUpdates(Array(repeating: .reject(status: 8), count: 3))
        }
        let transport: HTTP2ServerTransport.Posix = .http2NIOPosix(
            address: .ipv4(host: "127.0.0.1", port: 0), transportSecurity: .plaintext
        )
        let server = GRPCServer(transport: transport, services: [WireCAS(state: state), WireBytes(state: state)])
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { try await server.serve() }
            defer { server.beginGracefulShutdown() }
            let address = try await transport.listeningAddress
            let client = try await REAPICacheClient(
                endpoint: .init(host: "127.0.0.1", explicitPort: #require(address.ipv4?.port), isTLS: false),
                accountHandle: "account", instanceName: "project",
                backpressureRetryPolicy: .init(maximumRetryCount: 3, baseDelayMilliseconds: 1)
            ) { "token" }
            try await client.uploadBlobs([digest: source])
            #expect(await state.blobs[digest] == body)
            #expect(await (stream ? state.writeAttempts : state.updateCalls) == 4)

            let rejectedBody = Self.blob(body.count)
            let rejectedDigest = REAPI.digest(rejectedBody)
            try rejectedBody.write(to: source)
            if stream {
                await state.planWrites(Array(repeating: .reject, count: 10))
            } else {
                await state.planUpdates(Array(repeating: .reject(status: 8), count: 10))
            }
            let result = try await client.uploadAvailableBlobs([rejectedDigest: source])
            #expect(result.available.isEmpty)
            #expect(result.failures[rejectedDigest] != nil)
            #expect(await (stream ? state.writeAttempts : state.updateCalls) == 8)
        }
    }

    @Test(.inTemporaryDirectory, arguments: [1, 2, 4], [false, true])
    func uploadConcurrencyBoundsMixedBatchAndStreamTasks(limit: Int, overrideGuards: Bool) async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let state = WireCache()
        var blobs: [REAPI.Digest: URL] = [:]
        for index in 0 ..< 8 {
            let body = Data(repeating: UInt8(index), count: index % 2 == 0 ? 3 * 1024 * 1024 : 1024 * 1024 + 1)
            let source = directory.appending(component: "upload-\(index)").url
            try body.write(to: source)
            blobs[REAPI.digest(body)] = source
        }
        let transport: HTTP2ServerTransport.Posix = .http2NIOPosix(
            address: .ipv4(host: "127.0.0.1", port: 0), transportSecurity: .plaintext
        )
        let server = GRPCServer(transport: transport, services: [
            WireCAS(state: state, uploadDelay: .milliseconds(50)),
            WireBytes(state: state, uploadDelay: .milliseconds(50)),
        ])
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { try await server.serve() }
            defer { server.beginGracefulShutdown() }
            let address = try await transport.listeningAddress
            var guards = REAPICacheClient.TransferGuards.default
            if overrideGuards { guards.uploadConcurrency = limit }
            let client = try await REAPICacheClient(
                endpoint: .init(host: "127.0.0.1", explicitPort: #require(address.ipv4?.port), isTLS: false),
                accountHandle: "account", instanceName: "project", guards: guards,
                environment: ["TUIST_CACHE_CONCURRENCY_LIMIT": overrideGuards ? "8" : String(limit)]
            ) { "token" }
            try await client.uploadBlobs(blobs)
            #expect(state.uploadActivity.withLock { $0.peak } <= limit)
            #expect(state.uploadActivity.withLock { $0.active } == 0)
            #expect(await state.writeAttempts == 4)
            #expect(await state.updateCalls == 4)
            #expect(await state.blobs.count == 8)
        }
    }

    @Test(.inTemporaryDirectory) func honorsRetryInfoFromWriteTrailers() async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let body = Self.blob(3 * 1024 * 1024)
        let source = directory.appending(component: "upload").url
        try body.write(to: source)
        let state = WireCache()
        await state.planWrites([.reject])
        let rejection = try REAPIBackpressureRetryPolicyTests.error(seconds: 0, nanos: 500_000_000)
        let transport: HTTP2ServerTransport.Posix = .http2NIOPosix(
            address: .ipv4(host: "127.0.0.1", port: 0), transportSecurity: .plaintext
        )
        let server = GRPCServer(transport: transport, services: [
            WireCAS(state: state), WireBytes(state: state, admissionError: rejection),
        ])
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { try await server.serve() }
            defer { server.beginGracefulShutdown() }
            let address = try await transport.listeningAddress
            let client = try await REAPICacheClient(
                endpoint: .init(host: "127.0.0.1", explicitPort: #require(address.ipv4?.port), isTLS: false),
                accountHandle: "account", instanceName: "project",
                backpressureRetryPolicy: .init(baseDelayMilliseconds: 0)
            ) { "token" }
            try await client.uploadBlobs([REAPI.digest(body): source])
            let starts = await state.writeAttemptTimes
            #expect(starts.count == 2)
            let first = try #require(starts.first)
            let last = try #require(starts.last)
            #expect(last - first >= .milliseconds(500))
        }
    }

    @Test(.inTemporaryDirectory) func cancelsUploadDuringAdmissionBackoff() async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let body = Self.blob(3 * 1024 * 1024)
        let source = directory.appending(component: "upload").url
        try body.write(to: source)
        let state = WireCache()
        await state.planWrites(Array(repeating: .reject, count: 10))
        let transport: HTTP2ServerTransport.Posix = .http2NIOPosix(
            address: .ipv4(host: "127.0.0.1", port: 0), transportSecurity: .plaintext
        )
        let server = GRPCServer(transport: transport, services: [WireCAS(state: state), WireBytes(state: state)])
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { try await server.serve() }
            defer { server.beginGracefulShutdown() }
            let address = try await transport.listeningAddress
            let client = try await REAPICacheClient(
                endpoint: .init(host: "127.0.0.1", explicitPort: #require(address.ipv4?.port), isTLS: false),
                accountHandle: "account", instanceName: "project",
                backpressureRetryPolicy: .init(baseDelayMilliseconds: 30000)
            ) { "token" }
            let upload = Task { try await client.uploadBlobs([REAPI.digest(body): source]) }
            defer { upload.cancel() }
            let deadline = ContinuousClock.now + .seconds(5)
            while await state.writeAttempts == 0 {
                try #require(ContinuousClock.now < deadline)
                try await Task.sleep(for: .milliseconds(10))
            }
            // The server counts the attempt before the client reads its rejection, and a
            // cancellation in between fails the write itself. The backoff lasts 30 s, so a second
            // in, the upload is waiting it out.
            try await Task.sleep(for: .seconds(1))
            upload.cancel()
            do {
                try await upload.value
                Issue.record("A cancelled upload must not finish successfully")
            } catch {
                #expect(error is CancellationError || (error as? RPCError)?.code == .cancelled)
            }
            #expect(await state.writeAttempts == 1)
        }
    }

    @Test(arguments: ["0", "-1", "none", "not-an-integer"])
    func invalidSharedConcurrencyKeepsTheDefaults(value: String) async throws {
        _ = try await REAPICacheClient(
            endpoint: .init(host: "127.0.0.1", explicitPort: 1, isTLS: false),
            accountHandle: "account", instanceName: "project",
            environment: ["TUIST_CACHE_CONCURRENCY_LIMIT": value]
        ) { "token" }
    }

    @Test(.inTemporaryDirectory, arguments: [false, true])
    func readAdmissionKeepsTheShortPolicyAndDoesNotRetryBeforeLongHints(hint: Bool) async throws {
        let state = WireCache()
        let failure = hint ? try REAPIBackpressureRetryPolicyTests.error(seconds: 5)
            : RPCError(code: .resourceExhausted, message: "busy")
        let digest = REAPI.digest(Data("action".utf8))
        let transport: HTTP2ServerTransport.Posix = .http2NIOPosix(
            address: .ipv4(host: "127.0.0.1", port: 0), transportSecurity: .plaintext
        )
        let server = GRPCServer(transport: transport, services: [WireActions(state: state, failure: failure)])
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { try await server.serve() }
            defer { server.beginGracefulShutdown() }
            let address = try await transport.listeningAddress
            let client = try await REAPICacheClient(
                endpoint: .init(host: "127.0.0.1", explicitPort: #require(address.ipv4?.port), isTLS: false),
                accountHandle: "account", instanceName: "project",
                backpressureRetryPolicy: .init(baseDelayMilliseconds: 30000)
            ) { "token" }
            await #expect(throws: RPCError.self) { try await client.actionResult(for: digest) }
            #expect(await state.actionQueries[digest] == (hint ? 1 : 3))
        }
    }

    @Test(.inTemporaryDirectory, arguments: [false, true])
    func uploadDoesNotRetryWhenTheRequiredDelayExceedsItsBudget(longHint: Bool) async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let body = Self.blob(3 * 1024 * 1024)
        let source = directory.appending(component: "upload").url
        try body.write(to: source)
        let state = WireCache()
        await state.planWrites(Array(repeating: .reject, count: 10))
        let failure = longHint ? try REAPIBackpressureRetryPolicyTests.error(seconds: 300)
            : RPCError(code: .resourceExhausted, message: "busy")
        let transport: HTTP2ServerTransport.Posix = .http2NIOPosix(
            address: .ipv4(host: "127.0.0.1", port: 0), transportSecurity: .plaintext
        )
        let server = GRPCServer(transport: transport, services: [
            WireCAS(state: state), WireBytes(state: state, admissionError: failure),
        ])
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { try await server.serve() }
            defer { server.beginGracefulShutdown() }
            let address = try await transport.listeningAddress
            let client = try await REAPICacheClient(
                endpoint: .init(host: "127.0.0.1", explicitPort: #require(address.ipv4?.port), isTLS: false),
                accountHandle: "account", instanceName: "project",
                backpressureRetryPolicy: .init(maximumCumulativeDelay: longHint ? .seconds(60) : .zero)
            ) { "token" }
            let digest = REAPI.digest(body)
            let result = try await client.uploadAvailableBlobs([digest: source])
            #expect(result.available.isEmpty)
            #expect(result.failures[digest]?.contains("retry wait budget exhausted") == true)
            #expect(await state.writeAttempts == 1)
        }
    }

    @Test(.inTemporaryDirectory) func streamReadDoesNotResumeBeforeLongRetryHints() async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let state = WireCache()
        let body = Self.blob(3 * 1024 * 1024)
        let digest = REAPI.digest(body)
        await state.put(body, digest: digest)
        await state.plan([.reject(try REAPIBackpressureRetryPolicyTests.error(seconds: 5)), .complete], for: digest)
        let transport: HTTP2ServerTransport.Posix = .http2NIOPosix(
            address: .ipv4(host: "127.0.0.1", port: 0), transportSecurity: .plaintext
        )
        let server = GRPCServer(transport: transport, services: [WireBytes(state: state)])
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { try await server.serve() }
            defer { server.beginGracefulShutdown() }
            let address = try await transport.listeningAddress
            let client = try await REAPICacheClient(
                endpoint: .init(host: "127.0.0.1", explicitPort: #require(address.ipv4?.port), isTLS: false),
                accountHandle: "account", instanceName: "project"
            ) { "token" }
            await #expect(throws: RPCError.self) {
                try await client.downloadBlob(digest, to: directory.appending(component: "download").url)
            }
            #expect(await state.readOffsets[digest] == [0])
        }
    }

    @Test(.inTemporaryDirectory) func uploadAdmissionHasACumulativeWaitBudget() async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let body = Self.blob(3 * 1024 * 1024)
        let source = directory.appending(component: "upload").url
        try body.write(to: source)
        let state = WireCache()
        await state.planWrites(Array(repeating: .reject, count: 10))
        let failure = try REAPIBackpressureRetryPolicyTests.error(seconds: 0, nanos: 50_000_000)
        let transport: HTTP2ServerTransport.Posix = .http2NIOPosix(
            address: .ipv4(host: "127.0.0.1", port: 0), transportSecurity: .plaintext
        )
        let server = GRPCServer(transport: transport, services: [
            WireCAS(state: state), WireBytes(state: state, admissionError: failure),
        ])
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { try await server.serve() }
            defer { server.beginGracefulShutdown() }
            let address = try await transport.listeningAddress
            let client = try await REAPICacheClient(
                endpoint: .init(host: "127.0.0.1", explicitPort: #require(address.ipv4?.port), isTLS: false),
                accountHandle: "account", instanceName: "project",
                backpressureRetryPolicy: .init(baseDelayMilliseconds: 0, maximumCumulativeDelay: .milliseconds(120))
            ) { "token" }
            let digest = REAPI.digest(body)
            let result = try await client.uploadAvailableBlobs([digest: source])
            #expect(result.available.isEmpty)
            #expect(result.failures[digest]?.contains("retry wait budget exhausted") == true)
            #expect(await state.writeAttempts == 3)
        }
    }

    @Test(.inTemporaryDirectory, arguments: [2, 8, 80], [false, true])
    func refusedUploadRoundsShareOneWaitBudget(blobCount: Int, stream: Bool) async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let state = WireCache()
        var blobs: [REAPI.Digest: URL] = [:]
        for index in 0 ..< blobCount {
            let body = Data(repeating: UInt8(index), count: stream ? 3 * 1024 * 1024 : 1024 * 1024 + 1)
            let source = directory.appending(component: "upload-\(index)").url
            try body.write(to: source)
            blobs[REAPI.digest(body)] = source
        }
        await state.planWrites(Array(repeating: .reject, count: 1000))
        let failure = try REAPIBackpressureRetryPolicyTests.error(seconds: 0, nanos: 100_000_000)
        await state.planUpdates(Array(repeating: .fail(failure), count: 1000))
        let transport: HTTP2ServerTransport.Posix = .http2NIOPosix(
            address: .ipv4(host: "127.0.0.1", port: 0), transportSecurity: .plaintext
        )
        let server = GRPCServer(transport: transport, services: [
            WireCAS(state: state), WireBytes(state: state, admissionError: failure),
        ])
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { try await server.serve() }
            defer { server.beginGracefulShutdown() }
            let address = try await transport.listeningAddress
            var guards = REAPICacheClient.TransferGuards.default
            guards.uploadConcurrency = 2
            let client = try await REAPICacheClient(
                endpoint: .init(host: "127.0.0.1", explicitPort: #require(address.ipv4?.port), isTLS: false),
                accountHandle: "account", instanceName: "project", guards: guards,
                backpressureRetryPolicy: .init(baseDelayMilliseconds: 0, maximumCumulativeDelay: .milliseconds(600))
            ) { "token" }
            let result = try await client.uploadAvailableBlobs(blobs)
            #expect(result.available.isEmpty)
            #expect(result.failures.count == blobCount)
            #expect(result.failures.values.allSatisfy { $0.contains("retry wait budget exhausted") })
            let attempts = await (stream ? state.writeAttempts : state.updateCalls)
            // Each retry must spend at least 100 ms from one 600 ms budget, regardless of rounds.
            #expect(attempts > blobCount)
            #expect(attempts <= blobCount + 6)
        }
    }

    @Test(.inTemporaryDirectory) func presenceChecksAndWritesShareTheUploadWaitBudget() async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let body = Self.blob(3 * 1024 * 1024)
        let source = directory.appending(component: "upload").url
        try body.write(to: source)
        let state = WireCache()
        let failure = try REAPIBackpressureRetryPolicyTests.error(seconds: 0, nanos: 50_000_000)
        await state.planMissingFailures([failure])
        await state.planWrites(Array(repeating: .reject, count: 10))
        let transport: HTTP2ServerTransport.Posix = .http2NIOPosix(
            address: .ipv4(host: "127.0.0.1", port: 0), transportSecurity: .plaintext
        )
        let server = GRPCServer(transport: transport, services: [
            WireCAS(state: state), WireBytes(state: state, admissionError: failure),
        ])
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { try await server.serve() }
            defer { server.beginGracefulShutdown() }
            let address = try await transport.listeningAddress
            let client = try await REAPICacheClient(
                endpoint: .init(host: "127.0.0.1", explicitPort: #require(address.ipv4?.port), isTLS: false),
                accountHandle: "account", instanceName: "project",
                backpressureRetryPolicy: .init(baseDelayMilliseconds: 0, maximumCumulativeDelay: .milliseconds(75))
            ) { "token" }
            let digest = REAPI.digest(body)
            let result = try await client.uploadAvailableBlobs([digest: source])
            #expect(result.available.isEmpty)
            #expect(result.failures[digest]?.contains("retry wait budget exhausted") == true)
            #expect(await state.missingQueries == 2)
            #expect(await state.writeAttempts == 1)
        }
    }

    @Test(.inTemporaryDirectory) func exhaustedBudgetKeepsHealthyTransfersAndResetsForTheNextOperation() async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let state = WireCache()
        var blobs: [REAPI.Digest: URL] = [:]
        var healthy = Set<REAPI.Digest>()
        for index in 0 ..< 8 {
            let stream = index % 2 == 0
            let body = Data(repeating: UInt8(index), count: stream ? 3 * 1024 * 1024 : 1024 * 1024 + 1)
            let source = directory.appending(component: "upload-\(index)").url
            try body.write(to: source)
            let digest = REAPI.digest(body)
            blobs[digest] = source
            if !stream { healthy.insert(digest) }
        }
        await state.planWrites(Array(repeating: .reject, count: 100))
        let failure = try REAPIBackpressureRetryPolicyTests.error(seconds: 0, nanos: 50_000_000)
        let transport: HTTP2ServerTransport.Posix = .http2NIOPosix(
            address: .ipv4(host: "127.0.0.1", port: 0), transportSecurity: .plaintext
        )
        let server = GRPCServer(transport: transport, services: [
            WireCAS(state: state, uploadDelay: .milliseconds(150)), WireBytes(state: state, admissionError: failure),
        ])
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { try await server.serve() }
            defer { server.beginGracefulShutdown() }
            let address = try await transport.listeningAddress
            var guards = REAPICacheClient.TransferGuards.default
            guards.uploadConcurrency = 2
            let client = try await REAPICacheClient(
                endpoint: .init(host: "127.0.0.1", explicitPort: #require(address.ipv4?.port), isTLS: false),
                accountHandle: "account", instanceName: "project", guards: guards,
                backpressureRetryPolicy: .init(baseDelayMilliseconds: 0, maximumCumulativeDelay: .milliseconds(120))
            ) { "token" }
            let result = try await client.uploadAvailableBlobs(blobs)
            #expect(result.available == healthy)
            #expect(result.failures.count == 4)
            #expect(result.failures.values.allSatisfy { $0.contains("retry wait budget exhausted") })
            #expect(await state.blobs.count == 4)

            await state.planWrites([.reject])
            let digest = try #require(Set(blobs.keys).subtracting(healthy).first)
            try await client.uploadBlobs([digest: try #require(blobs[digest])])
            #expect(await state.blobs[digest] != nil)
        }
    }

    @Test(.inTemporaryDirectory) func retriesAnUploadThatStalls() async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let state = WireCache()
        let body = Self.blob(3 * 1024 * 1024)
        let digest = REAPI.digest(body)
        let source = directory.appending(component: "upload").url
        try body.write(to: source)
        await state.planWrites([.hang(after: 1024 * 1024)])
        let transport: HTTP2ServerTransport.Posix = .http2NIOPosix(
            address: .ipv4(host: "127.0.0.1", port: 0), transportSecurity: .plaintext
        )
        let server = GRPCServer(transport: transport, services: [
            WireCAS(state: state), WireBytes(state: state), WireCapabilities(),
        ])
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { try await server.serve() }
            defer { server.beginGracefulShutdown() }
            let address = try await transport.listeningAddress
            let client = try await REAPICacheClient(
                endpoint: .init(host: "127.0.0.1", explicitPort: #require(address.ipv4?.port), isTLS: false),
                accountHandle: "account", instanceName: "project",
                guards: Self.impatientGuards()
            ) { "token" }

            try await client.uploadBlobs([digest: source])

            // Prove that the first attempt reached the scripted stall. A healthy retry can also
            // hit the impatient idle guard on a busy executor, so its attempt count is not fixed.
            #expect(await state.stalledWriteBytes == [1024 * 1024])
            #expect(await state.writeAttempts >= 2)
            #expect(await state.blobs[digest] == body)
        }
    }

    /// Script refusals independently of time; advance the client's retry clock without sleeping.
    private func withDrainingCache(
        refusingFirst refusals: Int? = nil,
        activationPending: Bool = false,
        services: (WireCache) -> [any RegistrableRPCService],
        _ body: (REAPICacheClient, WireCache, DrainGate) async throws -> Void
    ) async throws {
        let now = Mutex(ContinuousClock.now)
        let timing = REAPIDrainRetryLadder.Timing(
            now: { now.withLock { $0 } },
            sleep: { delay in
                try Task.checkCancellation()
                now.withLock { $0 += delay }
            }
        )
        try await REAPIDrainRetryLadder.$timing.withValue(timing) {
            let state = WireCache()
            let gate = DrainGate(refusals: refusals, activationPending: activationPending)
            let transport: HTTP2ServerTransport.Posix = .http2NIOPosix(
                address: .ipv4(host: "127.0.0.1", port: 0), transportSecurity: .plaintext
            )
            let server = GRPCServer(transport: transport, services: services(state), interceptors: [gate])
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask { try await server.serve() }
                defer { server.beginGracefulShutdown() }
                let address = try await transport.listeningAddress
                let client = try await REAPICacheClient(
                    endpoint: .init(host: "127.0.0.1", explicitPort: #require(address.ipv4?.port), isTLS: false),
                    accountHandle: "account", instanceName: "project"
                ) { "token" }
                try await body(client, state, gate)
            }
        }
    }

    /// Four refusals exceed the ordinary retry budget and must still allow recovery.
    @Test(.inTemporaryDirectory, arguments: [false, true])
    func ridesOutADrainingReplicaWhileUploading(stream: Bool) async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let body = Self.blob(stream ? 3 * 1024 * 1024 : 1024)
        let digest = REAPI.digest(body)
        let source = directory.appending(component: "upload").url
        try body.write(to: source)

        try await withDrainingCache(
            refusingFirst: 4,
            services: { [WireCAS(state: $0), WireBytes(state: $0)] }
        ) { client, state, gate in
            try await client.uploadBlobs([digest: source])

            #expect(await state.blobs[digest] == body)
            #expect(gate.refusals == 4)
        }
    }

    @Test func ridesOutADrainingReplicaWhileLookingUpAnAction() async throws {
        try await withDrainingCache(
            refusingFirst: 4,
            services: { [WireActions(state: $0)] }
        ) { client, state, gate in
            let digest = REAPI.digest(Data("action".utf8))
            let result = REAPI.ActionResult.with { $0.exitCode = 0 }
            await state.put(result, digest: digest)

            let found = try await client.actionResult(for: digest)

            #expect(found == result)
            #expect(gate.refusals == 4)
        }
    }

    @Test(.inTemporaryDirectory) func ridesOutADrainingReplicaWhileReadingABlob() async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let body = Self.blob(3 * 1024 * 1024)
        let digest = REAPI.digest(body)
        let destination = directory.appending(component: "download").url

        try await withDrainingCache(
            refusingFirst: 4,
            services: { [WireCAS(state: $0), WireBytes(state: $0)] }
        ) { client, state, gate in
            await state.put(body, digest: digest)

            try await client.downloadBlob(digest, to: destination)

            #expect(try Data(contentsOf: destination) == body)
            #expect(gate.refusals == 4)
        }
    }

    /// A client that never reaches a serving replica fails instead of stalling for the rest of the drain.
    @Test(.timeLimit(.minutes(1))) func givesUpOnADrainThatOutlastsTheRetryWindow() async throws {
        try await withDrainingCache(
            services: { [WireActions(state: $0)] }
        ) { client, _, gate in
            let start = REAPIDrainRetryLadder.timing.now()
            let error = await #expect(throws: RPCError.self) {
                try await client.actionResult(for: REAPI.digest(Data("action".utf8)))
            }

            #expect(error?.code == .unavailable)
            #expect(error?.message == "server is draining")
            #expect(REAPIDrainRetryLadder.timing.now() - start == .seconds(5))
            #expect(gate.refusals == 9)
        }
    }

    /// The activation gateway answers while it wakes a cache; waiting on it is its own budget's job.
    @Test func keepsTheOrdinaryAttemptsForAnActivationGatewayAnswer() async throws {
        try await withDrainingCache(
            activationPending: true,
            services: { [WireActions(state: $0)] }
        ) { client, _, gate in
            await #expect(throws: RPCError.self) {
                try await client.actionResult(for: REAPI.digest(Data("action".utf8)))
            }

            #expect(gate.refusals == 3)
        }
    }

    @Test func drainRetriesStartAtOnceThenBackOffToAOneSecondCap() {
        var ladder = REAPIDrainRetryLadder()
        let now = ContinuousClock.now

        let delays = (0 ..< 5).map { _ in ladder.nextDelay(now: now) }

        #expect(delays == [.zero, .milliseconds(250), .milliseconds(500), .seconds(1), .seconds(1)])
    }

    @Test func drainRetriesNeverWaitPastTheWindow() {
        var ladder = REAPIDrainRetryLadder()
        let start = ContinuousClock.now
        var now = start
        let expectedDelays: [Duration] = [
            .zero, .milliseconds(250), .milliseconds(500),
            .seconds(1), .seconds(1), .seconds(1), .seconds(1), .milliseconds(250),
        ]
        for expected in expectedDelays {
            #expect(ladder.nextDelay(now: now) == expected)
            now += expected
        }

        #expect(now - start == .seconds(5))
        #expect(ladder.nextDelay(now: now) == nil)
        #expect(ladder.nextDelay(now: now + .seconds(60)) == nil)
    }

    @Test func drainRetriesIncludeRPCAndSchedulingDelaysInTheWindow() {
        var ladder = REAPIDrainRetryLadder()
        let start = ContinuousClock.now

        #expect(ladder.nextDelay(now: start) == .zero)
        #expect(ladder.nextDelay(now: start + .seconds(3)) == .milliseconds(250))
        #expect(ladder.nextDelay(now: start + .milliseconds(4900)) == .milliseconds(100))
        #expect(ladder.nextDelay(now: start + .seconds(5) - .nanoseconds(1)) == .nanoseconds(1))
        #expect(ladder.nextDelay(now: start + .seconds(5)) == nil)
        #expect(ladder.nextDelay(now: start + .seconds(30)) == nil)
    }

    @Test func onlyKurasDrainRefusalIsADrainRefusal() {
        var pending = Metadata()
        pending.addString("pending", forKey: "x-tuist-cache-activation")

        #expect(REAPIDrainRetryLadder.isDrainRefusal(RPCError(code: .unavailable, message: "server is draining")))
        #expect(!REAPIDrainRetryLadder.isDrainRefusal(RPCError(code: .unavailable, message: "connection refused")))
        #expect(!REAPIDrainRetryLadder.isDrainRefusal(RPCError(code: .resourceExhausted, message: "server is draining")))
        #expect(!REAPIDrainRetryLadder.isDrainRefusal(
            RPCError(code: .unavailable, message: "server is draining", metadata: pending)
        ))
    }

    private static let caPEM = """
    -----BEGIN CERTIFICATE-----
    MIIC1jCCAb6gAwIBAgIJAJlwwm+UwR8bMA0GCSqGSIb3DQEBCwUAMBgxFjAUBgNV
    BAMMDVR1aXN0IFRlc3QgQ0EwHhcNMjYwNzMwMTAyNzQzWhcNMzYwNzI3MTAyNzQz
    WjAYMRYwFAYDVQQDDA1UdWlzdCBUZXN0IENBMIIBIjANBgkqhkiG9w0BAQEFAAOC
    AQ8AMIIBCgKCAQEAqFVEuF4ifFLLwqHbmAq8n85/T48H9EZ+JgeNG/hqPohrEdYV
    xyqVUE3P486kMWiSBvj6DsiE52SYjpQ90UmvmZltgepdy5nas3O+l0PbP4t8RTnT
    UY8jKBd8XmW3/CXnf4UxRMN54SuY8ehsrxHFLjeW3IErDqwhFIT2okPKNRCZTY2t
    aUF5brOCenAA4fkrltFgTY6klIggRr4UtUgQXRqLAgNWH6wxiaqNpP+ObtZjNp5e
    YlgQxcJVkDso3fV+huvdjmh+mIrCmHRtHc6ctNqnH7E4NY6f5e0gURusJV+UX6xS
    T7UlKn0sGL9xUtKNJXnCH/UOOd5nzuENnSFbdwIDAQABoyMwITAPBgNVHRMBAf8E
    BTADAQH/MA4GA1UdDwEB/wQEAwIBBjANBgkqhkiG9w0BAQsFAAOCAQEAfmPzhf94
    F+CnPseiC6giYtrefx23r9G1P1e1wCSph5atFmdLW6Q2sDeab7LPSQUqnEx1/Q7I
    mYwgPNZExQoxBYla9zvqyC/TWYSR2768oLSwSAqGKa7iN+QiO+fFZJeelXW1Fz2z
    QQEd/RMZPotQMWTtoJ36gSwFrk8SraRT4l8E+iWhOTH+nNmPJWmcq3MPgL0j3aaS
    xuSsMl2S/1JBAVkwnsQt2Ldwxs8si7ACeeneESn1L22jtRiQJAvadurOOvmXYItY
    JJDM29xzYSuzuf7j46+zSYushfZ0faO9E9lp7PrYcUHNI4PPs1a3I/v5rtl1YtA8
    NQOawDBP+hdGwA==
    -----END CERTIFICATE-----
    """
}

private actor WireCache {
    nonisolated let uploadActivity = Mutex((active: 0, peak: 0))
    /// Read requests of any kind in flight at once: batch reads, splits, and ByteStream reads.
    nonisolated let readActivity = Mutex((active: 0, peak: 0))
    nonisolated func beginReadRequest() { readActivity.withLock { $0.active += 1; $0.peak = max($0.peak, $0.active) } }
    nonisolated func endReadRequest() { readActivity.withLock { $0.active -= 1 } }
    var blobs: [REAPI.Digest: Data] = [:]
    var actions: [REAPI.Digest: REAPI.ActionResult] = [:]
    var actionQueries: [REAPI.Digest: Int] = [:]
    var peakActionQueries = 0
    private var activeActionQueries = 0
    var lookupKinds: [String?] = []
    func recordLookup(_ kind: String?) { lookupKinds.append(kind) }
    func lookup(_ digest: REAPI.Digest) async throws -> REAPI.ActionResult? {
        actionQueries[digest, default: 0] += 1
        activeActionQueries += 1
        peakActionQueries = max(peakActionQueries, activeActionQueries)
        defer { activeActionQueries -= 1 }
        try await Task.sleep(for: .milliseconds(50))
        return actions[digest]
    }

    var missingQueries = 0
    private var missingFailures: [RPCError] = []
    func planMissingFailures(_ failures: [RPCError]) { missingFailures = failures }
    func recordMissingQuery() throws {
        missingQueries += 1
        if !missingFailures.isEmpty { throw missingFailures.removeFirst() }
    }

    var compressedUpdates = 0
    var compressedWrites = 0
    var compressedReads = 0
    var compressedBatchReads = 0
    func recordCompressedBatchRead() { compressedBatchReads += 1 }
    var streamWriteBytes = 0
    func recordCompressedUpdate() { compressedUpdates += 1 }
    func recordStreamWrite(bytes: Int, compressed: Bool) {
        streamWriteBytes += bytes
        if compressed { compressedWrites += 1 }
    }

    func recordCompressedRead() { compressedReads += 1 }
    var writes = 0
    var updateCalls = 0
    var readCalls = 0
    var largestBatch = 0
    private var failUpdate = false
    private var failRead = false
    func failNextBatches() { failUpdate = true; failRead = true }

    private var readFailures: [RPCError] = []
    func planReadFailures(_ failures: [RPCError]) { readFailures = failures }

    /// What each successive BatchUpdateBlobs call does, consumed in order; once used up, calls store their blobs.
    enum UpdateStep: Sendable {
        case reject(status: Int32)
        case fail(RPCError)
    }

    private var updateSteps: [UpdateStep] = []
    func planUpdates(_ steps: [UpdateStep]) { updateSteps = steps }
    func nextUpdateStep() -> UpdateStep? { updateSteps.isEmpty ? nil : updateSteps.removeFirst() }
    var updateBytes = 0
    var splices = 0
    var splitCalls = 0
    /// The chunks each spliced blob was assembled from, which `SplitBlob` describes.
    var recipes: [REAPI.Digest: [REAPI.Digest]] = [:]
    func splice(_ data: Data, digest: REAPI.Digest, chunks: [REAPI.Digest]) {
        put(data, digest: digest)
        recipes[digest] = chunks
    }

    func recipe(of digest: REAPI.Digest) -> [REAPI.Digest]? {
        splitCalls += 1
        return recipes[digest]
    }

    private var evictsBeforeSplice = false
    /// Drops the first chunk of the next splice, the way the cache evicts a chunk between its upload and the splice.
    func evictAChunkBeforeTheNextSplice() { evictsBeforeSplice = true }
    /// Batch uploads and splices in the order the cache received them.
    var events: [String] = []
    func beginSplice(chunks: [REAPI.Digest]) {
        splices += 1
        events.append("splice")
        if evictsBeforeSplice, let chunk = chunks.first {
            evictsBeforeSplice = false
            blobs[chunk] = nil
        }
    }

    func beginUpdate(bytes: Int) throws {
        updateCalls += 1
        updateBytes += bytes
        events.append("update")
        largestBatch = max(largestBatch, bytes)
        if failUpdate { failUpdate = false; throw RPCError(code: .unavailable, message: "Injected transient failure") }
    }

    func beginRead() throws {
        readCalls += 1
        if !readFailures.isEmpty { throw readFailures.removeFirst() }
        if failRead { failRead = false; throw RPCError(code: .resourceExhausted, message: "Injected transient pressure") }
    }

    /// What each successive ByteStream read of a blob does, consumed in order. A blob without a
    /// plan, or one whose plan is used up, is served whole.
    private var readPlans: [REAPI.Digest: [ReadPlan]] = [:]
    var readOffsets: [REAPI.Digest: [Int64]] = [:]
    func plan(_ plans: [ReadPlan], for digest: REAPI.Digest) { readPlans[digest] = plans }
    func nextPlan(for digest: REAPI.Digest, offset: Int64) -> ReadPlan {
        readOffsets[digest, default: []].append(offset)
        guard var plans = readPlans[digest], let plan = plans.first else { return .complete }
        plans.removeFirst()
        readPlans[digest] = plans
        return plan
    }

    /// What each successive ByteStream write does, consumed in order.
    private var writePlans: [WritePlan] = []
    var writeAttempts = 0
    var writeAttemptTimes: [ContinuousClock.Instant] = []
    var stalledWriteBytes: [Int] = []
    func recordStalledWrite(bytes: Int) { stalledWriteBytes.append(bytes) }
    func planWrites(_ plans: [WritePlan]) { writePlans = plans }
    func nextWritePlan() -> WritePlan {
        writeAttempts += 1
        writeAttemptTimes.append(.now)
        guard let plan = writePlans.first else { return .complete }
        writePlans.removeFirst()
        return plan
    }

    func put(_ data: Data, digest: REAPI.Digest) { blobs[digest] = data; writes += 1 }
    func put(_ result: REAPI.ActionResult, digest: REAPI.Digest) { actions[digest] = result }
    func corrupt(_ digest: REAPI.Digest) {
        guard var data = blobs[digest], !data.isEmpty else { return }
        data[data.startIndex] ^= 0xFF
        blobs[digest] = data
    }

    func drop(_ digests: [REAPI.Digest]) { for digest in digests {
        blobs[digest] = nil
    } }
}

private struct WireActions: Build_Bazel_Remote_Execution_V2_ActionCache.ServiceProtocol {
    let state: WireCache
    var failure: RPCError?
    var delay: Duration = .zero
    func getActionResult(
        request: ServerRequest<Build_Bazel_Remote_Execution_V2_GetActionResultRequest>,
        context _: ServerContext
    ) async throws -> ServerResponse<REAPI.ActionResult> {
        #expect(Array(request.metadata[stringValues: "authorization"]).first == "Bearer token")
        #expect(Array(request.metadata[stringValues: "x-tuist-account-handle"]).first == "account")
        #expect(request.message.instanceName == "project")
        #expect(request.message.digestFunction == .sha256)
        #expect(request.message.inlineStdout && request.message.inlineStderr)
        await state.recordLookup(Array(request.metadata[stringValues: "x-tuist-lookup"]).first)
        try await Task.sleep(for: delay)
        let result = try await state.lookup(request.message.actionDigest)
        if let failure { throw failure }
        guard let result else { throw RPCError(
            code: .notFound,
            message: "Missing action"
        ) }
        return ServerResponse(message: result, metadata: [:])
    }

    func updateActionResult(
        request: ServerRequest<Build_Bazel_Remote_Execution_V2_UpdateActionResultRequest>,
        context _: ServerContext
    ) async throws -> ServerResponse<REAPI.ActionResult> {
        #expect(request.message.instanceName == "project")
        #expect(request.message.digestFunction == .sha256)
        await state.put(request.message.actionResult, digest: request.message.actionDigest)
        return ServerResponse(message: request.message.actionResult, metadata: [:])
    }
}

private struct WireCAS: Build_Bazel_Remote_Execution_V2_ContentAddressableStorage.SimpleServiceProtocol {
    let state: WireCache
    var compressReads = true
    var readDelay: Duration = .zero
    var uploadDelay: Duration = .zero
    /// Like Kura before it served the empty blob: reported present by convention, but never stored.
    var reportsEmptyBlobWithoutStoringIt = false
    var splices = false

    func spliceBlob(
        request: Build_Bazel_Remote_Execution_V2_SpliceBlobRequest,
        context _: ServerContext
    ) async throws -> Build_Bazel_Remote_Execution_V2_SpliceBlobResponse {
        guard splices else { throw RPCError(code: .unimplemented, message: "SpliceBlob is not enabled") }
        #expect(request.instanceName == "project")
        #expect(request.digestFunction == .sha256)
        #expect(request.chunkingFunction == .fastCdc2020)
        await state.beginSplice(chunks: request.chunkDigests)
        let blobs = await state.blobs
        var data = Data()
        for chunk in request.chunkDigests {
            #expect(chunk.sizeBytes <= 2 * 1024 * 1024)
            guard let bytes = blobs[chunk] else {
                throw RPCError(code: .notFound, message: "one or more blob chunks are missing")
            }
            data.append(bytes)
        }
        guard REAPI.digest(data) == request.blobDigest else {
            throw RPCError(code: .invalidArgument, message: "chunk contents do not match the declared blob digest")
        }
        await state.splice(data, digest: request.blobDigest, chunks: request.chunkDigests)
        return .with { $0.blobDigest = request.blobDigest }
    }

    func splitBlob(
        request: Build_Bazel_Remote_Execution_V2_SplitBlobRequest,
        context _: ServerContext
    ) async throws -> Build_Bazel_Remote_Execution_V2_SplitBlobResponse {
        guard splices else { throw RPCError(code: .unimplemented, message: "SplitBlob is not served") }
        state.beginReadRequest()
        defer { state.endReadRequest() }
        if readDelay != .zero { try await Task.sleep(for: readDelay) }
        #expect(request.instanceName == "project")
        guard let chunks = await state.recipe(of: request.blobDigest) else {
            throw RPCError(code: .notFound, message: "blob has no chunk recipe")
        }
        return .with {
            $0.chunkDigests = chunks
            $0.chunkingFunction = .fastCdc2020
        }
    }

    func batchUpdateBlobs(
        request: Build_Bazel_Remote_Execution_V2_BatchUpdateBlobsRequest,
        context _: ServerContext
    ) async throws -> Build_Bazel_Remote_Execution_V2_BatchUpdateBlobsResponse {
        state.uploadActivity.withLock { $0.active += 1; $0.peak = max($0.peak, $0.active) }
        defer { state.uploadActivity.withLock { $0.active -= 1 } }
        if uploadDelay != .zero { try await Task.sleep(for: uploadDelay) }
        try await state.beginUpdate(bytes: request.requests.reduce(0) { $0 + $1.data.count })
        switch await state.nextUpdateStep() {
        case let .reject(status):
            return .with { $0.responses = request.requests.map { entry in .with {
                $0.digest = entry.digest
                $0.status.code = status
                $0.status.message = "Injected rejection"
            } } }
        case let .fail(error):
            throw error
        case nil:
            break
        }
        for entry in request.requests {
            let data: Data
            if entry.compressor == .zstd {
                data = try REAPICompression.decompress(entry.data, size: entry.digest.sizeBytes)
                await state.recordCompressedUpdate()
            } else {
                #expect(entry.compressor == .identity)
                data = entry.data
            }
            #expect(REAPI.digest(data) == entry.digest)
            await state.put(data, digest: entry.digest)
        }
        return .with { $0.responses = request.requests.map { entry in .with { $0.digest = entry.digest } } }
    }

    func batchReadBlobs(
        request: Build_Bazel_Remote_Execution_V2_BatchReadBlobsRequest,
        context _: ServerContext
    ) async throws -> Build_Bazel_Remote_Execution_V2_BatchReadBlobsResponse {
        state.beginReadRequest()
        defer { state.endReadRequest() }
        try await state.beginRead()
        if readDelay != .zero { try await Task.sleep(for: readDelay) }
        #expect(request.acceptableCompressors == [.zstd])
        let blobs = await state.blobs
        if compressReads, request.digests.contains(where: { (blobs[$0]?.count ?? 0) >= 1024 }) {
            await state.recordCompressedBatchRead()
        }
        return try .with { result in
            result.responses = try request.digests.map { digest in
                try .with {
                    $0.digest = digest
                    if let data = blobs[digest] {
                        if compressReads, request.acceptableCompressors.contains(.zstd), data.count >= 1024 {
                            $0.data = try REAPICompression.compress(data)
                            $0.compressor = .zstd
                        } else { $0.data = data }
                    } else { $0.status.code = 5 }
                }
            }
        }
    }

    func findMissingBlobs(
        request: Build_Bazel_Remote_Execution_V2_FindMissingBlobsRequest,
        context _: ServerContext
    ) async throws -> Build_Bazel_Remote_Execution_V2_FindMissingBlobsResponse {
        #expect(request.instanceName == "project")
        #expect(request.digestFunction == .sha256)
        try await state.recordMissingQuery()
        let present = await state.blobs
        return .with { $0.missingBlobDigests = request.blobDigests.filter {
            present[$0] == nil && !(reportsEmptyBlobWithoutStoringIt && $0 == REAPI.emptyBlob)
        } }
    }
}

/// How a scripted ByteStream read ends.
private enum ReadPlan: Sendable {
    case reject(RPCError)
    /// Serves the rest of the blob.
    case complete
    /// Serves this many bytes, then fails the stream the way a dropped connection does.
    case cut(after: Int)
    /// Serves this many bytes, then delivers nothing further.
    case hang(after: Int)
    /// Waits, then serves the rest of the blob, the way a slow link delivers a large message.
    case delayFirstMessage(Duration)
}

/// How a scripted ByteStream write ends.
private enum WritePlan: Sendable {
    case reject
    /// Accepts the whole blob.
    case complete
    /// Accepts this many bytes, then stops reading the request.
    case hang(after: Int)
}

private struct WireBytes: Google_Bytestream_ByteStream.SimpleServiceProtocol {
    let state: WireCache
    var uploadDelay: Duration = .zero
    var readDelay: Duration = .zero
    var admissionError: RPCError?
    func read(
        request: Google_Bytestream_ReadRequest,
        response: RPCWriter<Google_Bytestream_ReadResponse>,
        context _: ServerContext
    ) async throws {
        state.beginReadRequest()
        defer { state.endReadRequest() }
        if readDelay != .zero { try await Task.sleep(for: readDelay) }
        let digest = try parse(request.resourceName)
        guard let blob = await state.blobs[digest] else { throw RPCError(code: .notFound, message: "Missing blob") }
        guard request.readOffset >= 0, request.readOffset <= Int64(blob.count) else {
            throw RPCError(code: .outOfRange, message: "read_offset exceeds blob size")
        }
        let plan = await state.nextPlan(for: digest, offset: request.readOffset)
        // `read_offset` names an offset into the uncompressed blob, so a compressed read of a
        // resumed range is a new zstd stream over the remaining bytes, as Kura serves it.
        var data = blob.suffix(from: Int(request.readOffset))
        if request.resourceName.contains("/compressed-blobs/zstd/") {
            if await state.recipes[digest] != nil {
                throw RPCError(code: .unimplemented, message: "compressed reads of chunked blobs are not supported")
            }
            data = try REAPICompression.compress(Data(data))[...]
            await state.recordCompressedRead()
        }
        if case let .delayFirstMessage(delay) = plan { try await Task.sleep(for: delay) }
        let served: Int
        switch plan {
        case .complete, .delayFirstMessage: served = data.count
        case let .cut(after), let .hang(after): served = min(after, data.count)
        case let .reject(error): throw error
        }
        let payload = Data(data.prefix(served))
        for offset in stride(from: 0, to: payload.count, by: 16384) {
            try await response
                .write(.with { $0.data = payload.subdata(in: offset ..< min(offset + 16384, payload.count)) })
        }
        switch plan {
        case .complete, .delayFirstMessage: return
        case .cut: throw RPCError(code: .unavailable, message: "Injected mid-stream failure")
        case let .reject(error): throw error
        case .hang: try await Task.sleep(for: .seconds(30))
        }
    }

    func write(
        request: RPCAsyncSequence<Google_Bytestream_WriteRequest, any Error>,
        context: ServerContext
    ) async throws -> Google_Bytestream_WriteResponse {
        state.uploadActivity.withLock { $0.active += 1; $0.peak = max($0.peak, $0.active) }
        defer { state.uploadActivity.withLock { $0.active -= 1 } }
        if uploadDelay != .zero { try await Task.sleep(for: uploadDelay) }
        let plan = await state.nextWritePlan()
        if case .reject = plan {
            throw admissionError ?? RPCError(code: .resourceExhausted, message: "Injected staging rejection")
        }
        var data = Data()
        var digest: REAPI.Digest?
        var finished = false
        var compressed = false
        for try await message in request {
            #expect(message.writeOffset == data.count)
            #expect(message.data.count <= 2 * 1024 * 1024)
            #expect(!finished)
            digest = try parse(message.resourceName)
            compressed = message.resourceName.contains("/compressed-blobs/zstd/")
            data.append(message.data)
            finished = message.finishWrite
            if case let .hang(after) = plan, data.count >= after {
                await state.recordStalledWrite(bytes: data.count)
                // RPC cancellation does not cancel the handler's Task. Stop here permanently,
                // rather than waking up and sleeping again for every buffered upload message.
                try await context.cancellation.cancelled
                throw CancellationError()
            }
        }
        let expected = try #require(digest)
        #expect(finished)
        let wireSize = data.count
        if compressed { data = try REAPICompression.decompress(data, size: expected.sizeBytes) }
        #expect(REAPI.digest(data) == expected)
        await state.put(data, digest: expected)
        await state.recordStreamWrite(bytes: wireSize, compressed: compressed)
        return .with { $0.committedSize = Int64(wireSize) }
    }

    private func parse(_ name: String) throws -> REAPI.Digest {
        let parts = name.split(separator: "/")
        #expect(parts.first == "project")
        #expect(parts[parts.count - 3] == "blobs" ||
            (parts[parts.count - 3] == "zstd" && parts[parts.count - 4] == "compressed-blobs"))
        let size = try #require(Int64(parts.last!))
        return .with { $0.hash = String(parts[parts.count - 2]); $0.sizeBytes = size }
    }
}

private struct WireCapabilities: Build_Bazel_Remote_Execution_V2_Capabilities.SimpleServiceProtocol {
    var streamCompression = false
    var batchCompression = false
    var maximumBatchBytes: Int64 = 32 * 1024
    /// The FastCDC average chunk size the server splices with, or `nil` when it does not advertise splicing.
    var splicingAverageChunkBytes: UInt64?
    func getCapabilities(
        request _: Build_Bazel_Remote_Execution_V2_GetCapabilitiesRequest,
        context _: ServerContext
    ) async throws -> Build_Bazel_Remote_Execution_V2_ServerCapabilities {
        .with {
            $0.cacheCapabilities.digestFunctions = [.sha256]
            $0.cacheCapabilities.maxBatchTotalSizeBytes = maximumBatchBytes
            $0.cacheCapabilities.supportedCompressors = streamCompression ? [.zstd] : []
            $0.cacheCapabilities.supportedBatchUpdateCompressors = batchCompression ? [.zstd] : []
            if let splicingAverageChunkBytes {
                $0.cacheCapabilities.splitBlobSupport = true
                $0.cacheCapabilities.spliceBlobSupport = true
                $0.cacheCapabilities.fastCdc2020Params = .with { $0.avgChunkSizeBytes = splicingAverageChunkBytes }
            }
        }
    }
}

private struct NoBinaryFallback: CacheStoring {
    func fetch(_: Set<CacheStorableItem>, cacheCategory _: RemoteCacheCategory) async throws -> [CacheItem: AbsolutePath] {
        Issue.record("Binary lookup reached the selective-test delegate")
        return [:]
    }

    func store(_: [CacheStorableItem: [AbsolutePath]], cacheCategory _: RemoteCacheCategory) async throws -> [CacheStorableItem] {
        Issue.record("Binary store reached the selective-test delegate")
        return []
    }
}

/// Refuses the first configured calls before their handlers run, or every call when the count is nil.
private final class DrainGate: ServerInterceptor, Sendable {
    private let maximumRefusals: Int?
    private let activationPending: Bool
    private let state = Mutex(0)

    var refusals: Int { state.withLock { $0 } }

    init(refusals: Int?, activationPending: Bool) {
        maximumRefusals = refusals
        self.activationPending = activationPending
    }

    func intercept<Input: Sendable, Output: Sendable>(
        request: StreamingServerRequest<Input>,
        context: ServerContext,
        next: @Sendable (StreamingServerRequest<Input>, ServerContext) async throws -> StreamingServerResponse<Output>
    ) async throws -> StreamingServerResponse<Output> {
        let refuses = state.withLock { refusals in
            if let maximumRefusals, refusals >= maximumRefusals { return false }
            refusals += 1
            return true
        }
        guard refuses else { return try await next(request, context) }
        var metadata = Metadata()
        if activationPending { metadata.addString("pending", forKey: "x-tuist-cache-activation") }
        throw RPCError(code: .unavailable, message: "server is draining", metadata: metadata)
    }
}
