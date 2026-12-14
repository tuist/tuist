import Foundation
import Mockable
import Path
import Testing
import TuistConstants
import TuistCore
import TuistSupport
import TuistTesting
import XcodeGraph

import TestCoverageAttribution
@testable import TuistGenerator

private let irrelevantBundleName = ""

// swiftlint:disable:next type_body_length
@Suite(.coverageAttribution)
struct ResourcesProjectMapperTests {
    private let contentHasher: MockContentHashing
    private let buildableFolderChecker: MockBuildableFolderChecking
    private let subject: ResourcesProjectMapper

    init() {
        contentHasher = MockContentHashing()
        buildableFolderChecker = MockBuildableFolderChecking()
        subject = ResourcesProjectMapper(contentHasher: contentHasher, buildableFolderChecker: buildableFolderChecker)

        given(contentHasher)
            .hash(Parameter<Data>.any)
            .willProduce { String(data: $0, encoding: .utf8)! }
    }

    @Test
    func mapWhenTargetHasResourcesAndDoesntSupportThem() async throws {
        // Given
        let resources: [ResourceFileElement] = [.file(path: "/image.png")]
        let target = Target.test(product: .staticLibrary, sources: ["/Absolute/File.swift"], resources: .init(resources))
        let project = Project.test(targets: [target])
        given(buildableFolderChecker).containsResources(.value([])).willReturn(false)
        given(buildableFolderChecker).containsSources(.value([])).willReturn(false)

        // When
        let (gotProject, gotSideEffects) = try await subject.map(project: project)

        // Then: Side effects
        #expect(gotSideEffects.count == 1)
        let sideEffect = try #require(gotSideEffects.first)
        guard case let SideEffectDescriptor.file(file) = sideEffect else {
            Issue.record("Expected file descriptor")
            return
        }
        let expectedPath = project.path
            .appending(component: Constants.DerivedDirectory.name)
            .appending(component: Constants.DerivedDirectory.sources)
            .appending(component: "TuistBundle+\(target.name).swift")
        let expectedContents = BundleAccessorTemplate
            .swiftAccessorContents(target: target, bundleName: "\(project.name)_\(target.name)", project: project)
        #expect(file.path == expectedPath)
        #expect(file.contents == expectedContents.data(using: .utf8))

        // Then: Targets
        #expect(gotProject.targets.count == 2)
        let gotTarget = try #require(gotProject.targets.values.sorted().last)
        #expect(gotTarget.name == target.name)
        #expect(gotTarget.product == target.product)
        #expect(gotTarget.resources.resources.count == 0)
        #expect(gotTarget.sources.count == 2)
        #expect(gotTarget.sources.last?.path == expectedPath)
        #expect(gotTarget.sources.last?.contentHash != nil)
        #expect(gotTarget.dependencies.count == 1)
        #expect(gotTarget.dependencies.first == TargetDependency.target(
            name: "\(project.name)_\(target.name)",
            condition: .when([.ios])
        ))

        let resourcesTarget = try #require(gotProject.targets.values.sorted().first)
        #expect(resourcesTarget.name == "\(project.name)_\(target.name)")
        #expect(resourcesTarget.product == .bundle)
        #expect(resourcesTarget.destinations == target.destinations)
        #expect(resourcesTarget.bundleId == "\(target.bundleId).generated.resources")
        #expect(resourcesTarget.deploymentTargets == target.deploymentTargets)
        #expect(resourcesTarget.filesGroup == target.filesGroup)
        #expect(resourcesTarget.resources.resources == resources)
        #expect(resourcesTarget.settings?.base == [
            "SKIP_INSTALL": "YES",
            "CODE_SIGNING_ALLOWED": "NO",
            "GENERATE_MASTER_OBJECT_FILE": "NO",
            "VERSIONING_SYSTEM": "",
            "PACKAGE_RESOURCE_TARGET_KIND": "resource",
        ])
    }

    @Test
    func synthesizedBundleHasTuistSynthesizedTagAndInheritsParentTags() async throws {
        // Given
        let resources: [ResourceFileElement] = [.file(path: "/image.png")]
        let parentTags: Set<String> = ["custom-tag", "another-tag"]
        let target = Target.test(
            product: .staticLibrary,
            sources: ["/Absolute/File.swift"],
            resources: .init(resources),
            metadata: TargetMetadata(tags: parentTags)
        )
        let project = Project.test(targets: [target])
        given(buildableFolderChecker).containsResources(.value([])).willReturn(false)
        given(buildableFolderChecker).containsSources(.value([])).willReturn(false)

        // When
        let (gotProject, _) = try await subject.map(project: project)

        // Then
        let resourcesTarget = try #require(gotProject.targets.values.first(where: { $0.product == .bundle }))
        #expect(resourcesTarget.metadata.tags.contains("tuist:synthesized"))
        #expect(resourcesTarget.metadata.tags.contains("custom-tag"))
        #expect(resourcesTarget.metadata.tags.contains("another-tag"))
        #expect(resourcesTarget.metadata.tags.count == 3)
    }

    @Test
    func mapWhenExternalObjcStaticFrameworkHasResources() async throws {
        // Given
        let resources: [ResourceFileElement] = [.file(path: "/image.png")]
        let target = Target.test(
            product: .staticFramework,
            sources: ["/Absolute/File.m"],
            resources: .init(resources),
            metadata: .test(tags: [TargetTags.swiftPackage])
        )
        let project = Project.test(targets: [target], type: .external(hash: nil))
        given(buildableFolderChecker).containsResources(.value([])).willReturn(false)
        given(buildableFolderChecker).containsSources(.value([])).willReturn(false)

        // When
        let (gotProject, gotSideEffects) = try await subject.map(project: project)

        // Then
        let gotTarget = try #require(gotProject.targets.values.sorted().last)
        verifyObjcResourceAccessorGeneration(for: target, gotTarget: gotTarget, gotSideEffects: gotSideEffects)
    }

    @Test
    func mapWhenLocalSwiftPackageObjcStaticFrameworkHasResources() async throws {
        // Given
        let resources: [ResourceFileElement] = [.file(path: "/image.png")]
        let target = Target.test(
            product: .staticFramework,
            sources: ["/Absolute/File.m"],
            resources: .init(resources),
            metadata: .test(tags: [TargetTags.swiftPackage])
        )
        let project = Project.test(targets: [target], type: .local)
        given(buildableFolderChecker).containsResources(.value([])).willReturn(false)
        given(buildableFolderChecker).containsSources(.value([])).willReturn(false)

        // When
        let (gotProject, gotSideEffects) = try await subject.map(project: project)

        // Then
        let gotTarget = try #require(gotProject.targets.values.sorted().last)
        verifyObjcResourceAccessorGeneration(for: target, gotTarget: gotTarget, gotSideEffects: gotSideEffects)
    }

    @Test
    func mapWhenDisableBundleAccessorsIsTrueDoesNotGenerateAccessors() async throws {
        // Given
        let resources: [ResourceFileElement] = [.file(path: "/image.png")]
        let target = Target.test(product: .staticLibrary, resources: .init(resources))
        let project = Project.test(
            options: .test(
                disableBundleAccessors: true
            ),
            targets: [target]
        )
        given(buildableFolderChecker).containsResources(.value([])).willReturn(false)
        given(buildableFolderChecker).containsSources(.value([])).willReturn(false)

        // When
        let (gotProject, gotSideEffects) = try await subject.map(project: project)

        // Then
        #expect(project == gotProject)
        #expect(gotSideEffects == [])
    }

    @Test
    func mapWhenNoSources() async throws {
        // Given
        let resources: [ResourceFileElement] = [.file(path: "/image.png")]
        let target = Target.test(product: .staticLibrary, sources: [], resources: .init(resources))
        let project = Project.test(targets: [target])
        given(buildableFolderChecker).containsResources(.value([])).willReturn(false)
        given(buildableFolderChecker).containsSources(.value([])).willReturn(false)

        // When
        let (gotProject, gotSideEffects) = try await subject.map(project: project)

        // Then
        #expect(gotSideEffects == [])
        #expect(gotProject.targets.count == 2)

        let gotTarget = try #require(gotProject.targets.values.sorted().last)
        #expect(gotTarget.name == target.name)
        #expect(gotTarget.product == target.product)
        #expect(gotTarget.resources.resources.count == 0)
        #expect(gotTarget.sources.count == 0)
        #expect(gotTarget.dependencies.count == 1)
        #expect(gotTarget.dependencies.first == TargetDependency.target(
            name: "\(project.name)_\(target.name)",
            condition: .when([.ios])
        ))

        let resourcesTarget = try #require(gotProject.targets.values.sorted().first)
        #expect(resourcesTarget.name == "\(project.name)_\(target.name)")
        #expect(resourcesTarget.product == .bundle)
        #expect(resourcesTarget.destinations == target.destinations)
        #expect(resourcesTarget.bundleId == "\(target.bundleId).generated.resources")
        #expect(resourcesTarget.deploymentTargets == target.deploymentTargets)
        #expect(resourcesTarget.filesGroup == target.filesGroup)
        #expect(resourcesTarget.resources.resources == resources)
    }

    @Test
    func mapWhenNoSourcesButBuildableFolders() async throws {
        // Given
        let resources: [ResourceFileElement] = [.file(path: "/image.png")]
        let buildableFolders = [BuildableFolder(
            path: try AbsolutePath(validating: "/sources"),
            exceptions: BuildableFolderExceptions(exceptions: []),
            resolvedFiles: []
        )]
        let target = Target.test(
            product: .staticLibrary,
            sources: [],
            resources: .init(resources),
            buildableFolders: buildableFolders
        )
        let project = Project.test(targets: [target])
        given(buildableFolderChecker).containsResources(.value(buildableFolders)).willReturn(true)
        given(buildableFolderChecker).containsSources(.value(buildableFolders)).willReturn(true)

        // When
        let (gotProject, gotSideEffects) = try await subject.map(project: project)

        // Then: Side effects
        #expect(gotSideEffects.count == 1)
        let sideEffect = try #require(gotSideEffects.first)
        guard case let SideEffectDescriptor.file(file) = sideEffect else {
            Issue.record("Expected file descriptor")
            return
        }
        let expectedPath = project.path
            .appending(component: Constants.DerivedDirectory.name)
            .appending(component: Constants.DerivedDirectory.sources)
            .appending(component: "TuistBundle+\(target.name).swift")
        let expectedContents = BundleAccessorTemplate
            .swiftAccessorContents(target: target, bundleName: "\(project.name)_\(target.name)", project: project)
        #expect(file.path == expectedPath)
        #expect(file.contents == expectedContents.data(using: .utf8))

        let gotTarget = try #require(gotProject.targets.values.sorted().last)
        #expect(gotTarget.name == target.name)
        #expect(gotTarget.product == target.product)
        #expect(gotTarget.resources.resources.count == 0)
        #expect(gotTarget.sources.count == 1)
        #expect(gotTarget.dependencies.count == 1)
        #expect(gotTarget.dependencies.first == TargetDependency.target(
            name: "\(project.name)_\(target.name)",
            condition: .when([.ios])
        ))

        let resourcesTarget = try #require(gotProject.targets.values.sorted().first)
        #expect(resourcesTarget.name == "\(project.name)_\(target.name)")
        #expect(resourcesTarget.product == .bundle)
        #expect(resourcesTarget.destinations == target.destinations)
        #expect(resourcesTarget.bundleId == "\(target.bundleId).generated.resources")
        #expect(resourcesTarget.deploymentTargets == target.deploymentTargets)
        #expect(resourcesTarget.filesGroup == target.filesGroup)
        #expect(resourcesTarget.resources.resources == resources)
    }

    @Test
    func mapWhenNoSourcesAndResourcesButBuildableFolders() async throws {
        // Given
        let buildableFolders = [
            BuildableFolder(
                path: try AbsolutePath(validating: "/sources"),
                exceptions: BuildableFolderExceptions(exceptions: []),
                resolvedFiles: [
                    BuildableFolderFile(path: try AbsolutePath(validating: "/sources/File.swift"), compilerFlags: nil),
                ]
            ),
            BuildableFolder(
                path: try AbsolutePath(validating: "/resources"),
                exceptions: BuildableFolderExceptions(exceptions: []),
                resolvedFiles: [
                    BuildableFolderFile(
                        path: try AbsolutePath(validating: "/resources/en.lproj/Localizable.strings"),
                        compilerFlags: nil
                    ),
                    BuildableFolderFile(path: try AbsolutePath(validating: "/resources/Assets.xcassets"), compilerFlags: nil),
                ]
            ),
        ]
        let target = Target.test(
            product: .staticLibrary,
            sources: [],
            resources: ResourceFileElements([]),
            buildableFolders: buildableFolders
        )
        let project = Project.test(targets: [target])
        given(buildableFolderChecker).containsResources(.value(buildableFolders)).willReturn(true)
        given(buildableFolderChecker).containsSources(.value(buildableFolders)).willReturn(true)

        // When
        let (gotProject, gotSideEffects) = try await subject.map(project: project)

        // Then: Side effects
        #expect(gotSideEffects.count == 1)
        let sideEffect = try #require(gotSideEffects.first)
        guard case let SideEffectDescriptor.file(file) = sideEffect else {
            Issue.record("Expected file descriptor")
            return
        }
        let expectedPath = project.path
            .appending(component: Constants.DerivedDirectory.name)
            .appending(component: Constants.DerivedDirectory.sources)
            .appending(component: "TuistBundle+\(target.name).swift")
        let expectedContents = BundleAccessorTemplate
            .swiftAccessorContents(target: target, bundleName: "\(project.name)_\(target.name)", project: project)
        #expect(file.path == expectedPath)
        #expect(file.contents == expectedContents.data(using: .utf8))

        let gotTarget = try #require(gotProject.targets.values.sorted().last)
        #expect(gotTarget.name == target.name)
        #expect(gotTarget.product == target.product)
        #expect(gotTarget.resources.resources.count == 0)
        #expect(gotTarget.sources.count == 1)
        #expect(gotTarget.sources.allSatisfy { $0.path.extension == "swift" })
        #expect(gotTarget.dependencies.count == 1)
        #expect(gotTarget.dependencies.first == TargetDependency.target(
            name: "\(project.name)_\(target.name)",
            condition: .when([.ios])
        ))

        let resourcesTarget = try #require(gotProject.targets.values.sorted().first)
        #expect(resourcesTarget.name == "\(project.name)_\(target.name)")
        #expect(resourcesTarget.product == .bundle)
        #expect(resourcesTarget.destinations == target.destinations)
        #expect(resourcesTarget.bundleId == "\(target.bundleId).generated.resources")
        #expect(resourcesTarget.deploymentTargets == target.deploymentTargets)
        #expect(resourcesTarget.filesGroup == target.filesGroup)
        #expect(resourcesTarget.buildableFolders == [buildableFolders[1]])
        let expectedCatalogFolder = BuildableFolder(
            path: buildableFolders[1].path,
            exceptions: BuildableFolderExceptions(exceptions: [
                BuildableFolderException(
                    excluded: [buildableFolders[1].resolvedFiles[0].path],
                    compilerFlags: [:],
                    publicHeaders: [],
                    privateHeaders: []
                ),
            ]),
            resolvedFiles: [buildableFolders[1].resolvedFiles[1]]
        )
        #expect(gotTarget.buildableFolders == [buildableFolders[0], expectedCatalogFolder])
    }

    @Test
    func mapWhenStaticFrameworkBuildableFolderContainsMetalAndSwift() async throws {
        // Given
        let folderPath = try AbsolutePath(validating: "/Sources/Foo")
        let metalPath = try AbsolutePath(validating: "/Sources/Foo/Shader.metal")
        let swiftPath = try AbsolutePath(validating: "/Sources/Foo/Foo.swift")
        let buildableFolder = BuildableFolder(
            path: folderPath,
            exceptions: BuildableFolderExceptions(exceptions: []),
            resolvedFiles: [
                BuildableFolderFile(path: metalPath, compilerFlags: nil),
                BuildableFolderFile(path: swiftPath, compilerFlags: nil),
            ]
        )

        let target = Target.test(
            product: .staticFramework,
            sources: [],
            resources: ResourceFileElements([]),
            buildableFolders: [buildableFolder]
        )
        let project = Project.test(targets: [target])
        // Mirrors the production checker, which excludes source extensions (including `.metal`).
        given(buildableFolderChecker).containsResources(.value([buildableFolder])).willReturn(false)
        given(buildableFolderChecker).containsSources(.value([buildableFolder])).willReturn(true)

        // When
        let (gotProject, gotSideEffects) = try await subject.map(project: project)

        // Then: a companion bundle target is synthesized so `Bundle.module` exists and Xcode can
        // place the compiled `default.metallib` somewhere that `makeDefaultLibrary(bundle:)` can find.
        #expect(gotProject.targets.count == 2)

        let gotTarget = try #require(gotProject.targets.values.sorted().last)
        #expect(gotTarget.name == target.name)
        #expect(gotTarget.product == .staticFramework)
        let expectedSwiftFolder = BuildableFolder(
            path: folderPath,
            exceptions: BuildableFolderExceptions(
                exceptions: [
                    BuildableFolderException(
                        excluded: [metalPath],
                        compilerFlags: [:],
                        publicHeaders: [],
                        privateHeaders: []
                    ),
                ]
            ),
            resolvedFiles: [
                BuildableFolderFile(path: swiftPath, compilerFlags: nil),
            ]
        )
        #expect(gotTarget.buildableFolders == [expectedSwiftFolder])
        #expect(gotTarget.dependencies.contains(TargetDependency.target(
            name: "\(project.name)_\(target.name)",
            condition: .when([.ios])
        )))

        let resourcesTarget = try #require(gotProject.targets.values.sorted().first)
        #expect(resourcesTarget.product == .bundle)
        let expectedMetalFolder = BuildableFolder(
            path: folderPath,
            exceptions: BuildableFolderExceptions(
                exceptions: [
                    BuildableFolderException(
                        excluded: [swiftPath],
                        compilerFlags: [:],
                        publicHeaders: [],
                        privateHeaders: []
                    ),
                ]
            ),
            resolvedFiles: [
                BuildableFolderFile(path: metalPath, compilerFlags: nil),
            ]
        )
        #expect(resourcesTarget.buildableFolders == [expectedMetalFolder])
        // Sources added to the shared folder after generation must not compile into the bundle, but `.metal` does.
        guard case let .array(bundleExclusions)? = resourcesTarget.settings?.base["EXCLUDED_SOURCE_FILE_NAMES"] else {
            Issue.record("The bundle doesn't exclude source file names")
            return
        }
        #expect(bundleExclusions.first == "$(inherited)")
        #expect(bundleExclusions.contains("*.swift"))
        #expect(bundleExclusions.contains("*.m"))
        #expect(bundleExclusions.contains("*.h"))
        #expect(!bundleExclusions.contains("*.metal"))
        // Resources added to the shared folder after generation must not be copied into the static target, but the
        // catalogs it generates symbols from must stay.
        guard case let .array(targetExclusions)? = gotTarget.settings?.base["EXCLUDED_SOURCE_FILE_NAMES"] else {
            Issue.record("The static target doesn't exclude resource file names")
            return
        }
        #expect(targetExclusions.first == "$(inherited)")
        #expect(targetExclusions.contains("*.strings"))
        #expect(targetExclusions.contains("*.png"))
        #expect(!targetExclusions.contains("*.xcassets"))
        #expect(!targetExclusions.contains("*.xcstrings"))
        #expect(!targetExclusions.contains("*.swift"))

        // The TuistBundle+ swift accessor is generated so user code can call `Bundle.module`.
        #expect(gotSideEffects.count == 1)
    }

    @Test
    func mapWhenBuildableFolderContainsSourcesAndResources() async throws {
        // Given
        let sharedFolderPath = try AbsolutePath(validating: "/shared")
        let swiftFilePath = try AbsolutePath(validating: "/shared/File.swift")
        let assetsPath = try AbsolutePath(validating: "/shared/Assets.xcassets")

        let buildableFolder = BuildableFolder(
            path: sharedFolderPath,
            exceptions: BuildableFolderExceptions(exceptions: []),
            resolvedFiles: [
                BuildableFolderFile(path: swiftFilePath, compilerFlags: nil),
                BuildableFolderFile(path: assetsPath, compilerFlags: nil),
            ]
        )

        let target = Target.test(
            product: .staticFramework,
            sources: [],
            resources: ResourceFileElements([]),
            buildableFolders: [buildableFolder]
        )
        let project = Project.test(targets: [target])
        given(buildableFolderChecker).containsResources(.value([buildableFolder])).willReturn(true)
        given(buildableFolderChecker).containsSources(.value([buildableFolder])).willReturn(true)

        // When
        let (gotProject, _) = try await subject.map(project: project)

        // Then
        let gotTarget = try #require(gotProject.targets.values.sorted().last)
        #expect(gotTarget.buildableFolders.count == 1)
        #expect(gotTarget.buildableFolders.first == buildableFolder)
        #expect(gotTarget.sources.allSatisfy { $0.path.extension == "swift" })

        let resourcesTarget = try #require(gotProject.targets.values.sorted().first)
        #expect(resourcesTarget.buildableFolders.count == 1)
        let expectedResourcesFolder = BuildableFolder(
            path: sharedFolderPath,
            exceptions: BuildableFolderExceptions(
                exceptions: [
                    BuildableFolderException(
                        excluded: [swiftFilePath],
                        compilerFlags: [:],
                        publicHeaders: [],
                        privateHeaders: []
                    ),
                ]
            ),
            resolvedFiles: [
                BuildableFolderFile(path: assetsPath, compilerFlags: nil),
            ]
        )
        #expect(resourcesTarget.buildableFolders.first == expectedResourcesFolder)
    }

    @Test
    func mapWhenBuildableFolderIsAssetCatalogAddsItToMainTargetSources() async throws {
        // Given
        let assetsPath = try AbsolutePath(validating: "/Resources/Assets.xcassets")
        let buildableFolder = BuildableFolder(
            path: assetsPath,
            exceptions: BuildableFolderExceptions(exceptions: []),
            resolvedFiles: []
        )

        let target = Target.test(
            product: .staticFramework,
            sources: [],
            resources: ResourceFileElements([]),
            buildableFolders: [buildableFolder]
        )
        let project = Project.test(targets: [target])
        given(buildableFolderChecker).containsResources(.value([buildableFolder])).willReturn(true)
        given(buildableFolderChecker).containsSources(.value([buildableFolder])).willReturn(false)

        // When
        let (gotProject, gotSideEffects) = try await subject.map(project: project)

        // Then
        #expect(gotSideEffects.isEmpty)
        let gotTarget = try #require(gotProject.targets.values.sorted().last)
        #expect(gotTarget.buildableFolders.isEmpty)
        let xcassetsSources = gotTarget.sources.filter { $0.path.extension == "xcassets" }
        #expect(xcassetsSources.count == 1)
        #expect(xcassetsSources.first?.path == assetsPath)

        let resourcesTarget = try #require(gotProject.targets.values.sorted().first)
        #expect(resourcesTarget.product == .bundle)
        #expect(resourcesTarget.buildableFolders == [buildableFolder])
    }

    @Test
    func mapWhenStaticTargetBuildableFolderContainsOnlyXcstringsSharesSynchronizedMembership() async throws {
        // Given
        let sourcesFolderPath = try AbsolutePath(validating: "/Sources")
        let resourcesFolderPath = try AbsolutePath(validating: "/Resources")
        let swiftFilePath = try AbsolutePath(validating: "/Sources/File.swift")
        let xcstringsPath = try AbsolutePath(validating: "/Resources/Localizable.xcstrings")

        let buildableFolders = [
            BuildableFolder(
                path: sourcesFolderPath,
                exceptions: BuildableFolderExceptions(exceptions: []),
                resolvedFiles: [
                    BuildableFolderFile(path: swiftFilePath, compilerFlags: nil),
                ]
            ),
            BuildableFolder(
                path: resourcesFolderPath,
                exceptions: BuildableFolderExceptions(exceptions: []),
                resolvedFiles: [
                    BuildableFolderFile(path: xcstringsPath, compilerFlags: nil),
                ]
            ),
        ]

        let target = Target.test(
            product: .staticFramework,
            sources: [],
            resources: ResourceFileElements([]),
            buildableFolders: buildableFolders
        )
        let project = Project.test(targets: [target])
        given(buildableFolderChecker).containsResources(.value(buildableFolders)).willReturn(true)
        given(buildableFolderChecker).containsSources(.value(buildableFolders)).willReturn(true)

        // When
        let (gotProject, _) = try await subject.map(project: project)

        // Then
        let gotTarget = try #require(gotProject.targets.values.sorted().last)
        #expect(gotTarget.buildableFolders == buildableFolders)
        #expect(gotTarget.resources.resources.isEmpty)

        let resourcesTarget = try #require(gotProject.targets.values.sorted().first)
        #expect(resourcesTarget.product == .bundle)
        #expect(resourcesTarget.buildableFolders == [buildableFolders[1]])
    }

    @Test
    func mapWhenStaticTargetBuildableFolderContainsSourcesAndXcstringsKeepsCatalogSynchronized() async throws {
        // Given
        let buildableFolderPath = try AbsolutePath(validating: "/FeatureModule")
        let swiftFilePath = try AbsolutePath(validating: "/FeatureModule/FeatureView.swift")
        let xcstringsPath = try AbsolutePath(validating: "/FeatureModule/Resources/Localizable.xcstrings")

        let buildableFolder = BuildableFolder(
            path: buildableFolderPath,
            exceptions: BuildableFolderExceptions(exceptions: []),
            resolvedFiles: [
                BuildableFolderFile(path: swiftFilePath, compilerFlags: nil),
                BuildableFolderFile(path: xcstringsPath, compilerFlags: nil),
            ]
        )

        let target = Target.test(
            product: .staticFramework,
            sources: [],
            resources: ResourceFileElements([]),
            buildableFolders: [buildableFolder]
        )
        let project = Project.test(targets: [target])
        given(buildableFolderChecker).containsResources(.value([buildableFolder])).willReturn(true)
        given(buildableFolderChecker).containsSources(.value([buildableFolder])).willReturn(true)

        // When
        let (gotProject, _) = try await subject.map(project: project)

        // Then
        let gotTarget = try #require(gotProject.targets.values.sorted().last)
        #expect(gotTarget.buildableFolders == [buildableFolder])
        #expect(gotTarget.resources.resources.isEmpty)

        let resourcesTarget = try #require(gotProject.targets.values.sorted().first)
        #expect(resourcesTarget.product == .bundle)
        #expect(resourcesTarget.buildableFolders == [
            BuildableFolder(
                path: buildableFolderPath,
                exceptions: BuildableFolderExceptions(
                    exceptions: [
                        BuildableFolderException(
                            excluded: [swiftFilePath],
                            compilerFlags: [:],
                            publicHeaders: [],
                            privateHeaders: []
                        ),
                    ]
                ),
                resolvedFiles: [
                    BuildableFolderFile(path: xcstringsPath, compilerFlags: nil),
                ]
            ),
        ])
    }

    @Test
    // swiftlint:disable:next function_body_length
    func mapWhenNestedBuildableFoldersShareSourcesAndResources() async throws {
        // Given
        let rootPath = try AbsolutePath(validating: "/MyTarget")
        let sourcesPath = try AbsolutePath(validating: "/MyTarget/Sources")
        let nestedResourcesPath = try AbsolutePath(validating: "/MyTarget/Sources/Resources")
        let swiftFile = try AbsolutePath(validating: "/MyTarget/Sources/File.swift")
        let assetFolder = try AbsolutePath(validating: "/MyTarget/Sources/Resources/Asset.xcassets")

        let buildableFolders = [
            BuildableFolder(
                path: rootPath,
                exceptions: BuildableFolderExceptions(exceptions: []),
                resolvedFiles: [
                    BuildableFolderFile(path: swiftFile, compilerFlags: nil),
                    BuildableFolderFile(path: assetFolder, compilerFlags: nil),
                ]
            ),
            BuildableFolder(
                path: sourcesPath,
                exceptions: BuildableFolderExceptions(exceptions: []),
                resolvedFiles: [
                    BuildableFolderFile(path: swiftFile, compilerFlags: nil),
                    BuildableFolderFile(path: assetFolder, compilerFlags: nil),
                ]
            ),
            BuildableFolder(
                path: nestedResourcesPath,
                exceptions: BuildableFolderExceptions(exceptions: []),
                resolvedFiles: [
                    BuildableFolderFile(path: assetFolder, compilerFlags: nil),
                ]
            ),
        ]

        let target = Target.test(
            product: .staticFramework,
            sources: [],
            resources: ResourceFileElements([]),
            buildableFolders: buildableFolders
        )
        let project = Project.test(targets: [target])
        given(buildableFolderChecker).containsResources(.value(buildableFolders)).willReturn(true)
        given(buildableFolderChecker).containsSources(.value(buildableFolders)).willReturn(true)

        // When
        let (gotProject, _) = try await subject.map(project: project)

        // Then
        let gotTarget = try #require(gotProject.targets.values.sorted().last)
        #expect(gotTarget.buildableFolders == buildableFolders)
        #expect(gotTarget.sources.allSatisfy { $0.path.extension == "swift" })

        let resourcesTarget = try #require(gotProject.targets.values.sorted().first)
        #expect(resourcesTarget.buildableFolders.count == 3)

        let expectedRootResources = BuildableFolder(
            path: rootPath,
            exceptions: BuildableFolderExceptions(
                exceptions: [
                    BuildableFolderException(
                        excluded: [swiftFile],
                        compilerFlags: [:],
                        publicHeaders: [],
                        privateHeaders: []
                    ),
                ]
            ),
            resolvedFiles: [
                BuildableFolderFile(path: assetFolder, compilerFlags: nil),
            ]
        )

        #expect(resourcesTarget.buildableFolders.contains(expectedRootResources))
        let expectedSourcesFolderResourcesView = BuildableFolder(
            path: sourcesPath,
            exceptions: BuildableFolderExceptions(
                exceptions: [
                    BuildableFolderException(
                        excluded: [swiftFile],
                        compilerFlags: [:],
                        publicHeaders: [],
                        privateHeaders: []
                    ),
                ]
            ),
            resolvedFiles: [
                BuildableFolderFile(path: assetFolder, compilerFlags: nil),
            ]
        )
        #expect(resourcesTarget.buildableFolders.contains(expectedSourcesFolderResourcesView))
        #expect(resourcesTarget.buildableFolders.contains(buildableFolders[2]))
    }

    @Test
    func mapWhenTargetHasCoreDataModelsAndDoesntSupportThem() async throws {
        // Given
        let coreDataModels: [CoreDataModel] =
            [CoreDataModel(path: "/data.xcdatamodeld", versions: ["/data.xcdatamodeld"], currentVersion: "1")]
        let target = Target.test(product: .staticLibrary, sources: ["/Absolute/File.swift"], coreDataModels: coreDataModels)
        let project = Project.test(targets: [target])
        given(buildableFolderChecker).containsResources(.value([])).willReturn(false)
        given(buildableFolderChecker).containsSources(.value([])).willReturn(false)

        // When
        let (gotProject, gotSideEffects) = try await subject.map(project: project)

        // Then: Side effects
        #expect(gotSideEffects.count == 1)
        let sideEffect = try #require(gotSideEffects.first)
        guard case let SideEffectDescriptor.file(file) = sideEffect else {
            Issue.record("Expected file descriptor")
            return
        }
        let expectedPath = project.path
            .appending(component: Constants.DerivedDirectory.name)
            .appending(component: Constants.DerivedDirectory.sources)
            .appending(component: "TuistBundle+\(target.name).swift")
        let expectedContents = BundleAccessorTemplate
            .swiftAccessorContents(target: target, bundleName: "\(project.name)_\(target.name)", project: project)
        #expect(file.path == expectedPath)
        #expect(file.contents == expectedContents.data(using: .utf8))

        // Then: Targets
        #expect(gotProject.targets.count == 2)
        let gotTarget = try #require(gotProject.targets.values.sorted().last)
        #expect(gotTarget.name == target.name)
        #expect(gotTarget.product == target.product)
        #expect(gotTarget.resources.resources.count == 0)
        #expect(gotTarget.sources.count == 2)
        #expect(gotTarget.sources.last?.path == expectedPath)
        #expect(gotTarget.sources.last?.contentHash != nil)
        #expect(gotTarget.dependencies.count == 1)
        #expect(gotTarget.dependencies.first == TargetDependency.target(
            name: "\(project.name)_\(target.name)",
            condition: .when([.ios])
        ))

        let resourcesTarget = try #require(gotProject.targets.values.sorted().first)
        #expect(resourcesTarget.name == "\(project.name)_\(target.name)")
        #expect(resourcesTarget.product == .bundle)
        #expect(resourcesTarget.destinations == target.destinations)
        #expect(resourcesTarget.bundleId == "\(target.bundleId).generated.resources")
        #expect(resourcesTarget.deploymentTargets == target.deploymentTargets)
        #expect(resourcesTarget.filesGroup == target.filesGroup)
        #expect(resourcesTarget.coreDataModels == coreDataModels)
    }

    @Test
    func mapWhenTargetHasResourcesAndSupportsThem() async throws {
        // Given
        let resources: [ResourceFileElement] = [.file(path: "/image.png")]
        let target = Target.test(product: .framework, sources: ["/Absolute/File.swift"], resources: .init(resources))
        let project = Project.test(targets: [target])
        given(buildableFolderChecker).containsResources(.value([])).willReturn(false)
        given(buildableFolderChecker).containsSources(.value([])).willReturn(false)

        // When
        let (gotProject, gotSideEffects) = try await subject.map(project: project)

        // Then: Side effects
        #expect(gotSideEffects.count == 1)
        let sideEffect = try #require(gotSideEffects.first)
        guard case let SideEffectDescriptor.file(file) = sideEffect else {
            Issue.record("Expected file descriptor")
            return
        }
        let expectedPath = project.path
            .appending(component: Constants.DerivedDirectory.name)
            .appending(component: Constants.DerivedDirectory.sources)
            .appending(component: "TuistBundle+\(target.name).swift")
        let expectedContents = BundleAccessorTemplate
            .swiftAccessorContents(target: target, bundleName: irrelevantBundleName, project: project)
        #expect(file.path == expectedPath)
        #expect(file.contents == expectedContents.data(using: .utf8))

        // Then: Targets
        #expect(gotProject.targets.count == 1)
        let gotTarget = try #require(gotProject.targets.values.sorted().first)
        #expect(gotTarget.name == target.name)
        #expect(gotTarget.product == target.product)
        #expect(gotTarget.resources.resources == resources)
        #expect(gotTarget.sources.count == 2)
        #expect(gotTarget.sources.last?.path == expectedPath)
        #expect(gotTarget.sources.last?.contentHash != nil)
        #expect(gotTarget.dependencies.count == 0)
    }

    @Test
    func mapWhenTargetHasNoResourcesButHasMetalSourceFilesAndSupportsThem() async throws {
        // Given
        let target = Target.test(
            product: .framework,
            sources: ["/Absolute/File.swift", "/Absolute/File.metal"],
            resources: .init([])
        )
        let project = Project.test(targets: [target])
        given(buildableFolderChecker).containsResources(.value([])).willReturn(false)
        given(buildableFolderChecker).containsSources(.value([])).willReturn(false)

        // When
        let (gotProject, gotSideEffects) = try await subject.map(project: project)

        // Then: Side effects
        #expect(gotSideEffects.count == 1)
        let sideEffect = try #require(gotSideEffects.first)
        guard case let SideEffectDescriptor.file(file) = sideEffect else {
            Issue.record("Expected file descriptor")
            return
        }
        let expectedPath = project.path
            .appending(component: Constants.DerivedDirectory.name)
            .appending(component: Constants.DerivedDirectory.sources)
            .appending(component: "TuistBundle+\(target.name).swift")
        let expectedContents = BundleAccessorTemplate
            .swiftAccessorContents(target: target, bundleName: irrelevantBundleName, project: project)
        #expect(file.path == expectedPath)
        #expect(file.contents == expectedContents.data(using: .utf8))

        // Then: Targets
        #expect(gotProject.targets.count == 1)
        let gotTarget = try #require(gotProject.targets.values.sorted().first)
        #expect(gotTarget.name == target.name)
        #expect(gotTarget.product == target.product)
        #expect(gotTarget.sources.count == 3)
        #expect(gotTarget.sources.last?.path == expectedPath)
        #expect(gotTarget.sources.last?.contentHash != nil)
        #expect(gotTarget.dependencies.count == 0)
    }

    @Test
    func mapWhenTargetHasCoreDataModelsAndSupportsThem() async throws {
        // Given
        let coreDataModels: [CoreDataModel] =
            [CoreDataModel(path: "/data.xcdatamodeld", versions: ["/data.xcdatamodeld"], currentVersion: "1")]
        let target = Target.test(product: .framework, sources: ["/Absolute/File.swift"], coreDataModels: coreDataModels)
        let project = Project.test(targets: [target])
        given(buildableFolderChecker).containsResources(.value([])).willReturn(false)
        given(buildableFolderChecker).containsSources(.value([])).willReturn(false)

        // When
        let (gotProject, gotSideEffects) = try await subject.map(project: project)

        // Then: Side effects
        #expect(gotSideEffects.count == 1)
        let sideEffect = try #require(gotSideEffects.first)
        guard case let SideEffectDescriptor.file(file) = sideEffect else {
            Issue.record("Expected file descriptor")
            return
        }
        let expectedPath = project.path
            .appending(component: Constants.DerivedDirectory.name)
            .appending(component: Constants.DerivedDirectory.sources)
            .appending(component: "TuistBundle+\(target.name).swift")
        let expectedContents = BundleAccessorTemplate
            .swiftAccessorContents(target: target, bundleName: irrelevantBundleName, project: project)
        #expect(file.path == expectedPath)
        #expect(file.contents == expectedContents.data(using: .utf8))

        // Then: Targets
        #expect(gotProject.targets.count == 1)
        let gotTarget = try #require(gotProject.targets.values.sorted().first)
        #expect(gotTarget.name == target.name)
        #expect(gotTarget.product == target.product)
        #expect(gotTarget.coreDataModels == coreDataModels)
        #expect(gotTarget.sources.count == 2)
        #expect(gotTarget.sources.last?.path == expectedPath)
        #expect(gotTarget.sources.last?.contentHash != nil)
        #expect(gotTarget.dependencies.count == 0)
    }

    @Test
    func mapWhenTargetHasNoResources() async throws {
        // Given
        let resources: [ResourceFileElement] = []
        let target = Target.test(product: .framework, resources: .init(resources))
        let project = Project.test(targets: [target])
        given(buildableFolderChecker).containsResources(.value([])).willReturn(false)
        given(buildableFolderChecker).containsSources(.value([])).willReturn(false)

        // When
        let (gotProject, gotSideEffects) = try await subject.map(project: project)

        // Then
        #expect(Array(gotProject.targets.values) == [target])
        #expect(gotSideEffects.isEmpty)
    }

    @Test
    func mapWhenTargetDoesNotSupportSources() async throws {
        // Given
        let resources: [ResourceFileElement] = [
            .file(path: "/Some/ResourceA"),
            .file(path: "/Some/ResourceB"),
        ]
        let target = Target.test(product: .bundle, resources: .init(resources))
        let project = Project.test(targets: [target])
        given(buildableFolderChecker).containsResources(.value([])).willReturn(false)
        given(buildableFolderChecker).containsSources(.value([])).willReturn(false)

        // When
        let (gotProject, gotSideEffects) = try await subject.map(project: project)

        // Then
        #expect(Array(gotProject.targets.values) == [target])
        #expect(gotSideEffects.isEmpty)
    }

    @Test
    func mapWhenTargetHasNameWithHyphen() async throws {
        // Given
        let resources: [ResourceFileElement] = [.file(path: "/image.png")]
        let target = Target.test(
            name: "test-tuist",
            product: .staticLibrary,
            sources: ["/Absolute/File.swift"],
            resources: .init(resources)
        )
        let project = Project.test(targets: [target])
        given(buildableFolderChecker).containsResources(.value([])).willReturn(false)
        given(buildableFolderChecker).containsSources(.value([])).willReturn(false)

        // When
        let (_, gotSideEffects) = try await subject.map(project: project)

        // Then: Side effects
        #expect(gotSideEffects.count == 1)
        let sideEffect = try #require(gotSideEffects.first)
        guard case let SideEffectDescriptor.file(file) = sideEffect else {
            Issue.record("Expected file descriptor")
            return
        }
        let expectedPath = project.path
            .appending(component: Constants.DerivedDirectory.name)
            .appending(component: Constants.DerivedDirectory.sources)
            .appending(component: "TuistBundle+\(target.name.camelized.uppercasingFirst).swift")
        let expectedContents = BundleAccessorTemplate
            .swiftAccessorContents(target: target, bundleName: "\(project.name)_test_tuist", project: project)
        #expect(file.path == expectedPath)
        #expect(file.contents == expectedContents.data(using: .utf8))
    }

    @Test
    func mapWhenProjectIsExternalTargetHasSwiftSourceButNoResourceFiles() async throws {
        // Given
        let sources: [SourceFile] = ["/ViewController.swift"]
        let resources: [ResourceFileElement] = []
        let target = Target.test(product: .staticLibrary, sources: sources, resources: .init(resources))
        let project = Project.test(
            path: try AbsolutePath(validating: "/AbsolutePath/Project"),
            targets: [target],
            type: .external(hash: nil)
        )
        given(buildableFolderChecker).containsResources(.value([])).willReturn(false)
        given(buildableFolderChecker).containsSources(.value([])).willReturn(false)

        // When
        let (gotProject, gotSideEffects) = try await subject.map(project: project)

        // Then
        #expect(Array(gotProject.targets.values) == [target])
        #expect(gotSideEffects.isEmpty)
    }

    @Test
    func mapWhenProjectIsNotExternalTargetHasSwiftSourceButNoResourceFiles() async throws {
        // Given
        let sources: [SourceFile] = ["/ViewController.swift"]
        let resources: [ResourceFileElement] = []
        let target = Target.test(product: .staticLibrary, sources: sources, resources: .init(resources))
        let project = Project.test(path: try AbsolutePath(validating: "/AbsolutePath/Project"), targets: [target], type: .local)
        given(buildableFolderChecker).containsResources(.value([])).willReturn(false)
        given(buildableFolderChecker).containsSources(.value([])).willReturn(false)

        // When
        let (gotProject, gotSideEffects) = try await subject.map(project: project)

        // Then
        #expect(Array(gotProject.targets.values) == [target])
        #expect(gotSideEffects.isEmpty)
    }

    @Test
    func mapWhenProjectIsExternalTargetHasSwiftSourceAndResourceFiles() async throws {
        // Given
        let sources: [SourceFile] = ["/ViewController.swift"]
        let resources: [ResourceFileElement] = [.file(path: "/AbsolutePath/Project/Resources/image.png")]
        let target = Target.test(product: .staticLibrary, sources: sources, resources: .init(resources))
        let project = Project.test(
            path: try AbsolutePath(validating: "/AbsolutePath/Project"),
            targets: [target],
            type: .external(hash: nil)
        )
        given(buildableFolderChecker).containsResources(.value([])).willReturn(false)
        given(buildableFolderChecker).containsSources(.value([])).willReturn(false)

        // When
        let (_, gotSideEffects) = try await subject.map(project: project)

        // Then: Side effects
        try verifySideEffects(gotSideEffects, for: target, in: project, bundleName: "\(project.name)_\(target.name)")
    }

    @Test
    func mapWhenProjectIsNotExternalTargetHasSwiftSourceAndResourceFiles() async throws {
        // Given
        let sources: [SourceFile] = ["/ViewController.swift"]
        let resources: [ResourceFileElement] = [.file(path: "/AbsolutePath/Project/Resources/image.png")]
        let target = Target.test(product: .staticLibrary, sources: sources, resources: .init(resources))
        let project = Project.test(path: try AbsolutePath(validating: "/AbsolutePath/Project"), targets: [target], type: .local)
        given(buildableFolderChecker).containsResources(.value([])).willReturn(false)
        given(buildableFolderChecker).containsSources(.value([])).willReturn(false)

        // When
        let (_, gotSideEffects) = try await subject.map(project: project)

        // Then: Side effects
        try verifySideEffects(gotSideEffects, for: target, in: project, bundleName: "\(project.name)_\(target.name)")
    }

    @Test(arguments: [
        ("/ViewController.swift", true),
        ("/TargetResources.swift", false),
    ])
    func mapWhenProjectIsNotExternalTargetHasTargetResourcesSwiftSourceAndResourceFiles(
        sourceFile: SourceFile,
        expectsPublicImport: Bool
    ) async throws {
        // Given
        let sources: [SourceFile] = [sourceFile]
        let resources: [ResourceFileElement] = [.file(path: "/AbsolutePath/Project/Resources/image.png")]
        let target = Target.test(name: "Target", product: .staticLibrary, sources: sources, resources: .init(resources))
        let project = Project.test(path: try AbsolutePath(validating: "/AbsolutePath/Project"), targets: [target], type: .local)
        given(buildableFolderChecker).containsResources(.value([])).willReturn(false)
        given(buildableFolderChecker).containsSources(.value([])).willReturn(false)

        // When
        let (_, gotSideEffects) = try await subject.map(project: project)

        // Then: Side effects
        try verifySideEffects(gotSideEffects, for: target, in: project, bundleName: "\(project.name)_\(target.name)") { file in
            #expect(file.contents?.contains("public import Foundation".data(using: .utf8)!) == expectsPublicImport)
        }
    }

    @Test
    func mapWhenSwiftPackageTargetHasObjcAndCSourceFiles() async throws {
        // Given
        let sources: [SourceFile] = ["/ViewController.m", "/ViewController.c"]
        let resources: [ResourceFileElement] = [.file(path: "/AbsolutePath/Project/Resources/image.png")]
        let target = Target.test(
            product: .staticLibrary,
            sources: sources,
            resources: .init(resources),
            metadata: .test(tags: [TargetTags.swiftPackage])
        )
        let project = Project.test(
            path: try AbsolutePath(validating: "/AbsolutePath/Project"),
            targets: [target],
            type: .external(hash: nil)
        )
        given(buildableFolderChecker).containsResources(.value([])).willReturn(false)
        given(buildableFolderChecker).containsSources(.value([])).willReturn(false)

        // When
        let (gotProject, gotSideEffects) = try await subject.map(project: project)

        // Then
        let gotTarget = try #require(gotProject.targets.values.sorted().last)
        verifyObjcResourceAccessorGeneration(for: target, gotTarget: gotTarget, gotSideEffects: gotSideEffects)
    }

    @Test
    func mapWhenRegularProjectHasSwiftPackageDefinitionDoesNotGenerateObjcAccessors() async throws {
        // Given
        let sources: [SourceFile] = ["/ViewController.m"]
        let resources: [ResourceFileElement] = [.file(path: "/AbsolutePath/Project/Resources/image.png")]
        let target = Target.test(product: .staticLibrary, sources: sources, resources: .init(resources))
        let project = Project.test(
            path: try AbsolutePath(validating: "/AbsolutePath/Project"),
            settings: Settings(
                base: ["GCC_PREPROCESSOR_DEFINITIONS": ["$(inherited)", "SWIFT_PACKAGE=0"]],
                configurations: [:]
            ),
            targets: [target],
            type: .local
        )
        given(buildableFolderChecker).containsResources(.value([])).willReturn(false)
        given(buildableFolderChecker).containsSources(.value([])).willReturn(false)

        // When
        let (gotProject, gotSideEffects) = try await subject.map(project: project)

        // Then
        let gotTarget = try #require(gotProject.targets.values.sorted().last)
        #expect(gotTarget.settings?.base["GCC_PREFIX_HEADER"] == nil)
        #expect(gotTarget.sources.count == 1)
        #expect(gotSideEffects.count == 0)
    }

    @Test
    func mapWhenSwiftPackageProjectAndTargetNamesRequireCIdentifierSanitization() async throws {
        // Given
        let projectName = "3sdk-with.dash"
        let targetName = "target-with-dash"
        let expectedBundleName = "_sdk_with_dash_target_with_dash"
        let sources: [SourceFile] = ["/ViewController.m"]
        let resources: [ResourceFileElement] = [.file(path: "/AbsolutePath/Project/Resources/image.png")]
        let target = Target.test(
            name: targetName,
            product: .staticLibrary,
            sources: sources,
            resources: .init(resources),
            metadata: .test(tags: [TargetTags.swiftPackage])
        )
        let project = Project.test(
            path: try AbsolutePath(validating: "/AbsolutePath/Project"),
            name: projectName,
            targets: [target]
        )
        given(buildableFolderChecker).containsResources(.value([])).willReturn(false)
        given(buildableFolderChecker).containsSources(.value([])).willReturn(false)

        // When
        let (gotProject, gotSideEffects) = try await subject.map(project: project)
        let gotTarget = try #require(gotProject.targets.values.first(where: { $0.name == targetName }))
        let bundleTarget = try #require(gotProject.targets.values.sorted().first(where: { $0.product == .bundle }))

        // Then
        #expect(bundleTarget.name == expectedBundleName)
        #expect(bundleTarget.productName == expectedBundleName)
        #expect(gotTarget.settings?.base["PACKAGE_RESOURCE_BUNDLE_NAME"] == .string(expectedBundleName))
        verifyObjcResourceAccessorGeneration(for: target, gotTarget: gotTarget, gotSideEffects: gotSideEffects)
        #expect(gotProject.targets.count == 2)
    }

    @Test(arguments: [Product.staticFramework, .staticLibrary, .dynamicLibrary], [false, true])
    func mapWhenCatalogsOverlapExplicitDeclarations_preservesExplicitEntries(
        product: Product,
        assetsInSources: Bool
    ) async throws {
        let assets: AbsolutePath = "/Feature/Resources/Assets.xcassets"
        let strings: AbsolutePath = "/Feature/Resources/Localizable.xcstrings"
        let swift: AbsolutePath = "/Feature/Feature.swift"
        let image: AbsolutePath = "/Feature/Resources/image.png"
        let userException = BuildableFolderException(
            excluded: ["/Feature/Resources/Excluded.xcassets"],
            compilerFlags: [swift: "-DKEEP"],
            publicHeaders: [],
            privateHeaders: []
        )
        let folder = BuildableFolder(
            path: "/Feature",
            exceptions: .init(exceptions: [userException]),
            resolvedFiles: [swift, assets, strings, image].map { BuildableFolderFile(path: $0, compilerFlags: nil) }
        )
        let assetResource = ResourceFileElement.file(path: assets, tags: ["images"], inclusionCondition: .when([.ios]))
        let stringResource = ResourceFileElement.file(path: strings, tags: ["strings"], inclusionCondition: .when([.ios]))
        let assetSource = SourceFile(path: assets, compilerFlags: "-DASSETS", compilationCondition: .when([.ios]))
        let resources = assetsInSources ? [stringResource] : [assetResource, stringResource]
        let target = Target.test(
            product: product,
            sources: assetsInSources ? [assetSource] : [],
            resources: .init(resources),
            buildableFolders: [folder]
        )
        given(buildableFolderChecker).containsResources(.value([folder])).willReturn(true)
        given(buildableFolderChecker).containsSources(.value([folder])).willReturn(true)

        let (mappedProject, _) = try await subject.map(project: .test(targets: [target]))

        let main = try #require(mappedProject.targets[target.name])
        let bundle = try #require(mappedProject.targets.values.first { $0.product == .bundle })
        #expect(main.resources.resources == [stringResource])
        #expect(bundle.resources.resources == resources)
        #expect(main.sources.filter { $0.path == assets } == [assetsInSources ? assetSource : SourceFile(path: assets)])
        let mainFolder = try #require(main.buildableFolders.first)
        let bundleFolder = try #require(bundle.buildableFolders.first)
        #expect(mainFolder.resolvedFiles.map(\.path) == [swift])
        #expect(Set(bundleFolder.resolvedFiles.map(\.path)) == Set(assetsInSources ? [image, assets] : [image]))
        #expect(mainFolder.exceptions.exceptions.first == userException)
        #expect(bundleFolder.exceptions.exceptions.first == userException)
        #expect(Set(mainFolder.exceptions.flatMap(\.excluded)).isSuperset(of: [assets, strings, image]))
        #expect(Set(bundleFolder.exceptions.flatMap(\.excluded)).isSuperset(of: assetsInSources ? [swift, strings] : [
            swift,
            assets,
            strings,
        ]))
    }

    @Test
    func mapWhenStaticTargetHasXcassetsAddsThemAsSources() async throws {
        // Given
        let resources: [ResourceFileElement] = [
            .file(path: "/Resources/Assets.xcassets"),
            .file(path: "/Resources/image.png"),
        ]
        let target = Target.test(product: .staticLibrary, sources: ["/Absolute/File.swift"], resources: .init(resources))
        let project = Project.test(targets: [target])
        given(buildableFolderChecker).containsResources(.value([])).willReturn(false)
        given(buildableFolderChecker).containsSources(.value([])).willReturn(false)

        // When
        let (gotProject, _) = try await subject.map(project: project)

        // Then
        let gotTarget = try #require(gotProject.targets.values.sorted().last)
        #expect(gotTarget.resources.resources.isEmpty)
        let xcassetsSources = gotTarget.sources.filter { $0.path.extension == "xcassets" }
        #expect(xcassetsSources.count == 1)
        let expectedXcassetsPath = try AbsolutePath(validating: "/Resources/Assets.xcassets")
        #expect(xcassetsSources.first?.path == expectedXcassetsPath)

        let resourcesTarget = try #require(gotProject.targets.values.sorted().first)
        #expect(resourcesTarget.product == .bundle)
        #expect(resourcesTarget.resources.resources == resources)
    }

    @Test
    func mapWhenStaticTargetHasXcstringsKeepsThemOnMainResourcesAndBundle() async throws {
        // Given
        let resources: [ResourceFileElement] = [
            .file(path: "/Resources/Localizable.xcstrings"),
            .file(path: "/Resources/image.png"),
        ]
        let target = Target.test(product: .staticFramework, sources: ["/Absolute/File.swift"], resources: .init(resources))
        let project = Project.test(targets: [target])
        given(buildableFolderChecker).containsResources(.value([])).willReturn(false)
        given(buildableFolderChecker).containsSources(.value([])).willReturn(false)

        // When
        let (gotProject, _) = try await subject.map(project: project)

        // Then
        let expectedXcstringsPath = try AbsolutePath(validating: "/Resources/Localizable.xcstrings")
        let gotTarget = try #require(gotProject.targets.values.sorted().last)

        // Explicit xcstrings stays in Resources. swift-build moves it to Sources for string
        // symbol generation when enabled; Swift string extraction is controlled independently.
        #expect(gotTarget.resources.resources == [.file(path: expectedXcstringsPath)])
        // xcstrings is NOT in the main target's Sources phase. The Sources-phase placement only
        // works when STRING_CATALOG_GENERATE_SYMBOLS=YES, which swift-build auto-enables only
        // for SwiftPM packages, and Tuist-generated projects do not get that default.
        #expect(gotTarget.sources.contains(where: { $0.path.extension == "xcstrings" }) == false)

        let resourcesTarget = try #require(gotProject.targets.values.sorted().first)
        #expect(resourcesTarget.product == .bundle)
        let companionXcstrings = resourcesTarget.resources.resources.filter { $0.path.extension == "xcstrings" }
        #expect(companionXcstrings == [.file(path: expectedXcstringsPath)])
        let companionOtherResources = resourcesTarget.resources.resources.filter { $0.path.extension != "xcstrings" }
        #expect(companionOtherResources.count == 1)
    }

    @Test
    func mapWhenStaticTargetHasResourcesSetsPackageResourceBuildSettings() async throws {
        // Given
        let resources: [ResourceFileElement] = [
            .file(path: "/Resources/Assets.xcassets"),
        ]
        let target = Target.test(product: .staticLibrary, sources: ["/Absolute/File.swift"], resources: .init(resources))
        let project = Project.test(targets: [target])
        given(buildableFolderChecker).containsResources(.value([])).willReturn(false)
        given(buildableFolderChecker).containsSources(.value([])).willReturn(false)

        // When
        let (gotProject, _) = try await subject.map(project: project)

        // Then
        let gotTarget = try #require(gotProject.targets.values.sorted().last)
        let bundleNameSetting = gotTarget.settings?.base["PACKAGE_RESOURCE_BUNDLE_NAME"]
        #expect(bundleNameSetting == .string("\(project.name)_\(target.name)"))
        let targetKindSetting = gotTarget.settings?.base["PACKAGE_RESOURCE_TARGET_KIND"]
        #expect(targetKindSetting == .string("regular"))
    }

    @Test
    func mapWhenStaticTargetHasResourcesSetsModuleResourceBundleAvailableCondition() async throws {
        // Given
        let target = Target.test(
            product: .staticFramework,
            sources: ["/Absolute/File.swift"],
            resources: .init([.file(path: "/image.png")])
        )
        let project = Project.test(targets: [target])
        given(buildableFolderChecker).containsResources(.value([])).willReturn(false)
        given(buildableFolderChecker).containsSources(.value([])).willReturn(false)

        // When
        let (gotProject, _) = try await subject.map(project: project)

        // Then
        let gotTarget = try #require(gotProject.targets.values.sorted().last)
        #expect(
            gotTarget.settings?.base["SWIFT_ACTIVE_COMPILATION_CONDITIONS"] ==
                .array(["$(inherited)", "SWIFT_MODULE_RESOURCE_BUNDLE_AVAILABLE"])
        )
    }

    @Test
    func mapWhenStaticTargetHasExistingConditionsAppendsModuleResourceBundleAvailable() async throws {
        // Given
        let target = Target.test(
            product: .staticFramework,
            settings: Settings(
                base: ["SWIFT_ACTIVE_COMPILATION_CONDITIONS": .array(["$(inherited)", "CUSTOM_CONDITION"])],
                configurations: [:]
            ),
            sources: ["/Absolute/File.swift"],
            resources: .init([.file(path: "/image.png")])
        )
        let project = Project.test(targets: [target])
        given(buildableFolderChecker).containsResources(.value([])).willReturn(false)
        given(buildableFolderChecker).containsSources(.value([])).willReturn(false)

        // When
        let (gotProject, _) = try await subject.map(project: project)

        // Then
        let gotTarget = try #require(gotProject.targets.values.sorted().last)
        #expect(
            gotTarget.settings?.base["SWIFT_ACTIVE_COMPILATION_CONDITIONS"] ==
                .array(["$(inherited)", "CUSTOM_CONDITION", "SWIFT_MODULE_RESOURCE_BUNDLE_AVAILABLE"])
        )
    }

    @Test
    func mapWhenConfigurationDefinesConditionsAppendsModuleResourceBundleAvailable() async throws {
        // Given
        let target = Target.test(
            product: .staticFramework,
            settings: Settings(
                base: [:],
                configurations: [
                    .debug: Configuration(settings: ["SWIFT_ACTIVE_COMPILATION_CONDITIONS": .string("CUSTOM_DEBUG")]),
                    .release: Configuration(settings: [:]),
                ]
            ),
            sources: ["/Absolute/File.swift"],
            resources: .init([.file(path: "/image.png")])
        )
        let project = Project.test(targets: [target])
        given(buildableFolderChecker).containsResources(.value([])).willReturn(false)
        given(buildableFolderChecker).containsSources(.value([])).willReturn(false)

        // When
        let (gotProject, _) = try await subject.map(project: project)

        // Then
        let gotTarget = try #require(gotProject.targets.values.sorted().last)
        let settings = try #require(gotTarget.settings)
        #expect(
            settings.configurations[.debug]??.settings["SWIFT_ACTIVE_COMPILATION_CONDITIONS"] ==
                .string("CUSTOM_DEBUG SWIFT_MODULE_RESOURCE_BUNDLE_AVAILABLE")
        )
        #expect(settings.configurations[.release]??.settings["SWIFT_ACTIVE_COMPILATION_CONDITIONS"] == nil)
        #expect(
            settings.base["SWIFT_ACTIVE_COMPILATION_CONDITIONS"] ==
                .array(["$(inherited)", "SWIFT_MODULE_RESOURCE_BUNDLE_AVAILABLE"])
        )
    }

    @Test
    func mapWhenConditionsContainLookalikeTokenStillAppendsModuleResourceBundleAvailable() async throws {
        // Given
        let target = Target.test(
            product: .staticFramework,
            settings: Settings(
                base: ["SWIFT_ACTIVE_COMPILATION_CONDITIONS": .string("NOT_SWIFT_MODULE_RESOURCE_BUNDLE_AVAILABLE")],
                configurations: [:]
            ),
            sources: ["/Absolute/File.swift"],
            resources: .init([.file(path: "/image.png")])
        )
        let project = Project.test(targets: [target])
        given(buildableFolderChecker).containsResources(.value([])).willReturn(false)
        given(buildableFolderChecker).containsSources(.value([])).willReturn(false)

        // When
        let (gotProject, _) = try await subject.map(project: project)

        // Then
        let gotTarget = try #require(gotProject.targets.values.sorted().last)
        #expect(
            gotTarget.settings?.base["SWIFT_ACTIVE_COMPILATION_CONDITIONS"] ==
                .string("NOT_SWIFT_MODULE_RESOURCE_BUNDLE_AVAILABLE SWIFT_MODULE_RESOURCE_BUNDLE_AVAILABLE")
        )
    }

    @Test
    func mapWhenConditionAlreadyPresentInStringDoesNotDuplicateIt() async throws {
        // Given
        let target = Target.test(
            product: .staticFramework,
            settings: Settings(
                base: ["SWIFT_ACTIVE_COMPILATION_CONDITIONS": .string("SWIFT_MODULE_RESOURCE_BUNDLE_AVAILABLE CUSTOM")],
                configurations: [:]
            ),
            sources: ["/Absolute/File.swift"],
            resources: .init([.file(path: "/image.png")])
        )
        let project = Project.test(targets: [target])
        given(buildableFolderChecker).containsResources(.value([])).willReturn(false)
        given(buildableFolderChecker).containsSources(.value([])).willReturn(false)

        // When
        let (gotProject, _) = try await subject.map(project: project)

        // Then
        let gotTarget = try #require(gotProject.targets.values.sorted().last)
        #expect(
            gotTarget.settings?.base["SWIFT_ACTIVE_COMPILATION_CONDITIONS"] ==
                .string("SWIFT_MODULE_RESOURCE_BUNDLE_AVAILABLE CUSTOM")
        )
    }

    @Test
    func mapWhenDynamicFrameworkHasResourcesDoesNotSetModuleResourceBundleAvailableCondition() async throws {
        // Given
        let target = Target.test(
            product: .framework,
            sources: ["/Absolute/File.swift"],
            resources: .init([.file(path: "/image.png")])
        )
        let project = Project.test(targets: [target])
        given(buildableFolderChecker).containsResources(.value([])).willReturn(false)
        given(buildableFolderChecker).containsSources(.value([])).willReturn(false)

        // When
        let (gotProject, _) = try await subject.map(project: project)

        // Then
        let gotTarget = try #require(gotProject.targets.values.first(where: { $0.name == target.name }))
        #expect(gotTarget.settings?.base["SWIFT_ACTIVE_COMPILATION_CONDITIONS"] == nil)
    }

    @Test
    func mapWhenObjcOnlyStaticTargetHasResourcesDoesNotSetModuleResourceBundleAvailableCondition() async throws {
        // Given
        let target = Target.test(
            product: .staticFramework,
            sources: ["/Absolute/File.m"],
            resources: .init([.file(path: "/image.png")])
        )
        let project = Project.test(targets: [target])
        given(buildableFolderChecker).containsResources(.value([])).willReturn(false)
        given(buildableFolderChecker).containsSources(.value([])).willReturn(false)

        // When
        let (gotProject, _) = try await subject.map(project: project)

        // Then
        let gotTarget = try #require(gotProject.targets.values.first(where: { $0.name == target.name }))
        #expect(gotTarget.settings?.base["SWIFT_ACTIVE_COMPILATION_CONDITIONS"] == nil)
    }

    // MARK: - Helpers

    private func verifySideEffects(
        _ gotSideEffects: [SideEffectDescriptor],
        for target: Target,
        in project: Project,
        bundleName: String,
        additionalFileExpectations: ((FileDescriptor) -> Void)? = nil
    ) throws {
        #expect(gotSideEffects.count == 1)
        let sideEffect = try #require(gotSideEffects.first)
        guard case let SideEffectDescriptor.file(file) = sideEffect else {
            Issue.record("Expected file descriptor")
            return
        }
        let expectedPath = project.path
            .appending(component: Constants.DerivedDirectory.name)
            .appending(component: Constants.DerivedDirectory.sources)
            .appending(component: "TuistBundle+\(target.name.camelized.uppercasingFirst).swift")
        let expectedContents = BundleAccessorTemplate.swiftAccessorContents(
            target: target,
            bundleName: bundleName,
            project: project
        )
        #expect(file.path == expectedPath)
        #expect(file.contents == expectedContents.data(using: .utf8))
        if let additionalFileExpectations {
            additionalFileExpectations(file)
        }
    }

    private func verifyObjcResourceAccessorGeneration(
        for target: Target,
        gotTarget: Target,
        gotSideEffects: [SideEffectDescriptor]
    ) {
        #expect(gotTarget.settings?.base["GENERATE_RESOURCE_ACCESSORS"] == .string("YES"))
        #expect(gotTarget.settings?.base["GCC_PREFIX_HEADER"] == nil)
        #expect(gotTarget.sources.count == target.sources.count)
        #expect(gotSideEffects.isEmpty)
    }
}
