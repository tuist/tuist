import Foundation
import Path
import TuistConstants
import TuistCore
import TuistLogging
import TuistSupport
import XcodeGraph
import XcodeProj

public enum GroupFileElement: Hashable {
    case file(path: AbsolutePath, group: ProjectGroup)
    /// A compiler reference whose file is already visible inside a folder reference.
    case buildFile(path: AbsolutePath, group: ProjectGroup, sourceRoot: AbsolutePath)
    case folder(path: AbsolutePath, group: ProjectGroup)
    case synchronizedFolder(path: AbsolutePath, group: ProjectGroup)

    init(_ fileElement: FileElement, group: ProjectGroup) {
        switch fileElement {
        case let .file(path): self = .file(path: path, group: group)
        case let .folderReference(path): self = .folder(path: path, group: group)
        }
    }

    init(_ resourceFileElement: ResourceFileElement, group: ProjectGroup) {
        switch resourceFileElement {
        case let .file(path, _, _): self = .file(path: path, group: group)
        case let .folderReference(path, _, _): self = .folder(path: path, group: group)
        }
    }

    init?(_ copyFileElement: CopyFileElement, group: ProjectGroup) {
        switch copyFileElement {
        case let .file(path, _, _): self = .file(path: path, group: group)
        case let .folderReference(path, _, _): self = .folder(path: path, group: group)
        case .buildProduct: return nil
        }
    }

    var path: AbsolutePath {
        switch self {
        case let .file(path, _): return path
        case let .buildFile(path, _, _): return path
        case let .folder(path, _): return path
        case let .synchronizedFolder(path, _): return path
        }
    }

    var group: ProjectGroup {
        switch self {
        case let .file(_, group): return group
        case let .buildFile(_, group, _): return group
        case let .folder(_, group): return group
        case let .synchronizedFolder(_, group): return group
        }
    }

    var isBuildFile: Bool {
        if case .buildFile = self { return true }
        return false
    }
}

// swiftlint:disable:next type_body_length
class ProjectFileElements {
    // MARK: - Static

    // swiftlint:disable:next force_try
    static let localizedRegex = try! NSRegularExpression(
        pattern: "(.+\\.lproj)/.+",
        options: []
    )

    private static let localizedGroupExtensions = [
        "storyboard",
        "strings",
        "xib",
        "intentdefinition",
    ]

    // MARK: - Attributes

    var elements: [AbsolutePath: PBXFileElement] = [:]
    var folderReferences: [AbsolutePath: PBXFileReference] = [:]
    var products: [String: PBXFileReference] = [:]
    var compiled: [AbsolutePath: PBXFileReference] = [:]
    var knownRegions: Set<String> = Set([])
    private let cacheDirectoriesProvider: CacheDirectoriesProviding
    private var swiftPackageManagerScratchDirectories: Set<AbsolutePath>

    // MARK: - Init

    init(
        _ elements: [AbsolutePath: PBXFileElement] = [:],
        cacheDirectoriesProvider: CacheDirectoriesProviding = CacheDirectoriesProvider(),
        swiftPackageManagerScratchDirectories: Set<AbsolutePath> = []
    ) {
        self.elements = elements
        self.cacheDirectoriesProvider = cacheDirectoriesProvider
        self.swiftPackageManagerScratchDirectories = swiftPackageManagerScratchDirectories
    }

    func generateProjectFiles(
        project: Project,
        graphTraverser: GraphTraversing,
        groups: ProjectGroups,
        pbxproj: PBXProj
    ) throws {
        swiftPackageManagerScratchDirectories.formUnion(
            graphTraverser.projects.values.compactMap(\.swiftPackageManagerScratchDirectory)
        )
        var files = Set<GroupFileElement>()

        for target in project.targets.values.sorted() {
            try files.formUnion(targetFiles(target: target, project: project))
        }
        let projectFileElements = projectFiles(project: project)
        files.formUnion(projectFileElements)

        // The first element for a path wins, and sets iterate in a different order in every process. A file can be
        // compile-only in one target and a regular file in another, like an asset catalog that a SwiftPM C-family
        // module shares with its resource bundle, so the regular element always goes first.
        let sortedFiles = files.sorted { one, two -> Bool in
            one.path == two.path ? !one.isBuildFile && two.isBuildFile : one.path < two.path
        }

        // Files
        try generate(
            files: sortedFiles,
            groups: groups,
            pbxproj: pbxproj,
            sourceRootPath: project.sourceRootPath
        )

        // Products
        let directProducts = project.targets.values.map {
            GraphDependencyReference.product(
                target: $0.name, productName: $0.productNameWithExtension, condition: nil
            )
        }

        // Dependencies
        Logger.current.debug("Fetching all project dependencies for \(project.name)")
        let dependencies = try graphTraverser.allProjectDependencies(path: project.path).sorted()
        Logger.current.debug("Fetched \(dependencies.count) dependencies for \(project.name)")

        try generate(
            dependencyReferences: Set(directProducts + dependencies),
            groups: groups,
            pbxproj: pbxproj,
            sourceRootPath: project.sourceRootPath,
            filesGroup: project.filesGroup
        )
    }

    func projectFiles(project: Project) -> Set<GroupFileElement> {
        var fileElements = Set<GroupFileElement>()

        // Config files
        // xcconfigs inside a buildable folder are referenced through an anchored baseConfigurationReference, so a flat
        // file reference would duplicate them at the project root (see `targetFiles`).
        let buildableFolderPaths = project.targets.values.flatMap { $0.buildableFolders.map(\.path) }
        let configFiles = project.settings.configurations.values.compactMap { $0?.xcconfig }
            .filter { xcconfig in !buildableFolderPaths.contains { xcconfig.isDescendant(of: $0) } }

        fileElements.formUnion(
            configFiles.map {
                GroupFileElement.file(path: $0, group: project.filesGroup)
            }
        )

        // Additional files
        fileElements.formUnion(
            project.additionalFiles.map {
                GroupFileElement($0, group: project.filesGroup)
            }
        )

        // Add the .storekit files if needed. StoreKit files must be added to the
        // project/workspace so that the scheme can correctly reference them.
        // In case the configuration already contains such file, we should avoid adding it twice
        let storekitFiles = project.schemes.compactMap { scheme -> GroupFileElement? in
            guard let path = scheme.runAction?.options.storeKitConfigurationPath else { return nil }
            return GroupFileElement.file(path: path, group: project.filesGroup)
        }

        fileElements.formUnion(storekitFiles)

        // Add the .xctestplan files. Generated plans are written as side effects after the project,
        // so without a file element they never appear in the navigator even though the scheme
        // references them. Plans inside a buildable folder are already surfaced by that folder.
        let testPlanFiles = project.schemes.flatMap { scheme -> [AbsolutePath] in
            (scheme.testAction?.testPlans ?? []).map(\.path)
        }
        .filter { planPath in !buildableFolderPaths.contains { planPath.isDescendant(of: $0) } }
        .map { GroupFileElement.file(path: $0, group: project.filesGroup) }

        fileElements.formUnion(testPlanFiles)

        // Add the .gpx files if needed. GPS Exchange files must be added to the
        // project/workspace so that the scheme can correctly reference them.
        // In case the configuration already contains such file, we should avoid adding it twice
        let runActionGPXFiles = gpxFilesForRunAction(
            in: project.schemes, filesGroup: project.filesGroup
        )
        fileElements.formUnion(runActionGPXFiles)

        let testActionGPXFiles = gpxFilesForTestAction(
            in: project.schemes, filesGroup: project.filesGroup
        )
        fileElements.formUnion(testActionGPXFiles)

        return fileElements
    }

    func targetSynchronizedGroups(target: Target, project: Project) throws -> Set<GroupFileElement> {
        var groups = Set<GroupFileElement>()
        groups.formUnion(
            target.buildableFolders.map {
                GroupFileElement.synchronizedFolder(
                    path: $0.path,
                    group: project.filesGroup
                )
            }
        )
        return groups
    }

    /// XcodeProj assigns stable file IDs while walking navigator groups. Temporarily expose
    /// compile-only references to that walk, then keep them out of the serialized navigator.
    func finalizeBuildFileReferences(in pbxproj: PBXProj, mainGroup: PBXGroup) throws {
        let references = elements.values.compactMap { $0 as? PBXFileReference }
            .filter { $0.sourceTree == .sourceRoot && $0.uuid.hasPrefix("TEMP_") }
            .sorted { ($0.path ?? "") < ($1.path ?? "") }
        guard !references.isEmpty else { return }
        let children = mainGroup.children
        mainGroup.children += references
        defer { mainGroup.children = children }
        _ = try pbxproj.dataRepresentation(outputSettings: PBXOutputSettings())
    }

    func targetFiles(target: Target, project: Project) throws -> Set<GroupFileElement> {
        var files = Set<AbsolutePath>()
        files.formUnion(target.sources.map(\.path))
        files.formUnion(target.playgrounds)

        if let headers = target.headers, headers.sourceLayout == nil {
            files.formUnion(headers.public)
            files.formUnion(headers.private)
            files.formUnion(headers.project)
        }

        // Support files
        // Info.plist, entitlements and xcconfig paths are surfaced to Xcode through build settings
        // (INFOPLIST_FILE, CODE_SIGN_ENTITLEMENTS) or an anchored baseConfigurationReference, so when they live inside
        // a buildable folder they are already visible nested in the synchronized group. Adding a flat file reference
        // here would duplicate them at the project root.
        if let infoPlist = target.infoPlist, let path = infoPlist.path, !isInsideBuildableFolder(path, of: target) {
            files.insert(path)
        }

        if let entitlements = target.entitlements, let path = entitlements.path, !isInsideBuildableFolder(path, of: target) {
            files.insert(path)
        }

        // Config files
        target.settings?.configurations.xcconfigs().forEach { configFilePath in
            guard !isInsideBuildableFolder(configFilePath, of: target) else { return }
            files.insert(configFilePath)
        }

        // Additional files
        files.formUnion(target.additionalFiles.map(\.path))

        // Elements
        var elements = Set<GroupFileElement>()
        let headerTree = target.headers?.sourceLayout.map { Self.headerTree(root: $0.root) } ?? (folders: [], files: [])
        elements.formUnion(headerTree.folders.map { .folder(path: $0, group: target.filesGroup) })
        files.formUnion(headerTree.files)
        elements.formUnion(files.map { path in
            if headerTree.folders.contains(where: { path.isDescendant(of: $0) }) {
                return GroupFileElement.buildFile(
                    path: path,
                    group: target.filesGroup,
                    sourceRoot: project.xcodeProjPath.parentDirectory
                )
            }
            return GroupFileElement.file(path: path, group: target.filesGroup)
        })
        // Core Data models need their version group even inside a header tree: like SwiftPM's PIF builder, the module
        // (for code generation) and its resource bundle share one reference to the model.
        //   - https://github.com/swiftlang/swift-package-manager/blob/main/Sources/SwiftBuildSupport/PackagePIFProjectBuilder.swift#L300-L314
        let coreDataPaths = target.coreDataModels.flatMap { [$0.path] + $0.versions }
        elements.formUnion(coreDataPaths.map { GroupFileElement.file(path: $0, group: target.filesGroup) })
        elements.formUnion(
            target.resources.resources.map {
                GroupFileElement($0, group: target.filesGroup)
            }
        )
        try elements.formUnion(targetSynchronizedGroups(target: target, project: project))

        for copyFile in target.copyFiles {
            elements.formUnion(
                copyFile.files.compactMap {
                    GroupFileElement(
                        $0,
                        group: target.filesGroup
                    )
                }
            )
        }

        return elements
    }

    /// The references that make a SwiftPM target's header tree visible without adding its headers to build planning.
    /// Xcode resolves a referenced folder that directly contains `Package.swift` as a local package, along with its
    /// dependencies, so a package directory (the root of a target declared with `path: "."`) is referenced through its
    /// contents instead. Hidden entries, manifests, and wrapper directories such as `.xcodeproj`, which Xcode would open
    /// by their extension, are left out.
    private static func headerTree(root: AbsolutePath) -> (folders: [AbsolutePath], files: [AbsolutePath]) {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: root.appending(component: "Package.swift").pathString),
              let children = try? fileManager.contentsOfDirectory(atPath: root.pathString)
        else { return ([root], []) }
        var tree: (folders: [AbsolutePath], files: [AbsolutePath]) = ([], [])
        for child in children.sorted()
            where !child.hasPrefix(".") && child != "Package.swift" && !child.hasPrefix("Package@swift-")
        {
            let path = root.appending(component: child)
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: path.pathString, isDirectory: &isDirectory) else { continue }
            if !isDirectory.boolValue {
                tree.files.append(path)
            } else if path.extension == nil {
                let nested = headerTree(root: path)
                tree.folders += nested.folders
                tree.files += nested.files
            }
        }
        return tree
    }

    func generate(
        files: [GroupFileElement],
        groups: ProjectGroups,
        pbxproj: PBXProj,
        sourceRootPath: AbsolutePath
    ) throws {
        for file in files {
            try generate(
                fileElement: file, groups: groups, pbxproj: pbxproj, sourceRootPath: sourceRootPath
            )
        }
    }

    // swiftlint:disable:next function_body_length
    func generate(
        dependencyReferences: Set<GraphDependencyReference>,
        groups: ProjectGroups,
        pbxproj: PBXProj,
        sourceRootPath: AbsolutePath,
        filesGroup: ProjectGroup
    ) throws {
        for dependency in dependencyReferences.sorted() {
            switch dependency {
            case let .macro(path):
                try generatePrecompiledDependency(
                    path,
                    groups: groups,
                    pbxproj: pbxproj,
                    group: filesGroup,
                    sourceRootPath: sourceRootPath
                )
            case let .xcframework(path, expectedSignature, _, _, _):
                try generatePrecompiledDependency(
                    path,
                    expectedSignature: expectedSignature,
                    groups: groups,
                    pbxproj: pbxproj,
                    group: filesGroup,
                    sourceRootPath: sourceRootPath
                )
            case let .framework(path, _, _, _, _, _, _, _, _):
                try generatePrecompiledDependency(
                    path,
                    groups: groups,
                    pbxproj: pbxproj,
                    group: filesGroup,
                    sourceRootPath: sourceRootPath
                )
            case let .library(path, _, _, _, _):
                try generatePrecompiledDependency(
                    path,
                    groups: groups,
                    pbxproj: pbxproj,
                    group: filesGroup,
                    sourceRootPath: sourceRootPath
                )
            case let .bundle(path, _):
                try generatePrecompiledDependency(
                    path,
                    groups: groups,
                    pbxproj: pbxproj,
                    group: filesGroup,
                    sourceRootPath: sourceRootPath
                )
            case let .sdk(sdkNodePath, _, _, _):
                generateSDKFileElement(
                    sdkNodePath: sdkNodePath,
                    toGroup: groups.frameworks,
                    pbxproj: pbxproj
                )
            case let .product(target: target, productName: productName, _, _):
                try generateProduct(
                    targetName: target,
                    productName: productName,
                    groups: groups,
                    pbxproj: pbxproj
                )
            case let .foreignBuildOutput(path, _, _):
                try generatePrecompiledDependency(
                    path,
                    groups: groups,
                    pbxproj: pbxproj,
                    group: filesGroup,
                    sourceRootPath: sourceRootPath
                )
            case .packageProduct:
                break
            }
        }
    }

    func generatePrecompiledDependency(
        _ path: AbsolutePath,
        expectedSignature: String? = nil,
        groups: ProjectGroups,
        pbxproj: PBXProj,
        group: ProjectGroup,
        sourceRootPath: AbsolutePath
    ) throws {
        // Pre-compiled artifact from the cache
        let cacheDirectory = cacheDirectoriesProvider.cacheDirectory()
        let defaultSwiftPackageManagerScratchDirectory = sourceRootPath.appending(
            component: Constants.SwiftPackageManager.packageBuildDirectoryName
        )
        let isSwiftPackageManagerArtifact = swiftPackageManagerScratchDirectories.contains(where: {
            path.isDescendantOfOrEqual(to: $0)
        })
            || path.isDescendantOfOrEqual(to: defaultSwiftPackageManagerScratchDirectory)
        if path.pathString.contains(cacheDirectory.pathString) {
            guard compiled[path] == nil else {
                return
            }
            let fileElement = addFileElementWithAbsolutePath(
                from: sourceRootPath,
                fileAbsolutePath: path,
                name: path.basename,
                expectedSignature: expectedSignature,
                toGroup: groups.cachedFrameworks,
                pbxproj: pbxproj
            )
            compiled[path] = fileElement
        } else if isSwiftPackageManagerArtifact {
            guard compiled[path] == nil else {
                return
            }
            let fileElement = addFileElementWithAbsolutePath(
                from: sourceRootPath,
                fileAbsolutePath: path,
                name: path.basename,
                expectedSignature: expectedSignature,
                toGroup: groups.frameworks,
                pbxproj: pbxproj
            )
            compiled[path] = fileElement
        } else {
            let fileElement = GroupFileElement.file(path: path, group: group)
            try generate(
                fileElement: fileElement,
                expectedSignature: expectedSignature,
                groups: groups,
                pbxproj: pbxproj,
                sourceRootPath: sourceRootPath
            )
        }
    }

    private func generateProduct(
        targetName: String,
        productName: String,
        groups: ProjectGroups,
        pbxproj: PBXProj
    ) throws {
        guard products[targetName] == nil else { return }
        let fileType = try RelativePath(validating: productName).extension.flatMap {
            Xcode.filetype(extension: $0)
        }
        let fileReference = PBXFileReference(
            sourceTree: .buildProductsDir,
            explicitFileType: fileType,
            path: productName,
            includeInIndex: false
        )

        pbxproj.add(object: fileReference)
        groups.products.children.append(fileReference)
        products[targetName] = fileReference
    }

    func generate(
        fileElement: GroupFileElement,
        expectedSignature: String? = nil,
        groups: ProjectGroups,
        pbxproj: PBXProj,
        sourceRootPath: AbsolutePath
    ) throws {
        // The file already exists
        if elements[fileElement.path] != nil,
           !(fileElement.isFolderReference && folderReferences[fileElement.path] == nil)
        {
            return
        }

        let fileElementRelativeToSourceRoot = fileElement.path.relative(to: sourceRootPath)
        if case let .buildFile(_, _, projectDirectory) = fileElement {
            // Keep the reference needed by PBXSourcesBuildPhase without a second navigator
            // hierarchy. SOURCE_ROOT makes it independent of an enclosing PBXGroup.
            let reference = PBXFileReference(
                sourceTree: .sourceRoot,
                lastKnownFileType: fileElement.path.extension.flatMap { Xcode.filetype(extension: $0) },
                path: fileElement.path.relative(to: projectDirectory).pathString
            )
            pbxproj.add(object: reference)
            elements[fileElement.path] = reference
            return
        }
        let closestRelativeRelativePath =
            try closestRelativeElementPath(
                pathRelativeToSourceRoot: fileElementRelativeToSourceRoot
            )
        let closestRelativeAbsolutePath = sourceRootPath.appending(closestRelativeRelativePath)
        // Add the first relative element.
        let group: PBXGroup
        switch fileElement.group {
        case let .group(name: groupName):
            group = try groups.projectGroup(named: groupName)
        }
        let remainingRelativePaths = if closestRelativeAbsolutePath == fileElement.path {
            [RelativePath]()
        } else {
            try fileElement.path.relative(to: closestRelativeAbsolutePath).components
                .map { try RelativePath(validating: $0) }
        }
        let relativePaths = [closestRelativeRelativePath] + remainingRelativePaths
        var lastGroup: PBXGroup! = group
        var lastPath = sourceRootPath
        for relativePath in relativePaths.enumerated() {
            if lastGroup == nil { return }
            guard let element = addElement(
                fileElement,
                relativePath: relativePath.element,
                expectedSignature: expectedSignature,
                isLeaf: relativePath.offset == relativePaths.count - 1,
                from: lastPath,
                toGroup: lastGroup!,
                pbxproj: pbxproj
            )
            else {
                return
            }
            if element.path == fileElement.path {
                return
            }
            if element.element is PBXFileSystemSynchronizedRootGroup {
                addFileElementRelativeToGroup(
                    from: lastPath,
                    fileAbsolutePath: fileElement.path,
                    fileRelativePath: fileElement.path.relative(to: lastPath),
                    name: fileElement.path.basename,
                    expectedSignature: expectedSignature,
                    toGroup: lastGroup!,
                    pbxproj: pbxproj
                )
                return
            }
            lastGroup = element.element as? PBXGroup
            lastPath = element.path
        }
    }

    // MARK: - Internal

    @discardableResult func addElement(
        _ element: GroupFileElement,
        relativePath: RelativePath,
        expectedSignature: String? = nil,
        isLeaf: Bool,
        from: AbsolutePath,
        toGroup: PBXGroup,
        pbxproj: PBXProj
    ) -> (element: PBXFileElement, path: AbsolutePath)? {
        let absolutePath = from.appending(relativePath)
        let isFolderReferenceLeaf = if isLeaf,
                                       case let GroupFileElement.folder(path: folderPath, _) = element,
                                       folderPath == absolutePath
        {
            true
        } else {
            false
        }

        if !isFolderReferenceLeaf, elements[absolutePath] != nil {
            return (element: elements[absolutePath]!, path: from.appending(relativePath))
        }

        // If the path is ../../xx we specify the name
        // to prevent Xcode from using that as a name.
        var name: String?
        let components = relativePath.components
        if components.count != 1 {
            name = components.last!
        }

        // Synchronized group
        if isLocalized(path: absolutePath) {
            // Localized container (e.g. /path/to/en.lproj) we don't add it directly
            // an element will get added once the next path component is evaluated
            //
            // note: assumption here is a path to a nested resource is always provided
            return (element: toGroup, path: absolutePath)
        } else if isLocalized(path: from) {
            // Localized file (e.g. /path/to/en.lproj/foo.png)
            addLocalizedFile(
                localizedFile: absolutePath,
                toGroup: toGroup,
                pbxproj: pbxproj
            )
            return nil
        } else if isVersionGroup(path: absolutePath) {
            return addVersionGroupElement(
                from: from,
                folderAbsolutePath: absolutePath,
                folderRelativePath: relativePath,
                name: name,
                toGroup: toGroup,
                pbxproj: pbxproj
            )
        } else if !isLeaf {
            return addGroupElement(
                from: from,
                folderAbsolutePath: absolutePath,
                folderRelativePath: relativePath,
                name: name,
                toGroup: toGroup,
                pbxproj: pbxproj
            )
        } else if case let GroupFileElement.synchronizedFolder(path: absolutePath, _) = element {
            return addSynchronizedGroupElement(
                from: from,
                folderAbsolutePath: absolutePath,
                folderRelativePath: relativePath,
                name: name,
                toGroup: toGroup,
                pbxproj: pbxproj
            )
        } else if isFolderReferenceLeaf {
            if let fileReference = folderReferences[absolutePath] {
                return (element: fileReference, path: absolutePath)
            }
            addFolderReferenceElementRelativeToGroup(
                from: from,
                folderAbsolutePath: absolutePath,
                folderRelativePath: relativePath,
                name: name,
                toGroup: toGroup,
                pbxproj: pbxproj
            )
            return nil
        } else {
            addFileElementRelativeToGroup(
                from: from,
                fileAbsolutePath: absolutePath,
                fileRelativePath: relativePath,
                name: name,
                expectedSignature: expectedSignature,
                toGroup: toGroup,
                pbxproj: pbxproj
            )
            return nil
        }
    }

    func addLocalizedFile(
        localizedFile: AbsolutePath,
        toGroup: PBXGroup,
        pbxproj: PBXProj
    ) {
        // e.g.
        // from: resources/en.lproj/
        // localizedFile: resources/en.lproj/App.strings
        let fileName = localizedFile.basename // e.g. App.strings
        let localizedContainer = localizedFile.parentDirectory // e.g. resources/en.lproj
        let variantGroupPath = localizedContainer
            .parentDirectory
            .appending(component: fileName) // e.g. resources/App.strings

        let variantGroup: PBXVariantGroup
        if let existingVariantGroup = self.variantGroup(containing: localizedFile) {
            variantGroup = existingVariantGroup.group
            // For variant groups formed by Interface Builder files (.xib or .storyboard) and corresponding .strings
            // files, name and path of the group must have the extension of the Interface Builder file. Since the order
            // in which such groups are formed is not deterministic, we must change the name and path here as necessary.
            if ["xib", "storyboard"].contains(localizedFile.extension),
               !variantGroup.nameOrPath.hasSuffix(fileName)
            {
                variantGroup.name = fileName
                elements[existingVariantGroup.path] = nil
                elements[variantGroupPath] = variantGroup
            }
        } else {
            variantGroup = addVariantGroup(
                variantGroupPath: variantGroupPath,
                localizedName: fileName,
                toGroup: toGroup,
                pbxproj: pbxproj
            )
        }

        // Localized element
        addLocalizedFileElement(
            localizedFile: localizedFile,
            variantGroup: variantGroup,
            localizedContainer: localizedContainer,
            pbxproj: pbxproj
        )
    }

    private func addVariantGroup(
        variantGroupPath: AbsolutePath,
        localizedName: String,
        toGroup: PBXGroup,
        pbxproj: PBXProj
    ) -> PBXVariantGroup {
        let variantGroup = PBXVariantGroup(children: [], sourceTree: .group, name: localizedName)
        pbxproj.add(object: variantGroup)
        toGroup.children.append(variantGroup)
        elements[variantGroupPath] = variantGroup
        return variantGroup
    }

    private func addLocalizedFileElement(
        localizedFile: AbsolutePath,
        variantGroup: PBXVariantGroup,
        localizedContainer: AbsolutePath,
        pbxproj: PBXProj
    ) {
        let localizedFilePath = localizedFile.relative(to: localizedContainer.parentDirectory)
        let lastKnownFileType = localizedFile.extension.flatMap { Xcode.filetype(extension: $0) }
        let language = localizedContainer.basenameWithoutExt
        let localizedFileReference = PBXFileReference(
            sourceTree: .group,
            name: language,
            lastKnownFileType: lastKnownFileType,
            path: localizedFilePath.pathString
        )
        pbxproj.add(object: localizedFileReference)
        variantGroup.children.append(localizedFileReference)
        knownRegions.insert(language)
    }

    func addVersionGroupElement(
        from: AbsolutePath,
        folderAbsolutePath: AbsolutePath,
        folderRelativePath: RelativePath,
        name: String?,
        toGroup: PBXGroup,
        pbxproj: PBXProj
    ) -> (element: PBXFileElement, path: AbsolutePath) {
        let group = XCVersionGroup(
            currentVersion: nil,
            path: folderRelativePath.pathString,
            name: name,
            sourceTree: .group,
            versionGroupType: versionGroupType(for: folderRelativePath)
        )
        pbxproj.add(object: group)
        toGroup.children.append(group)
        elements[folderAbsolutePath] = group
        return (element: group, path: from.appending(folderRelativePath))
    }

    func addSynchronizedGroupElement(
        from: AbsolutePath,
        folderAbsolutePath: AbsolutePath,
        folderRelativePath: RelativePath,
        name: String?,
        toGroup: PBXGroup,
        pbxproj: PBXProj
    ) -> (element: PBXFileElement, path: AbsolutePath) {
        let group = PBXFileSystemSynchronizedRootGroup(
            sourceTree: .group, path: folderRelativePath.pathString, name: name
        )
        pbxproj.add(object: group)
        toGroup.children.append(group)
        elements[folderAbsolutePath] = group
        return (element: group, path: from.appending(folderRelativePath))
    }

    func addGroupElement(
        from: AbsolutePath,
        folderAbsolutePath: AbsolutePath,
        folderRelativePath: RelativePath,
        name: String?,
        toGroup: PBXGroup,
        pbxproj: PBXProj
    ) -> (element: PBXFileElement, path: AbsolutePath) {
        let group = PBXGroup(
            children: [], sourceTree: .group, name: name, path: folderRelativePath.pathString
        )
        pbxproj.add(object: group)
        toGroup.children.append(group)
        elements[folderAbsolutePath] = group
        return (element: group, path: from.appending(folderRelativePath))
    }

    func addFileElementRelativeToGroup(
        from _: AbsolutePath,
        fileAbsolutePath: AbsolutePath,
        fileRelativePath: RelativePath,
        name: String?,
        expectedSignature: String? = nil,
        toGroup: PBXGroup,
        pbxproj: PBXProj
    ) {
        let lastKnownFileType = fileAbsolutePath.extension.flatMap { Xcode.filetype(extension: $0) }
        let file = PBXFileReference(
            sourceTree: .group,
            name: name,
            lastKnownFileType: lastKnownFileType,
            path: fileRelativePath.pathString,
            expectedSignature: expectedSignature,
            xcLanguageSpecificationIdentifier:
            xcLanguageSpecificationIdentifierFromLastKnownFileType(lastKnownFileType)
        )
        pbxproj.add(object: file)
        toGroup.children.append(file)
        elements[fileAbsolutePath] = file
    }

    func addFolderReferenceElementRelativeToGroup(
        from _: AbsolutePath,
        folderAbsolutePath: AbsolutePath,
        folderRelativePath: RelativePath,
        name: String?,
        toGroup: PBXGroup,
        pbxproj: PBXProj
    ) {
        let file = PBXFileReference(
            sourceTree: .group,
            name: name,
            path: folderRelativePath.pathString
        )
        pbxproj.add(object: file)
        toGroup.children.append(file)
        folderReferences[folderAbsolutePath] = file
    }

    @discardableResult
    func addFileElementWithAbsolutePath(
        from _: AbsolutePath,
        fileAbsolutePath: AbsolutePath,
        name: String?,
        expectedSignature: String?,
        toGroup: PBXGroup,
        pbxproj: PBXProj
    ) -> PBXFileReference {
        let lastKnownFileType = fileAbsolutePath.extension.flatMap { Xcode.filetype(extension: $0) }
        let file = PBXFileReference(
            sourceTree: .absolute,
            name: name,
            lastKnownFileType: lastKnownFileType,
            path: fileAbsolutePath.pathString,
            expectedSignature: expectedSignature,
            xcLanguageSpecificationIdentifier:
            xcLanguageSpecificationIdentifierFromLastKnownFileType(lastKnownFileType)
        )
        pbxproj.add(object: file)
        toGroup.children.append(file)
        elements[fileAbsolutePath] = file
        return file
    }

    private func xcLanguageSpecificationIdentifierFromLastKnownFileType(
        _ lastKnownFileType: String?
    ) -> String? {
        lastKnownFileType == "file.playground" ? "xcode.lang.swift" : nil
    }

    private func generateSDKFileElement(
        sdkNodePath: AbsolutePath,
        toGroup: PBXGroup,
        pbxproj: PBXProj
    ) {
        guard compiled[sdkNodePath] == nil else {
            return
        }

        addSDKElement(sdkNodePath: sdkNodePath, toGroup: toGroup, pbxproj: pbxproj)
    }

    private func addSDKElement(
        sdkNodePath: AbsolutePath,
        toGroup: PBXGroup,
        pbxproj: PBXProj
    ) {
        // swiftlint:disable:next force_try
        let sdkPath = sdkNodePath.relative(to: try! AbsolutePath(validating: "/")) // SDK paths are relative

        let lastKnownFileType = sdkPath.extension.flatMap { Xcode.filetype(extension: $0) }
        let file = PBXFileReference(
            sourceTree: .developerDir,
            name: sdkPath.basename,
            lastKnownFileType: lastKnownFileType,
            path: sdkPath.pathString
        )
        pbxproj.add(object: file)
        toGroup.children.append(file)
        compiled[sdkNodePath] = file
    }

    func group(path: AbsolutePath) -> PBXGroup? {
        elements[path] as? PBXGroup
    }

    func product(target name: String) -> PBXFileReference? {
        products[name]
    }

    func sdk(path: AbsolutePath) -> PBXFileReference? {
        compiled[path]
    }

    func file(path: AbsolutePath) -> PBXFileReference? {
        elements[path] as? PBXFileReference ?? folderReferences[path]
    }

    /// Returns the synchronized root group (buildable folder) that contains the given path, together with the path of
    /// the file relative to that group. When the path is contained in nested buildable folders, the most specific
    /// (deepest) one is returned. Used to reference xcconfig files through an anchored `baseConfigurationReference`
    /// instead of a flat file reference.
    func synchronizedRootGroup(containing path: AbsolutePath)
        -> (group: PBXFileSystemSynchronizedRootGroup, relativePath: String)?
    {
        // Every target configuration with an xcconfig asks, so look up the ancestors instead of scanning every element.
        var folderPath = path.parentDirectory
        while !folderPath.isRoot {
            if let group = elements[folderPath] as? PBXFileSystemSynchronizedRootGroup {
                return (group, path.relative(to: folderPath).pathString)
            }
            folderPath = folderPath.parentDirectory
        }
        return nil
    }

    private func isInsideBuildableFolder(_ path: AbsolutePath, of target: Target) -> Bool {
        target.buildableFolders.contains { path.isDescendant(of: $0.path) }
    }

    func isLocalized(path: AbsolutePath) -> Bool {
        path.extension == "lproj"
    }

    func isVersionGroup(path: AbsolutePath) -> Bool {
        path.extension == "xcdatamodeld"
    }

    /// Normalizes a path. Some paths have no direct representation in Xcode,
    /// like localizable files. This method normalizes those and returns a project
    /// representable path.
    ///
    /// - Example:
    ///   /test/es.lproj/Main.storyboard ~> /test/es.lproj
    func normalize(_ path: AbsolutePath) -> AbsolutePath {
        let pathString = path.pathString
        let range = NSRange(location: 0, length: pathString.count)
        if let localizedMatch = ProjectFileElements.localizedRegex.firstMatch(
            in: pathString,
            options: [],
            range: range
        ) {
            let lprojPath = (pathString as NSString).substring(with: localizedMatch.range(at: 1))
            return try! AbsolutePath(validating: lprojPath) // swiftlint:disable:this force_try
        } else {
            return path
        }
    }

    /// Returns the relative path of the closest relative element to the source root path.
    /// If source root path is /a/b/c/project/ and file path is /a/d/myfile.swift
    /// this method will return ../../../d/
    func closestRelativeElementPath(pathRelativeToSourceRoot: RelativePath) throws -> RelativePath {
        let relativePathComponents = pathRelativeToSourceRoot.components
        let firstElementComponents = relativePathComponents.reduce(into: [String]()) {
            components, component in
            let isLastRelative = components.last == ".." || components.last == "."
            if components.last != nil, !isLastRelative { return }
            components.append(component)
        }
        if firstElementComponents.isEmpty, !relativePathComponents.isEmpty {
            return try RelativePath(validating: relativePathComponents.first!)
        } else {
            return try RelativePath(validating: firstElementComponents.joined(separator: "/"))
        }
    }

    func variantGroup(containing localizedFile: AbsolutePath) -> (
        group: PBXVariantGroup, path: AbsolutePath
    )? {
        let variantGroupBasePath = localizedFile.parentDirectory.parentDirectory

        // Variant groups used to localize Interface Builder or Intent Definition files (.xib, .storyboard or .intentdefition)
        // can contain files of these, respectively, and corresponding .strings files. However, the groups' names must always
        // use the extension of the main file, i.e. either .xib or .storyboard. Since the order in which such
        // groups are formed is not deterministic, we must check for existing groups having the same name as the
        // localized file and any of these extensions.
        if let fileExtension = localizedFile.extension,
           Self.localizedGroupExtensions.contains(fileExtension)
        {
            for groupExtension in Self.localizedGroupExtensions {
                let variantGroupPath = variantGroupBasePath.appending(
                    component: "\(localizedFile.basenameWithoutExt).\(groupExtension)"
                )
                if let variantGroup = elements[variantGroupPath] as? PBXVariantGroup {
                    return (variantGroup, variantGroupPath)
                }
            }
        }

        let variantGroupPath = variantGroupBasePath.appending(component: localizedFile.basename)
        guard let variantGroup = elements[variantGroupPath] as? PBXVariantGroup else {
            return nil
        }

        return (variantGroup, variantGroupPath)
    }

    private func versionGroupType(for filePath: RelativePath) -> String? {
        switch filePath.extension {
        case "xcdatamodeld":
            return "wrapper.xcdatamodel"
        case let fileExtension?:
            return Xcode.filetype(extension: fileExtension)
        default:
            return nil
        }
    }

    /// Finds and returns the gpx files used by the Run Action for all schemes.
    func gpxFilesForRunAction(in schemes: [Scheme], filesGroup: ProjectGroup) -> [GroupFileElement] {
        let gpxFiles = schemes.compactMap { scheme -> GroupFileElement? in
            guard case let .gpxFile(path) = scheme.runAction?.options.simulatedLocation else {
                return nil
            }

            return GroupFileElement.file(path: path, group: filesGroup)
        }

        return gpxFiles
    }

    /// Finds and returns the gpx files used by the Test Action for all schemes.
    func gpxFilesForTestAction(in schemes: [Scheme], filesGroup: ProjectGroup) -> [GroupFileElement] {
        let gpxFiles = schemes.compactMap { scheme -> [GroupFileElement] in
            guard let testAction = scheme.testAction else { return [] }

            let elements = testAction.targets.compactMap { target -> GroupFileElement? in
                guard case let .gpxFile(path) = target.simulatedLocation else {
                    return nil
                }

                return GroupFileElement.file(path: path, group: filesGroup)
            }

            return elements
        }
        .flatMap { $0 }

        return gpxFiles
    }
}

extension GroupFileElement {
    fileprivate var isFolderReference: Bool {
        if case .folder = self { return true }
        return false
    }
}
