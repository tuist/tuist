import Foundation
import Mockable
import Path
import TestCoverageAttribution
import Testing
import TuistCore
import TuistTesting
import XcodeGraph
import XcodeProj
import XCTest
@testable import TuistGenerator

final class LinkGeneratorPathTests: TuistUnitTestCase {
    func test_xcodeValue() throws {
        let path = try AbsolutePath(validating: "/my-path")
        XCTAssertEqual(LinkGeneratorPath.absolutePath(path).xcodeValue(sourceRootPath: .root), "$(SRCROOT)/my-path")
        XCTAssertEqual(
            LinkGeneratorPath.string("$(DEVELOPER_FRAMEWORKS_DIR)").xcodeValue(sourceRootPath: .root),
            "$(DEVELOPER_FRAMEWORKS_DIR)"
        )
    }
}

@Suite(.coverageAttribution)
struct LinkGeneratorUnlinkedDependencyTests {
    @Test func embedsButDoesNotLinkAFrameworkDependedOnWithNoneStatus() throws {
        // Given: an app that depends on a package's framework target with `.none`, which is what
        // `.external(name: "MCP", status: .none)` maps to
        let subject = LinkGenerator(embedScriptGenerator: MockEmbedScriptGenerator())
        let app = Target.test(name: "App", product: .app)
        let appProject = Project.test(path: "/App", targets: [app], type: .local)
        let packageProject = Project.test(
            path: "/Packages/MCP",
            targets: [.test(name: "MCP", product: .framework)],
            type: .external(hash: nil)
        )
        let graph = Graph.test(
            projects: [appProject.path: appProject, packageProject.path: packageProject],
            dependencies: [
                .target(name: "App", path: appProject.path): [
                    .target(name: "MCP", path: packageProject.path, status: .none),
                ],
            ]
        )
        let graphTraverser = GraphTraverser(graph: graph)
        let pbxproj = PBXProj()
        let pbxTarget = PBXNativeTarget(name: "App")
        let fileElements = ProjectFileElements()
        let mcpFile = PBXFileReference()
        pbxproj.add(object: mcpFile)
        fileElements.products["MCP"] = mcpFile

        // When
        try subject.generateEmbedPhase(
            target: app,
            pbxTarget: pbxTarget,
            pbxproj: pbxproj,
            fileElements: fileElements,
            sourceRootPath: appProject.path,
            path: appProject.path,
            graphTraverser: graphTraverser
        )
        try subject.generateLinkingPhase(
            target: app,
            pbxTarget: pbxTarget,
            pbxproj: pbxproj,
            fileElements: fileElements,
            path: appProject.path,
            graphTraverser: graphTraverser
        )

        // Then
        let embedBuildPhase = try #require(pbxTarget.embedFrameworksBuildPhases().first)
        #expect(embedBuildPhase.files?.map(\.file) == [mcpFile])
        let linkBuildPhase = try #require(try pbxTarget.frameworksBuildPhase())
        #expect((linkBuildPhase.files ?? []).isEmpty)
    }
}

@Suite(.coverageAttribution)
struct LinkGeneratorPackageTests {
    @Test func generatePackagesAddsRuntimePackageFromStaticTargetChainAsBuildOnlyDependency() throws {
        // Given
        let subject = LinkGenerator(embedScriptGenerator: MockEmbedScriptGenerator())
        let target = Target.test(
            name: "Test",
            destinations: [.iPhone, .mac],
            product: .staticFramework,
            dependencies: [
                .target(name: "FeatureCore"),
            ]
        )
        let pbxproj = PBXProj()
        let pbxTarget = PBXNativeTarget(name: target.name)
        pbxproj.add(object: pbxTarget)

        let buildConfiguration = XCBuildConfiguration(
            name: "Debug",
            buildSettings: ["EXCLUDED_SOURCE_FILE_NAMES": "Existing.o"]
        )
        let configurationList = XCConfigurationList(buildConfigurations: [buildConfiguration])
        pbxproj.add(object: buildConfiguration)
        pbxproj.add(object: configurationList)
        pbxTarget.buildConfigurationList = configurationList

        let frameworksBuildPhase = PBXFrameworksBuildPhase()
        pbxproj.add(object: frameworksBuildPhase)
        pbxTarget.buildPhases.append(frameworksBuildPhase)

        let graphTraverser = MockGraphTraversing()
        given(graphTraverser)
            .packageProductsLinkedThroughStaticTargets(path: .any, name: .any)
            .willReturn([.packageProduct(product: "OrderedCollections", condition: .when([.ios]))])

        // When
        try subject.generatePackages(
            target: target,
            pbxTarget: pbxTarget,
            pbxproj: pbxproj,
            path: "/path",
            graphTraverser: graphTraverser
        )

        // Then
        #expect(pbxTarget.packageProductDependencies?.map(\.productName) == ["OrderedCollections"])
        let resolvedFrameworksBuildPhase = try pbxTarget.frameworksBuildPhase()
        let generatedFrameworksBuildPhase = try #require(resolvedFrameworksBuildPhase)
        let files = try #require(generatedFrameworksBuildPhase.files)
        #expect(files.isEmpty)
        #expect(pbxTarget.dependencies.map(\.product?.productName) == ["OrderedCollections"])
        #expect(pbxTarget.dependencies.map(\.platformFilter) == ["ios"])
        #expect(
            buildConfiguration.buildSettings["EXCLUDED_SOURCE_FILE_NAMES"]
                == .array(["$(inherited)", "Existing.o", "$(BUILT_PRODUCTS_DIR)/*.o"])
        )
    }
}

final class LinkGeneratorTests: XCTestCase {
    var embedScriptGenerator: MockEmbedScriptGenerator!
    var subject: LinkGenerator!

    override func setUp() {
        super.setUp()
        embedScriptGenerator = MockEmbedScriptGenerator()
        subject = LinkGenerator(embedScriptGenerator: embedScriptGenerator)
    }

    override func tearDown() {
        subject = nil
        embedScriptGenerator = nil
        super.tearDown()
    }

    func test_linkGeneratorError_description() {
        XCTAssertEqual(
            LinkGeneratorError.missingProduct(name: "name").description,
            "Couldn't find a reference for the product name."
        )
        XCTAssertEqual(
            LinkGeneratorError.missingReference(path: try AbsolutePath(validating: "/")).description,
            "Couldn't find a reference for the file at path /."
        )
        XCTAssertEqual(
            LinkGeneratorError.missingConfigurationList(targetName: "target").description,
            "The target target doesn't have a configuration list."
        )
    }

    func test_linkGeneratorError_type() {
        XCTAssertEqual(LinkGeneratorError.missingProduct(name: "name").type, .bug)
        XCTAssertEqual(LinkGeneratorError.missingReference(path: try AbsolutePath(validating: "/")).type, .bug)
        XCTAssertEqual(LinkGeneratorError.missingConfigurationList(targetName: "target").type, .bug)
    }

    func test_generateEmbedPhase_embedsPackageProductsThroughTheirExistingProductReference() throws {
        // Given
        let pbxproj = PBXProj()
        let (pbxTarget, target) = createTargets(product: .app)
        let productReference = XCSwiftPackageProductDependency(productName: "Pkg")
        pbxproj.add(object: productReference)
        pbxproj.add(object: PBXBuildFile(product: productReference))
        let graphTraverser = MockGraphTraversing()
        given(graphTraverser)
            .embeddableFrameworks(path: .any, name: .any)
            .willReturn([.packageProduct(product: "Pkg", condition: nil)])

        // When
        try subject.generateEmbedPhase(
            target: target,
            pbxTarget: pbxTarget,
            pbxproj: pbxproj,
            fileElements: ProjectFileElements(),
            sourceRootPath: try AbsolutePath(validating: "/"),
            path: try AbsolutePath(validating: "/path/"),
            graphTraverser: graphTraverser
        )

        // Then
        let embedBuildPhase = try XCTUnwrap(pbxTarget.embedFrameworksBuildPhases().first)
        XCTAssertEqual(embedBuildPhase.files?.map(\.product), [productReference])
    }

    func test_generateEmbedPhase() throws {
        // Given
        var dependencies: Set<GraphDependencyReference> = []
        dependencies.insert(GraphDependencyReference.testFramework())
        dependencies.insert(GraphDependencyReference.product(
            target: "Test",
            productName: "Test.framework"
        ))
        let pbxproj = PBXProj()
        let (pbxTarget, target) = createTargets(product: .framework)
        let fileElements = ProjectFileElements()
        let wakaFile = PBXFileReference()
        pbxproj.add(object: wakaFile)
        fileElements.products["Test"] = wakaFile
        let sourceRootPath = try AbsolutePath(validating: "/")
        embedScriptGenerator.scriptStub = .success(EmbedScript(
            script: "script",
            inputPaths: [try RelativePath(validating: "frameworks/A.framework")],
            outputPaths: ["output/A.framework"]
        ))

        let path = try AbsolutePath(validating: "/path/")
        let graphTraverser = MockGraphTraversing()
        given(graphTraverser)
            .embeddableFrameworks(path: .any, name: .any)
            .willReturn(dependencies)

        // When
        try subject.generateEmbedPhase(
            target: target,
            pbxTarget: pbxTarget,
            pbxproj: pbxproj,
            fileElements: fileElements,
            sourceRootPath: sourceRootPath,
            path: path,
            graphTraverser: graphTraverser
        )

        // Then
        let scriptBuildPhase: PBXShellScriptBuildPhase? = pbxTarget.buildPhases.first as? PBXShellScriptBuildPhase
        XCTAssertEqual(scriptBuildPhase?.name, "Embed Precompiled Frameworks")
        XCTAssertEqual(scriptBuildPhase?.shellScript, "script")
        XCTAssertEqual(scriptBuildPhase?.inputPaths, ["$(SRCROOT)/frameworks/A.framework"])
        XCTAssertEqual(scriptBuildPhase?.outputPaths, ["output/A.framework"])

        let embedBuildPhase = try XCTUnwrap(pbxTarget.embedFrameworksBuildPhases().first)
        XCTAssertEqual(embedBuildPhase.name, "Embed Frameworks")
        XCTAssertEqual(embedBuildPhase.dstPath, "")
        XCTAssertEqual(embedBuildPhase.dstSubfolderSpec, .frameworks)
        XCTAssertEqual(embedBuildPhase.files?.map(\.file), [
            wakaFile,
        ])
        XCTAssertEqual(embedBuildPhase.files?.compactMap(\.settings), [
            ["ATTRIBUTES": ["CodeSignOnCopy", "RemoveHeadersOnCopy"]],
        ])
    }

    func test_generateEmbedPhaseWithNoEmbeddableFrameworks() throws {
        // Given
        var dependencies: Set<GraphDependencyReference> = []
        dependencies.insert(GraphDependencyReference.product(
            target: "Test",
            productName: "Test.framework"
        ))
        let pbxproj = PBXProj()
        let (pbxTarget, target) = createTargets(product: .framework)
        let fileElements = ProjectFileElements()
        let wakaFile = PBXFileReference()
        pbxproj.add(object: wakaFile)
        fileElements.products["Test"] = wakaFile
        let sourceRootPath = try AbsolutePath(validating: "/")

        let path = try AbsolutePath(validating: "/path/")
        let graphTraverser = MockGraphTraversing()
        given(graphTraverser)
            .embeddableFrameworks(path: .any, name: .any)
            .willReturn(dependencies)

        // When
        try subject.generateEmbedPhase(
            target: target,
            pbxTarget: pbxTarget,
            pbxproj: pbxproj,
            fileElements: fileElements,
            sourceRootPath: sourceRootPath,
            path: path,
            graphTraverser: graphTraverser
        )

        // Then
        let scriptBuildPhase: PBXShellScriptBuildPhase? = pbxTarget.buildPhases.first as? PBXShellScriptBuildPhase
        XCTAssertNil(scriptBuildPhase)

        let embedBuildPhase = try XCTUnwrap(pbxTarget.embedFrameworksBuildPhases().first)
        XCTAssertEqual(embedBuildPhase.name, "Embed Frameworks")
        XCTAssertEqual(embedBuildPhase.dstPath, "")
        XCTAssertEqual(embedBuildPhase.dstSubfolderSpec, .frameworks)
        XCTAssertEqual(embedBuildPhase.files?.map(\.file), [
            wakaFile,
        ])
        XCTAssertEqual(embedBuildPhase.files?.compactMap(\.settings), [
            ["ATTRIBUTES": ["CodeSignOnCopy", "RemoveHeadersOnCopy"]],
        ])
    }

    func test_generateEmbedPhase_includesSymbols_when_nonTestTarget() throws {
        try Product.allCases.filter { !$0.testsBundle }.forEach { product in
            // Given

            var dependencies: Set<GraphDependencyReference> = []
            dependencies.insert(GraphDependencyReference.testFramework())
            dependencies.insert(GraphDependencyReference.product(
                target: "Test",
                productName: "Test.framework"
            ))
            let pbxproj = PBXProj()
            let (pbxTarget, target) = createTargets(product: product)
            let fileElements = ProjectFileElements()
            let wakaFile = PBXFileReference()
            pbxproj.add(object: wakaFile)
            fileElements.products["Test"] = wakaFile
            let sourceRootPath = try AbsolutePath(validating: "/")
            embedScriptGenerator.scriptStub = .success(EmbedScript(
                script: "script",
                inputPaths: [try RelativePath(validating: "frameworks/A.framework")],
                outputPaths: ["output/A.framework"]
            ))
            let path = try AbsolutePath(validating: "/path/")
            let graphTraverser = MockGraphTraversing()
            given(graphTraverser)
                .embeddableFrameworks(path: .any, name: .any)
                .willReturn(dependencies)

            // When
            try subject.generateEmbedPhase(
                target: target,
                pbxTarget: pbxTarget,
                pbxproj: pbxproj,
                fileElements: fileElements,
                sourceRootPath: sourceRootPath,
                path: path,
                graphTraverser: graphTraverser
            )

            XCTAssert(
                embedScriptGenerator.scriptArgs.last?.2 == true,
                "Expected `includeSymbolsInFileLists == true` for product `\(product)`"
            )
        }
    }

    func test_generateEmbedPhase_doesNot_includesSymbols_when_testTarget() throws {
        for product in Product.allCases.filter(\.testsBundle) {
            // Given

            var dependencies: Set<GraphDependencyReference> = []
            dependencies.insert(GraphDependencyReference.testFramework())
            dependencies.insert(GraphDependencyReference.product(
                target: "Test",
                productName: "Test.framework"
            ))
            let pbxproj = PBXProj()
            let (pbxTarget, target) = createTargets(product: product)
            let fileElements = ProjectFileElements()
            let wakaFile = PBXFileReference()
            pbxproj.add(object: wakaFile)
            fileElements.products["Test"] = wakaFile
            let sourceRootPath = try AbsolutePath(validating: "/")
            embedScriptGenerator.scriptStub = .success(EmbedScript(
                script: "script",
                inputPaths: [try RelativePath(validating: "frameworks/A.framework")],
                outputPaths: ["output/A.framework"]
            ))
            let path = try AbsolutePath(validating: "/path/")
            let graphTraverser = MockGraphTraversing()
            given(graphTraverser)
                .embeddableFrameworks(path: .any, name: .any)
                .willReturn(dependencies)

            // When
            try subject.generateEmbedPhase(
                target: target,
                pbxTarget: pbxTarget,
                pbxproj: pbxproj,
                fileElements: fileElements,
                sourceRootPath: sourceRootPath,
                path: path,
                graphTraverser: graphTraverser
            )

            XCTAssert(
                embedScriptGenerator.scriptArgs.last?.2 == false,
                "Expected `includeSymbolsInFileLists == false` for product `\(product)`"
            )
        }
    }

    func test_generateEmbedPhase_throws_when_aProductIsMissing() throws {
        var dependencies: Set<GraphDependencyReference> = []
        dependencies.insert(GraphDependencyReference.product(
            target: "Test",
            productName: "Test.framework"
        ))
        let pbxproj = PBXProj()
        let (pbxTarget, target) = createTargets(product: .framework)
        let fileElements = ProjectFileElements()
        let sourceRootPath = try AbsolutePath(validating: "/")
        let path = try AbsolutePath(validating: "/path/")
        let graphTraverser = MockGraphTraversing()
        given(graphTraverser)
            .embeddableFrameworks(path: .any, name: .any)
            .willReturn(dependencies)

        XCTAssertThrowsError(try subject.generateEmbedPhase(
            target: target,
            pbxTarget: pbxTarget,
            pbxproj: pbxproj,
            fileElements: fileElements,
            sourceRootPath: sourceRootPath,
            path: path,
            graphTraverser: graphTraverser
        )) {
            XCTAssertEqual($0 as? LinkGeneratorError, LinkGeneratorError.missingProduct(name: "Test"))
        }
    }

    func test_generateEmbedPhase_setupEmbedFrameworksBuildPhase_whenXCFrameworkIsPresent() throws {
        // Given
        var dependencies: Set<GraphDependencyReference> = []
        dependencies.insert(GraphDependencyReference.testXCFramework(path: "/Frameworks/Test.xcframework"))
        let pbxproj = PBXProj()
        let (pbxTarget, target) = createTargets(product: .framework)
        let sourceRootPath = try AbsolutePath(validating: "/")

        let group = PBXGroup()
        pbxproj.add(object: group)

        let fileAbsolutePath = try AbsolutePath(validating: "/Frameworks/Test.xcframework")
        let fileElements = createFileElements(fileAbsolutePath: fileAbsolutePath)
        let path = try AbsolutePath(validating: "/path/")
        let graphTraverser = MockGraphTraversing()
        given(graphTraverser)
            .embeddableFrameworks(path: .any, name: .any)
            .willReturn(dependencies)

        // When
        try subject.generateEmbedPhase(
            target: target,
            pbxTarget: pbxTarget,
            pbxproj: pbxproj,
            fileElements: fileElements,
            sourceRootPath: sourceRootPath,
            path: path,
            graphTraverser: graphTraverser
        )

        // Then
        let copyBuildPhase = try XCTUnwrap(pbxTarget.embedFrameworksBuildPhases().first)
        XCTAssertEqual(copyBuildPhase.name, "Embed Frameworks")
        let buildFiles = try XCTUnwrap(copyBuildPhase.files)
        XCTAssertEqual(buildFiles.map { $0.file?.path }, ["Test.xcframework"])
        XCTAssertEqual(buildFiles.map(\.settings), [
            ["ATTRIBUTES": ["CodeSignOnCopy", "RemoveHeadersOnCopy"]],
        ])
    }

    func test_generateLinks_generatesEmbeddedFrameworksForLocalEmbedPackage() throws {
        // Given
        let (pbxTarget, target) = createTargets(product: .framework)
        let pbxproj = PBXProj()

        let productDependency = XCSwiftPackageProductDependency(productName: "Product", isPlugin: false)
        let buildFile = PBXBuildFile(product: productDependency)
        pbxproj.add(object: buildFile)

        let configurationList = XCConfigurationList(buildConfigurations: [])
        pbxproj.add(object: configurationList)
        pbxTarget.buildConfigurationList = configurationList

        let fileElements = ProjectFileElements()
        let path = try AbsolutePath(validating: "/path/")
        let sourceRootPath = try AbsolutePath(validating: "/")

        var dependencies: Set<GraphDependencyReference> = []
        dependencies.insert(GraphDependencyReference.testPackageProduct())

        let searchPaths = Set([
            try AbsolutePath(validating: "/path/to/libraries"),
            try AbsolutePath(validating: "/path/to/other/libraries"),
        ])

        let graphTraverser = MockGraphTraversing()

        given(graphTraverser)
            .embeddableFrameworks(path: .any, name: .any)
            .willReturn(dependencies)

        given(graphTraverser)
            .librariesSearchPaths(path: .any, name: .any)
            .willReturn(searchPaths)

        given(graphTraverser)
            .searchablePathDependencies(path: .any, name: .any)
            .willReturn(dependencies)

        given(graphTraverser)
            .librariesPublicHeadersFolders(path: .any, name: .any)
            .willReturn(
                [
                    try AbsolutePath(validating: "/headers"),
                ]
            )

        given(graphTraverser)
            .librariesSwiftIncludePaths(path: .any, name: .any)
            .willReturn(Set(searchPaths.map { SwiftIncludePath(path: $0) }))

        given(graphTraverser)
            .runPathSearchPaths(path: .any, name: .any)
            .willReturn(
                [
                    try AbsolutePath(validating: "/path/Dependencies/Frameworks/"),
                    try AbsolutePath(validating: "/path/Dependencies/XCFrameworks/"),
                ]
            )

        given(graphTraverser)
            .linkableDependencies(path: .any, name: .any)
            .willReturn(dependencies)

        given(graphTraverser)
            .copyProductDependencies(path: .any, name: .any)
            .willReturn(dependencies)

        given(graphTraverser)
            .executableDependencies(path: .any, name: .any)
            .willReturn(dependencies)

        // When
        _ = try subject.generateLinks(
            target: target,
            pbxTarget: pbxTarget,
            pbxproj: pbxproj,
            fileElements: fileElements,
            path: path,
            sourceRootPath: sourceRootPath,
            graphTraverser: graphTraverser
        )

        // Then
        let copyBuildPhase = try XCTUnwrap(pbxTarget.embedFrameworksBuildPhases().first)
        XCTAssertEqual(copyBuildPhase.name, "Embed Frameworks")

        let buildFiles = try XCTUnwrap(copyBuildPhase.files)
        XCTAssertEqual(buildFiles.map { $0.product?.productName }, ["Product"])
        XCTAssertEqual(buildFiles.map(\.settings), [
            ["ATTRIBUTES": ["CodeSignOnCopy", "RemoveHeadersOnCopy"]],
        ])
    }

    func test_generateLinkingPhase_initializesPackageProductDependencies() throws {
        // Given
        let target = Target.test(
            name: "Test",
            product: .framework
        )
        let pbxproj = PBXProj()
        let pbxTarget = PBXNativeTarget(name: target.name)
        pbxproj.add(object: pbxTarget)
        let graphTraverser = MockGraphTraversing()
        given(graphTraverser)
            .linkableDependencies(path: .any, name: .any)
            .willReturn([.packageProduct(product: "OrderedCollections")])

        // When
        try subject.generateLinkingPhase(
            target: target,
            pbxTarget: pbxTarget,
            pbxproj: pbxproj,
            fileElements: ProjectFileElements(),
            path: "/path",
            graphTraverser: graphTraverser
        )

        // Then
        XCTAssertEqual(pbxTarget.packageProductDependencies?.map(\.productName), ["OrderedCollections"])
        XCTAssertEqual(try pbxTarget.frameworksBuildPhase()?.files?.map(\.product?.productName), ["OrderedCollections"])
    }

    func test_generatePackages_preservesPluginAndMacroRolesForStaticTarget() throws {
        // Given
        let target = Target.test(
            name: "Test",
            product: .staticFramework,
            dependencies: [
                .package(product: "Plugin", type: .plugin),
                .package(product: "Macro", type: .macro),
            ]
        )
        let pbxproj = PBXProj()
        let pbxTarget = PBXNativeTarget(name: target.name)
        pbxproj.add(object: pbxTarget)

        let frameworksBuildPhase = PBXFrameworksBuildPhase()
        pbxproj.add(object: frameworksBuildPhase)
        pbxTarget.buildPhases.append(frameworksBuildPhase)

        let graphTraverser = MockGraphTraversing()
        given(graphTraverser)
            .packageProductsLinkedThroughStaticTargets(path: .any, name: .any)
            .willReturn([])

        // When
        try subject.generatePackages(
            target: target,
            pbxTarget: pbxTarget,
            pbxproj: pbxproj,
            path: "/path",
            graphTraverser: graphTraverser
        )

        // Then
        XCTAssertEqual(pbxTarget.dependencies.map(\.product?.productName), ["Plugin"])
        XCTAssertEqual(pbxTarget.packageProductDependencies?.map(\.productName), ["Macro"])
        XCTAssertEqual(try pbxTarget.frameworksBuildPhase()?.files?.map(\.product?.productName), ["Macro"])
    }

    func test_generateEmbedPhase_setupEmbedFrameworksBuildPhase_whenPackageProductIsPresent() throws {
        // Given
        var dependencies: Set<GraphDependencyReference> = []
        dependencies.insert(GraphDependencyReference.testPackageProduct())
        dependencies.insert(
            GraphDependencyReference.testPackageProduct(
                product: "ProductWithPlatformCondition",
                condition: .when([.catalyst])
            )
        )

        let pbxproj = PBXProj()
        let (pbxTarget, target) = createTargets(product: .framework)
        let sourceRootPath = try AbsolutePath(validating: "/")

        let productDependency = XCSwiftPackageProductDependency(productName: "Product", isPlugin: false)
        pbxproj.add(object: PBXBuildFile(product: productDependency))

        let productDependencyWithPlatformCondition = XCSwiftPackageProductDependency(
            productName: "ProductWithPlatformCondition",
            isPlugin: false
        )
        pbxproj.add(object: PBXBuildFile(product: productDependencyWithPlatformCondition))

        let fileElements = ProjectFileElements()
        let path = try AbsolutePath(validating: "/path/")
        let graphTraverser = MockGraphTraversing()
        given(graphTraverser)
            .embeddableFrameworks(path: .any, name: .any)
            .willReturn(dependencies)

        // When
        try subject.generateEmbedPhase(
            target: target,
            pbxTarget: pbxTarget,
            pbxproj: pbxproj,
            fileElements: fileElements,
            sourceRootPath: sourceRootPath,
            path: path,
            graphTraverser: graphTraverser
        )

        // Then
        let copyBuildPhase = try XCTUnwrap(pbxTarget.embedFrameworksBuildPhases().first)
        XCTAssertEqual(copyBuildPhase.name, "Embed Frameworks")
        let buildFiles = try XCTUnwrap(copyBuildPhase.files)
        XCTAssertEqual(Set(buildFiles.map { $0.product?.productName }), ["Product", "ProductWithPlatformCondition"])
        XCTAssertEqual(Set(buildFiles.map(\.settings)), [
            ["ATTRIBUTES": ["CodeSignOnCopy", "RemoveHeadersOnCopy"]],
        ])
        XCTAssertEqual(
            buildFiles.reduce(into: [String: String]()) { $0[$1.product?.productName] = $1.platformFilter },
            ["ProductWithPlatformCondition": "maccatalyst"]
        )
    }

    func test_setupRunPathSearchPath() throws {
        // Given
        let paths = [
            try AbsolutePath(validating: "/path/Dependencies/Frameworks/"),
            try AbsolutePath(validating: "/path/Dependencies/XCFrameworks/"),
        ].shuffled()
        let sourceRootPath = try AbsolutePath(validating: "/path")
        let xcodeprojElements = createXcodeprojElements()
        xcodeprojElements.config.buildSettings["LD_RUNPATH_SEARCH_PATHS"] = .array(["my/custom/path"])
        let target = Target.test()
        let path = try AbsolutePath(validating: "/path/")
        let graphTraverser = MockGraphTraversing()
        given(graphTraverser)
            .runPathSearchPaths(path: .any, name: .any)
            .willReturn(Set(paths))

        // When
        try subject.setupRunPathSearchPaths(
            target: target,
            pbxTarget: xcodeprojElements.pbxTarget,
            sourceRootPath: sourceRootPath,
            path: path,
            graphTraverser: graphTraverser
        )

        // Then
        let config = xcodeprojElements.config
        XCTAssertEqual(config.buildSettings["LD_RUNPATH_SEARCH_PATHS"]?.arrayValue, [
            "$(inherited)",
            "my/custom/path",
            "$(SRCROOT)/Dependencies/Frameworks",
            "$(SRCROOT)/Dependencies/XCFrameworks",
        ])
    }

    func test_setupHeadersSearchPath() throws {
        let headersFolders = [try AbsolutePath(validating: "/headers")]
        let pbxproj = PBXProj()

        let pbxTarget = PBXNativeTarget(name: "Test")
        pbxproj.add(object: pbxTarget)

        let configurationList = XCConfigurationList(buildConfigurations: [])
        pbxproj.add(object: configurationList)
        pbxTarget.buildConfigurationList = configurationList

        let config = XCBuildConfiguration(name: "Debug")
        pbxproj.add(object: config)
        configurationList.buildConfigurations.append(config)

        let sourceRootPath = try AbsolutePath(validating: "/")
        let target = Target.test()
        let path = try AbsolutePath(validating: "/path/")
        let graphTraverser = MockGraphTraversing()
        given(graphTraverser)
            .librariesPublicHeadersFolders(path: .any, name: .any)
            .willReturn(Set(headersFolders))

        try subject.setupHeadersSearchPath(
            target: target,
            pbxTarget: pbxTarget,
            sourceRootPath: sourceRootPath,
            path: path,
            graphTraverser: graphTraverser
        )

        let expected = ["$(inherited)", "$(SRCROOT)/headers"]
        XCTAssertEqual(config.buildSettings["HEADER_SEARCH_PATHS"]?.arrayValue, expected)
    }

    func test_setupHeadersSearchPaths_extendCustomSettings() throws {
        // Given
        let searchPaths = [
            try AbsolutePath(validating: "/path/to/libraries"),
            try AbsolutePath(validating: "/path/to/other/libraries"),
        ]
        let sourceRootPath = try AbsolutePath(validating: "/path")
        let xcodeprojElements = createXcodeprojElements()
        xcodeprojElements.config.buildSettings["HEADER_SEARCH_PATHS"] = "my/custom/path"
        let target = Target.test()
        let path = try AbsolutePath(validating: "/path/")
        let graphTraverser = MockGraphTraversing()
        given(graphTraverser)
            .librariesPublicHeadersFolders(path: .any, name: .any)
            .willReturn(Set(searchPaths))

        // When
        try subject.setupHeadersSearchPath(
            target: target,
            pbxTarget: xcodeprojElements.pbxTarget,
            sourceRootPath: sourceRootPath,
            path: path,
            graphTraverser: graphTraverser
        )

        // Then
        let config = xcodeprojElements.config
        XCTAssertEqual(config.buildSettings["HEADER_SEARCH_PATHS"]?.arrayValue, [
            "$(inherited)",
            "my/custom/path",
            "$(SRCROOT)/to/libraries",
            "$(SRCROOT)/to/other/libraries",
        ])
    }

    func test_setupHeadersSearchPaths_mergesDuplicates() throws {
        // Given
        let searchPaths = [
            try AbsolutePath(validating: "/path/to/libraries"),
            try AbsolutePath(validating: "/path/to/libraries"),
            try AbsolutePath(validating: "/path/to/libraries"),
        ]
        let sourceRootPath = try AbsolutePath(validating: "/path")
        let xcodeprojElements = createXcodeprojElements()
        let target = Target.test()
        let path = try AbsolutePath(validating: "/path/")
        let graphTraverser = MockGraphTraversing()
        given(graphTraverser)
            .librariesPublicHeadersFolders(path: .any, name: .any)
            .willReturn(Set(searchPaths))

        // When
        try subject.setupHeadersSearchPath(
            target: target,
            pbxTarget: xcodeprojElements.pbxTarget,
            sourceRootPath: sourceRootPath,
            path: path,
            graphTraverser: graphTraverser
        )

        // Then
        let config = xcodeprojElements.config
        XCTAssertEqual(config.buildSettings["HEADER_SEARCH_PATHS"]?.arrayValue, [
            "$(inherited)",
            "$(SRCROOT)/to/libraries",
        ])
    }

    func test_setupHeadersSearchPath_throws_whenTheConfigurationListIsMissing() throws {
        let headersFolders = [try AbsolutePath(validating: "/headers")]
        let pbxproj = PBXProj()

        let pbxTarget = PBXNativeTarget(name: "Test")
        pbxproj.add(object: pbxTarget)
        let sourceRootPath = try AbsolutePath(validating: "/")
        let target = Target.test()
        let path = try AbsolutePath(validating: "/path/")
        let graphTraverser = MockGraphTraversing()
        given(graphTraverser)
            .librariesPublicHeadersFolders(path: .any, name: .any)
            .willReturn(Set(headersFolders))

        XCTAssertThrowsError(try subject.setupHeadersSearchPath(
            target: target,
            pbxTarget: pbxTarget,
            sourceRootPath: sourceRootPath,
            path: path,
            graphTraverser: graphTraverser
        )) {
            XCTAssertEqual($0 as? LinkGeneratorError, LinkGeneratorError.missingConfigurationList(targetName: pbxTarget.name))
        }
    }

    func test_setupLibrarySearchPaths_multiplePaths() throws {
        // Given
        let searchPaths = [
            try AbsolutePath(validating: "/path/to/libraries"),
            try AbsolutePath(validating: "/path/to/other/libraries"),
        ]
        let sourceRootPath = try AbsolutePath(validating: "/path")
        let xcodeprojElements = createXcodeprojElements()
        let target = Target.test()
        let path = try AbsolutePath(validating: "/path/")
        let graphTraverser = MockGraphTraversing()
        given(graphTraverser)
            .librariesSearchPaths(path: .any, name: .any)
            .willReturn(Set(searchPaths))

        // When
        try subject.setupLibrarySearchPaths(
            target: target,
            pbxTarget: xcodeprojElements.pbxTarget,
            sourceRootPath: sourceRootPath,
            path: path,
            graphTraverser: graphTraverser
        )

        // Then
        let config = xcodeprojElements.config
        let expectedSearchPaths = [
            "$(inherited)",
            "$(SRCROOT)/to/libraries",
            "$(SRCROOT)/to/other/libraries",
        ]
        XCTAssertEqual(config.buildSettings["LIBRARY_SEARCH_PATHS"]?.arrayValue, expectedSearchPaths)
        let expectedLdFlags = ["$(inherited)", "-L$(DT_TOOLCHAIN_DIR)/usr/lib/swift/$(PLATFORM_NAME)"]
        XCTAssertEqual(config.buildSettings["OTHER_LDFLAGS"]?.arrayValue, expectedLdFlags)
    }

    func test_setupLibrarySearchPaths_noPaths() throws {
        // Given
        let searchPaths: [AbsolutePath] = []
        let sourceRootPath = try AbsolutePath(validating: "/path")
        let xcodeprojElements = createXcodeprojElements()
        let target = Target.test(product: .staticLibrary)
        let path = try AbsolutePath(validating: "/path/")
        let graphTraverser = MockGraphTraversing()
        given(graphTraverser)
            .librariesSearchPaths(path: .any, name: .any)
            .willReturn(Set(searchPaths))

        // When
        try subject.setupLibrarySearchPaths(
            target: target,
            pbxTarget: xcodeprojElements.pbxTarget,
            sourceRootPath: sourceRootPath,
            path: path,
            graphTraverser: graphTraverser
        )

        // Then
        let config = xcodeprojElements.config
        XCTAssertNil(config.buildSettings["LIBRARY_SEARCH_PATHS"])
        XCTAssertNil(config.buildSettings["OTHER_LDFLAGS"])
    }

    func test_setupLibrarySearchPaths_noLibraryPaths_withSwiftToolchainLdFlag() throws {
        // Given: A dynamic framework with no library search paths gets the Swift toolchain
        // path added to OTHER_LDFLAGS so that auto-linked Swift compatibility libraries
        // can be found when linking with clang (ObjC-only targets)
        let searchPaths: [AbsolutePath] = []
        let sourceRootPath = try AbsolutePath(validating: "/path")
        let xcodeprojElements = createXcodeprojElements()
        let target = Target.test(product: .framework)
        let path = try AbsolutePath(validating: "/path/")
        let graphTraverser = MockGraphTraversing()
        given(graphTraverser)
            .librariesSearchPaths(path: .any, name: .any)
            .willReturn(Set(searchPaths))

        // When
        try subject.setupLibrarySearchPaths(
            target: target,
            pbxTarget: xcodeprojElements.pbxTarget,
            sourceRootPath: sourceRootPath,
            path: path,
            graphTraverser: graphTraverser
        )

        // Then
        let config = xcodeprojElements.config
        XCTAssertNil(config.buildSettings["LIBRARY_SEARCH_PATHS"])
        let expectedLdFlags = ["$(inherited)", "-L$(DT_TOOLCHAIN_DIR)/usr/lib/swift/$(PLATFORM_NAME)"]
        XCTAssertEqual(config.buildSettings["OTHER_LDFLAGS"]?.arrayValue, expectedLdFlags)
    }

    func test_setupSwiftIncludePaths_multiplePaths() throws {
        // Given
        let searchPaths = [
            try AbsolutePath(validating: "/path/to/libraries"),
            try AbsolutePath(validating: "/path/to/other/libraries"),
        ]
        let sourceRootPath = try AbsolutePath(validating: "/path")
        let xcodeprojElements = createXcodeprojElements()
        let target = Target.test()
        let path = try AbsolutePath(validating: "/path/")
        let graphTraverser = MockGraphTraversing()
        given(graphTraverser)
            .librariesSwiftIncludePaths(path: .any, name: .any)
            .willReturn(Set(searchPaths.map { SwiftIncludePath(path: $0) }))

        // When
        try subject.setupSwiftIncludePaths(
            target: target,
            pbxTarget: xcodeprojElements.pbxTarget,
            sourceRootPath: sourceRootPath,
            path: path,
            graphTraverser: graphTraverser
        )

        // Then
        let config = xcodeprojElements.config
        let expected = ["$(inherited)", "$(SRCROOT)/to/libraries", "$(SRCROOT)/to/other/libraries"]
        XCTAssertEqual(config.buildSettings["SWIFT_INCLUDE_PATHS"]?.arrayValue, expected)
    }

    func test_setupSwiftIncludePaths_sdkConditionedPaths() throws {
        // Given
        let sourceRootPath = try AbsolutePath(validating: "/path")
        let xcodeprojElements = createXcodeprojElements()
        let target = Target.test()
        let path = try AbsolutePath(validating: "/path/")
        let graphTraverser = MockGraphTraversing()
        given(graphTraverser)
            .librariesSwiftIncludePaths(path: .any, name: .any)
            .willReturn([
                SwiftIncludePath(path: try AbsolutePath(validating: "/path/to/modules")),
                SwiftIncludePath(
                    path: try AbsolutePath(validating: "/path/Lib.xcframework/ios-arm64"),
                    sdkCondition: "sdk=iphoneos*"
                ),
                SwiftIncludePath(
                    path: try AbsolutePath(validating: "/path/Lib.xcframework/ios-arm64_x86_64-simulator"),
                    sdkCondition: "sdk=iphonesimulator*"
                ),
            ])

        // When
        try subject.setupSwiftIncludePaths(
            target: target,
            pbxTarget: xcodeprojElements.pbxTarget,
            sourceRootPath: sourceRootPath,
            path: path,
            graphTraverser: graphTraverser
        )

        // Then
        let config = xcodeprojElements.config
        XCTAssertEqual(
            config.buildSettings["SWIFT_INCLUDE_PATHS"]?.arrayValue,
            ["$(inherited)", "$(SRCROOT)/to/modules"]
        )
        XCTAssertEqual(
            config.buildSettings["SWIFT_INCLUDE_PATHS[sdk=iphoneos*]"]?.arrayValue,
            ["$(inherited)", "$(SRCROOT)/Lib.xcframework/ios-arm64"]
        )
        XCTAssertEqual(
            config.buildSettings["SWIFT_INCLUDE_PATHS[sdk=iphonesimulator*]"]?.arrayValue,
            ["$(inherited)", "$(SRCROOT)/Lib.xcframework/ios-arm64_x86_64-simulator"]
        )
    }

    func test_setupSwiftIncludePaths_noPaths() throws {
        // Given
        let searchPaths: [AbsolutePath] = []
        let sourceRootPath = try AbsolutePath(validating: "/path")
        let xcodeprojElements = createXcodeprojElements()
        let target = Target.test()
        let path = try AbsolutePath(validating: "/path/")
        let graphTraverser = MockGraphTraversing()
        given(graphTraverser)
            .librariesSwiftIncludePaths(path: .any, name: .any)
            .willReturn(Set(searchPaths.map { SwiftIncludePath(path: $0) }))

        // When
        try subject.setupSwiftIncludePaths(
            target: target,
            pbxTarget: xcodeprojElements.pbxTarget,
            sourceRootPath: sourceRootPath,
            path: path,
            graphTraverser: graphTraverser
        )

        // Then
        let config = xcodeprojElements.config
        XCTAssertNil(config.buildSettings["SWIFT_INCLUDE_PATHS"])
    }

    func test_generateLinkingPhase() throws {
        var dependencies: Set<GraphDependencyReference> = []
        dependencies.insert(GraphDependencyReference.testFramework(path: "/test.framework"))
        dependencies.insert(GraphDependencyReference.product(
            target: "Test",
            productName: "Test.framework"
        ))
        let pbxproj = PBXProj()
        let (pbxTarget, target) = createTargets(product: .framework)
        let fileElements = ProjectFileElements()
        let testFile = PBXFileReference()
        pbxproj.add(object: testFile)
        let wakaFile = PBXFileReference()
        pbxproj.add(object: wakaFile)
        fileElements.products["Test"] = wakaFile
        fileElements.elements[try AbsolutePath(validating: "/test.framework")] = testFile
        let path = try AbsolutePath(validating: "/path/")
        let graphTraverser = MockGraphTraversing()
        given(graphTraverser)
            .linkableDependencies(path: .any, name: .any)
            .willReturn(dependencies)

        try subject.generateLinkingPhase(
            target: target,
            pbxTarget: pbxTarget,
            pbxproj: pbxproj,
            fileElements: fileElements,
            path: path,
            graphTraverser: graphTraverser
        )

        let buildPhase = try pbxTarget.frameworksBuildPhase()

        let testBuildFile: PBXBuildFile? = buildPhase?.files?.first
        let wakaBuildFile: PBXBuildFile? = buildPhase?.files?.last

        XCTAssertEqual(testBuildFile?.file, testFile)
        XCTAssertEqual(wakaBuildFile?.file, wakaFile)
    }

    func test_generateLinkingPhase_requiredProduct() throws {
        var dependencies: Set<GraphDependencyReference> = []
        dependencies.insert(GraphDependencyReference.testFramework(path: "/test.framework"))
        dependencies.insert(GraphDependencyReference.product(
            target: "Test",
            productName: "Test.framework",
            status: .required
        ))
        let pbxproj = PBXProj()
        let (pbxTarget, target) = createTargets(product: .framework)
        let fileElements = ProjectFileElements()
        let testFile = PBXFileReference()
        pbxproj.add(object: testFile)
        let wakaFile = PBXFileReference()
        pbxproj.add(object: wakaFile)
        fileElements.products["Test"] = wakaFile
        fileElements.elements[try AbsolutePath(validating: "/test.framework")] = testFile
        let path = try AbsolutePath(validating: "/path/")
        let graphTraverser = MockGraphTraversing()
        given(graphTraverser)
            .linkableDependencies(path: .any, name: .any)
            .willReturn(dependencies)

        try subject.generateLinkingPhase(
            target: target,
            pbxTarget: pbxTarget,
            pbxproj: pbxproj,
            fileElements: fileElements,
            path: path,
            graphTraverser: graphTraverser
        )

        let buildPhase = try pbxTarget.frameworksBuildPhase()

        let testBuildFile: PBXBuildFile? = buildPhase?.files?.first
        XCTAssertNil(testBuildFile?.settings?["ATTRIBUTES"])
    }

    func test_generateLinkingPhase_optionalProduct() throws {
        var dependencies: Set<GraphDependencyReference> = []
        dependencies.insert(GraphDependencyReference.testFramework(path: "/test.framework"))
        dependencies.insert(GraphDependencyReference.product(
            target: "Test",
            productName: "Test.framework",
            status: .optional
        ))
        let pbxproj = PBXProj()
        let (pbxTarget, target) = createTargets(product: .framework)
        let fileElements = ProjectFileElements()
        let testFile = PBXFileReference()
        pbxproj.add(object: testFile)
        let wakaFile = PBXFileReference()
        pbxproj.add(object: wakaFile)
        fileElements.products["Test"] = wakaFile
        fileElements.elements[try AbsolutePath(validating: "/test.framework")] = testFile
        let path = try AbsolutePath(validating: "/path/")
        let graphTraverser = MockGraphTraversing()
        given(graphTraverser)
            .linkableDependencies(path: .any, name: .any)
            .willReturn(dependencies)

        try subject.generateLinkingPhase(
            target: target,
            pbxTarget: pbxTarget,
            pbxproj: pbxproj,
            fileElements: fileElements,
            path: path,
            graphTraverser: graphTraverser
        )

        let buildPhase = try pbxTarget.frameworksBuildPhase()

        let testBuildFile: PBXBuildFile? = buildPhase?.files?.first
        let attributes: [String]? = testBuildFile?.settings?["ATTRIBUTES"]?.arrayValue
        XCTAssertEqual(attributes, ["Weak"])
    }

    func test_generateLinkingPhase_optionalFramework() throws {
        var dependencies: Set<GraphDependencyReference> = []
        dependencies.insert(GraphDependencyReference.testFramework(path: "/test.framework", status: .optional))
        dependencies.insert(GraphDependencyReference.product(
            target: "Test",
            productName: "Test.framework"
        ))
        let pbxproj = PBXProj()
        let (pbxTarget, target) = createTargets(product: .framework)
        let fileElements = ProjectFileElements()
        let testFile = PBXFileReference()
        pbxproj.add(object: testFile)
        let wakaFile = PBXFileReference()
        pbxproj.add(object: wakaFile)
        fileElements.products["Test"] = wakaFile
        fileElements.elements[try AbsolutePath(validating: "/test.framework")] = testFile
        let path = try AbsolutePath(validating: "/path/")
        let graphTraverser = MockGraphTraversing()
        given(graphTraverser)
            .linkableDependencies(path: .any, name: .any)
            .willReturn(dependencies)

        try subject.generateLinkingPhase(
            target: target,
            pbxTarget: pbxTarget,
            pbxproj: pbxproj,
            fileElements: fileElements,
            path: path,
            graphTraverser: graphTraverser
        )

        let buildPhase = try pbxTarget.frameworksBuildPhase()

        let testBuildFile: PBXBuildFile? = buildPhase?.files?.last
        let attributes: [String]? = testBuildFile?.settings?["ATTRIBUTES"]?.arrayValue
        XCTAssertEqual(attributes, ["Weak"])
    }

    func test_generateLinkingPhase_throws_whenFileReferenceIsMissing() throws {
        var dependencies: Set<GraphDependencyReference> = []
        dependencies.insert(GraphDependencyReference.testFramework(path: "/test.framework"))
        let pbxproj = PBXProj()
        let (pbxTarget, target) = createTargets(product: .framework)
        let fileElements = ProjectFileElements()
        let path = try AbsolutePath(validating: "/path/")
        let graphTraverser = MockGraphTraversing()
        given(graphTraverser)
            .linkableDependencies(path: .any, name: .any)
            .willReturn(dependencies)

        XCTAssertThrowsError(try subject.generateLinkingPhase(
            target: target,
            pbxTarget: pbxTarget,
            pbxproj: pbxproj,
            fileElements: fileElements,
            path: path,
            graphTraverser: graphTraverser
        )) {
            XCTAssertEqual(
                $0 as? LinkGeneratorError,
                LinkGeneratorError.missingReference(path: try! AbsolutePath(validating: "/test.framework"))
            )
        }
    }

    func test_generateLinkingPhase_throws_whenProductIsMissing() throws {
        var dependencies: Set<GraphDependencyReference> = []
        dependencies.insert(GraphDependencyReference.product(
            target: "Test",
            productName: "Test.framework"
        ))
        let pbxproj = PBXProj()
        let (pbxTarget, target) = createTargets(product: .framework)
        let fileElements = ProjectFileElements()
        let path = try AbsolutePath(validating: "/path/")
        let graphTraverser = MockGraphTraversing()
        given(graphTraverser)
            .linkableDependencies(path: .any, name: .any)
            .willReturn(dependencies)

        XCTAssertThrowsError(try subject.generateLinkingPhase(
            target: target,
            pbxTarget: pbxTarget,
            pbxproj: pbxproj,
            fileElements: fileElements,
            path: path,
            graphTraverser: graphTraverser
        )) {
            XCTAssertEqual($0 as? LinkGeneratorError, LinkGeneratorError.missingProduct(name: "Test"))
        }
    }

    func test_generateLinkingPhase_sdk() throws {
        // Given
        var dependencies: Set<GraphDependencyReference> = []
        dependencies.insert(GraphDependencyReference.sdk(
            path: "/Strong/Foo.framework",
            status: .required,
            source: .developer
        ))
        dependencies.insert(GraphDependencyReference.sdk(
            path: "/Weak/Bar.framework",
            status: .optional,
            source: .developer
        ))
        let pbxproj = PBXProj()
        let (pbxTarget, target) = createTargets(product: .framework)
        let fileElements = ProjectFileElements()
        let requiredFile = PBXFileReference(name: "required")
        let optionalFile = PBXFileReference(name: "optional")
        fileElements.compiled["/Strong/Foo.framework"] = requiredFile
        fileElements.compiled["/Weak/Bar.framework"] = optionalFile
        let path = try AbsolutePath(validating: "/path/")
        let graphTraverser = MockGraphTraversing()
        given(graphTraverser)
            .linkableDependencies(path: .any, name: .any)
            .willReturn(dependencies)

        // When
        try subject.generateLinkingPhase(
            target: target,
            pbxTarget: pbxTarget,
            pbxproj: pbxproj,
            fileElements: fileElements,
            path: path,
            graphTraverser: graphTraverser
        )

        // Then
        let buildPhase = try pbxTarget.frameworksBuildPhase()

        XCTAssertNotNil(buildPhase)
        XCTAssertEqual(buildPhase?.files?.map(\.file), [
            requiredFile,
            optionalFile,
        ])
        XCTAssertEqual(buildPhase?.files?.map(\.settings), [
            nil,
            ["ATTRIBUTES": ["Weak"]],
        ])
    }

    func test_generateCopyProductsBuildPhase_staticTargetDependsOnStaticProducts() throws {
        // Given
        let path = try AbsolutePath(validating: "/path/")
        var dependencies: Set<GraphDependencyReference> = []
        dependencies
            .insert(GraphDependencyReference.testProduct(target: "StaticDependency", productName: "libStaticDependency.a"))
        let staticDependency = Target.test(name: "StaticDependency", product: .staticLibrary)
        let target = Target.test()
        let graphTraverser = MockGraphTraversing()
        given(graphTraverser)
            .copyProductDependencies(path: .any, name: .any)
            .willReturn(dependencies)
        let fileElements = createProjectFileElements(for: [staticDependency])
        let xcodeProjElements = createXcodeprojElements()

        // When
        try subject.generateCopyProductsBuildPhase(
            path: path,
            target: target,
            graphTraverser: graphTraverser,
            pbxTarget: xcodeProjElements.pbxTarget,
            pbxproj: xcodeProjElements.pbxproj,
            fileElements: fileElements
        )

        // Then
        let copyProductsPhase = xcodeProjElements
            .pbxTarget
            .buildPhases
            .compactMap { $0 as? PBXCopyFilesBuildPhase }
            .first(where: { $0.name() == "Dependencies" })
        XCTAssertEqual(copyProductsPhase?.dstSubfolderSpec, .productsDirectory)

        let buildFiles = copyProductsPhase?.files?.compactMap { $0.file?.path }
        XCTAssertEqual(buildFiles, [
            "libStaticDependency.a",
        ])
    }

    func test_generateCopyProductsBuildPhase_staticTargetDependsOnStaticXCFramework2() throws {
        // Given
        let path = AbsolutePath("/path/")
        let target: Target = .test(name: "StaticFramework", product: .staticFramework)
        let xcframeworkA: GraphDependency = .testXCFramework(
            path: path.appending(components: "XCFrameworks", "StaticLibraryA.xcframework"),
            linking: .static
        )
        let xcframeworkB: GraphDependency = .testXCFramework(
            path: path.appending(components: "XCFrameworks", "StaticLibraryB.xcframework"),
            linking: .static
        )
        let project = Project.test(path: path, targets: [target])
        let graph = Graph.test(
            projects: [path: project],
            dependencies: [
                .target(name: target.name, path: path): [
                    xcframeworkA,
                    xcframeworkB,
                ],
            ]
        )
        let graphTraverser = GraphTraverser(graph: graph)
        let fileElements = createProjectFileElements(
            for: [
                xcframeworkA,
                xcframeworkB,
            ],
            projectPath: path
        )
        let xcodeProjElements = createXcodeprojElements()

        // When
        try subject.generateCopyProductsBuildPhase(
            path: path,
            target: target,
            graphTraverser: graphTraverser,
            pbxTarget: xcodeProjElements.pbxTarget,
            pbxproj: xcodeProjElements.pbxproj,
            fileElements: fileElements
        )

        // Then
        let copyProductsPhase = try XCTUnwrap(
            xcodeProjElements
                .pbxTarget
                .buildPhases
                .compactMap { $0 as? PBXCopyFilesBuildPhase }
                .first(where: { $0.name() == "Static XCFramework Dependencies" })
        )

        XCTAssertEqual(copyProductsPhase.dstSubfolderSpec, .productsDirectory)
        XCTAssertEqual(copyProductsPhase.dstPath, "_StaticXCFrameworkDependencies/StaticFramework")

        let buildFiles = copyProductsPhase.files?.compactMap { $0.file?.path }
        XCTAssertEqual(buildFiles, [
            "XCFrameworks/StaticLibraryA.xcframework",
            "XCFrameworks/StaticLibraryB.xcframework",
        ])
    }

    func test_generateCopyProductsBuildPhase_dynamicTargetDependsOnStaticProducts() throws {
        // Given
        let path = try AbsolutePath(validating: "/path/")
        let staticDependency = Target.test(name: "StaticDependency", product: .staticLibrary)
        let target = Target.test(name: "Dynamic", product: .framework)
        let project = Project.test(path: path, targets: [target, staticDependency])
        let graph = Graph.test(
            projects: [path: project],
            dependencies: [
                .target(name: target.name, path: path): [
                    .target(name: staticDependency.name, path: path),
                ],
            ]
        )
        let graphTraverser = GraphTraverser(graph: graph)
        let fileElements = createProjectFileElements(for: [staticDependency])
        let xcodeProjElements = createXcodeprojElements()

        // When
        try subject.generateCopyProductsBuildPhase(
            path: path,
            target: target,
            graphTraverser: graphTraverser,
            pbxTarget: xcodeProjElements.pbxTarget,
            pbxproj: xcodeProjElements.pbxproj,
            fileElements: fileElements
        )

        // Then
        let copyProductsPhase = xcodeProjElements
            .pbxTarget
            .buildPhases
            .compactMap { $0 as? PBXCopyFilesBuildPhase }
            .first(where: { $0.name() == "Dependencies" })
        XCTAssertNil(copyProductsPhase)
    }

    func test_generateCopyProductsBuildPhase_resourceBundles() throws {
        // Given
        let path = try AbsolutePath(validating: "/path/")
        let resourceBundle = Target.test(name: "ResourceBundle", product: .bundle)
        let target = Target.test(name: "Target", product: .app)
        let project = Project.test(path: path, targets: [target, resourceBundle])
        let graph = Graph.test(
            projects: [path: project],
            dependencies: [
                .target(name: target.name, path: path): [
                    .target(name: resourceBundle.name, path: path),
                ],
            ]
        )
        let fileElements = createProjectFileElements(for: [resourceBundle])
        let xcodeProjElements = createXcodeprojElements()
        let graphTraverser = GraphTraverser(graph: graph)

        // When
        try subject.generateCopyProductsBuildPhase(
            path: path,
            target: target,
            graphTraverser: graphTraverser,
            pbxTarget: xcodeProjElements.pbxTarget,
            pbxproj: xcodeProjElements.pbxproj,
            fileElements: fileElements
        )

        // Then
        let copyProductsPhase = xcodeProjElements
            .pbxTarget
            .buildPhases
            .compactMap { $0 as? PBXCopyFilesBuildPhase }
            .first(where: { $0.name() == "Dependencies" })
        XCTAssertEqual(copyProductsPhase?.dstSubfolderSpec, .productsDirectory)

        let buildFiles = copyProductsPhase?.files?.compactMap { $0.file?.path }
        XCTAssertEqual(buildFiles, [
            "ResourceBundle.bundle",
        ])
    }

    // MARK: - Helpers

    struct XcodeprojElements {
        var pbxproj: PBXProj
        var pbxTarget: PBXNativeTarget
        var config: XCBuildConfiguration
    }

    func createXcodeprojElements() -> XcodeprojElements {
        let pbxproj = PBXProj()
        let pbxTarget = PBXNativeTarget(name: "Test")
        pbxproj.add(object: pbxTarget)

        let configurationList = XCConfigurationList(buildConfigurations: [])
        pbxproj.add(object: configurationList)
        pbxTarget.buildConfigurationList = configurationList

        let config = XCBuildConfiguration(name: "Debug")
        pbxproj.add(object: config)
        configurationList.buildConfigurations.append(config)

        return XcodeprojElements(
            pbxproj: pbxproj,
            pbxTarget: pbxTarget,
            config: config
        )
    }

    func createProjectFileElements(for targets: [Target]) -> ProjectFileElements {
        let projectFileElements = ProjectFileElements()
        for target in targets {
            projectFileElements.products[target.name] = PBXFileReference(path: target.productNameWithExtension)
        }

        return projectFileElements
    }

    func createProjectFileElements(
        for dependencies: [GraphDependency],
        projectPath: AbsolutePath
    ) -> ProjectFileElements {
        let projectFileElements = ProjectFileElements()
        for dependency in dependencies {
            switch dependency {
            case let .xcframework(xcframework):
                projectFileElements.elements[xcframework.path] = PBXFileReference(
                    path: xcframework.path.relative(to: projectPath).pathString
                )
            default:
                XCTFail("Scenarios not handled in this test stub")
            }
        }
        return projectFileElements
    }

    private func createTargets(product: Product) -> (PBXTarget, Target) {
        (
            PBXNativeTarget(name: "Test"),
            Target.test(name: "Test", product: product)
        )
    }

    private func createFileElements(fileAbsolutePath: AbsolutePath) -> ProjectFileElements {
        let fileElements = ProjectFileElements()
        fileElements.elements[fileAbsolutePath] = PBXFileReference(path: fileAbsolutePath.basename)
        return fileElements
    }
}
