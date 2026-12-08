import FileSystem
import FileSystemTesting
import Foundation
import Mockable
import Path
import SwiftProtobuf
import TestCoverageAttribution
import Testing
import TuistCache
import TuistCore
import TuistEnvironment
import TuistEnvironmentTesting
import TuistREAPI
import TuistServer
import TuistTesting
import XcodeGraph

@testable import TuistCacheEE

@Suite(.coverageAttribution)
struct BinaryCacheStorageTests {
    private let fingerprints = ["ios-device": "device-inputs", "ios-simulator": "simulator-inputs", "macos-device": "mac-inputs"]

    @Test(.inTemporaryDirectory) func sdkActionsShareBlobsAndNarrowReadersOnlyDownloadTheirSlices() async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let remote = MemoryREAPICache()
        let producer = subject(directory.appending(component: "producer"), remote: remote)
        let artifact = directory.appending(component: "Shared.xcframework")
        try await makeArtifact(at: artifact, variants: Set(fingerprints.keys))
        let combined = item("combined", fingerprints)
        #expect(try await producer.store([combined: [artifact]], cacheCategory: .binaries) == [combined])
        #expect(await remote.actions.count == 3)
        let shared = REAPI.digest(Data("shared-resource".utf8))
        #expect(await remote.uploads[shared] == 1)

        let reader = subject(directory.appending(component: "reader"), remote: remote)
        let ios = item("ios", fingerprints.filter { $0.key != "macos-device" })
        let hits = try await reader.fetch([ios], cacheCategory: .binaries)
        let path = try #require(hits.values.first)
        #expect(try await XCFrameworkCoverageService().coverage(at: path).keys.sorted() == ["ios-device", "ios-simulator"])
        #expect(await remote.downloads[shared] == 1)
        let exact = try BinaryCacheAction(name: ios.name, targetHash: ios.hash)
        #expect(await remote.queries[exact.digest] == nil)
        #expect(await remote.downloads[REAPI.digest(Data("macos-device".utf8))] == nil)
        let count = await remote.downloads
        #expect(try await reader.fetch([ios], cacheCategory: .binaries).values.first == path)
        #expect(await remote.downloads == count)
        #expect(try await reader.fetch([combined], cacheCategory: .binaries).count == 1)
        #expect(await remote.downloads[shared] == 1)
        #expect(await remote.downloads[REAPI.digest(Data("macos-device".utf8))] == 1)
    }

    @Test(.inTemporaryDirectory) func independentlyWarmedSDKsComposeWithoutSubsetRecords() async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let remote = MemoryREAPICache()
        let producer = subject(directory.appending(component: "producer"), remote: remote)
        let artifact = directory.appending(component: "Shared.xcframework")
        try await makeArtifact(at: artifact, variants: Set(fingerprints.keys))
        let ios = item("ios", fingerprints.filter { $0.key != "macos-device" })
        _ = try await producer.store([ios: [artifact]], cacheCategory: .binaries)
        let reader = subject(directory.appending(component: "reader"), remote: remote)
        let combined = item("combined", fingerprints)
        #expect(try await reader.fetch([combined], cacheCategory: .binaries).isEmpty)
        let mac = item("mac", fingerprints.filter { $0.key == "macos-device" })
        _ = try await subject(directory.appending(component: "other-producer"), remote: remote)
            .store([mac: [artifact]], cacheCategory: .binaries)
        let hits = try await reader.fetch([combined], cacheCategory: .binaries)
        #expect(hits.count == 1)
        #expect(await remote.actions.count == 3)
        #expect(await remote.uploads.values.allSatisfy { $0 == 1 })
        let fresh = subject(directory.appending(component: "fresh-reader"), remote: remote)
        #expect(try await fresh.fetch([item("different-consumer-graph", fingerprints)], cacheCategory: .binaries).count == 1)
        for variant in fingerprints.keys {
            var changed = fingerprints
            changed[variant] = "changed-compilation-settings"
            #expect(try await fresh.fetch([item("changed", changed)], cacheCategory: .binaries).isEmpty)
        }
    }

    @Test(.inTemporaryDirectory, arguments: [BinaryCacheVariant.iosSimulator, .iosDevice])
    func partialWarmAndFullWarmShareSDKKeysAndOnlyPlanMissingBuilds(firstVariant: BinaryCacheVariant) async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let cache = subject(directory.appending(component: "cache"))
        let target = GraphTarget.test(target: .test(name: "Shared", product: .framework))
        let sdkHashes = fingerprints.filter { $0.key != "macos-device" }
        let inputs = ["same-target-hash": sdkHashes]
        let targets = [(target, "same-target-hash")]
        let selection: BinaryCacheSDKSelection = firstVariant == .iosSimulator ? .simulators : .devices
        let missingVariant: BinaryCacheVariant = firstVariant == .iosSimulator ? .iosDevice : .iosSimulator
        let withCatalyst = fingerprints.merging(["ios-maccatalyst": "catalyst-inputs"]) { _, new in new }
        #expect(selection.fingerprints(withCatalyst) == [
            firstVariant.rawValue: sdkHashes[firstVariant.rawValue]!, "macos-device": "mac-inputs",
        ])
        // A warm's per-SDK batch still builds macros, which run on the Mac and link their dependencies' macOS slices.
        #expect(BinaryCacheSDKSelection.variant(firstVariant).fingerprints(withCatalyst) == [
            firstVariant.rawValue: sdkHashes[firstVariant.rawValue]!, "macos-device": "mac-inputs",
        ])
        let cold = try await CacheWarmPlan.make(
            targets: targets, fingerprints: inputs, storage: cache, preserving: []
        ).batches
        #expect(cold.count == 1 && cold[0].variant == nil)
        #expect(cold[0].fingerprints == inputs)
        let partial = try await CacheWarmPlan.make(
            targets: targets, fingerprints: inputs, sdkSelection: selection, storage: cache, preserving: []
        ).batches
        #expect(partial.map(\.variant) == [firstVariant])
        let partialArtifact = directory.appending(components: "partial", "Shared.xcframework")
        try await makeArtifact(at: partialArtifact, variants: [firstVariant.rawValue])
        let partialItem = CacheStorableItem(name: "Shared", hash: "same-target-hash", metadata: .init(
            binaryCacheFingerprints: partial[0].fingerprints["same-target-hash"]!, requiresSDKSlices: true
        ))
        _ = try await cache.store([partialItem: [partialArtifact]], cacheCategory: .binaries)
        #expect(try await cache.fetch([item("same-target-hash", sdkHashes)], cacheCategory: .binaries).isEmpty)
        let remaining = try await CacheWarmPlan.make(
            targets: targets, fingerprints: inputs, storage: cache, preserving: []
        ).batches
        #expect(remaining.map(\.variant) == [missingVariant])
        let remainingArtifact = directory.appending(components: "remaining", "Shared.xcframework")
        try await makeArtifact(at: remainingArtifact, variants: [missingVariant.rawValue])
        _ = try await cache.store([CacheStorableItem(name: "Shared", hash: "same-target-hash", metadata: .init(
            binaryCacheFingerprints: remaining[0].fingerprints["same-target-hash"]!, requiresSDKSlices: true
        )): [remainingArtifact]], cacheCategory: .binaries)
        let restored = try #require(try await cache.fetch([item("same-target-hash", sdkHashes)], cacheCategory: .binaries).values
            .first)
        #expect(try await XCFrameworkCoverageService().coverage(at: restored).keys.sorted() == ["ios-device", "ios-simulator"])
        for selection in [BinaryCacheSDKSelection.all, .simulators, .devices] {
            #expect(try await CacheWarmPlan.make(
                targets: targets, fingerprints: inputs, sdkSelection: selection, storage: cache, preserving: []
            ).batches.isEmpty)
        }
    }

    @Test(.inTemporaryDirectory) func asymmetricSDKMissesStaySeparateAndLocalSlicesCanBeRepublished() async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let root = directory.appending(component: "cache")
        let local = subject(root)
        let targets = ["Consumer", "Dependency"].map {
            (GraphTarget.test(target: .test(name: $0, product: .framework)), $0.lowercased())
        }
        let inputs = Dictionary(uniqueKeysWithValues: targets.map { target, hash in
            (hash, ["ios-device": "\(target.target.name)-device", "ios-simulator": "\(target.target.name)-simulator"])
        })
        for (index, variant) in [BinaryCacheVariant.iosDevice, .iosSimulator].enumerated() {
            let (target, hash) = targets[index]
            let artifact = directory.appending(component: "\(target.target.name).xcframework")
            try await makeArtifact(at: artifact, variants: [variant.rawValue], name: target.target.name)
            _ = try await local.store([CacheStorableItem(name: target.target.name, hash: hash, metadata: .init(
                binaryCacheFingerprints: [variant.rawValue: inputs[hash]![variant.rawValue]!], requiresSDKSlices: true
            )): [artifact]], cacheCategory: .binaries)
        }
        let remote = MemoryREAPICache()
        let cache = subject(root, remote: remote)
        let plan = try await CacheWarmPlan.make(
            targets: targets, fingerprints: inputs, storage: cache, preserving: []
        )
        #expect(plan.batches.map(\.variant) == [.iosDevice, .iosSimulator])
        #expect(plan.batches[0].targets.map(\.0.target.name) == ["Dependency"])
        #expect(plan.batches[1].targets.map(\.0.target.name) == ["Consumer"])
        #expect(plan.localHits.flatMap(\.keys).count == 2)
        let debugPlan = try await CacheWarmPlan.make(
            targets: targets, fingerprints: inputs, generateOnly: true, storage: cache, preserving: []
        )
        #expect(debugPlan.batches.count == 1)
        let debugBatch = try #require(debugPlan.batches.first)
        #expect(debugBatch.variant == nil)
        #expect(Set(debugBatch.targets.map(\.0.target.name)) == ["Consumer", "Dependency"])
        #expect(debugBatch.fingerprints == inputs)
        for hits in plan.localHits {
            try await cache.republishIfNeeded(hits, cacheCategory: .binaries)
        }
        #expect(await remote.actions.count == 2)
    }

    @Test(.inTemporaryDirectory) func partialPublicationCannotFallBackToACompleteTargetAction() async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let remote = MemoryREAPICache()
        let cache = subject(directory.appending(component: "cache"), remote: remote)
        let artifact = directory.appending(component: "Shared.xcframework")
        try await makeArtifact(at: artifact, variants: ["ios-device"])
        let target = CacheStorableItem(name: "Shared", hash: "full-target-hash", metadata: .init(
            binaryCacheFingerprints: ["ios-simulator": "simulator-inputs"], requiresSDKSlices: true
        ))
        await #expect(throws: CacheUploadError.self) {
            try await cache.store([target: [artifact]], cacheCategory: .binaries)
        }
        #expect(try await cache.fetch([item("full-target-hash", fingerprints)], cacheCategory: .binaries).isEmpty)
        #expect(await remote.actions.isEmpty)
    }

    @Test(.inTemporaryDirectory) func missingAndCorruptBlobsAreMisses() async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let remote = MemoryREAPICache()
        let artifact = directory.appending(component: "Shared.xcframework")
        try await makeArtifact(at: artifact, variants: Set(fingerprints.keys))
        let combined = item("combined", fingerprints)
        _ = try await subject(directory.appending(component: "producer"), remote: remote)
            .store([combined: [artifact]], cacheCategory: .binaries)
        let binary = REAPI.digest(Data("ios-device".utf8))
        await remote.corrupt(binary)
        #expect(try await subject(directory.appending(component: "reader"), remote: remote)
            .fetch([combined], cacheCategory: .binaries).isEmpty)
    }

    @Test(.inTemporaryDirectory) func localOnlyCacheRestoresSlicesAndRepairsMissingMaterialization() async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let producer = subject(directory.appending(component: "cache"))
        let artifact = directory.appending(component: "Shared.xcframework")
        try await makeArtifact(at: artifact, variants: Set(fingerprints.keys))
        let combined = item("combined", fingerprints)
        _ = try await producer.store([combined: [artifact]], cacheCategory: .binaries)
        let path = try #require(try await producer.fetch([combined], cacheCategory: .binaries).values.first)
        try await FileSystem().remove(path)
        let freshReader = subject(directory.appending(component: "cache"))
        #expect(try await freshReader.fetch([combined], cacheCategory: .binaries).values.first == path)
    }

    @Test(.inTemporaryDirectory) func failedBlobUploadDoesNotPublishActions() async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let remote = MemoryREAPICache()
        await remote.failUploads()
        let artifact = directory.appending(component: "Shared.xcframework")
        try await makeArtifact(at: artifact, variants: Set(fingerprints.keys))
        let cache = subject(directory.appending(component: "cache"), remote: remote)
        let target = item("combined", fingerprints)
        let error = await #expect(throws: CacheUploadError.self) {
            try await cache.store([target: [artifact]], cacheCategory: .binaries)
        }
        #expect(error?.failures.map(\.item) == [target])
        #expect(await remote.actions.isEmpty)
        #expect(try await cache.fetch([target], cacheCategory: .binaries).count == 1)
    }

    @Test(.inTemporaryDirectory) func preservesSDKSymbolsAndStoresExternalCompanionsInExactREAPITree() async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let artifact = directory.appending(component: "Shared.xcframework")
        try await makeArtifact(at: artifact, variants: ["ios-device"])
        let symbols = artifact.appending(components: ["ios-device", "dSYMs", "Shared.framework.dSYM"])
        try await FileSystem().makeDirectory(at: symbols)
        try Data("debug-symbols".utf8).write(to: symbols.appending(component: "DWARF").url)
        let plist = artifact.appending(component: "Info.plist").url
        var info = try #require(PropertyListSerialization
            .propertyList(
                from: await FileSystem().readFile(at: AbsolutePath(validating: plist.path)),
                format: nil
            ) as? [String: Any])
        var libraries = try #require(info["AvailableLibraries"] as? [[String: Any]])
        libraries[0]["DebugSymbolsPath"] = "dSYMs"
        info["AvailableLibraries"] = libraries
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: plist)
        let target = item("device", ["ios-device": "device-inputs"])
        let remote = MemoryREAPICache()
        _ = try await subject(directory.appending(component: "producer"), remote: remote)
            .store([target: [artifact]], cacheCategory: .binaries)
        let hit = try #require(try await subject(directory.appending(component: "reader"), remote: remote)
            .fetch([target], cacheCategory: .binaries).values.first)
        #expect(try await FileSystem().readFile(at: hit.appending(components: [
            "ios-device",
            "dSYMs",
            "Shared.framework.dSYM",
            "DWARF",
        ]))
            == Data("debug-symbols".utf8))

        let exactRemote = MemoryREAPICache()
        let companion = directory.appending(component: "Shared.bundle")
        try await FileSystem().makeDirectory(at: companion)
        try Data("companion".utf8).write(to: companion.appending(component: "resource").url)
        let cache = subject(directory.appending(component: "exact-producer"), remote: exactRemote)
        #expect(try await cache.store([target: [artifact, companion]], cacheCategory: .binaries) == [target])
        #expect(await exactRemote.actions.count == 1)
        let reader = subject(directory.appending(component: "exact-reader"), remote: exactRemote)
        let restored = try #require(try await reader.fetch([target], cacheCategory: .binaries).values.first)
        #expect(restored.extension == "xcframework")
        #expect(try await FileSystem().readFile(at: restored.parentDirectory.appending(components: [
            "Shared.bundle",
            "resource",
        ]))
            == Data("companion".utf8))
        #expect(try await reader.fetch([item("changed", target.metadata.binaryCacheFingerprints)], cacheCategory: .binaries)
            .isEmpty)
    }

    @Test(.inTemporaryDirectory, arguments: ["bundle", "macro", "framework"])
    func exactProductsRoundTripAndRepairLocally(product: String) async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let remote = MemoryREAPICache()
        let artifact = directory.appending(component: "Shared." + product)
        if product == "macro" {
            try await FileSystem().writeText("#!/bin/sh\necho macro\n", at: artifact)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: artifact.pathString)
        } else {
            try await FileSystem().makeDirectory(at: artifact)
            try await FileSystem().writeText("payload", at: artifact.appending(component: "contents"))
            try await FileSystem().createSymbolicLink(
                from: artifact.appending(component: "link"),
                to: RelativePath(validating: "contents")
            )
        }
        let target = item("exact", [:])
        _ = try await subject(directory.appending(component: "producer"), remote: remote)
            .store([target: [artifact]], cacheCategory: .binaries)
        #expect(await remote.actions.count == 1)
        let path = directory.appending(component: "reader")
        let reader = subject(path, remote: remote)
        let restored = try #require(try await reader.fetch([target], cacheCategory: .binaries).values.first)
        #expect(restored.extension == product)
        if product == "macro" {
            #expect(FileManager.default.isExecutableFile(atPath: restored.pathString))
            let expected = try await FileSystem().readFile(at: artifact)
            #expect(try await FileSystem().readFile(at: restored) == expected)
        } else {
            #expect(try await FileSystem()
                .readFile(at: restored.appending(component: "link")) == Data("payload".utf8))
        }
        try await FileSystem().remove(restored)
        #expect(try await subject(path).fetch([target], cacheCategory: .binaries).values.first == restored)
        #expect(try await reader.fetch([item("changed", [:])], cacheCategory: .binaries).isEmpty)
    }

    @Test(.inTemporaryDirectory) func arm64OnlySimulatorWarmStoresSDKSlicesThatArm64ConsumersRead() async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let artifact = directory.appending(component: "Shared.xcframework")
        try await makeArtifact(
            at: artifact, variants: ["ios-device", "ios-simulator"], architectures: ["ios-simulator": [.arm64]]
        )
        let remote = MemoryREAPICache()
        let sdk = fingerprints.filter { $0.key != "macos-device" }
        let warm = item("warm", sdk, architectures: ["ios-simulator": ["arm64"]], requiresSDKSlices: true)
        #expect(try await subject(directory.appending(component: "producer"), remote: remote)
            .store([warm: [artifact]], cacheCategory: .binaries) == [warm])
        #expect(await remote.actions.count == 2)
        #expect(await remote.actions.values.allSatisfy { $0.outputDirectories.first?.path == "slice" })

        let reader = subject(directory.appending(component: "reader"), remote: remote)
        let simulator = item(
            "simulator-consumer", ["ios-simulator": "simulator-inputs"], architectures: ["ios-simulator": ["arm64"]]
        )
        let restored = try #require(try await reader.fetch([simulator], cacheCategory: .binaries).values.first)
        #expect(try await XCFrameworkCoverageService().coverage(at: restored) == ["ios-simulator": ["arm64"]])
        #expect(await remote.downloads[REAPI.digest(Data("ios-device".utf8))] == nil)
        #expect(await remote.downloads[REAPI.digest(Data("ios-simulator".utf8))] == 1)
    }

    @Test(.inTemporaryDirectory) func arm64OnlySimulatorWarmPlansNoRebuildOnceItsSlicesExist() async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let cache = subject(directory.appending(component: "cache"))
        let targets = [(GraphTarget.test(target: .test(name: "Shared", product: .framework)), "target-hash")]
        let inputs = ["target-hash": ["ios-simulator": "simulator-inputs"]]
        let architectures = ["target-hash": ["ios-simulator": ["arm64"]]]
        let plan = try await CacheWarmPlan.make(
            targets: targets, fingerprints: inputs, architectures: architectures, sdkSelection: .simulators,
            storage: cache, preserving: []
        ).batches
        #expect(plan.map(\.variant) == [.iosSimulator])
        let artifact = directory.appending(component: "Shared.xcframework")
        try await makeArtifact(at: artifact, variants: ["ios-simulator"], architectures: ["ios-simulator": [.arm64]])
        let warm = item(
            "target-hash", ["ios-simulator": "simulator-inputs"], architectures: ["ios-simulator": ["arm64"]],
            requiresSDKSlices: true
        )
        #expect(try await cache.store([warm: [artifact]], cacheCategory: .binaries) == [warm])
        #expect(try await CacheWarmPlan.make(
            targets: targets, fingerprints: inputs, architectures: architectures, sdkSelection: .simulators,
            storage: cache, preserving: []
        ).batches.isEmpty)
        #expect(try await CacheWarmPlan.make(
            targets: targets, fingerprints: inputs, sdkSelection: .simulators, storage: cache, preserving: []
        ).batches.map(\.variant) == [.iosSimulator])
    }

    @Test(.inTemporaryDirectory) func warmPlanSkipsRemoteSlicesWithoutDownloadingThem() async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let remote = MemoryREAPICache()
        let artifact = directory.appending(component: "Shared.xcframework")
        try await makeArtifact(at: artifact, variants: Set(fingerprints.keys))
        _ = try await subject(directory.appending(component: "producer"), remote: remote)
            .store([item("producer-hash", fingerprints): [artifact]], cacheCategory: .binaries)
        let reader = subject(directory.appending(component: "reader"), remote: remote)

        let plan = try await CacheWarmPlan.make(
            targets: [(GraphTarget.test(target: .test(name: "Shared", product: .framework)), "reader-hash")],
            fingerprints: ["reader-hash": fingerprints],
            storage: reader,
            preserving: []
        )

        #expect(plan.batches.isEmpty)
        #expect(plan.localHits.isEmpty)
        #expect(await remote.downloads.isEmpty)
    }

    @Test(.inTemporaryDirectory) func lookupReturnsLocalOnlyTargetsWithThePathRepublishingNeeds() async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let cache = subject(directory.appending(component: "cache"))
        let artifact = directory.appending(component: "Shared.xcframework")
        try await makeArtifact(at: artifact, variants: Set(fingerprints.keys))
        let target = item("target-hash", fingerprints)
        _ = try await cache.store([target: [artifact]], cacheCategory: .binaries)

        let hits = try await cache.lookup([target], cacheCategory: .binaries, preserving: [])

        #expect(hits.keys.map(\.source) == [.local])
        let path = try #require(hits.values.first ?? nil)
        #expect(try await FileSystem().exists(path))
    }

    @Test(.inTemporaryDirectory) func consumersBuildingStandardArchitecturesNeverReadReducedSlices() async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let artifact = directory.appending(component: "Shared.xcframework")
        try await makeArtifact(at: artifact, variants: ["ios-simulator"], architectures: ["ios-simulator": [.arm64]])
        let remote = MemoryREAPICache()
        let warm = item(
            "warm", ["ios-simulator": "simulator-inputs"], architectures: ["ios-simulator": ["arm64"]], requiresSDKSlices: true
        )
        #expect(try await subject(directory.appending(component: "producer"), remote: remote)
            .store([warm: [artifact]], cacheCategory: .binaries) == [warm])
        let reader = subject(directory.appending(component: "reader"), remote: remote)
        #expect(try await reader.fetch([item("standard", ["ios-simulator": "simulator-inputs"])], cacheCategory: .binaries)
            .isEmpty)
        #expect(try await reader.fetch(
            [item("x86_64", ["ios-simulator": "simulator-inputs"], architectures: ["ios-simulator": ["x86_64"]])],
            cacheCategory: .binaries
        ).isEmpty)
        #expect(await remote.downloads.isEmpty)
    }

    @Test(.inTemporaryDirectory) func undeclaredNarrowerSlicesKeepTheExactTargetAction() async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let artifact = directory.appending(component: "Shared.xcframework")
        try await makeArtifact(at: artifact, variants: ["macos-device"], architectures: ["macos-device": [.arm64]])
        let remote = MemoryREAPICache()
        let target = item("undeclared", ["macos-device": "mac-inputs"])
        #expect(try await subject(directory.appending(component: "producer"), remote: remote)
            .store([target: [artifact]], cacheCategory: .binaries) == [target])
        let exact = try BinaryCacheAction(name: target.name, targetHash: target.hash)
        #expect(await remote.actions[exact.digest]?.outputDirectories.first?.path == "outputs")
        #expect(await remote.actions.count == 1)
        let restored = try #require(try await subject(directory.appending(component: "reader"), remote: remote)
            .fetch([target], cacheCategory: .binaries).values.first)
        #expect(try await XCFrameworkCoverageService().coverage(at: restored)["macos-device"] == ["arm64"])
        await #expect(throws: CacheUploadError.self) {
            try await subject(directory.appending(component: "sdk-producer"), remote: MemoryREAPICache())
                .store(
                    [item("sdk-warm", ["macos-device": "mac-inputs"], requiresSDKSlices: true): [artifact]],
                    cacheCategory: .binaries
                )
        }
    }

    @Test(.inTemporaryDirectory) func arm64ConsumersFallBackToStandardSlices() async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let artifact = directory.appending(component: "Shared.xcframework")
        try await makeArtifact(at: artifact, variants: ["ios-simulator"])
        let remote = MemoryREAPICache()
        let warm = item("warm", ["ios-simulator": "simulator-inputs"], requiresSDKSlices: true)
        _ = try await subject(directory.appending(component: "producer"), remote: remote)
            .store([warm: [artifact]], cacheCategory: .binaries)
        let consumer = item("arm64", ["ios-simulator": "simulator-inputs"], architectures: ["ios-simulator": ["arm64"]])
        let restored = try #require(try await subject(directory.appending(component: "reader"), remote: remote)
            .fetch([consumer], cacheCategory: .binaries).values.first)
        #expect(try await XCFrameworkCoverageService().coverage(at: restored)["ios-simulator"] == ["arm64", "x86_64"])
    }

    @Test(.inTemporaryDirectory) func selectiveTestsKeepTheirExistingStorage() async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let delegate = RecordingSelectiveTestsStorage()
        let cache = BinaryCacheStorage(selectiveTestsStorage: delegate, local: BinaryCacheLocalStore(
            directory: directory.appending(component: "Binaries")
        ))
        let target = item("tests", [:])
        #expect(try await cache.store([target: []], cacheCategory: .selectiveTests) == [target])
        _ = try await cache.fetch([target], cacheCategory: .selectiveTests, preserving: ["protected"])
        #expect(await delegate.categories == [.selectiveTests, .selectiveTests])
        #expect(await delegate.preserved == ["protected"])
        #expect(try await cache.fetch([target], cacheCategory: .binaries).isEmpty)
        #expect(await delegate.categories.count == 2)
    }

    @Test(.inTemporaryDirectory) func corruptExactOutputIsAMissWithoutOldStorageFallback() async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let remote = MemoryREAPICache()
        let artifact = directory.appending(component: "Shared.macro")
        let data = Data("macro executable".utf8)
        try data.write(to: artifact.url)
        let target = item("macro", [:])
        _ = try await subject(directory.appending(component: "producer"), remote: remote)
            .store([target: [artifact]], cacheCategory: .binaries)
        await remote.corrupt(REAPI.digest(data))
        #expect(try await subject(directory.appending(component: "reader"), remote: remote)
            .fetch([target], cacheCategory: .binaries).isEmpty)
    }

    @Test(.inTemporaryDirectory, .withMockedEnvironment())
    func blobAdmissionEvictsOldContentAndProtectsResolvedArtifacts() async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let environment = try #require(Environment.mocked)
        environment.variables["TUIST_CACHE_MAX_BYTES"] = "1000000"
        let binaries = directory.appending(component: "Binaries")
        let provider = MockCacheDirectoriesProviding()
        given(provider).cacheDirectory(for: .value(.binaries)).willReturn(binaries)
        let local = BinaryCacheLocalStore(
            directory: binaries,
            pruner: BinaryCachePruner(cacheDirectoriesProvider: provider)
        )
        let first = Data(repeating: 1, count: 500_000)
        let second = Data(repeating: 2, count: 500_000)
        let firstDigest = REAPI.digest(first)
        let secondDigest = REAPI.digest(second)
        let source = directory.appending(component: "source").url
        try first.write(to: source)
        try await local.storeBlob(firstDigest, from: source, preserving: [])
        try second.write(to: source)
        await #expect(throws: REAPICacheError.self) {
            try await local.storeBlob(secondDigest, from: source, preserving: [local.blobEntry(firstDigest)])
        }
        #expect(try await local.blob(firstDigest) != nil)
        #expect(try await local.blob(secondDigest) == nil)
        try await FileSystem().setFileTimes(
            of: local.blobPath(firstDigest), lastAccessDate: nil, lastModificationDate: Date(timeIntervalSince1970: 0)
        )
        try await local.storeBlob(secondDigest, from: source, preserving: [])
        #expect(try await local.blob(firstDigest) == nil)
        #expect(try await local.blob(secondDigest) != nil)
    }

    @Test(.inTemporaryDirectory) func thousandTargetMissesAreBoundedAndQueriedOnlyOnce() async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let remote = MemoryREAPICache()
        await remote.delayLookups()
        let targets = Set((0 ..< 1000).map { item("target-\($0)", ["ios-device": "sdk-\($0)"]) })
        #expect(try await subject(directory, remote: remote).fetch(targets, cacheCategory: .binaries).isEmpty)
        #expect(await remote.queries.count == 2000)
        #expect(await remote.queries.values.allSatisfy { $0 == 1 })
        #expect(await remote.maximumActiveLookups > 1)
        #expect(await remote.maximumActiveLookups <= 100)
    }

    @Test(.inTemporaryDirectory, .withMockedEnvironment())
    func actionRecordsShareTheBinaryBudgetAndPruning() async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        Environment.mocked?.variables["TUIST_CACHE_MAX_BYTES"] = "100000"
        let binaries = directory.appending(component: "Binaries")
        let provider = MockCacheDirectoriesProviding()
        given(provider).cacheDirectory(for: .value(.binaries)).willReturn(binaries)
        let pruner = BinaryCachePruner(cacheDirectoriesProvider: provider)
        let local = BinaryCacheLocalStore(directory: binaries, pruner: pruner)
        let payload = Data(repeating: 1, count: 10000)
        let digest = REAPI.digest(payload)
        let result = REAPI.ActionResult.with {
            $0.outputDirectories = [.with { $0.path = String(repeating: "x", count: 60000) }]
        }
        let source = directory.appending(component: "blob").url
        try payload.write(to: source)
        let admission = try await local.admission(preserving: [])
        try await local.storeBlob(digest, from: source, preserving: [], admission: admission)
        try await local.storeAction(result, digest: digest, preserving: [local.blobEntry(digest)], admission: admission)
        try await local.storeAction(result, digest: digest, preserving: [local.blobEntry(digest)], admission: admission)
        #expect(try await local.action(digest) == result)
        #expect(try await local.blob(digest) != nil)
        #expect(try await FileSystem().exists(binaries.appending(components: [
            "action-\(digest.hash)", "result.pb",
        ])))
        let remaining = try #require(try await pruner.headroom())
        let resultSize = try result.serializedData().count
        #expect(remaining == 90000 - payload.count - resultSize)
        #expect(await admission.admit(remaining))
        #expect(await admission.admit(1) == false)
        try await FileSystem().setFileTimes(
            of: binaries.appending(component: "action-\(digest.hash)"),
            lastAccessDate: nil,
            lastModificationDate: Date(timeIntervalSince1970: 0)
        )
        try await pruner.clean(maxBytes: payload.count, minimumEntries: 0, preserving: [local.blobEntry(digest)])
        #expect(try await local.action(digest) == nil)
        #expect(try await local.blob(digest) != nil)
    }

    @Test(.inTemporaryDirectory) func invalidTargetAndPartialUploadDoNotDiscardHealthyTargets() async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let good = directory.appending(component: "CustomProduct.macro")
        let failed = directory.appending(component: "Failed.macro")
        try Data("good".utf8).write(to: good.url)
        try Data("failed".utf8).write(to: failed.url)
        let remote = MemoryREAPICache()
        await remote.failUpload(REAPI.digest(Data("failed".utf8)))
        let healthy = item("good", [:])
        let error = await #expect(throws: CacheUploadError.self) {
            try await subject(directory.appending(component: "producer"), remote: remote).store([
                healthy: [good], item("failed", [:]): [failed],
                item("invalid", [:]): [directory.appending(component: "missing.bundle")],
            ], cacheCategory: .binaries)
        }
        #expect(error?.failures.map(\.item.hash).sorted() == ["failed", "invalid"])
        let reason = try #require(error?.failures.first { $0.item.hash == "failed" }?.reason)
        #expect(reason.hasPrefix("1 of "))
        #expect(reason.hasSuffix(" blobs could not be uploaded: Injected rejection"))
        #expect(await remote.actions.count == 1)
        let restored = try #require(try await subject(directory.appending(component: "reader"), remote: remote)
            .fetch([healthy], cacheCategory: .binaries).values.first)
        #expect(restored.basename == "CustomProduct.macro")
        #expect(try await FileSystem().readFile(at: restored) == Data("good".utf8))
    }

    @Test(.inTemporaryDirectory, .withMockedEnvironment())
    func tightBudgetRetainsMaterializationWithoutKeepingDuplicateCASPayload() async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        Environment.mocked?.variables["TUIST_CACHE_MAX_BYTES"] = "100000"
        let binaries = directory.appending(component: "Binaries")
        let provider = MockCacheDirectoriesProviding()
        given(provider).cacheDirectory(for: .value(.binaries)).willReturn(binaries)
        let local = BinaryCacheLocalStore(
            directory: binaries,
            pruner: BinaryCachePruner(cacheDirectoriesProvider: provider)
        )
        let remote = MemoryREAPICache()
        let cache = BinaryCacheStorage(selectiveTestsStorage: EmptyCacheStorage(), local: local, remote: remote)
        let path = directory.appending(component: "Shared.macro")
        let body = Data(repeating: 42, count: 60000)
        try body.write(to: path.url)
        let target = item("budget", [:])
        #expect(try await cache.store([target: [path]], cacheCategory: .binaries) == [target])
        #expect(try await local.blob(REAPI.digest(body)) == nil)
        let restored = try #require(try await cache.fetch([target], cacheCategory: .binaries).values.first)
        #expect(try await FileSystem().readFile(at: restored) == body)
        #expect(await remote.downloads.isEmpty)
        let fresh = BinaryCacheStorage(selectiveTestsStorage: EmptyCacheStorage(), local: local, remote: remote)
        #expect(try await fresh.fetch([target], cacheCategory: .binaries).values.first == restored)
        #expect(await remote.downloads.isEmpty)
    }

    @Test(.inTemporaryDirectory, .withMockedEnvironment())
    func blobEvictedAfterThePrefetchFoundItIsDownloadedAgain() async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        // A module budget of 250 KB.
        Environment.mocked?.variables["TUIST_CACHE_MAX_BYTES"] = "277780"
        let remote = MemoryREAPICache()
        let held = Data(repeating: 1, count: 60000)
        let downloaded = Data(repeating: 2, count: 60000)
        var targets: [String: (CacheStorableItem, Data)] = [:]
        for (name, body) in [("held", held), ("downloaded", downloaded)] {
            let path = directory.appending(components: [name, "Shared.macro"])
            try await FileSystem().makeDirectory(at: path.parentDirectory)
            try body.write(to: path.url)
            let target = item(name, [:])
            #expect(try await subject(directory.appending(component: "producer"), remote: remote)
                .store([target: [path]], cacheCategory: .binaries) == [target])
            targets[name] = (target, body)
        }
        let binaries = directory.appending(component: "Binaries")
        let provider = MockCacheDirectoriesProviding()
        given(provider).cacheDirectory(for: .value(.binaries)).willReturn(binaries)
        let local = BinaryCacheLocalStore(directory: binaries, pruner: BinaryCachePruner(cacheDirectoriesProvider: provider))
        // A warm volume near its budget: the held module's blob is its oldest entry, then unrelated ones.
        let unrelated = (3 ... 5).map { Data(repeating: $0, count: 60000) }
        for body in [held] + unrelated {
            let source = directory.appending(component: "source").url
            try body.write(to: source)
            try await local.storeBlob(REAPI.digest(body), from: source, preserving: [])
        }
        for (body, age) in zip([held] + unrelated, [7200.0, 6600, 6000, 5400]) {
            try await FileSystem().setFileTimes(
                of: local.blobPath(REAPI.digest(body)), lastAccessDate: nil, lastModificationDate: Date().addingTimeInterval(-age)
            )
        }

        // Prefetching the other module's blob evicts the held one before its module is assembled.
        let restored = try await BinaryCacheStorage(selectiveTestsStorage: EmptyCacheStorage(), local: local, remote: remote)
            .fetch(Set(targets.values.map(\.0)), cacheCategory: .binaries)

        #expect(Set(restored.keys.map(\.hash)) == Set(targets.keys))
        for (item, path) in restored {
            #expect(try await FileSystem().readFile(at: path) == targets[item.hash]?.1)
        }
        #expect(await remote.downloads[REAPI.digest(held)] == 1)
    }

    @Test(.inTemporaryDirectory) func overlappingFetchOperationsShareOneLocalAdmissionAndCAS() async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let remote = MemoryREAPICache()
        let artifact = directory.appending(component: "Shared.xcframework")
        try await makeArtifact(at: artifact, variants: Set(fingerprints.keys))
        _ = try await subject(directory.appending(component: "producer"), remote: remote)
            .store([item("combined", fingerprints): [artifact]], cacheCategory: .binaries)
        let reader = subject(directory.appending(component: "reader"), remote: remote)
        async let ios = reader.fetch([item("ios", fingerprints.filter { $0.key != "macos-device" })], cacheCategory: .binaries)
        async let mac = reader.fetch([item("mac", fingerprints.filter { $0.key == "macos-device" })], cacheCategory: .binaries)
        let hits = try await (ios, mac)
        #expect(hits.0.count == 1)
        #expect(hits.1.count == 1)
        #expect(await remote.downloads[REAPI.digest(Data("shared-resource".utf8))] == 1)
    }

    @Test(.inTemporaryDirectory) func multipleNamesAndEquivalentActionsRestoreWithoutRacingPublication() async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let remote = MemoryREAPICache()
        let artifact = directory.appending(component: "Shared.xcframework")
        try await makeArtifact(at: artifact, variants: Set(fingerprints.keys))
        let items = Set((0 ..< 8).map { index in
            CacheStorableItem(
                name: "Module\(index / 2)", hash: "target-\(index)",
                metadata: .init(binaryCacheFingerprints: fingerprints)
            )
        })
        _ = try await subject(directory.appending(component: "producer"), remote: remote)
            .store(Dictionary(uniqueKeysWithValues: items.map { ($0, [artifact]) }), cacheCategory: .binaries)
        let restored = try await subject(directory.appending(component: "reader"), remote: remote)
            .fetch(items, cacheCategory: .binaries)
        #expect(restored.count == 8)
        #expect(Set(restored.values).count == 4)
        for path in Set(restored.values) {
            #expect(try await XCFrameworkCoverageService().coverage(at: path).count == 3)
            #expect(try ArtifactSigner().isValid(path))
        }
        #expect(await remote.downloads[REAPI.digest(Data("shared-resource".utf8))] == 1)
    }

    @Test(.inTemporaryDirectory, arguments: [false, true])
    func materializesReadyModulesBeforeUnrelatedDownloadsFinish(missingDelayedBlob: Bool) async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let fileSystem = FileSystem()
        let remote = MemoryREAPICache()
        let ready = directory.appending(component: "Ready.xcframework")
        let slow = directory.appending(component: "Slow.xcframework")
        try await makeArtifact(at: ready, variants: Set(fingerprints.keys))
        try await fileSystem.copy(ready, to: slow)
        let delayed = Data("delayed-module-only-resource".utf8)
        try delayed.write(to: slow.appending(components: ["ios-device", "Shared.framework", "delayed"]).url)
        let inputs = Dictionary(uniqueKeysWithValues: [ready, slow].map { path in
            (CacheStorableItem(name: path.basenameWithoutExt, hash: path.basename, metadata: .init(
                binaryCacheFingerprints: fingerprints
            )), [path])
        })
        _ = try await subject(directory.appending(component: "producer"), remote: remote).store(inputs, cacheCategory: .binaries)
        if missingDelayedBlob { await remote.corrupt(REAPI.digest(delayed)) }
        let reader = directory.appending(component: "reader")
        let gated = GatedREAPICache(remote: remote, delayed: REAPI.digest(delayed)) {
            let deadline = ContinuousClock.now.advanced(by: .seconds(5))
            var published = false
            while ContinuousClock.now < deadline {
                if try await !fileSystem.glob(directory: reader, include: ["Binaries/*/Ready.xcframework"]).collect().isEmpty {
                    published = true
                    break
                }
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(published, "The ready module must be published while the unrelated blob is still blocked")
        }
        let restored = try await subject(reader, remote: gated).fetch(Set(inputs.keys), cacheCategory: .binaries)
        #expect(restored.count == (missingDelayedBlob ? 1 : 2))
    }

    @Test(.inTemporaryDirectory, arguments: [true, false])
    func republishRestoresLocalHitsTheRemoteEvicted(sliced: Bool) async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let remote = MemoryREAPICache()
        let producer = subject(directory.appending(component: "producer"), remote: remote)
        let artifact: AbsolutePath
        if sliced {
            artifact = directory.appending(component: "Shared.xcframework")
            try await makeArtifact(at: artifact, variants: Set(fingerprints.keys))
        } else {
            artifact = directory.appending(component: "Shared.bundle")
            try await FileSystem().makeDirectory(at: artifact)
            try await FileSystem().writeText("payload", at: artifact.appending(component: "contents"))
        }
        let target = item("evicted", sliced ? fingerprints : [:])
        _ = try await producer.store([target: [artifact]], cacheCategory: .binaries)
        let hits = try await producer.fetch([target], cacheCategory: .binaries)
        #expect(hits.keys.map(\.source) == [.local])
        await remote.evictAll()

        try await producer.republishIfNeeded([target: try #require(hits.values.first)], cacheCategory: .binaries)

        let reader = subject(directory.appending(component: "reader"), remote: remote)
        #expect(try await reader.fetch([target], cacheCategory: .binaries).keys.map(\.source) == [.remote])
    }

    @Test(.inTemporaryDirectory) func republishLeavesPublishedLocalHitsUntouched() async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let remote = MemoryREAPICache()
        let producer = subject(directory.appending(component: "producer"), remote: remote)
        let artifact = directory.appending(component: "Shared.xcframework")
        try await makeArtifact(at: artifact, variants: Set(fingerprints.keys))
        let target = item("published", fingerprints)
        _ = try await producer.store([target: [artifact]], cacheCategory: .binaries)
        let hits = try await producer.fetch([target], cacheCategory: .binaries)
        let uploads = await remote.uploads
        let actions = await remote.actions

        try await producer.republishIfNeeded([target: try #require(hits.values.first)], cacheCategory: .binaries)

        #expect(await remote.uploads == uploads)
        #expect(await remote.actions == actions)
        for (variant, fingerprint) in fingerprints {
            let action = try BinaryCacheAction(name: target.name, variant: variant, fingerprint: fingerprint)
            #expect(await remote.queries[action.digest] == nil)
            #expect(await remote.presenceQueries[action.digest] == 1)
        }
    }

    @Test(.inTemporaryDirectory) func blobPublicationRefreshesRecencyAndRepairsCorruption() async throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let fileSystem = FileSystem()
        let local = BinaryCacheLocalStore(directory: directory.appending(component: "Binaries"))
        let source = directory.appending(component: "download")
        let data = Data("verified-download".utf8)
        let digest = REAPI.digest(data)
        try data.write(to: source.url)
        try await fileSystem.setFileTimes(of: source, lastAccessDate: nil, lastModificationDate: Date(timeIntervalSince1970: 0))
        let before = Date()
        try await local.storeBlob(digest, from: source.url, preserving: [], verified: true, move: true)
        #expect(try await !fileSystem.exists(source))
        let metadata = try #require(await fileSystem.fileMetadata(at: local.blobPath(digest)))
        #expect(metadata.lastModificationDate >= before)
        let cached = try #require(await local.blob(digest))
        try Data("corrupt".utf8).write(to: cached)
        #expect(try await local.blob(digest) == nil)
        try data.write(to: source.url)
        try await local.storeBlob(digest, from: source.url, preserving: [])
        #expect(try REAPI.digest(file: #require(await local.blob(digest))) == digest)
    }

    private func subject(_ path: AbsolutePath, remote: (any REAPICacheStoring)? = nil) -> BinaryCacheStorage {
        BinaryCacheStorage(selectiveTestsStorage: EmptyCacheStorage(), local: BinaryCacheLocalStore(
            directory: path.appending(component: "Binaries")
        ), remote: remote)
    }

    private func item(
        _ hash: String,
        _ fingerprints: [String: String],
        architectures: [String: [String]] = [:],
        requiresSDKSlices: Bool = false
    ) -> CacheStorableItem {
        CacheStorableItem(name: "Shared", hash: hash, metadata: .init(
            binaryCacheFingerprints: fingerprints,
            requiresSDKSlices: requiresSDKSlices,
            binaryCacheArchitectures: architectures
        ))
    }

    private func makeArtifact(
        at path: AbsolutePath,
        variants: Set<String>,
        name: String = "Shared",
        architectures: [String: [BinaryArchitecture]] = [:]
    ) async throws {
        let fileSystem = FileSystem()
        try await fileSystem.makeDirectory(at: path)
        let libraries = try BinaryCacheVariant.allCases.filter { variants.contains($0.rawValue) }.map { variant in
            XCFrameworkInfoPlist.Library(
                identifier: variant.rawValue, path: try RelativePath(validating: "\(name).framework"), mergeable: false,
                platform: variant == .macos ? .macOS : .iOS,
                platformVariant: variant == .iosSimulator ? .simulator : variant == .catalyst ? .maccatalyst : nil,
                architectures: architectures[variant.rawValue] ?? Array(variant.architectures)
            )
        }
        for library in libraries {
            let framework = path.appending(component: library.identifier).appending(library.path)
            try await fileSystem.makeDirectory(at: framework)
            try Data(library.identifier.utf8).write(to: framework.appending(component: name).url)
            try Data("shared-resource".utf8).write(to: framework.appending(component: "resource").url)
        }
        try await fileSystem.writeAsPlist(XCFrameworkInfoPlist(libraries: libraries), at: path.appending(component: "Info.plist"))
    }
}

actor MemoryREAPICache: REAPICacheStoring {
    var actions: [REAPI.Digest: REAPI.ActionResult] = [:]
    var blobs: [REAPI.Digest: Data] = [:]
    var uploads: [REAPI.Digest: Int] = [:]
    var downloads: [REAPI.Digest: Int] = [:]
    var queries: [REAPI.Digest: Int] = [:]
    var presenceQueries: [REAPI.Digest: Int] = [:]
    var maximumActiveLookups = 0
    private var activeLookups = 0
    private var delayed = false
    private var rejected: Set<REAPI.Digest> = []
    func delayLookups() { delayed = true }
    func failUpload(_ digest: REAPI.Digest) { rejected.insert(digest) }
    private var fail = false
    func failUploads() { fail = true }
    func corrupt(_ digest: REAPI.Digest) { blobs[digest] = Data("corrupt".utf8) }
    func evictAll() {
        actions = [:]
        blobs = [:]
    }

    func actionResult(for digest: REAPI.Digest) async throws -> REAPI.ActionResult? {
        queries[digest, default: 0] += 1
        activeLookups += 1
        maximumActiveLookups = max(maximumActiveLookups, activeLookups)
        defer { activeLookups -= 1 }
        if delayed { try await Task.sleep(for: .milliseconds(2)) }
        return actions[digest]
    }

    func containsActionResult(for digest: REAPI.Digest) async throws -> Bool {
        presenceQueries[digest, default: 0] += 1
        return actions[digest] != nil
    }

    func uploadAvailableBlobs(_ incoming: [REAPI.Digest: URL]) async throws -> REAPIBlobUpload {
        let accepted = incoming.filter { !rejected.contains($0.key) }
        try await uploadBlobs(accepted)
        return REAPIBlobUpload(
            available: Set(accepted.keys),
            failures: Dictionary(uniqueKeysWithValues: incoming.keys.filter(rejected.contains).map { ($0, "Injected rejection") })
        )
    }

    func storeActionResult(_ result: REAPI.ActionResult, for digest: REAPI.Digest) async throws { actions[digest] = result }
    func uploadBlobs(_ incoming: [REAPI.Digest: URL]) async throws {
        if fail { throw REAPICacheError.corruptBlob }
        for (digest, path) in incoming where blobs[digest] == nil {
            let data = try await FileSystem().readFile(at: AbsolutePath(validating: path.path))
            #expect(REAPI.digest(data) == digest)
            blobs[digest] = data
            uploads[digest, default: 0] += 1
        }
    }

    func downloadBlob(_ digest: REAPI.Digest, to path: URL) async throws {
        guard let data = blobs[digest] else { throw REAPICacheError.corruptBlob }
        downloads[digest, default: 0] += 1
        try data.write(to: path)
    }
}

private struct GatedREAPICache: REAPICacheStoring {
    let remote: MemoryREAPICache
    let delayed: REAPI.Digest
    let beforeDelayed: @Sendable () async throws -> Void

    func actionResult(for digest: REAPI.Digest) async throws -> REAPI.ActionResult? {
        try await remote.actionResult(for: digest)
    }

    func containsActionResult(for digest: REAPI.Digest) async throws -> Bool {
        try await remote.containsActionResult(for: digest)
    }

    func storeActionResult(_ result: REAPI.ActionResult, for digest: REAPI.Digest) async throws {
        try await remote.storeActionResult(result, for: digest)
    }

    func uploadBlobs(_ blobs: [REAPI.Digest: URL]) async throws { try await remote.uploadBlobs(blobs) }
    func downloadBlob(_ digest: REAPI.Digest, to path: URL) async throws { try await remote.downloadBlob(digest, to: path) }

    func downloadAvailableBlobs(
        _ blobs: [REAPI.Digest: URL], orderedDigests _: [REAPI.Digest],
        onDownloaded: @escaping @Sendable (REAPI.Digest) async throws -> Void
    ) async throws -> Set<REAPI.Digest> {
        var completed = Set<REAPI.Digest>()
        for (digest, path) in blobs.sorted(by: { $0.key != delayed && $1.key == delayed }) {
            if digest == delayed { try await beforeDelayed() }
            try await remote.downloadBlob(digest, to: path)
            guard try REAPI.digest(file: path) == digest else { continue }
            try await onDownloaded(digest)
            completed.insert(digest)
        }
        return completed
    }
}

private struct EmptyCacheStorage: CacheStoring {
    func fetch(_: Set<CacheStorableItem>, cacheCategory: RemoteCacheCategory) async throws -> [CacheItem: AbsolutePath] {
        #expect(cacheCategory != .binaries)
        return [:]
    }

    func store(
        _: [CacheStorableItem: [AbsolutePath]],
        cacheCategory: RemoteCacheCategory
    ) async throws -> [CacheStorableItem] {
        #expect(cacheCategory != .binaries)
        return []
    }
}

private actor RecordingSelectiveTestsStorage: CacheStoring {
    var categories: [RemoteCacheCategory] = []
    var preserved: Set<String> = []
    func fetch(_ items: Set<CacheStorableItem>, cacheCategory: RemoteCacheCategory) async throws -> [CacheItem: AbsolutePath] {
        try await fetch(items, cacheCategory: cacheCategory, preserving: [])
    }

    func fetch(
        _: Set<CacheStorableItem>,
        cacheCategory: RemoteCacheCategory,
        preserving: Set<String>
    ) async throws -> [CacheItem: AbsolutePath] {
        categories.append(cacheCategory)
        preserved = preserving
        return [:]
    }

    func store(
        _ items: [CacheStorableItem: [AbsolutePath]],
        cacheCategory: RemoteCacheCategory
    ) async throws -> [CacheStorableItem] {
        categories.append(cacheCategory)
        return Array(items.keys)
    }
}
