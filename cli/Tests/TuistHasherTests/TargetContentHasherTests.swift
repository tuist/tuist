import FileSystem
import FileSystemTesting
import Foundation
import Mockable
import Path
import Testing
import TuistCore
import TuistTesting
import XcodeGraph

@testable import TuistHasher

struct TargetContentHasherTests {
    private var contentHasher: MockContentHashing!
    private var coreDataModelsContentHasher: MockCoreDataModelsContentHashing!
    private var sourceFilesContentHasher: MockSourceFilesContentHashing!
    private var targetScriptsContentHasher: MockTargetScriptsContentHashing!
    private var resourcesContentHasher: MockResourcesContentHashing!
    private var copyFilesContentHasher: MockCopyFilesContentHashing!
    private var headersContentHasher: MockHeadersContentHashing!
    private var deploymentTargetContentHasher: MockDeploymentTargetsContentHashing!
    private var plistContentHasher: MockPlistContentHashing!
    private var settingsContentHasher: MockSettingsContentHashing!
    private var dependenciesContentHasher: MockDependenciesContentHashing!
    private var foreignBuildHasher: MockForeignBuildHashing!
    private var additionalHashingInputsHasher: MockAdditionalHashingInputsHashing!
    private var subject: TargetContentHasher!

    init() async throws {
        contentHasher = MockContentHashing()
        coreDataModelsContentHasher = MockCoreDataModelsContentHashing()
        sourceFilesContentHasher = MockSourceFilesContentHashing()
        targetScriptsContentHasher = MockTargetScriptsContentHashing()
        resourcesContentHasher = MockResourcesContentHashing()
        copyFilesContentHasher = MockCopyFilesContentHashing()
        headersContentHasher = MockHeadersContentHashing()
        deploymentTargetContentHasher = MockDeploymentTargetsContentHashing()
        plistContentHasher = MockPlistContentHashing()
        settingsContentHasher = MockSettingsContentHashing()
        dependenciesContentHasher = MockDependenciesContentHashing()
        foreignBuildHasher = MockForeignBuildHashing()
        additionalHashingInputsHasher = MockAdditionalHashingInputsHashing()
        subject = TargetContentHasher(
            contentHasher: contentHasher,
            sourceFilesContentHasher: sourceFilesContentHasher,
            targetScriptsContentHasher: targetScriptsContentHasher,
            coreDataModelsContentHasher: coreDataModelsContentHasher,
            resourcesContentHasher: resourcesContentHasher,
            copyFilesContentHasher: copyFilesContentHasher,
            headersContentHasher: headersContentHasher,
            deploymentTargetContentHasher: deploymentTargetContentHasher,
            plistContentHasher: plistContentHasher,
            settingsContentHasher: settingsContentHasher,
            dependenciesContentHasher: dependenciesContentHasher,
            foreignBuildHasher: foreignBuildHasher,
            additionalHashingInputsHasher: additionalHashingInputsHasher
        )

        given(contentHasher)
            .hash(Parameter<[String]>.any)
            .willProduce { $0.joined(separator: "-") }
        given(contentHasher).hash(.any).willProduce { (value: String) -> String in
            return value
        }
        given(contentHasher)
            .hash(path: .any)
            .willProduce { $0.pathString }

        given(settingsContentHasher)
            .hash(settings: .any)
            .willReturn("settings_hash")

        given(sourceFilesContentHasher)
            .hash(identifier: .any, sources: .any)
            .willReturn(MerkleNode(hash: "sources_hash", identifier: "sources"))
        given(resourcesContentHasher)
            .hash(identifier: .any, resources: .any)
            .willReturn(MerkleNode(hash: "resources_hash", identifier: "resources"))
        given(copyFilesContentHasher)
            .hash(identifier: .any, copyFiles: .any)
            .willReturn(MerkleNode(hash: "copy_files_hash", identifier: "copy_files"))
        given(coreDataModelsContentHasher!)
            .hash(coreDataModels: .any)
            .willReturn("core_data_models_hash")
        given(dependenciesContentHasher)
            .hash(graphTarget: .any, hashedTargets: .any, hashedPaths: .any)
            .willReturn(DependenciesContentHash(hashedPaths: [:], hash: "dependencies_hash"))
        given(additionalHashingInputsHasher)
            .hash(inputs: .any, hashedPaths: .any, sourceRootPath: .any)
            .willReturn((hash: nil, hashedPaths: [:]))
        given(targetScriptsContentHasher)
            .hash(targetScripts: .any, sourceRootPath: .any)
            .willReturn("target_scripts_hash")
        given(contentHasher)
            .hash(Parameter<[String: String]>.any)
            .willReturn("dictionary_hash")
        given(deploymentTargetContentHasher)
            .hash(deploymentTargets: .any)
            .willReturn("deployment_targets_hash")
    }

    @Test func hash_when_targetBelongsToExternalProjectWithHash() async throws {
        // Given
        let target = GraphTarget.test(project: .test(type: .external(hash: "hash")))

        // When
        let got = try await subject.contentHash(
            for: target,
            hashedTargets: [:],
            hashedPaths: [:],
            destination: nil
        )

        // Then
        #expect(got.hash == "hash-Target-app-settings_hash-settings_hash-dependencies_hash-iPad-iPhone")
        #expect(
            got.subhashes == TargetContentHashSubhashes(
                dependencies: "dependencies_hash",
                projectSettings: "settings_hash",
                targetSettings: "settings_hash",
                external: "hash",
                destinations: ["iPad", "iPhone"]
            )
        )
    }

    @Test func hash_when_targetBelongsToExternalProjectWithHash_with_additional_string() async throws {
        // Given
        let target = GraphTarget.test(project: .test(type: .external(hash: "hash")))

        // When
        let got = try await subject.contentHash(
            for: target,
            hashedTargets: [:],
            hashedPaths: [:],
            destination: nil,
            additionalStrings: ["additional_string_one", "additional_string_two"]
        )

        // Then
        #expect(
            got.hash ==
                "hash-Target-app-settings_hash-settings_hash-dependencies_hash-iPad-iPhone-additional_string_one-additional_string_two"
        )
        #expect(
            got.subhashes == TargetContentHashSubhashes(
                dependencies: "dependencies_hash",
                projectSettings: "settings_hash",
                targetSettings: "settings_hash",
                additionalStrings: ["additional_string_one", "additional_string_two"],
                external: "hash",
                destinations: ["iPad", "iPhone"]
            )
        )
    }

    @Test func hash_with_additional_strings() async throws {
        // Given
        let target = GraphTarget.test(project: .test())

        // When
        let got = try await subject.contentHash(
            for: target,
            hashedTargets: [:],
            hashedPaths: [:],
            destination: .test(
                device: .test(name: "iPhone 16"),
                runtime: .test(name: "iOS-16")
            ),
            additionalStrings: ["additional_string"]
        )

        // Then
        #expect(
            got.hash ==
                """
                Target-app-io.tuist.Target-Target-dependencies_hash-sources_hash-resources_hash-copy_files_hash\
                -core_data_models_hash-target_scripts_hash-dictionary_hash-iPad-iPhone-additional_string-iPad\
                -iPhone-deployment_targets_hash-settings_hash-settings_hash
                """
        )
        #expect(
            got.subhashes == TargetContentHashSubhashes(
                sources: "sources_hash",
                resources: "resources_hash",
                copyFiles: "copy_files_hash",
                coreDataModels: "core_data_models_hash",
                targetScripts: "target_scripts_hash",
                dependencies: "dependencies_hash",
                environment: "dictionary_hash",
                deploymentTarget: "deployment_targets_hash",
                projectSettings: "settings_hash",
                targetSettings: "settings_hash",
                additionalStrings: ["additional_string"],
                destinations: ["iPad", "iPhone"]
            )
        )
    }

    @Test func hash_with_additional_hashing_inputs() async throws {
        // Given
        let hashingInputs: [TargetHashingInput] = [.string("codegen-version")]
        let inputPath = try AbsolutePath(validating: "/test/template.stencil")
        let target = GraphTarget.test(
            target: .test(additionalHashingInputs: hashingInputs),
            project: .test()
        )
        additionalHashingInputsHasher.reset([.given])
        given(additionalHashingInputsHasher)
            .hash(
                inputs: .any,
                hashedPaths: .any,
                sourceRootPath: .any
            )
            .willReturn((
                hash: "additional_hashing_inputs_hash",
                hashedPaths: [inputPath: "template_hash"]
            ))

        // When
        let got = try await subject.contentHash(
            for: target,
            hashedTargets: [:],
            hashedPaths: [:],
            destination: nil
        )

        // Then
        #expect(got.hash.contains("additional_hashing_inputs_hash"))
        #expect(got.hashedPaths[inputPath] == "template_hash")
        #expect(got.subhashes.additionalHashingInputs == "additional_hashing_inputs_hash")
        verify(additionalHashingInputsHasher)
            .hash(
                inputs: .value(hashingInputs),
                hashedPaths: .any,
                sourceRootPath: .any
            )
            .called(1)
    }

    @Test func hash_with_buildable_folders() async throws {
        // Given
        let target = GraphTarget.test(target: .test(buildableFolders: [
            BuildableFolder(
                path: try AbsolutePath(validating: "/test/Resources"),
                exceptions: BuildableFolderExceptions(exceptions: [
                    BuildableFolderException(
                        excluded: [],
                        compilerFlags: [:],
                        publicHeaders: ["/test/headers/private/public.h"],
                        privateHeaders: ["/test/headers/public.h"]
                    ),
                ]),
                resolvedFiles: [BuildableFolderFile(
                    path: try AbsolutePath(validating: "/test/Resources/Image.png"),
                    compilerFlags: nil
                )]
            ),
            BuildableFolder(
                path: try AbsolutePath(validating: "/test/Sources"),
                exceptions: BuildableFolderExceptions(exceptions: [
                    BuildableFolderException(
                        excluded: [],
                        compilerFlags: [:],
                        publicHeaders: ["/test/headers/public.h"],
                        privateHeaders: ["/test/headers/private.h"]
                    ),
                ]),
                resolvedFiles: [
                    BuildableFolderFile(
                        path: try AbsolutePath(validating: "/test/Sources/File.swift"),
                        compilerFlags: "compiler-flags"
                    ),
                    BuildableFolderFile(
                        path: try AbsolutePath(validating: "/test/headers/public.h"),
                        compilerFlags: nil
                    ),
                    BuildableFolderFile(
                        path: try AbsolutePath(validating: "/test/headers/private.h"),
                        compilerFlags: nil
                    ),
                ]
            ),
        ]), project: .test())

        // When
        let got = try await subject.contentHash(
            for: target,
            hashedTargets: [:],
            hashedPaths: [:],
            destination: .test(
                device: .test(name: "iPhone 16"),
                runtime: .test(name: "iOS-16")
            ),
            additionalStrings: []
        )

        // Then
        #expect(
            got.hash ==
                """
                Target-app-io.tuist.Target-Target-dependencies_hash-sources_hash-resources_hash-copy_files_hash-core_data_models_hash-target_scripts_hash-dictionary_hash-iPad-iPhone-Image.png-/test/Resources/Image.png--../headers/private.h-/test/headers/private.h--private-header-../headers/public.h-/test/headers/public.h--public-header-File.swift-/test/Sources/File.swift-compiler-flags-iPad-iPhone-deployment_targets_hash-settings_hash-settings_hash
                """
        )
        #expect(
            got.subhashes == TargetContentHashSubhashes(
                sources: "sources_hash",
                resources: "resources_hash",
                copyFiles: "copy_files_hash",
                coreDataModels: "core_data_models_hash",
                targetScripts: "target_scripts_hash",
                dependencies: "dependencies_hash",
                environment: "dictionary_hash",
                deploymentTarget: "deployment_targets_hash",
                projectSettings: "settings_hash",
                targetSettings: "settings_hash",
                buildableFolders:
                "Image.png-/test/Resources/Image.png--../headers/private.h-/test/headers/private.h--private-header-../headers/public.h-/test/headers/public.h--public-header-File.swift-/test/Sources/File.swift-compiler-flags",
                destinations: ["iPad", "iPhone"]
            )
        )
    }

    @Test(.inTemporaryDirectory) func hash_with_buildable_folders_changes_when_a_file_is_renamed() async throws {
        // Given: the same content under two names, hashed by content rather than the mock's path echo.
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let folderPath = temporaryDirectory.appending(component: "Sources")
        let fileSystem = FileSystem()
        try await fileSystem.makeDirectory(at: folderPath)
        for name in ["Before.swift", "After.swift"] {
            try await fileSystem.writeText("let value = 1", at: folderPath.appending(component: name))
        }
        let subject = TargetContentHasher(
            contentHasher: ContentHasher(),
            sourceFilesContentHasher: sourceFilesContentHasher,
            targetScriptsContentHasher: targetScriptsContentHasher,
            coreDataModelsContentHasher: coreDataModelsContentHasher,
            resourcesContentHasher: resourcesContentHasher,
            copyFilesContentHasher: copyFilesContentHasher,
            headersContentHasher: headersContentHasher,
            deploymentTargetContentHasher: deploymentTargetContentHasher,
            plistContentHasher: plistContentHasher,
            settingsContentHasher: settingsContentHasher,
            dependenciesContentHasher: dependenciesContentHasher,
            foreignBuildHasher: foreignBuildHasher,
            additionalHashingInputsHasher: additionalHashingInputsHasher
        )
        func buildableFoldersHash(fileName: String) async throws -> String? {
            let target = GraphTarget.test(target: .test(buildableFolders: [
                BuildableFolder(
                    path: folderPath,
                    exceptions: BuildableFolderExceptions(exceptions: []),
                    resolvedFiles: [
                        BuildableFolderFile(path: folderPath.appending(component: fileName), compilerFlags: nil),
                    ]
                ),
            ]), project: .test())
            return try await subject.contentHash(
                for: target,
                hashedTargets: [:],
                hashedPaths: [:],
                destination: nil
            ).subhashes.buildableFolders
        }

        // When
        let before = try await buildableFoldersHash(fileName: "Before.swift")
        let after = try await buildableFoldersHash(fileName: "After.swift")

        // Then: the name reaches the product through `#fileID` and private symbol names.
        #expect(before != nil)
        #expect(before != after)
    }

    @Test func hash_changes_when_sibling_target_adds_cross_target_membership() async throws {
        // Given: target "B" has no buildable folders of its own; sibling "A" optionally adds one of its
        // buildable-folder files to "B" via an additive cross-target membership exception.
        let includedPath = try AbsolutePath(validating: "/test/A/Shared.swift")
        let folderPath = try AbsolutePath(validating: "/test/A")
        let targetB = Target.test(name: "B", buildableFolders: [])

        func graphTarget(includingIntoB: Bool) -> GraphTarget {
            let exceptions: BuildableFolderExceptions = includingIntoB
                ? BuildableFolderExceptions(exceptions: [
                    BuildableFolderException(
                        excluded: [],
                        compilerFlags: [:],
                        publicHeaders: [],
                        privateHeaders: [],
                        target: "B",
                        included: [includedPath]
                    ),
                ])
                : BuildableFolderExceptions(exceptions: [])
            let targetA = Target.test(name: "A", buildableFolders: [
                BuildableFolder(
                    path: folderPath,
                    exceptions: exceptions,
                    resolvedFiles: [BuildableFolderFile(path: includedPath, compilerFlags: nil)]
                ),
            ])
            return GraphTarget.test(target: targetB, project: .test(targets: [targetA, targetB]))
        }

        // When
        let withMembership = try await subject.contentHash(
            for: graphTarget(includingIntoB: true),
            hashedTargets: [:],
            hashedPaths: [:],
            destination: nil
        )
        let withoutMembership = try await subject.contentHash(
            for: graphTarget(includingIntoB: false),
            hashedTargets: [:],
            hashedPaths: [:],
            destination: nil
        )

        // Then: B's hash reflects the file added to it from A's folder.
        #expect(withMembership.hash != withoutMembership.hash)
        #expect(withMembership.subhashes.buildableFolders != withoutMembership.subhashes.buildableFolders)
    }

    @Test func hash_with_buildable_folders_ignores_ds_store_files() async throws {
        // Given
        let targetWithDSStore = GraphTarget.test(target: .test(buildableFolders: [
            BuildableFolder(
                path: try AbsolutePath(validating: "/test/Sources"),
                exceptions: BuildableFolderExceptions(exceptions: []),
                resolvedFiles: [
                    BuildableFolderFile(
                        path: try AbsolutePath(validating: "/test/Sources/.DS_Store"),
                        compilerFlags: nil
                    ),
                    BuildableFolderFile(
                        path: try AbsolutePath(validating: "/test/Sources/File.swift"),
                        compilerFlags: nil
                    ),
                ]
            ),
        ]), project: .test())
        let targetWithoutDSStore = GraphTarget.test(target: .test(buildableFolders: [
            BuildableFolder(
                path: try AbsolutePath(validating: "/test/Sources"),
                exceptions: BuildableFolderExceptions(exceptions: []),
                resolvedFiles: [
                    BuildableFolderFile(
                        path: try AbsolutePath(validating: "/test/Sources/File.swift"),
                        compilerFlags: nil
                    ),
                ]
            ),
        ]), project: .test())

        // When
        let gotWithDSStore = try await subject.contentHash(
            for: targetWithDSStore,
            hashedTargets: [:],
            hashedPaths: [:],
            destination: .test(
                device: .test(name: "iPhone 16"),
                runtime: .test(name: "iOS-16")
            ),
            additionalStrings: []
        )
        let gotWithoutDSStore = try await subject.contentHash(
            for: targetWithoutDSStore,
            hashedTargets: [:],
            hashedPaths: [:],
            destination: .test(
                device: .test(name: "iPhone 16"),
                runtime: .test(name: "iOS-16")
            ),
            additionalStrings: []
        )

        // Then
        #expect(gotWithDSStore.hash == gotWithoutDSStore.hash)
        #expect(gotWithDSStore.subhashes == gotWithoutDSStore.subhashes)
    }

    @Test func hash_with_buildable_folders_changes_with_declared_contents() async throws {
        // Given
        func target(contents: Set<BuildableFolderContent>?) throws -> GraphTarget {
            GraphTarget.test(target: .test(buildableFolders: [
                BuildableFolder(
                    path: try AbsolutePath(validating: "/test/Generated"),
                    exceptions: BuildableFolderExceptions(exceptions: []),
                    resolvedFiles: [],
                    contents: contents
                ),
            ]), project: .test())
        }

        // When
        var hashes: [String?] = []
        for contents: Set<BuildableFolderContent>? in [nil, [.sources], [.sources, .resources]] {
            hashes.append(try await subject.contentHash(
                for: try target(contents: contents),
                hashedTargets: [:],
                hashedPaths: [:],
                destination: nil,
                additionalStrings: []
            ).subhashes.buildableFolders)
        }

        // Then
        #expect(hashes[0] == nil)
        #expect(Set(hashes).count == 3)
    }

    @Test func hash_changes_when_embedded_product_references_differ() async throws {
        // Given
        let target = GraphTarget.test(project: .test())

        // When
        let withoutEmbedded = try await subject.contentHash(
            for: target,
            hashedTargets: [:],
            hashedPaths: [:],
            destination: nil,
            embeddedProductReferences: []
        )
        let withEmbedded = try await subject.contentHash(
            for: target,
            hashedTargets: [:],
            hashedPaths: [:],
            destination: nil,
            embeddedProductReferences: ["product:Resources:Resources.bundle"]
        )

        // Then
        #expect(withoutEmbedded.hash != withEmbedded.hash)
        #expect(withoutEmbedded.subhashes.embeddedProductReferences == nil)
        #expect(withEmbedded.subhashes.embeddedProductReferences != nil)
    }

    @Test func hash_is_stable_regardless_of_embedded_product_references_order() async throws {
        // Given
        let target = GraphTarget.test(project: .test())

        // When
        let ordered = try await subject.contentHash(
            for: target,
            hashedTargets: [:],
            hashedPaths: [:],
            destination: nil,
            embeddedProductReferences: ["product:A:A.bundle", "product:B:B.bundle"]
        )
        let reordered = try await subject.contentHash(
            for: target,
            hashedTargets: [:],
            hashedPaths: [:],
            destination: nil,
            embeddedProductReferences: ["product:B:B.bundle", "product:A:A.bundle"]
        )

        // Then
        #expect(ordered.hash == reordered.hash)
    }

    @Test func hash_for_external_target_changes_when_embedded_product_references_differ() async throws {
        // Given
        let target = GraphTarget.test(project: .test(type: .external(hash: "hash")))

        // When
        let withoutEmbedded = try await subject.contentHash(
            for: target,
            hashedTargets: [:],
            hashedPaths: [:],
            destination: nil,
            embeddedProductReferences: []
        )
        let withEmbedded = try await subject.contentHash(
            for: target,
            hashedTargets: [:],
            hashedPaths: [:],
            destination: nil,
            embeddedProductReferences: ["product:Resources:Resources.bundle"]
        )

        // Then
        #expect(withoutEmbedded.hash != withEmbedded.hash)
        #expect(withoutEmbedded.subhashes.embeddedProductReferences == nil)
        #expect(withEmbedded.subhashes.embeddedProductReferences != nil)
    }

    @Test func externalPackageLayoutContributesWithoutBuildSettings() async throws {
        let project = Project.test(type: .external(hash: "revision"))
        let ordinary = Target.test(headers: .test())
        var package = ordinary
        package.headers = .test(sourceLayout: .init(
            root: "/package", publicHeaders: "/package/include", moduleMap: "/package/include/module.modulemap",
            moduleName: "CLib", usesDirectoryModuleMap: false
        ))
        let before = try await subject.contentHash(
            for: .test(target: ordinary, project: project), hashedTargets: [:], hashedPaths: [:], destination: nil
        )
        let after = try await subject.contentHash(
            for: .test(target: package, project: project), hashedTargets: [:], hashedPaths: [:], destination: nil
        )
        #expect(before.hash != after.hash)
        #expect(after.subhashes.headers == "\(HeadersContentHasher.swiftPackageLayoutVersion)-CLib-include-false")
        #expect(before.subhashes.targetSettings == after.subhashes.targetSettings)
        #expect(before.subhashes.external == after.subhashes.external)

        // Cached frameworks of `include/<Module>/` layouts changed shape, so only their keys change.
        var nested = package
        nested.headers = .test(public: ["/package/include/CLib/CLib.h"], sourceLayout: package.headers?.sourceLayout)
        let nestedHash = try await subject.contentHash(
            for: .test(target: nested, project: project), hashedTargets: [:], hashedPaths: [:], destination: nil
        )
        #expect(nestedHash.subhashes.headers == "\(try #require(after.subhashes.headers))-framework-headers-namespace")

        // Earlier artifacts left out textually included files, such as aws-c-common's `.inl` headers.
        var textual = package
        textual.headers = .test(public: ["/package/include/error.inl"], sourceLayout: package.headers?.sourceLayout)
        let textualHash = try await subject.contentHash(
            for: .test(target: textual, project: project), hashedTargets: [:], hashedPaths: [:], destination: nil
        )
        #expect(textualHash.subhashes.headers == "\(try #require(after.subhashes.headers))-textual-headers")
    }

    @Test func hash_with_destination() async throws {
        // Given
        let target = GraphTarget.test(
            target: .test(
                product: .uiTests
            ),
            project: .test()
        )

        // When
        let got = try await subject.contentHash(
            for: target,
            hashedTargets: [:],
            hashedPaths: [:],
            destination: .test(
                device: .test(
                    name: "iPhone 16",
                    runtimeIdentifier: "iOS-16"
                )
            ),
            additionalStrings: []
        )

        // Then
        #expect(
            got.hash.contains("iPhone 16") == true
        )
        #expect(
            got.hash.contains("iOS-16") == true
        )
        #expect(
            got.subhashes == TargetContentHashSubhashes(
                sources: "sources_hash",
                resources: "resources_hash",
                copyFiles: "copy_files_hash",
                coreDataModels: "core_data_models_hash",
                targetScripts: "target_scripts_hash",
                dependencies: "dependencies_hash",
                environment: "dictionary_hash",
                deploymentTarget: "deployment_targets_hash",
                projectSettings: "settings_hash",
                targetSettings: "settings_hash",
                destinations: ["iPad", "iPhone"],
                testDevice: "iPhone 16",
                testRuntime: "iOS-16"
            )
        )
    }

    @Test(arguments: [false, true]) func captures_effective_destinations_used_for_hash(external: Bool) async throws {
        let project = Project.test(type: external ? .external(hash: "external-hash") : .local)
        let broad = GraphTarget.test(
            target: .test(destinations: [.iPad, .iPhone, .mac, .macWithiPadDesign], product: .staticFramework),
            project: project
        )
        let narrow = GraphTarget.test(
            target: .test(destinations: [.iPad, .iPhone, .macWithiPadDesign], product: .staticFramework),
            project: project
        )
        let first = try await subject.contentHash(for: broad, hashedTargets: [:], hashedPaths: [:], destination: nil)
        let second = try await subject.contentHash(for: narrow, hashedTargets: [:], hashedPaths: [:], destination: nil)

        #expect(first.hash != second.hash)
        #expect(first.subhashes.destinations == ["iPad", "iPhone", "mac", "macWithiPadDesign"])
        #expect(second.subhashes.destinations == ["iPad", "iPhone", "macWithiPadDesign"])
        #expect(first.hash.replacingOccurrences(of: "-mac-", with: "-") == second.hash)
        #expect(first.subhashes.projectSettings == second.subhashes.projectSettings)
        #expect(first.subhashes.dependencies == second.subhashes.dependencies)
        #expect(first.subhashes.external == second.subhashes.external)
    }

    @Test func captures_foreign_build_hash_without_changing_composition() async throws {
        let target = GraphTarget.test(target: .test(foreignBuild: ForeignBuild(
            script: "build-library",
            inputs: [],
            output: .xcframework(path: try AbsolutePath(validating: "/tmp/Library.xcframework"), linking: .static)
        )))
        given(foreignBuildHasher).hash(inputs: .any, hashedPaths: .any)
            .willReturn((hash: "foreign-inputs", hashedPaths: [:]))

        let result = try await subject.contentHash(for: target, hashedTargets: [:], hashedPaths: [:], destination: nil)

        #expect(result.subhashes.foreignBuild == "foreignBuild-Target-build-library-foreign-inputs")
        #expect(result.hash.hasSuffix("-foreignBuild-Target-build-library-foreign-inputs"))
        #expect(result.subhashes.testDevice == nil)
        #expect(result.subhashes.testRuntime == nil)
    }

    @Test func historical_subhashes_decode_without_inventing_inputs() throws {
        let historical = Data(#"{"projectSettings":"settings","additionalStrings":[]}"#.utf8)
        let subhashes = try JSONDecoder().decode(TargetContentHashSubhashes.self, from: historical)
        #expect(subhashes.destinations == nil)
        #expect(subhashes.foreignBuild == nil)
        #expect(subhashes.testDevice == nil)
        #expect(subhashes.testRuntime == nil)
        #expect(subhashes.embeddedProductReferences == nil)
    }
}
