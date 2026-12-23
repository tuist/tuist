import Foundation
import Path
import PathKit
import TuistConstants
import TuistCore
import TuistLogging
import TuistSupport
import XcodeGraph
import XcodeProj

enum LinkGeneratorError: FatalError, Equatable {
    case missingProduct(name: String)
    case missingReference(path: AbsolutePath)
    case missingConfigurationList(targetName: String)

    var description: String {
        switch self {
        case let .missingProduct(name):
            return "Couldn't find a reference for the product \(name)."
        case let .missingReference(path):
            return "Couldn't find a reference for the file at path \(path.pathString)."
        case let .missingConfigurationList(targetName):
            return "The target \(targetName) doesn't have a configuration list."
        }
    }

    var type: ErrorType {
        switch self {
        case .missingProduct, .missingConfigurationList, .missingReference:
            return .bug
        }
    }
}

protocol LinkGenerating {
    func generateLinks(
        target: Target,
        pbxTarget: PBXTarget,
        pbxproj: PBXProj,
        fileElements: ProjectFileElements,
        path: AbsolutePath,
        sourceRootPath: AbsolutePath,
        graphTraverser: GraphTraversing
    ) throws -> [SideEffectDescriptor]
}

/// When generating build settings like "framework search path", some of the path might be relative to paths
/// defined by environment variables like $(DEVELOPER_FRAMEWORKS_DIR). This enum represents both
/// types of supported paths.
enum LinkGeneratorPath: Hashable {
    case absolutePath(AbsolutePath)
    case string(String)

    func xcodeValue(sourceRootPath: AbsolutePath) -> String {
        switch self {
        case let .absolutePath(path):
            return "$(SRCROOT)/\(Self.relativePathString(path, to: sourceRootPath))"
        case let .string(value):
            return value
        }
    }

    /// `path.relative(to: base).pathString`, computed by scanning the two path strings.
    ///
    /// Every target's search path settings relativize every path it is given, and `relative(to:)` splits both paths
    /// into arrays of component strings on every call. Absolute paths are normalized (no empty, `.` or `..` components
    /// and no trailing separator), so for ASCII paths, whose component equality is byte equality, the relative path is
    /// one `..` per base component after the shared ones followed by the remaining path components. Anything else,
    /// including the root and equal paths, goes through `relative(to:)`.
    static func relativePathString(_ path: AbsolutePath, to base: AbsolutePath) -> String {
        let pathBytes = Array(path.pathString.utf8)
        let baseBytes = Array(base.pathString.utf8)
        let slash: UInt8 = 0x2F // "/"
        guard pathBytes.count > 1, baseBytes.count > 1, pathBytes != baseBytes,
              pathBytes.allSatisfy({ $0 < 0x80 }), baseBytes.allSatisfy({ $0 < 0x80 })
        else { return path.relative(to: base).pathString }

        // The end of the longest shared run of whole components, at a separator or the end of a path.
        var shared = 0
        var index = 1
        while index <= min(pathBytes.count, baseBytes.count) {
            let pathEnds = index == pathBytes.count || pathBytes[index] == slash
            let baseEnds = index == baseBytes.count || baseBytes[index] == slash
            if pathEnds, baseEnds { shared = index }
            if pathEnds != baseEnds { break }
            if !pathEnds, pathBytes[index] != baseBytes[index] { break }
            index += 1
        }

        let parentCount = baseBytes[shared...].count(where: { $0 == slash })
        var components = Array(repeating: "..", count: parentCount)
        if shared + 1 < pathBytes.count {
            components.append(String(Substring(path.pathString.utf8.dropFirst(shared + 1))))
        }
        return components.joined(separator: "/")
    }
}

struct LinkGenerator: LinkGenerating { // swiftlint:disable:this type_body_length
    /// Utility that generates the script to embed dynamic frameworks.
    let embedScriptGenerator: EmbedScriptGenerating

    /// Initializes the link generator with its attributes.
    /// - Parameter embedScriptGenerator: Utility that generates the script to embed dynamic frameworks.
    init(embedScriptGenerator: EmbedScriptGenerating = EmbedScriptGenerator()) {
        self.embedScriptGenerator = embedScriptGenerator
    }

    // MARK: - LinkGenerating

    func generateLinks(
        target: Target,
        pbxTarget: PBXTarget,
        pbxproj: PBXProj,
        fileElements: ProjectFileElements,
        path: AbsolutePath,
        sourceRootPath: AbsolutePath,
        graphTraverser: GraphTraversing
    ) throws -> [SideEffectDescriptor] {
        let sideEffects = try setupSearchAndIncludePaths(
            target: target,
            pbxTarget: pbxTarget,
            sourceRootPath: sourceRootPath,
            path: path,
            graphTraverser: graphTraverser
        )

        try generateLinkingPhase(
            target: target,
            pbxTarget: pbxTarget,
            pbxproj: pbxproj,
            fileElements: fileElements,
            path: path,
            graphTraverser: graphTraverser
        )

        try generatePackages(
            target: target,
            pbxTarget: pbxTarget,
            pbxproj: pbxproj,
            path: path,
            graphTraverser: graphTraverser
        )

        try generateEmbedPhase(
            target: target,
            pbxTarget: pbxTarget,
            pbxproj: pbxproj,
            fileElements: fileElements,
            sourceRootPath: sourceRootPath,
            path: path,
            graphTraverser: graphTraverser
        )

        try generateCopyProductsBuildPhase(
            path: path,
            target: target,
            graphTraverser: graphTraverser,
            pbxTarget: pbxTarget,
            pbxproj: pbxproj,
            fileElements: fileElements
        )

        return sideEffects
    }

    private func setupSearchAndIncludePaths(
        target: Target,
        pbxTarget: PBXTarget,
        sourceRootPath: AbsolutePath,
        path: AbsolutePath,
        graphTraverser: GraphTraversing
    ) throws -> [SideEffectDescriptor] {
        try setupHeadersSearchPath(
            target: target,
            pbxTarget: pbxTarget,
            sourceRootPath: sourceRootPath,
            path: path,
            graphTraverser: graphTraverser
        )

        try setupLibrarySearchPaths(
            target: target,
            pbxTarget: pbxTarget,
            sourceRootPath: sourceRootPath,
            path: path,
            graphTraverser: graphTraverser
        )

        try setupSwiftIncludePaths(
            target: target,
            pbxTarget: pbxTarget,
            sourceRootPath: sourceRootPath,
            path: path,
            graphTraverser: graphTraverser
        )

        try setupRunPathSearchPaths(
            target: target,
            pbxTarget: pbxTarget,
            sourceRootPath: sourceRootPath,
            path: path,
            graphTraverser: graphTraverser
        )

        return []
    }

    func generatePackages(
        target: Target,
        pbxTarget: PBXTarget,
        pbxproj: PBXProj,
        path: AbsolutePath,
        graphTraverser: GraphTraversing
    ) throws {
        for dependency in target.dependencies {
            switch dependency {
            case let .package(product: product, type: type, condition: condition):
                guard !target.canLinkStaticProducts() || type == .plugin || type == .macro else {
                    continue
                }
                let role: PBXTarget.SwiftPackageProductRole
                switch type {
                case .plugin:
                    role = .plugin
                case .macro:
                    role = .link
                case .runtime, .runtimeEmbedded, .runtimeDynamic, .runtimeDynamicEmbedded:
                    role = target.product.isStatic ? .buildOnly : .link
                }
                guard role != .buildOnly else { continue }
                try pbxTarget.addSwiftPackageProduct(
                    productName: product,
                    role: role,
                    pbxproj: pbxproj,
                    target: target,
                    condition: condition
                )
            case .framework, .library, .project, .sdk, .target, .xcframework, .xctest:
                break
            }
        }

        let buildOnlyPackageProducts = target.product.isStatic
            ? graphTraverser.packageProductsLinkedThroughStaticTargets(path: path, name: target.name).sorted()
            : []
        for case let .packageProduct(product, condition) in buildOnlyPackageProducts {
            try pbxTarget.addSwiftPackageProduct(
                productName: product,
                role: .buildOnly,
                pbxproj: pbxproj,
                target: target,
                condition: condition
            )
        }

        if !buildOnlyPackageProducts.isEmpty {
            // Xcode needs package product dependencies to propagate transitive package build settings,
            // including C module maps, but their object files must stay out of static archives. Package
            // products can contain targets with unrelated names, so the exclusion cannot use product names.
            try setup(
                setting: "EXCLUDED_SOURCE_FILE_NAMES",
                values: ["$(BUILT_PRODUCTS_DIR)/*.o"],
                pbxTarget: pbxTarget
            )
        }
    }

    // swiftlint:disable:next function_body_length
    func generateEmbedPhase(
        target: Target,
        pbxTarget: PBXTarget,
        pbxproj: PBXProj,
        fileElements: ProjectFileElements,
        sourceRootPath: AbsolutePath,
        path: AbsolutePath,
        graphTraverser: GraphTraversing
    ) throws {
        let embeddableFrameworks = graphTraverser.embeddableFrameworks(path: path, name: target.name).sorted()

        let embedPhase = PBXCopyFilesBuildPhase(
            dstPath: "",
            dstSubfolderSpec: .frameworks,
            name: "Embed Frameworks"
        )

        var frameworkReferences: [GraphDependencyReference] = []
        // Collecting them walks every build file of the project, which grows with each generated target, so it only
        // happens for a target that embeds a package product.
        let productRefs = embeddableFrameworks.contains { if case .packageProduct = $0 { true } else { false } }
            ? pbxproj.buildFiles.compactMap(\.product) : []

        for dependency in embeddableFrameworks {
            switch dependency {
            case .framework:
                frameworkReferences.append(dependency)
            case let .xcframework(path, _, _, _, condition):
                guard let fileRef = fileElements.file(path: path) else {
                    throw LinkGeneratorError.missingReference(path: path)
                }
                let buildFile = PBXBuildFile(
                    file: fileRef,
                    settings: ["ATTRIBUTES": ["CodeSignOnCopy", "RemoveHeadersOnCopy"]]
                )
                buildFile.applyCondition(condition, applicableTo: target)
                pbxproj.add(object: buildFile)
                embedPhase.files?.append(buildFile)
            case let .product(dependencyTarget, _, _, condition):
                guard let fileRef = fileElements.product(target: dependencyTarget) else {
                    throw LinkGeneratorError.missingProduct(name: dependencyTarget)
                }
                let buildFile = PBXBuildFile(
                    file: fileRef,
                    settings: ["ATTRIBUTES": ["CodeSignOnCopy", "RemoveHeadersOnCopy"]]
                )
                buildFile.applyCondition(condition, applicableTo: target)
                pbxproj.add(object: buildFile)
                embedPhase.files?.append(buildFile)
            case let .packageProduct(product, condition):
                guard let productRef = productRefs.first(where: { $0.productName == product }) else {
                    break
                }

                let buildFile = PBXBuildFile(
                    product: productRef,
                    settings: ["ATTRIBUTES": ["CodeSignOnCopy", "RemoveHeadersOnCopy"]]
                )
                buildFile.applyCondition(condition, applicableTo: target)
                pbxproj.add(object: buildFile)
                embedPhase.files?.append(buildFile)
            case let .foreignBuildOutput(path, linking, condition):
                if linking == .dynamic {
                    guard let fileRef = fileElements.file(path: path) else {
                        throw LinkGeneratorError.missingReference(path: path)
                    }
                    let buildFile = PBXBuildFile(
                        file: fileRef,
                        settings: ["ATTRIBUTES": ["CodeSignOnCopy", "RemoveHeadersOnCopy"]]
                    )
                    buildFile.applyCondition(condition, applicableTo: target)
                    pbxproj.add(object: buildFile)
                    embedPhase.files?.append(buildFile)
                }
            case .library, .bundle, .sdk, .macro:
                // Do nothing
                break
            }
        }

        if !frameworkReferences.isEmpty {
            let precompiledEmbedPhase = PBXShellScriptBuildPhase(name: "Embed Precompiled Frameworks")

            let script = try embedScriptGenerator.script(
                sourceRootPath: sourceRootPath,
                frameworkReferences: frameworkReferences,
                includeSymbolsInFileLists: !target.product.testsBundle
            )

            precompiledEmbedPhase.shellScript = script.script
            precompiledEmbedPhase.inputPaths = script.inputPaths
                .map { "$(SRCROOT)/\($0.pathString)" }
            precompiledEmbedPhase.outputPaths = script.outputPaths

            pbxproj.add(object: precompiledEmbedPhase)
            pbxTarget.buildPhases.append(precompiledEmbedPhase)
        }

        pbxproj.add(object: embedPhase)
        pbxTarget.buildPhases.append(embedPhase)
    }

    func setupHeadersSearchPath(
        target: Target,
        pbxTarget: PBXTarget,
        sourceRootPath: AbsolutePath,
        path: AbsolutePath,
        graphTraverser: GraphTraversing
    ) throws {
        let headersSearchPaths = graphTraverser.librariesPublicHeadersFolders(path: path, name: target.name).sorted()
        try setup(
            setting: "HEADER_SEARCH_PATHS",
            paths: headersSearchPaths.map(LinkGeneratorPath.absolutePath),
            pbxTarget: pbxTarget,
            sourceRootPath: sourceRootPath
        )
    }

    func setupLibrarySearchPaths(
        target: Target,
        pbxTarget: PBXTarget,
        sourceRootPath: AbsolutePath,
        path: AbsolutePath,
        graphTraverser: GraphTraversing
    ) throws {
        let librarySearchPaths = try graphTraverser.librariesSearchPaths(path: path, name: target.name).sorted()
        let paths: [LinkGeneratorPath] = librarySearchPaths.map(LinkGeneratorPath.absolutePath)
        try setup(
            setting: "LIBRARY_SEARCH_PATHS",
            paths: paths,
            pbxTarget: pbxTarget,
            sourceRootPath: sourceRootPath
        )

        if target.canLinkStaticProducts() {
            try setupSwiftToolchainLinkerSearchPath(pbxTarget: pbxTarget)
        }
    }

    private func setupSwiftToolchainLinkerSearchPath(pbxTarget: PBXTarget) throws {
        guard let configurationList = pbxTarget.buildConfigurationList else {
            throw LinkGeneratorError.missingConfigurationList(targetName: pbxTarget.name)
        }
        let swiftToolchainSearchPath = "-L$(DT_TOOLCHAIN_DIR)/usr/lib/swift/$(PLATFORM_NAME)"
        for configuration in configurationList.buildConfigurations {
            let existingFlags = configuration.buildSettings["OTHER_LDFLAGS"]
            var flags: [String]
            switch existingFlags {
            case let .array(existing):
                flags = existing
            case let .string(existing):
                flags = [existing]
            case .none:
                flags = ["$(inherited)"]
            }
            if !flags.contains(swiftToolchainSearchPath) {
                flags.append(swiftToolchainSearchPath)
            }
            configuration.buildSettings["OTHER_LDFLAGS"] = .array(flags)
        }
    }

    func setupSwiftIncludePaths(
        target: Target,
        pbxTarget: PBXTarget,
        sourceRootPath: AbsolutePath,
        path: AbsolutePath,
        graphTraverser: GraphTraversing
    ) throws {
        let swiftIncludePathsBySDKCondition = Dictionary(
            grouping: graphTraverser.librariesSwiftIncludePaths(path: path, name: target.name),
            by: \.sdkCondition
        )
        for (sdkCondition, swiftIncludePaths) in swiftIncludePathsBySDKCondition {
            try setup(
                setting: sdkCondition.map { "SWIFT_INCLUDE_PATHS[\($0)]" } ?? "SWIFT_INCLUDE_PATHS",
                paths: swiftIncludePaths.map(\.path).sorted().map(LinkGeneratorPath.absolutePath),
                pbxTarget: pbxTarget,
                sourceRootPath: sourceRootPath
            )
        }
    }

    func setupRunPathSearchPaths(
        target: Target,
        pbxTarget: PBXTarget,
        sourceRootPath: AbsolutePath,
        path: AbsolutePath,
        graphTraverser: GraphTraversing
    ) throws {
        let runPathSearchPaths = graphTraverser.runPathSearchPaths(path: path, name: target.name).sorted()
        try setup(
            setting: "LD_RUNPATH_SEARCH_PATHS",
            paths: runPathSearchPaths.map(LinkGeneratorPath.absolutePath),
            pbxTarget: pbxTarget,
            sourceRootPath: sourceRootPath
        )
    }

    private func setup(
        setting name: String,
        paths: [LinkGeneratorPath],
        pbxTarget: PBXTarget,
        sourceRootPath: AbsolutePath
    ) throws {
        guard let configurationList = pbxTarget.buildConfigurationList else {
            throw LinkGeneratorError.missingConfigurationList(targetName: pbxTarget.name)
        }
        guard !paths.isEmpty else {
            return
        }
        let value = SettingValue
            .array(["$(inherited)"] + Set(paths.map { $0.xcodeValue(sourceRootPath: sourceRootPath) }).sorted())
        let newSetting = [name: value]
        let helper = SettingsHelper()
        for configuration in configurationList.buildConfigurations {
            try helper.extend(buildSettings: &configuration.buildSettings, with: newSetting)
        }
    }

    private func setup(
        setting name: String,
        values: [String],
        pbxTarget: PBXTarget
    ) throws {
        guard let configurationList = pbxTarget.buildConfigurationList else {
            throw LinkGeneratorError.missingConfigurationList(targetName: pbxTarget.name)
        }
        let value = SettingValue.array(["$(inherited)"] + values)
        let newSetting = [name: value]
        let helper = SettingsHelper()
        for configuration in configurationList.buildConfigurations {
            try helper.extend(buildSettings: &configuration.buildSettings, with: newSetting)
        }
    }

    func generateLinkingPhase(
        target: Target,
        pbxTarget: PBXTarget,
        pbxproj: PBXProj,
        fileElements: ProjectFileElements,
        path: AbsolutePath,
        graphTraverser: GraphTraversing
    ) throws {
        let linkableDependencies = try graphTraverser.linkableDependencies(path: path, name: target.name).sorted()

        let buildPhase = PBXFrameworksBuildPhase()
        pbxproj.add(object: buildPhase)
        pbxTarget.buildPhases.append(buildPhase)

        // `files` is computed from object references, so every append through it rebuilds the whole array.
        // Appending in batches keeps linking linear in the number of dependencies.
        var pendingBuildFiles: [PBXBuildFile] = []
        func flushPendingBuildFiles() {
            guard !pendingBuildFiles.isEmpty else { return }
            buildPhase.files?.append(contentsOf: pendingBuildFiles)
            pendingBuildFiles.removeAll()
        }

        func addBuildFile(
            _ path: AbsolutePath,
            condition: PlatformCondition?,
            status: LinkingStatus = .required
        ) throws {
            guard status != .none else { return }
            guard let fileRef = fileElements.file(path: path) else {
                throw LinkGeneratorError.missingReference(path: path)
            }
            var settings: [String: BuildFileSetting]?
            if status == .optional {
                settings = ["ATTRIBUTES": ["Weak"]]
            }
            let buildFile = PBXBuildFile(file: fileRef, settings: settings)
            buildFile.applyCondition(condition, applicableTo: target)
            pbxproj.add(object: buildFile)
            pendingBuildFiles.append(buildFile)
        }

        for dependency in linkableDependencies {
            switch dependency {
            case let .framework(path, _, _, _, _, _, _, status, condition):
                try addBuildFile(path, condition: condition, status: status)
            case let .library(path, _, _, _, condition):
                try addBuildFile(path, condition: condition)
            case let .xcframework(path, _, _, status, condition):
                try addBuildFile(path, condition: condition, status: status)
            case let .foreignBuildOutput(path, _, condition):
                try addBuildFile(path, condition: condition)
            case .bundle, .macro:
                break
            case let .packageProduct(product, condition):
                // Appends to this phase directly, after the files added so far.
                flushPendingBuildFiles()
                try pbxTarget.addSwiftPackageProduct(
                    productName: product,
                    role: .link,
                    pbxproj: pbxproj,
                    target: target,
                    condition: condition
                )
            case let .product(dependencyTarget, _, status, condition):
                guard status != .none else { continue }
                guard let fileRef = fileElements.product(target: dependencyTarget) else {
                    throw LinkGeneratorError.missingProduct(name: dependencyTarget)
                }
                let settings: [String: BuildFileSetting]? = status == .optional ? ["ATTRIBUTES": ["Weak"]] : nil
                let buildFile = PBXBuildFile(file: fileRef, settings: settings)
                buildFile.applyCondition(condition, applicableTo: target)
                pbxproj.add(object: buildFile)
                pendingBuildFiles.append(buildFile)
            case let .sdk(sdkPath, sdkStatus, _, condition):
                guard sdkStatus != .none else { continue }
                guard let fileRef = fileElements.sdk(path: sdkPath) else {
                    throw LinkGeneratorError.missingReference(path: sdkPath)
                }

                let buildFile = createSDKBuildFile(for: fileRef, status: sdkStatus)
                buildFile.applyCondition(condition, applicableTo: target)
                pbxproj.add(object: buildFile)
                pendingBuildFiles.append(buildFile)
            }
        }
        flushPendingBuildFiles()
    }

    func generateCopyProductsBuildPhase(
        path: AbsolutePath,
        target: Target,
        graphTraverser: GraphTraversing,
        pbxTarget: PBXTarget,
        pbxproj: PBXProj,
        fileElements: ProjectFileElements
    ) throws {
        let dependencies = graphTraverser.copyProductDependencies(path: path, name: target.name).sorted()

        // If the current target, which is non-shared (e.g., static lib), depends on other focused targets which
        // include Swift code, we must ensure those are treated as dependencies so that Xcode builds the targets
        // in the correct order. Unfortunately, those deps can be part of other projects which would require
        // cross-project references.
        //
        // Thankfully, there's an easy workaround because we can just create a phony copy phase which depends on
        // the outputs of the deps (i.e., the static libs). The copy phase will effectively say "Copy libX.a from
        // Products Dir into Products Dir" which is a nop. To be on the safe side, we're explicitly marking the
        // copy phase as only running for deployment postprocessing (i.e., "Copy only when installing") and
        // disabling deployment postprocessing (it's enabled by default for release builds).
        //
        // This technique also allows resource bundles that reside in different projects to get built ahead of the
        // "Copy Bundle Resources" phase.
        try generateDependenciesBuildPhase(
            dependencies: dependencies,
            dstSubfolderSpec: .productsDirectory,
            buildPhaseName: "Dependencies",
            target: target,
            pbxTarget: pbxTarget,
            pbxproj: pbxproj,
            fileElements: fileElements
        )

        // For static framewor/library XCFrameworks, we need Xcode to process it to extract the
        // the relevant product within it based on the architecture and place in
        // the products directory. This allows the current target to see the symbols from the XCFramework.
        //
        // Copying to products is not a nop like it is for regular static targets due to the processing step,
        // applying the same technique results in the following error:
        //
        // ```
        // Multiple commands produce  ...
        // ```
        // A slightly different build phase is needed, where the destination is unique per target (this does
        // lead to some wasted derrived data disk space, but only when archiving to limit impact).
        // As of Xcode 14.2, this seems to achieve the desired effect of getting Xcode to process the XCFramework
        // without explicitly linking it nor producing the multiple commands error.
        try generateStaticXCFrameworksDependenciesBuildPhase(
            dependencies: dependencies,
            pbxTarget: pbxTarget,
            pbxproj: pbxproj,
            target: target,
            fileElements: fileElements
        )
    }

    private func generateDependenciesBuildPhase(
        dependencies: [GraphDependencyReference],
        dstSubfolderSpec: PBXCopyFilesBuildPhase.SubFolder,
        buildPhaseName: String,
        target: Target,
        pbxTarget: PBXTarget,
        pbxproj: PBXProj,
        fileElements: ProjectFileElements
    ) throws {
        var files: [PBXBuildFile] = []

        for dependency in dependencies.sorted() {
            switch dependency {
            case let .product(target: dependencyTarget, _, _, condition: condition):
                guard let fileRef = fileElements.product(target: dependencyTarget) else {
                    throw LinkGeneratorError.missingProduct(name: dependencyTarget)
                }

                let buildFile = PBXBuildFile(file: fileRef)
                buildFile.applyCondition(condition, applicableTo: target)
                pbxproj.add(object: buildFile)
                files.append(buildFile)
            case let .framework(path: path, _, _, _, _, _, _, _, condition),
                 let .library(path: path, _, _, _, condition):
                guard let fileRef = fileElements.file(path: path) else {
                    throw LinkGeneratorError.missingReference(path: path)
                }
                let buildFile = PBXBuildFile(file: fileRef)
                buildFile.applyCondition(condition, applicableTo: target)
                pbxproj.add(object: buildFile)
                files.append(buildFile)
            default:
                break
            }
        }

        // Nothing to link, move on.
        if files.isEmpty {
            return
        }

        let buildPhase = PBXCopyFilesBuildPhase(
            dstPath: nil,
            dstSubfolderSpec: dstSubfolderSpec,
            name: buildPhaseName,
            buildActionMask: 8,
            files: files,
            runOnlyForDeploymentPostprocessing: true
        )

        pbxproj.add(object: buildPhase)
        pbxTarget.buildPhases.append(buildPhase)
    }

    private func generateStaticXCFrameworksDependenciesBuildPhase(
        dependencies: [GraphDependencyReference],
        pbxTarget: PBXTarget,
        pbxproj: PBXProj,
        target: Target,
        fileElements: ProjectFileElements
    ) throws {
        var files: [PBXBuildFile] = []

        for dependency in dependencies.sorted() {
            switch dependency {
            case let .xcframework(path: path, _, _, _, condition):
                guard let fileRef = fileElements.file(path: path) else {
                    throw LinkGeneratorError.missingReference(path: path)
                }
                let buildFile = PBXBuildFile(file: fileRef)
                buildFile.applyCondition(condition, applicableTo: target)
                pbxproj.add(object: buildFile)
                files.append(buildFile)
            default:
                break
            }
        }

        if files.isEmpty {
            return
        }

        // Need a unique (but stable) destination path per target
        // to avoid "multiple commands produce:" errors in Xcode
        let buildPhase = PBXCopyFilesBuildPhase(
            dstPath: "_StaticXCFrameworkDependencies/\(target.name)",
            dstSubfolderSpec: .productsDirectory,
            name: "Static XCFramework Dependencies",
            buildActionMask: 8,
            files: files,
            runOnlyForDeploymentPostprocessing: true
        )

        pbxproj.add(object: buildPhase)
        pbxTarget.buildPhases.append(buildPhase)
    }

    func createSDKBuildFile(for fileReference: PBXFileReference, status: LinkingStatus) -> PBXBuildFile {
        var settings: [String: BuildFileSetting]?
        if status == .optional {
            settings = ["ATTRIBUTES": ["Weak"]]
        }
        return PBXBuildFile(
            file: fileReference,
            settings: settings
        )
    }
}

extension PBXTarget {
    enum SwiftPackageProductRole {
        case buildOnly
        case link
        case plugin
    }

    func addSwiftPackageProduct(
        productName: String,
        role: SwiftPackageProductRole,
        pbxproj: PBXProj,
        target: Target,
        condition: PlatformCondition?
    ) throws {
        let productDependency = XCSwiftPackageProductDependency(productName: productName, isPlugin: role == .plugin)
        pbxproj.add(object: productDependency)

        switch role {
        case .buildOnly, .plugin:
            let targetDependency = PBXTargetDependency(product: productDependency)
            if role == .buildOnly {
                targetDependency.applyCondition(condition, applicableTo: target)
                // Preserve the package product dependency for package-imparted compiler settings.
                if packageProductDependencies == nil {
                    packageProductDependencies = []
                }
                packageProductDependencies?.append(productDependency)
            }
            pbxproj.add(object: targetDependency)

            dependencies.append(targetDependency)
        case .link:
            // Build file
            let buildFile = PBXBuildFile(product: productDependency)
            buildFile.applyCondition(condition, applicableTo: target)
            pbxproj.add(object: buildFile)

            if packageProductDependencies == nil {
                packageProductDependencies = []
            }
            packageProductDependencies?.append(productDependency)

            // Link the product
            guard let frameworksBuildPhase = try frameworksBuildPhase() else {
                throw "No frameworks build phase"
            }

            frameworksBuildPhase.files?.append(buildFile)
        }
    }
}
