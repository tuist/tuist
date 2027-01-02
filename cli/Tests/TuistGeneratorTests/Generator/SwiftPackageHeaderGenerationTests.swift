import FileSystem
import FileSystemTesting
import Foundation
import Mockable
import Path
import TestCoverageAttribution
import Testing
import struct TSCUtility.Version
import TuistCore
import TuistSupport
import XcodeGraph
import XcodeProj
@testable import TuistGenerator
@testable import TuistTesting

@Suite(.coverageAttribution)
struct SwiftPackageHeaderGenerationTests {
    @Test(arguments: [1, 10000]) func headerCountDoesNotIncreaseBuildGraph(count: Int) throws {
        let root: AbsolutePath = "/Package"
        let headers = Headers(
            public: (0 ..< count).map { root.appending(components: "include", "vendor", "Header\($0).hpp") },
            private: [], project: [],
            sourceLayout: .init(
                root: root, publicHeaders: root.appending(component: "include"),
                moduleMap: root.appending(components: "include", "module.modulemap"),
                moduleName: "CLib", usesDirectoryModuleMap: false
            )
        )
        let target = Target.test(name: "CLib", headers: headers)
        let project = Project.test(path: root, targets: [target])
        let files = ProjectFileElements()
        let elements = try files.targetFiles(target: target, project: project)
        #expect(elements.contains(.folder(path: root, group: target.filesGroup)))
        #expect(!elements.contains { headers.public.contains($0.path) })
        let pbx = PBXProj()
        let nativeTarget = PBXNativeTarget(name: "CLib")
        try BuildPhaseGenerator().generateHeadersBuildPhase(
            headers: headers, buildableFolders: [], pbxTarget: nativeTarget,
            fileElements: files, pbxproj: pbx
        )
        #expect(nativeTarget.buildPhases.isEmpty)
        #expect(pbx.buildFiles.isEmpty)
    }

    @Test func directoryNamespacesDoNotChangeCustomModuleMaps() throws {
        let root: AbsolutePath = "/Package"
        func target(_ name: String, directory: Bool) -> Target {
            .test(name: name, headers: .test(
                public: [
                    root.appending(components: "include", name, "Nested.h"),
                    root.appending(components: "include", "Flat.h"),
                ],
                sourceLayout: .init(
                    root: root, publicHeaders: root.appending(component: "include"),
                    moduleMap: root.appending(component: "module.modulemap"),
                    moduleName: name, usesDirectoryModuleMap: directory
                )
            ))
        }
        let project = Project.test(
            path: root,
            targets: [target("Directory", directory: true), target("Custom", directory: false)]
        )
        let graph = Graph.test(projects: [root: project])
        let (mapped, effects) = SwiftPackageHeaderNamespaceMapper().map(graph: graph)
        #expect(effects.count == 1)
        #expect(mapped.projects[root]?.targets["Directory"]?.settings?.base["HEADER_SEARCH_PATHS"] != nil)
        #expect(mapped.projects[root]?.targets["Custom"]?.settings == project.targets["Custom"]?.settings)
    }

    @Test func sourceFilesRemainBuildableWithoutDuplicatingNavigatorGroups() throws {
        let root: AbsolutePath = "/Package/Sources/CLib"
        let source = root.appending(component: "CLib.c")
        let target = Target.test(name: "CLib", sources: [.init(path: source)], headers: .test(sourceLayout: .init(
            root: root, publicHeaders: root.appending(component: "include"),
            moduleMap: root.appending(components: "include", "module.modulemap"),
            moduleName: "CLib", usesDirectoryModuleMap: false
        )))
        let project = Project.test(
            path: "/Package",
            sourceRootPath: "/Package",
            xcodeProjPath: "/Derived/CLib/CLib.xcodeproj",
            targets: [target]
        )
        let files = ProjectFileElements()
        let pbx = PBXProj()
        let groups = ProjectGroups.generate(project: project, pbxproj: pbx)
        try files.generate(
            files: Array(files.targetFiles(target: target, project: project)),
            groups: groups,
            pbxproj: pbx,
            sourceRootPath: project.sourceRootPath
        )
        let reference = try #require(files.elements[source] as? PBXFileReference)
        #expect(reference.sourceTree == .sourceRoot)
        #expect(reference.path == "../../Package/Sources/CLib/CLib.c")
        #expect(!pbx.groups.contains { $0.children.contains(reference) })
        #expect(!pbx.groups.contains { $0.path == "CLib" })
        #expect(files.folderReferences[root] != nil)
    }

    /// Like SwiftPM's PIF builder, a model shares one navigator element between the module (code generation) and its
    /// resource bundle, so it needs its version group even when it lives inside the header tree.
    @Test func coreDataModelsInsideHeaderTreesKeepTheirVersionGroup() throws {
        let root: AbsolutePath = "/Package/Sources/CLib"
        let model = root.appending(components: "Resources", "Example.xcdatamodeld")
        let version = model.appending(component: "Example.xcdatamodel")
        let target = Target.test(
            name: "CLib",
            coreDataModels: [CoreDataModel(path: model, versions: [version], currentVersion: "Example")],
            headers: .test(sourceLayout: .init(
                root: root, publicHeaders: root.appending(component: "include"),
                moduleMap: root.appending(components: "include", "module.modulemap"),
                moduleName: "CLib", usesDirectoryModuleMap: false
            ))
        )
        let project = Project.test(
            path: "/Package",
            sourceRootPath: "/Package",
            xcodeProjPath: "/Derived/CLib/CLib.xcodeproj",
            targets: [target]
        )
        let files = ProjectFileElements()
        let pbx = PBXProj()
        let groups = ProjectGroups.generate(project: project, pbxproj: pbx)
        try files.generateProjectFiles(
            project: project,
            graphTraverser: GraphTraverser(graph: .test(projects: [project.path: project])),
            groups: groups,
            pbxproj: pbx
        )

        let versionGroup = try #require(files.group(path: model) as? XCVersionGroup)
        let versionReference = try #require(files.file(path: version))
        #expect(versionGroup.children == [versionReference])
    }

    @Test(
        .withMockedSwiftVersionProvider,
        .withMockedXcodeController,
        .inTemporaryDirectory,
        arguments: ProjectFormat.allCases
    ) func writtenProjectsKeepCompileOnlySourcesInSourcesPhase(format: ProjectFormat) async throws {
        let temporaryPath = try #require(FileSystem.temporaryTestDirectory)
        given(try #require(SwiftVersionProvider.mocked)).swiftVersion().willReturn("6.0")
        given(try #require(XcodeController.mocked)).selectedVersion().willReturn(Version(27, 2, 0))
        let root = temporaryPath.appending(components: "Package", "Sources", "CLib")
        let source = root.appending(component: "PlatformMutex.c")
        let target = Target.test(name: "CLib", product: .staticLibrary, sources: [.init(path: source)], headers: .test(
            sourceLayout: .init(
                root: root, publicHeaders: root.appending(component: "include"),
                moduleMap: root.appending(components: "include", "module.modulemap"),
                moduleName: "CLib", usesDirectoryModuleMap: false
            )
        ))
        let project = Project.test(
            path: temporaryPath.appending(component: "Package"),
            sourceRootPath: temporaryPath.appending(component: "Package"),
            xcodeProjPath: temporaryPath.appending(components: "Derived", "CLib.xcodeproj"),
            name: "CLib",
            targets: [target]
        )
        let graph = Graph.test(projects: [project.path: project])
        let descriptor = try await ProjectDescriptorGenerator().generate(
            project: project,
            graphTraverser: GraphTraverser(graph: graph)
        )
        descriptor.xcodeProj.projectFormat = format

        try await XcodeProjWriter().write(project: descriptor)

        let written = try XcodeProj(pathString: project.xcodeProjPath.pathString)
        let writtenTarget = try #require(written.pbxproj.nativeTargets.first { $0.name == "CLib" })
        let sources = try #require(try writtenTarget.sourcesBuildPhase()?.files)
        let sourcePaths = try sources.compactMap {
            try $0.file?.fullPath(sourceRoot: project.xcodeProjPath.parentDirectory.pathString)
        }
        #expect(try sourcePaths.map { try AbsolutePath(validating: $0) } == [source])
    }

    /// Xcode resolves a referenced folder that directly contains `Package.swift` as a local package, along with its
    /// dependencies. A target declared with `path: "."` has its package directory as root, so the root's contents are
    /// referenced instead, still keeping its sources compile-only and its header tree out of build planning.
    @Test(.inTemporaryDirectory) func packageRootIsNotReferencedAsAFolder() throws {
        let root = try #require(FileSystem.temporaryTestDirectory)
        let classes = root.appending(component: "Classes")
        let source = classes.appending(component: "CLib.m")
        let rootSource = root.appending(component: "Root.c")
        let readme = root.appending(component: "README.md")
        let nestedPackage = root.appending(component: "Example")
        let nestedSources = nestedPackage.appending(component: "Sources")
        let hidden = root.appending(component: ".git")
        let wrapper = root.appending(component: "_Pods.xcodeproj")
        for directory in [classes, nestedSources, hidden, wrapper] {
            try FileManager.default.createDirectory(at: directory.url, withIntermediateDirectories: true)
        }
        for file in [
            root.appending(component: "Package.swift"), root.appending(component: "Package@swift-5.9.swift"),
            nestedPackage.appending(component: "Package.swift"), source, classes.appending(component: "CLib.h"),
            rootSource, readme,
        ] {
            try "".write(to: file.url, atomically: true, encoding: .utf8)
        }
        let target = Target.test(
            name: "CLib",
            sources: [.init(path: source), .init(path: rootSource)],
            headers: .test(sourceLayout: .init(
                root: root, publicHeaders: classes, moduleMap: classes.appending(component: "module.modulemap"),
                moduleName: "CLib", usesDirectoryModuleMap: false
            ))
        )
        let project = Project.test(
            path: root,
            sourceRootPath: root,
            xcodeProjPath: "/Derived/CLib/CLib.xcodeproj",
            targets: [target]
        )
        let files = ProjectFileElements()
        let elements = try files.targetFiles(target: target, project: project)
        #expect(elements == [
            .folder(path: classes, group: target.filesGroup),
            .folder(path: nestedSources, group: target.filesGroup),
            .buildFile(path: source, group: target.filesGroup, sourceRoot: "/Derived/CLib"),
            .file(path: rootSource, group: target.filesGroup),
            .file(path: readme, group: target.filesGroup),
        ])

        let pbx = PBXProj()
        let groups = ProjectGroups.generate(project: project, pbxproj: pbx)
        try files.generate(files: Array(elements), groups: groups, pbxproj: pbx, sourceRootPath: project.sourceRootPath)
        #expect(Set(files.folderReferences.keys) == [classes, nestedSources])
        let reference = try #require(files.elements[source] as? PBXFileReference)
        #expect(reference.sourceTree == .sourceRoot)
        #expect(!pbx.groups.contains { $0.children.contains(reference) })
    }

    @Test func compileOnlyReferencesHaveStableIDs() throws {
        func generate() throws -> Data {
            let main = PBXGroup(children: [])
            let configurations = XCConfigurationList()
            let project = PBXProject(
                name: "CLib", buildConfigurationList: configurations,
                compatibilityVersion: nil, preferredProjectObjectVersion: nil,
                minimizedProjectReferenceProxies: nil, mainGroup: main
            )
            let pbx = PBXProj(rootObject: project, objects: [main, configurations, project])
            let reference = PBXFileReference(sourceTree: .sourceRoot, path: "../../Sources/CLib.c")
            pbx.add(object: reference)
            let path: AbsolutePath = "/Sources/CLib.c"
            let files = ProjectFileElements([path: reference])
            try files.finalizeBuildFileReferences(in: pbx, mainGroup: main)
            #expect(!reference.uuid.hasPrefix("TEMP_"))
            #expect(main.children.isEmpty)
            return try #require(try pbx.dataRepresentation(outputSettings: PBXOutputSettings()))
        }
        #expect(try generate() == generate())
    }

    /// An edge keeps the linking status its dependent declared, but importing a module needs the module maps of the
    /// package targets it imports whatever that status is.
    @Test(arguments: [LinkingStatus.required, .optional, .none])
    func packageModuleMapsReachTransitiveDependentsWhateverTheLinkingStatus(status: LinkingStatus) throws {
        let root: AbsolutePath = "/Package"
        let include = root.appending(component: "include")
        let package = Target.test(name: "CLib", headers: .test(sourceLayout: .init(
            root: root, publicHeaders: include, moduleMap: include.appending(component: "module.modulemap"),
            moduleName: "CLib", usesDirectoryModuleMap: false
        )))
        let project = Project.test(
            path: root,
            xcodeProjPath: root.appending(components: "Derived", "Package.xcodeproj"),
            targets: [
                package, .test(name: "Feature"), .test(name: "FeatureConsumer"), .test(name: "App"),
                .test(name: "DirectConsumer"), .test(name: "Unrelated"),
            ]
        )
        let graph = Graph.test(
            path: root,
            projects: [root: project],
            dependencies: [
                .target(name: "App", path: root): [.target(name: "FeatureConsumer", path: root, status: status)],
                .target(name: "FeatureConsumer", path: root): [.target(name: "Feature", path: root, status: status)],
                .target(name: "Feature", path: root): [.target(name: "CLib", path: root)],
                .target(name: "DirectConsumer", path: root): [.target(name: "CLib", path: root, status: status)],
                .target(name: "CLib", path: root): [],
                .target(name: "Unrelated", path: root): [],
            ]
        )

        let (mapped, _, _) = try SwiftPackageSourceHeadersMapper().map(graph: graph, environment: MapperEnvironment())

        let targets = try #require(mapped.projects[root]?.targets)
        let moduleMapFlag = "-fmodule-map-file=\"$(PROJECT_DIR)/../include/module.modulemap\""
        for name in ["Feature", "FeatureConsumer", "App", "DirectConsumer"] {
            let settings = targets[name]?.settings?.base
            #expect(settings?["OTHER_SWIFT_FLAGS"] == .array(["$(inherited)", "-Xcc", moduleMapFlag]), "\(name)")
            #expect(settings?["OTHER_CFLAGS"] == .array(["$(inherited)", moduleMapFlag]), "\(name)")
            #expect(
                settings?["HEADER_SEARCH_PATHS"] == .array(["$(inherited)", "\"$(PROJECT_DIR)/../include\""]),
                "\(name)"
            )
        }
        #expect(targets["Unrelated"]?.settings == project.targets["Unrelated"]?.settings)
    }

    @Test func packageModuleMapsAreBoundAfterBinaryReplacement() throws {
        let root: AbsolutePath = "/Package"
        let include = root.appending(component: "include")
        let moduleMap = include.appending(component: "module.modulemap")
        let package = Target.test(name: "CLib", settings: .test(base: [
            "MODULEMAP_FILE": .string(moduleMap.pathString),
            "HEADER_SEARCH_PATHS": .array([include.pathString]),
        ]), headers: .test(sourceLayout: .init(
            root: root, publicHeaders: include, moduleMap: moduleMap, moduleName: "CLib", usesDirectoryModuleMap: false
        )))
        let consumer = Target.test(name: "Consumer", settings: .test(
            baseDebug: ["OTHER_SWIFT_FLAGS": ["-D", "BASE_DEBUG"]],
            configurations: [
                .debug: .init(settings: ["OTHER_CFLAGS": "-DDEBUG"]),
                .release: .init(settings: ["OTHER_CFLAGS": ["$(inherited)", "-DRELEASE"]]),
            ]
        ))
        let origin = GraphDependency.target(name: "Consumer", path: root)
        let dependency = GraphDependency.target(name: "CLib", path: root)
        let graph = Graph.test(
            path: root,
            projects: [root: .test(
                path: root, xcodeProjPath: root.appending(components: "Derived", "Package.xcodeproj"), targets: [
                    package,
                    consumer,
                ]
            )],
            dependencies: [origin: [dependency]]
        )
        let (prepared, effects, _) = try ModuleMapMapper().map(graph: graph, environment: MapperEnvironment())
        #expect(prepared.projects[root]?.targets["Consumer"]?.settings?.base["OTHER_CFLAGS"] == nil)
        #expect(!effects.contains { if case .file = $0 { return true }; return false })
        let (source, _, _) = try SwiftPackageSourceHeadersMapper().map(graph: prepared, environment: MapperEnvironment())
        #expect(source.projects[root]?.targets["Consumer"]?.settings?.base["OTHER_CFLAGS"] == .array([
            "$(inherited)", "-fmodule-map-file=\"$(PROJECT_DIR)/../include/module.modulemap\"",
        ]))
        let settings = try #require(source.projects[root]?.targets["Consumer"]?.settings)
        #expect(settings.baseDebug["OTHER_SWIFT_FLAGS"] == .array([
            "-D", "BASE_DEBUG", "-Xcc", "-fmodule-map-file=\"$(PROJECT_DIR)/../include/module.modulemap\"",
        ]))
        #expect(settings.configurations[.debug]??.settings["OTHER_CFLAGS"] == .array([
            "-DDEBUG", "-fmodule-map-file=\"$(PROJECT_DIR)/../include/module.modulemap\"",
        ]))
        #expect(settings.configurations[.release]??.settings["OTHER_CFLAGS"] == .array(["$(inherited)", "-DRELEASE"]))
        var cached = prepared
        cached.projects[root]?.targets["CLib"] = nil
        cached.dependencies[origin] = [.testXCFramework(path: root.appending(component: "CLib.xcframework"))]
        let (binary, _, _) = try SwiftPackageSourceHeadersMapper().map(graph: cached, environment: MapperEnvironment())
        #expect(binary.projects[root]?.targets["Consumer"]?.settings?.base["OTHER_CFLAGS"] == nil)
        #expect(binary.projects[root]?.targets["Consumer"]?.settings?.base["HEADER_SEARCH_PATHS"] == nil)
    }

    @Test(arguments: ["/Checkout", "/Users/ci/Other Checkout"] as [AbsolutePath])
    func headerSearchPathsWithSpacesDoNotDependOnTheCheckoutPath(checkout: AbsolutePath) throws {
        #expect(try consumerHeaderSearchPaths(
            checkout: checkout,
            packageSearchPaths: ["$(SRCROOT)/Sources/Kits", "\"$(SRCROOT)/Sources/Data Model\""]
        ) == .array([
            "$(inherited)",
            "\"$(PROJECT_DIR)/../../Package/Sources/Data Model\"",
            "\"$(PROJECT_DIR)/../../Package/Sources/Kits\"",
        ]))
    }

    @Test func headerSearchPathsWithSeveralQuotedPathsAreKept() throws {
        #expect(try consumerHeaderSearchPaths(
            checkout: "/Checkout",
            packageSearchPaths: ["\"/SDK/First Headers\" \"/SDK/Second Headers\""]
        ) == .array(["$(inherited)", "\"/SDK/First Headers\" \"/SDK/Second Headers\""]))
    }

    private func consumerHeaderSearchPaths(
        checkout: AbsolutePath,
        packageSearchPaths: [String]
    ) throws -> SettingValue? {
        let root = checkout.appending(component: "Package")
        let include = root.appending(component: "include")
        let package = Target.test(
            name: "CLib",
            settings: .test(base: ["HEADER_SEARCH_PATHS": .array(packageSearchPaths)]),
            headers: .test(sourceLayout: .init(
                root: root, publicHeaders: include, moduleMap: include.appending(component: "module.modulemap"),
                moduleName: "CLib", usesDirectoryModuleMap: false
            ))
        )
        let consumer = Target.test(name: "Consumer")
        let graph = Graph.test(
            path: root,
            projects: [root: .test(
                path: root,
                xcodeProjPath: checkout.appending(components: "Derived", "CLib", "CLib.xcodeproj"),
                targets: [package, consumer]
            )],
            dependencies: [
                .target(name: "Consumer", path: root): [.target(name: "CLib", path: root)],
            ]
        )
        let (mapped, _, _) = try SwiftPackageSourceHeadersMapper().map(graph: graph, environment: MapperEnvironment())
        return mapped.projects[root]?.targets["Consumer"]?.settings?.base["HEADER_SEARCH_PATHS"]
    }
}
