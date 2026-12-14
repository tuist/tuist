import FileSystem
import FileSystemTesting
import Foundation
import Path
import TestCoverageAttribution
import Testing
import TuistCore
import TuistSupport
import XcodeGraph
import XcodeProj
@testable import TuistGenerator

@Suite(.coverageAttribution)
struct TargetGeneratorTests {
    var path: AbsolutePath!
    var subject: TargetGenerator!
    var pbxproj: PBXProj!
    var pbxProject: PBXProject!
    var fileElements: ProjectFileElements!

    init() {
        path = try! AbsolutePath(validating: "/test")
        pbxproj = PBXProj()
        pbxProject = createPbxProject(pbxproj: pbxproj)
        fileElements = ProjectFileElements([:])
        subject = TargetGenerator()
    }

    @Test func generateTarget_synchronizedGroups() async throws {
        // Given
        let buildableFolderPath = path.appending(component: "Sources")
        let target = Target.test(
            name: "MyFramework",
            product: .framework,
            scripts: [],
            buildableFolders: [
                BuildableFolder(path: buildableFolderPath, exceptions: BuildableFolderExceptions(exceptions: [
                    BuildableFolderException(
                        excluded: [path.appending(components: ["Sources", "Excluded.swift"])],
                        compilerFlags: [path.appending(components: ["Sources", "CompilerFlags.swift"]): "-print-stats"],
                        publicHeaders: [path.appending(components: ["Sources", "Headers", "Public.h"])],
                        privateHeaders: [path.appending(components: ["Sources", "Headers", "Private.h"])],
                        platformFilters: [
                            path.appending(components: ["Sources", "Resources", "ios_only.mp4"]):
                                .when([.ios])!,
                        ]
                    ),
                ]), resolvedFiles: [
                    BuildableFolderFile(path: path.appending(components: ["Sources", "Included.swift"]), compilerFlags: nil),
                    BuildableFolderFile(
                        path: path.appending(components: ["Sources", "CompilerFlags.swift"]),
                        compilerFlags: "-print-stats"
                    ),
                    BuildableFolderFile(path: path.appending(components: ["Sources", "Headers", "Public.h"]), compilerFlags: nil),
                    BuildableFolderFile(
                        path: path.appending(components: ["Sources", "Headers", "Private.h"]),
                        compilerFlags: nil
                    ),
                ]),
            ]
        )
        let project = Project.test(
            path: path,
            sourceRootPath: path,
            xcodeProjPath: path.appending(component: "Test.xcodeproj"),
            targets: [target]
        )
        let graph = Graph.test()
        let graphTraverser = GraphTraverser(graph: graph)
        let groups = ProjectGroups.generate(
            project: project,
            pbxproj: pbxproj
        )
        try fileElements.generateProjectFiles(
            project: project,
            graphTraverser: graphTraverser,
            groups: groups,
            pbxproj: pbxproj
        )

        // When
        let (generatedTarget, _) = try await subject.generateTarget(
            target: target,
            project: project,
            pbxproj: pbxproj,
            pbxProject: pbxProject,
            projectSettings: Settings.test(),
            fileElements: fileElements,
            path: path,
            graphTraverser: graphTraverser
        )

        // Then
        #expect(generatedTarget.fileSystemSynchronizedGroups?.count != 0)
        let group = try #require(generatedTarget.fileSystemSynchronizedGroups?.first)
        #expect(group.path == "Sources")
        #expect(group.exceptions?.count == 1)
        let exception = try #require(group.exceptions?.first as? PBXFileSystemSynchronizedBuildFileExceptionSet)
        #expect(exception.membershipExceptions == ["Excluded.swift"])
        #expect(exception.additionalCompilerFlagsByRelativePath == ["CompilerFlags.swift": "-print-stats"])
        #expect(exception.publicHeaders == ["Headers/Public.h"])
        #expect(exception.privateHeaders == ["Headers/Private.h"])
        #expect(exception.platformFiltersByRelativePath == ["Resources/ios_only.mp4": ["ios"]])
    }

    @Test func generateTarget_synchronizedGroups_excludesLocalizedFilesInVariantGroupForm() async throws {
        // Given: every locale of Localizable.strings is excluded; only one locale of Other.strings is.
        let folderPath = path.appending(component: "Sources")
        let target = Target.test(
            name: "Kit",
            product: .staticFramework,
            scripts: [],
            buildableFolders: [
                BuildableFolder(path: folderPath, exceptions: BuildableFolderExceptions(exceptions: [
                    BuildableFolderException(
                        excluded: [
                            folderPath.appending(components: ["en.lproj", "Localizable.strings"]),
                            folderPath.appending(components: ["ru.lproj", "Localizable.strings"]),
                            folderPath.appending(components: ["Sub", "en.lproj", "Localizable.strings"]),
                            folderPath.appending(components: ["Sub", "en.lproj", "Other.strings"]),
                        ],
                        compilerFlags: [:],
                        publicHeaders: [],
                        privateHeaders: []
                    ),
                ]), resolvedFiles: [
                    BuildableFolderFile(path: folderPath.appending(component: "Greeting.swift"), compilerFlags: nil),
                    BuildableFolderFile(
                        path: folderPath.appending(components: ["Sub", "ru.lproj", "Other.strings"]),
                        compilerFlags: nil
                    ),
                ]),
            ]
        )
        let project = Project.test(
            path: path,
            sourceRootPath: path,
            xcodeProjPath: path.appending(component: "Test.xcodeproj"),
            targets: [target]
        )
        let graphTraverser = GraphTraverser(graph: Graph.test())
        let groups = ProjectGroups.generate(project: project, pbxproj: pbxproj)
        try fileElements.generateProjectFiles(
            project: project,
            graphTraverser: graphTraverser,
            groups: groups,
            pbxproj: pbxproj
        )

        // When
        let (generatedTarget, _) = try await subject.generateTarget(
            target: target,
            project: project,
            pbxproj: pbxproj,
            pbxProject: pbxProject,
            projectSettings: Settings.test(),
            fileElements: fileElements,
            path: path,
            graphTraverser: graphTraverser
        )

        // Then: Xcode ignores per-locale paths for localized files, so fully excluded ones use the variant form.
        // A file with a locale still in the target keeps the per-locale path.
        let group = try #require(generatedTarget.fileSystemSynchronizedGroups?.first)
        let exception = try #require(group.exceptions?.first as? PBXFileSystemSynchronizedBuildFileExceptionSet)
        #expect(exception.membershipExceptions == [
            "/Localized: Localizable.strings",
            "/Localized: Sub/Localizable.strings",
            "Sub/en.lproj/Other.strings",
        ])
    }

    @Test func generateTarget_macro_usesHostBuildToolProductType() async throws {
        // Given
        let target = Target.test(name: "MacroImplementation", destinations: [.mac], product: .macro)
        let project = Project.test(
            path: path,
            sourceRootPath: path,
            xcodeProjPath: path.appending(component: "Test.xcodeproj"),
            targets: [target]
        )
        let graphTraverser = GraphTraverser(graph: .test())
        let groups = ProjectGroups.generate(project: project, pbxproj: pbxproj)
        try fileElements.generateProjectFiles(
            project: project,
            graphTraverser: graphTraverser,
            groups: groups,
            pbxproj: pbxproj
        )

        // When
        let (generatedTarget, _) = try await subject.generateTarget(
            target: target,
            project: project,
            pbxproj: pbxproj,
            pbxProject: pbxProject,
            projectSettings: .test(),
            fileElements: fileElements,
            path: path,
            graphTraverser: graphTraverser
        )

        // Then
        #expect(generatedTarget.productType == .hostBuildTool)
    }

    @Test func generateTarget_synchronizedGroups_mapsTargetHeadersIntoSynchronizedExceptions() async throws {
        // Given
        let buildableFolderPath = path.appending(component: "Sources")
        let publicHeaderPath = path.appending(components: ["Sources", "Headers", "Public.h"])
        let privateHeaderPath = path.appending(components: ["Sources", "Headers", "Private.h"])
        let projectHeaderPath = path.appending(components: ["Sources", "Headers", "Project.h"])
        let target = Target.test(
            name: "MyFramework",
            product: .framework,
            headers: Headers(
                public: [publicHeaderPath],
                private: [privateHeaderPath],
                project: [projectHeaderPath]
            ),
            scripts: [],
            buildableFolders: [
                BuildableFolder(path: buildableFolderPath, exceptions: BuildableFolderExceptions(exceptions: []), resolvedFiles: [
                    BuildableFolderFile(path: path.appending(components: ["Sources", "Included.swift"]), compilerFlags: nil),
                    BuildableFolderFile(path: publicHeaderPath, compilerFlags: nil),
                    BuildableFolderFile(path: privateHeaderPath, compilerFlags: nil),
                    BuildableFolderFile(path: projectHeaderPath, compilerFlags: nil),
                ]),
            ]
        )
        let project = Project.test(
            path: path,
            sourceRootPath: path,
            xcodeProjPath: path.appending(component: "Test.xcodeproj"),
            targets: [target]
        )
        let graph = Graph.test()
        let graphTraverser = GraphTraverser(graph: graph)
        let groups = ProjectGroups.generate(
            project: project,
            pbxproj: pbxproj
        )
        try fileElements.generateProjectFiles(
            project: project,
            graphTraverser: graphTraverser,
            groups: groups,
            pbxproj: pbxproj
        )

        // When
        let (generatedTarget, _) = try await subject.generateTarget(
            target: target,
            project: project,
            pbxproj: pbxproj,
            pbxProject: pbxProject,
            projectSettings: Settings.test(),
            fileElements: fileElements,
            path: path,
            graphTraverser: graphTraverser
        )

        // Then
        let group = try #require(generatedTarget.fileSystemSynchronizedGroups?.first)
        #expect(group.exceptions?.count == 1)
        let exception = try #require(group.exceptions?.first as? PBXFileSystemSynchronizedBuildFileExceptionSet)
        #expect(exception.membershipExceptions == nil || exception.membershipExceptions == [])
        #expect(exception.publicHeaders == ["Headers/Public.h"])
        #expect(exception.privateHeaders == ["Headers/Private.h"])
    }

    @Test(.inTemporaryDirectory) func generateTarget_synchronizedGroups_withExcludedFolders() async throws {
        // Given
        let temporaryPath = try #require(FileSystem.temporaryTestDirectory)
        let sourcesPath = temporaryPath.appending(component: "Sources")
        let excludedFolderPath = sourcesPath.appending(component: "ExcludedFolder")
        try await FileSystem().makeDirectory(at: excludedFolderPath)

        let target = Target.test(
            name: "MyFramework",
            product: .framework,
            scripts: [],
            buildableFolders: [
                BuildableFolder(path: sourcesPath, exceptions: BuildableFolderExceptions(exceptions: [
                    BuildableFolderException(
                        excluded: [
                            excludedFolderPath,
                            sourcesPath.appending(component: "ExcludedFile.swift"),
                        ],
                        compilerFlags: [:],
                        publicHeaders: [],
                        privateHeaders: [],
                        platformFilters: [:]
                    ),
                ]), resolvedFiles: [
                    BuildableFolderFile(path: sourcesPath.appending(component: "Included.swift"), compilerFlags: nil),
                ]),
            ]
        )
        let project = Project.test(
            path: temporaryPath,
            sourceRootPath: temporaryPath,
            xcodeProjPath: temporaryPath.appending(component: "Test.xcodeproj"),
            targets: [target]
        )
        let graph = Graph.test()
        let graphTraverser = GraphTraverser(graph: graph)
        let pbxproj = PBXProj()
        let pbxProject = createPbxProject(pbxproj: pbxproj)
        let groups = ProjectGroups.generate(
            project: project,
            pbxproj: pbxproj
        )
        let fileElements = ProjectFileElements([:])
        try fileElements.generateProjectFiles(
            project: project,
            graphTraverser: graphTraverser,
            groups: groups,
            pbxproj: pbxproj
        )

        // When
        let (generatedTarget, _) = try await subject.generateTarget(
            target: target,
            project: project,
            pbxproj: pbxproj,
            pbxProject: pbxProject,
            projectSettings: Settings.test(),
            fileElements: fileElements,
            path: temporaryPath,
            graphTraverser: graphTraverser
        )

        // Then
        let group = try #require(generatedTarget.fileSystemSynchronizedGroups?.first)
        #expect(group.explicitFolders == ["ExcludedFolder"])
        let exception = try #require(group.exceptions?.first as? PBXFileSystemSynchronizedBuildFileExceptionSet)
        #expect(exception.membershipExceptions == ["ExcludedFolder", "ExcludedFile.swift"])
    }

    @Test func generateBuildableFolderForeignExceptions_addsMembershipForForeignTarget() async throws {
        // Given
        let buildableFolderPath = path.appending(component: "App")
        let sharedStub = buildableFolderPath.appending(component: "SharedStub.swift")
        let appTarget = Target.test(
            name: "App",
            product: .app,
            buildableFolders: [
                BuildableFolder(
                    path: buildableFolderPath,
                    exceptions: BuildableFolderExceptions(exceptions: [
                        BuildableFolderException(
                            excluded: [],
                            compilerFlags: [:],
                            publicHeaders: [],
                            privateHeaders: [],
                            platformFilters: [:],
                            target: "AppTests",
                            included: [sharedStub]
                        ),
                    ]),
                    resolvedFiles: []
                ),
            ]
        )
        let testsTarget = Target.test(name: "AppTests", product: .unitTests)
        let project = Project.test(
            path: path,
            sourceRootPath: path,
            xcodeProjPath: path.appending(component: "Test.xcodeproj"),
            targets: [appTarget, testsTarget]
        )
        let graph = Graph.test()
        let graphTraverser = GraphTraverser(graph: graph)
        let groups = ProjectGroups.generate(project: project, pbxproj: pbxproj)
        try fileElements.generateProjectFiles(
            project: project,
            graphTraverser: graphTraverser,
            groups: groups,
            pbxproj: pbxproj
        )
        let appPBXTarget = PBXNativeTarget(name: "App")
        let testsPBXTarget = PBXNativeTarget(name: "AppTests")
        pbxproj.add(object: appPBXTarget)
        pbxproj.add(object: testsPBXTarget)

        // When
        try subject.generateBuildableFolderForeignExceptions(
            targets: [appTarget, testsTarget],
            nativeTargets: ["App": appPBXTarget, "AppTests": testsPBXTarget],
            fileElements: fileElements,
            pbxproj: pbxproj
        )

        // Then: the foreign exception set lives on the App folder but targets AppTests, with no flat file reference.
        let group = try #require(fileElements.elements[buildableFolderPath] as? PBXFileSystemSynchronizedRootGroup)
        let exception = try #require(group.exceptions?.first as? PBXFileSystemSynchronizedBuildFileExceptionSet)
        #expect(exception.membershipExceptions == ["SharedStub.swift"])
        #expect(exception.target?.name == "AppTests")
        #expect(fileElements.file(path: sharedStub) == nil)
    }

    @Test func generateTarget_productName() async throws {
        // Given
        let target = Target.test(
            name: "MyFramework",
            product: .framework,
            scripts: [
                TargetScript(
                    name: "pre",
                    order: .pre,
                    script: .tool(path: "echo", args: ["pre1", "pre2"])
                ),
                TargetScript(
                    name: "post",
                    order: .post,
                    script: .tool(path: "echo", args: ["post1", "post2"]),
                    inputFileListPaths: ["/tmp/b"],
                    outputFileListPaths: ["/tmp/d"]
                ),
            ]
        )
        let project = Project.test(
            path: path,
            sourceRootPath: path,
            xcodeProjPath: path.appending(component: "Test.xcodeproj"),
            targets: [target]
        )
        let graph = Graph.test()
        let graphTraverser = GraphTraverser(graph: graph)
        let groups = ProjectGroups.generate(
            project: project,
            pbxproj: pbxproj
        )
        try fileElements.generateProjectFiles(
            project: project,
            graphTraverser: graphTraverser,
            groups: groups,
            pbxproj: pbxproj
        )

        // When
        let (generatedTarget, _) = try await subject.generateTarget(
            target: target,
            project: project,
            pbxproj: pbxproj,
            pbxProject: pbxProject,
            projectSettings: Settings.test(),
            fileElements: fileElements,
            path: path,
            graphTraverser: graphTraverser
        )

        // Then
        #expect(generatedTarget.productName == "MyFramework")
        #expect(generatedTarget.productNameWithExtension() == "MyFramework.framework")
        #expect(generatedTarget.productType == .framework)
        let preBuildPhase = try #require(generatedTarget.buildPhases.first(where: { $0.name() == "pre" }))
        let postBuildPhase = try #require(generatedTarget.buildPhases.first(where: { $0.name() == "post" }))

        #expect(preBuildPhase.inputFileListPaths == [])
        #expect(preBuildPhase.outputFileListPaths == [])

        #expect(postBuildPhase.inputFileListPaths == ["/tmp/b"])
        #expect(postBuildPhase.outputFileListPaths == ["/tmp/d"])
    }

    @Test func test_generateTargetDependencies() async throws {
        // Given
        let targetA = Target.test(
            name: "TargetA",
            destinations: [.mac, .iPhone]
        )
        let targetB = Target.test(
            name: "TargetB",
            destinations: [.mac, .iPhone]
        )
        let targetC = Target.test(name: "TargetC")
        let project: Project = .test(path: path, targets: [targetA, targetB, targetC])
        let nativeTargetA = createNativeTarget(for: targetA)
        let nativeTargetB = createNativeTarget(for: targetB)
        let nativeTargetC = createNativeTarget(for: targetC)
        let graph = Graph.test(
            projects: [path: project],
            dependencies: [
                .target(name: targetA.name, path: path): [
                    .target(name: targetB.name, path: path),
                    .target(name: targetC.name, path: path),
                ],
            ],
            dependencyConditions: [
                GraphEdge(
                    from: .target(name: targetA.name, path: path),
                    to: .target(name: targetC.name, path: path)
                ):
                    .when([.ios])!,
            ]
        )
        let graphTraverser = GraphTraverser(graph: graph)

        // When
        try subject.generateTargetDependencies(
            path: path,
            targets: [targetA, targetB, targetC],
            nativeTargets: [
                "TargetA": nativeTargetA,
                "TargetB": nativeTargetB,
                "TargetC": nativeTargetC,
            ],
            graphTraverser: graphTraverser
        )

        // Then
        let expected: [PBXTargetDependency] = [
            PBXTargetDependency(name: "TargetB"),
            PBXTargetDependency(name: "TargetC", platformFilter: "ios"),
        ]

        for (index, dependency) in nativeTargetA.dependencies.enumerated() {
            #expect(dependency.name == expected[index].name)
            #expect(dependency.platformFilter == expected[index].platformFilter)
            #expect(dependency.platformFilters == expected[index].platformFilters)
        }
    }

    @Test func generateTarget_actions() async throws {
        // Given
        let graph = Graph.test()
        let graphTraverser = GraphTraverser(graph: graph)
        let target = Target.test(
            sources: [],
            resources: .init([]),
            scripts: [
                TargetScript(
                    name: "post",
                    order: .post,
                    script: .scriptPath(path: path.appending(component: "script.sh"), args: ["arg"])
                ),
                TargetScript(
                    name: "pre",
                    order: .pre,
                    script: .scriptPath(path: path.appending(component: "script.sh"), args: ["arg"])
                ),
            ]
        )
        let project = Project.test(
            path: path,
            sourceRootPath: path,
            xcodeProjPath: path.appending(component: "Project.xcodeproj"),
            targets: [target]
        )
        let groups = ProjectGroups.generate(
            project: project,
            pbxproj: pbxproj
        )
        try fileElements.generateProjectFiles(
            project: project,
            graphTraverser: graphTraverser,
            groups: groups,
            pbxproj: pbxproj
        )

        // When
        let (pbxTarget, _) = try await subject.generateTarget(
            target: target,
            project: project,
            pbxproj: pbxproj,
            pbxProject: pbxProject,
            projectSettings: Settings.test(),
            fileElements: fileElements,
            path: path,
            graphTraverser: graphTraverser
        )

        // Then
        let preBuildPhase = pbxTarget.buildPhases.first as? PBXShellScriptBuildPhase
        #expect(preBuildPhase?.name == "pre")
        #expect(preBuildPhase?.shellPath == "/bin/sh")
        #expect(preBuildPhase?.shellScript == "\"$SRCROOT\"/script.sh arg")

        let postBuildPhase = pbxTarget.buildPhases.last as? PBXShellScriptBuildPhase
        #expect(postBuildPhase?.name == "post")
        #expect(postBuildPhase?.shellPath == "/bin/sh")
        #expect(postBuildPhase?.shellScript == "\"$SRCROOT\"/script.sh arg")
    }

    @Test func generateTarget_whenAggregateTarget_generatesOnlyScriptPhases() async throws {
        // Given
        let outputPath = path.appending(component: "SharedKMP.xcframework")
        let target = Target.test(
            name: "SharedKMP",
            product: .framework,
            sources: [],
            resources: .init([]),
            scripts: [
                TargetScript(
                    name: "Foreign Build: SharedKMP",
                    order: .pre,
                    script: .embedded("gradle build")
                ),
                TargetScript(
                    name: "post",
                    order: .post,
                    script: .embedded("echo post")
                ),
            ],
            foreignBuild: ForeignBuild(
                script: "gradle build",
                inputs: [],
                output: .xcframework(path: outputPath, linking: .dynamic)
            )
        )
        let project = Project.test(
            path: path,
            sourceRootPath: path,
            xcodeProjPath: path.appending(component: "Project.xcodeproj"),
            targets: [target]
        )
        let graph = Graph.test(path: project.path, projects: [project.path: project])
        let graphTraverser = GraphTraverser(graph: graph)
        let groups = ProjectGroups.generate(
            project: project,
            pbxproj: pbxproj
        )
        try fileElements.generateProjectFiles(
            project: project,
            graphTraverser: graphTraverser,
            groups: groups,
            pbxproj: pbxproj
        )

        // When
        let (pbxTarget, _) = try await subject.generateTarget(
            target: target,
            project: project,
            pbxproj: pbxproj,
            pbxProject: pbxProject,
            projectSettings: project.settings,
            fileElements: fileElements,
            path: path,
            graphTraverser: graphTraverser
        )

        // Then
        #expect(pbxTarget is PBXAggregateTarget)
        #expect(pbxTarget.buildPhases.count == 2)
        #expect(pbxTarget.buildPhases.compactMap { $0 as? PBXShellScriptBuildPhase }.count == 2)
        #expect(pbxTarget.buildPhases.map { $0.name() } == ["Foreign Build: SharedKMP", "post"])
    }

    // MARK: - Helpers

    private func createNativeTarget(for target: Target) -> PBXNativeTarget {
        let nativeTarget = PBXNativeTarget(name: target.name)
        pbxproj.add(object: nativeTarget)
        return nativeTarget
    }

    private func createPbxProject(pbxproj: PBXProj) -> PBXProject {
        let configList = XCConfigurationList(buildConfigurations: [])
        pbxproj.add(object: configList)
        let mainGroup = PBXGroup()
        pbxproj.add(object: mainGroup)
        let pbxProject = PBXProject(
            name: "Project",
            buildConfigurationList: configList,
            compatibilityVersion: "0",
            preferredProjectObjectVersion: nil,
            minimizedProjectReferenceProxies: nil,
            mainGroup: mainGroup
        )
        pbxproj.add(object: pbxProject)
        return pbxProject
    }
}
