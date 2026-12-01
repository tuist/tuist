import FileSystem
import Foundation
import Path
import TuistCore
import TuistLogging
import TuistSupport
import XcodeGraph
import XcodeProj

protocol TargetGenerating {
    func generateTarget(
        target: Target,
        project: Project,
        pbxproj: PBXProj,
        pbxProject: PBXProject,
        projectSettings: Settings,
        fileElements: ProjectFileElements,
        path: AbsolutePath,
        graphTraverser: GraphTraversing
    ) async throws -> (PBXTarget, [SideEffectDescriptor])

    func generateTargetDependencies(
        path: AbsolutePath,
        targets: [Target],
        nativeTargets: [String: PBXTarget],
        graphTraverser: GraphTraversing
    ) throws

    func generateBuildableFolderForeignExceptions(
        targets: [Target],
        nativeTargets: [String: PBXTarget],
        fileElements: ProjectFileElements,
        pbxproj: PBXProj
    ) throws
}

struct TargetGenerator: TargetGenerating {
    // MARK: - Attributes

    let configGenerator: ConfigGenerating
    let buildPhaseGenerator: BuildPhaseGenerating
    let linkGenerator: LinkGenerating
    let buildRulesGenerator: BuildRulesGenerating
    let fileSystem: FileSysteming

    // MARK: - Init

    init(
        configGenerator: ConfigGenerating = ConfigGenerator(),
        buildPhaseGenerator: BuildPhaseGenerating = BuildPhaseGenerator(),
        linkGenerator: LinkGenerating = LinkGenerator(),
        buildRulesGenerator: BuildRulesGenerating = BuildRulesGenerator(),
        fileSystem: FileSysteming = FileSystem()
    ) {
        self.configGenerator = configGenerator
        self.buildPhaseGenerator = buildPhaseGenerator
        self.linkGenerator = linkGenerator
        self.buildRulesGenerator = buildRulesGenerator
        self.fileSystem = fileSystem
    }

    // MARK: - TargetGenerating

    // swiftlint:disable:next function_body_length
    func generateTarget(
        target: Target,
        project: Project,
        pbxproj: PBXProj,
        pbxProject: PBXProject,
        projectSettings: Settings,
        fileElements: ProjectFileElements,
        path: AbsolutePath,
        graphTraverser: GraphTraversing
    ) async throws -> (PBXTarget, [SideEffectDescriptor]) {
        Logger.current.debug("TargetGenerator: Starting generation for target \(target.name)")

        let pbxTarget: PBXTarget
        if target.isAggregate {
            Logger.current.debug("TargetGenerator: Creating PBXAggregateTarget for \(target.name)")
            pbxTarget = PBXAggregateTarget(
                name: target.name,
                buildConfigurationList: nil,
                buildPhases: [],
                buildRules: [],
                dependencies: [],
                productName: target.productName
            )
        } else {
            let productFileReference = fileElements.products[target.name]!
            Logger.current.debug("TargetGenerator: Creating PBXNativeTarget for \(target.name)")
            pbxTarget = PBXNativeTarget(
                name: target.name,
                buildConfigurationList: nil,
                buildPhases: [],
                buildRules: [],
                dependencies: [],
                productInstallPath: nil,
                productName: target.productName,
                product: productFileReference,
                productType: target.product.xcodeValue
            )
        }
        pbxproj.add(object: pbxTarget)
        pbxProject.targets.append(pbxTarget)

        // Buildable folders
        Logger.current.debug("TargetGenerator: Generating synchronized groups for \(target.name)")
        try await generateSynchronizedGroups(target: target, fileElements: fileElements, pbxTarget: pbxTarget, pbxproj: pbxproj)

        // Pre actions
        Logger.current.debug("TargetGenerator: Generating pre-scripts for \(target.name)")
        try await buildPhaseGenerator.generateScripts(
            target.scripts.preScripts,
            pbxTarget: pbxTarget,
            pbxproj: pbxproj,
            sourceRootPath: project.sourceRootPath
        )

        // Build configuration
        Logger.current.debug("TargetGenerator: Generating target config for \(target.name)")
        try await configGenerator.generateTargetConfig(
            target,
            project: project,
            pbxTarget: pbxTarget,
            pbxproj: pbxproj,
            projectSettings: projectSettings,
            fileElements: fileElements,
            graphTraverser: graphTraverser,
            sourceRootPath: project.sourceRootPath
        )

        if target.isAggregate {
            Logger.current.debug("TargetGenerator: Generating post-scripts for aggregate target \(target.name)")
            try await buildPhaseGenerator.generateScripts(
                target.scripts.postScripts,
                pbxTarget: pbxTarget,
                pbxproj: pbxproj,
                sourceRootPath: project.sourceRootPath
            )
            Logger.current.debug("TargetGenerator: Finished generation for aggregate target \(target.name)")
            return (pbxTarget, [])
        }

        // Build phases
        Logger.current.debug("TargetGenerator: Generating build phases for \(target.name)")
        try await buildPhaseGenerator.generateBuildPhases(
            path: path,
            target: target,
            graphTraverser: graphTraverser,
            pbxTarget: pbxTarget,
            fileElements: fileElements,
            pbxproj: pbxproj
        )

        // Links
        Logger.current.debug("TargetGenerator: Generating links for \(target.name)")
        let linkSideEffects = try linkGenerator.generateLinks(
            target: target,
            pbxTarget: pbxTarget,
            pbxproj: pbxproj,
            fileElements: fileElements,
            path: path,
            sourceRootPath: project.sourceRootPath,
            graphTraverser: graphTraverser
        )

        // Post actions
        Logger.current.debug("TargetGenerator: Generating post-scripts for \(target.name)")
        try await buildPhaseGenerator.generateScripts(
            target.scripts.postScripts,
            pbxTarget: pbxTarget,
            pbxproj: pbxproj,
            sourceRootPath: project.sourceRootPath
        )

        Logger.current.debug("TargetGenerator: Generating build rules for \(target.name)")
        try buildRulesGenerator.generateBuildRules(
            target: target,
            pbxTarget: pbxTarget,
            pbxproj: pbxproj
        )

        Logger.current.debug("TargetGenerator: Finished generation for target \(target.name)")
        return (pbxTarget, linkSideEffects)
    }

    private func generateSynchronizedGroups(
        target: Target,
        fileElements: ProjectFileElements,
        pbxTarget: PBXTarget,
        pbxproj: PBXProj
    ) async throws {
        for buildableFolder in target.buildableFolders {
            guard let fileElement = fileElements.elements[buildableFolder.path],
                  let synchronizedGroup = fileElement as? PBXFileSystemSynchronizedRootGroup else { continue }
            if pbxTarget.fileSystemSynchronizedGroups == nil {
                pbxTarget.fileSystemSynchronizedGroups = []
            }
            pbxTarget.fileSystemSynchronizedGroups?.append(synchronizedGroup)

            var explicitFolders: [String] = []

            // Exceptions addressed to a foreign target (additive cross-target membership) are handled after every
            // target has been generated, in `generateBuildableFolderForeignExceptions`, where the foreign PBXTarget
            // exists.
            for exception in buildableFolder.exceptions where exception.target == nil {
                let membershipExceptions = buildableFolder.membershipExceptions(excluding: exception.excluded)

                for excludedPath in exception.excluded {
                    guard excludedPath.isDescendant(of: buildableFolder.path) else { continue }
                    if try await fileSystem.exists(excludedPath, isDirectory: true) {
                        explicitFolders.append(excludedPath.relative(to: buildableFolder.path).pathString)
                    }
                }

                let additionalCompilerFlagsByRelativePath = Dictionary(uniqueKeysWithValues: exception.compilerFlags
                    .compactMap { path, compilerFlags -> (
                        String,
                        String
                    )? in
                        guard path.isDescendant(of: buildableFolder.path) else { return nil }
                        return (path.relative(to: buildableFolder.path).pathString, compilerFlags)
                    }
                )

                let platformFiltersByRelativePath = Dictionary(
                    uniqueKeysWithValues: exception.platformFilters
                        .compactMap { path, condition -> (String, [String])? in
                            guard path.isDescendant(of: buildableFolder.path) else { return nil }
                            return (
                                path.relative(to: buildableFolder.path).pathString,
                                condition.platformFilters.xcodeprojValue
                            )
                        }
                )

                let exceptionSet = PBXFileSystemSynchronizedBuildFileExceptionSet(
                    target: pbxTarget,
                    membershipExceptions: membershipExceptions,
                    publicHeaders: exception.publicHeaders.map { $0.relative(to: buildableFolder.path).pathString },
                    privateHeaders: exception.privateHeaders.map { $0.relative(to: buildableFolder.path).pathString },
                    additionalCompilerFlagsByRelativePath: additionalCompilerFlagsByRelativePath,
                    attributesByRelativePath: nil,
                    platformFiltersByRelativePath: platformFiltersByRelativePath.isEmpty ? nil : platformFiltersByRelativePath
                )
                pbxproj.add(object: exceptionSet)
                synchronizedGroup.exceptions?.append(exceptionSet)
            }

            let targetHeadersInSynchronizedGroup = synchronizedHeaders(
                buildableFolderPath: buildableFolder.path,
                targetHeaders: target.headers,
                buildableFolderExceptions: buildableFolder.exceptions
            )
            if !targetHeadersInSynchronizedGroup.public.isEmpty || !targetHeadersInSynchronizedGroup.private.isEmpty {
                let exceptionSet = PBXFileSystemSynchronizedBuildFileExceptionSet(
                    target: pbxTarget,
                    membershipExceptions: [],
                    publicHeaders: targetHeadersInSynchronizedGroup.public,
                    privateHeaders: targetHeadersInSynchronizedGroup.private,
                    additionalCompilerFlagsByRelativePath: [:],
                    attributesByRelativePath: nil,
                    platformFiltersByRelativePath: nil
                )
                pbxproj.add(object: exceptionSet)
                synchronizedGroup.exceptions?.append(exceptionSet)
            }

            if !explicitFolders.isEmpty {
                synchronizedGroup.explicitFolders = explicitFolders
            }
        }
    }

    func generateBuildableFolderForeignExceptions(
        targets: [Target],
        nativeTargets: [String: PBXTarget],
        fileElements: ProjectFileElements,
        pbxproj: PBXProj
    ) throws {
        for target in targets {
            for buildableFolder in target.buildableFolders {
                guard let fileElement = fileElements.elements[buildableFolder.path],
                      let synchronizedGroup = fileElement as? PBXFileSystemSynchronizedRootGroup else { continue }

                for exception in buildableFolder.exceptions {
                    guard let foreignTargetName = exception.target else { continue }
                    guard let foreignTarget = nativeTargets[foreignTargetName] else {
                        Logger.current
                            .warning(
                                "Target '\(target.name)' references unknown target '\(foreignTargetName)' in a buildable folder exception. Skipping."
                            )
                        continue
                    }

                    let membershipExceptions = exception.included.compactMap {
                        $0.isDescendant(of: buildableFolder.path) ? $0.relative(to: buildableFolder.path).pathString : nil
                    }

                    let additionalCompilerFlagsByRelativePath = Dictionary(
                        uniqueKeysWithValues: exception.compilerFlags.compactMap { path, compilerFlags -> (String, String)? in
                            guard path.isDescendant(of: buildableFolder.path) else { return nil }
                            return (path.relative(to: buildableFolder.path).pathString, compilerFlags)
                        }
                    )

                    let platformFiltersByRelativePath = Dictionary(
                        uniqueKeysWithValues: exception.platformFilters.compactMap { path, condition -> (String, [String])? in
                            guard path.isDescendant(of: buildableFolder.path) else { return nil }
                            return (path.relative(to: buildableFolder.path).pathString, condition.platformFilters.xcodeprojValue)
                        }
                    )

                    guard !membershipExceptions.isEmpty || !additionalCompilerFlagsByRelativePath.isEmpty else { continue }

                    let exceptionSet = PBXFileSystemSynchronizedBuildFileExceptionSet(
                        target: foreignTarget,
                        membershipExceptions: membershipExceptions,
                        publicHeaders: [],
                        privateHeaders: [],
                        additionalCompilerFlagsByRelativePath: additionalCompilerFlagsByRelativePath,
                        attributesByRelativePath: nil,
                        platformFiltersByRelativePath: platformFiltersByRelativePath.isEmpty ? nil : platformFiltersByRelativePath
                    )
                    pbxproj.add(object: exceptionSet)
                    if synchronizedGroup.exceptions == nil {
                        synchronizedGroup.exceptions = []
                    }
                    synchronizedGroup.exceptions?.append(exceptionSet)
                }
            }
        }
    }

    private func synchronizedHeaders(
        buildableFolderPath: AbsolutePath,
        targetHeaders: Headers?,
        buildableFolderExceptions: BuildableFolderExceptions
    ) -> (public: [String], private: [String]) {
        guard let targetHeaders else { return (public: [], private: []) }

        let existingPublicHeaders = Set(
            buildableFolderExceptions
                .flatMap(\.publicHeaders)
                .filter { $0.isDescendant(of: buildableFolderPath) }
                .map { $0.relative(to: buildableFolderPath).pathString }
        )
        let existingPrivateHeaders = Set(
            buildableFolderExceptions
                .flatMap(\.privateHeaders)
                .filter { $0.isDescendant(of: buildableFolderPath) }
                .map { $0.relative(to: buildableFolderPath).pathString }
        )

        let publicHeaders = Set(
            targetHeaders.public
                .filter { $0.isDescendant(of: buildableFolderPath) }
                .map { $0.relative(to: buildableFolderPath).pathString }
        )
        let privateHeaders = Set(
            targetHeaders.private
                .filter { $0.isDescendant(of: buildableFolderPath) }
                .map { $0.relative(to: buildableFolderPath).pathString }
        )

        return (
            public: Array(publicHeaders.subtracting(existingPublicHeaders)).sorted(),
            private: Array(privateHeaders.subtracting(existingPrivateHeaders)).sorted()
        )
    }

    func generateTargetDependencies(
        path: AbsolutePath,
        targets: [Target],
        nativeTargets: [String: PBXTarget],
        graphTraverser: GraphTraversing
    ) throws {
        Logger.current.debug("TargetGenerator: Generating dependencies for \(targets.count) targets")
        for targetSpec in targets {
            let dependenciesAndConditions = graphTraverser.directLocalTargetDependencies(
                path: path,
                name: targetSpec.name
            ).sorted()

            Logger.current.debug("TargetGenerator: Target \(targetSpec.name) has \(dependenciesAndConditions.count) dependencies")
            for dependency in dependenciesAndConditions {
                let nativeTarget = nativeTargets[targetSpec.name]!
                let nativeDependency = nativeTargets[dependency.target.name]!
                let pbxTargetDependency: PBXTargetDependency?
                if let nativeTarget = nativeTarget as? PBXNativeTarget {
                    pbxTargetDependency = try nativeTarget.addDependency(target: nativeDependency)
                } else if let aggregateTarget = nativeTarget as? PBXAggregateTarget {
                    pbxTargetDependency = try aggregateTarget.addDependency(target: nativeDependency)
                } else {
                    pbxTargetDependency = nil
                }
                pbxTargetDependency?.applyCondition(dependency.condition, applicableTo: targetSpec)
            }
        }
        Logger.current.debug("TargetGenerator: Finished generating target dependencies")
    }
}

extension BuildableFolder {
    /// Xcode ignores per-locale paths such as `en.lproj/Localizable.strings` in a synchronized folder's
    /// membership exceptions. It only honours the variant-group form `/Localized: Localizable.strings`, which
    /// covers every locale of the file. When no locale of a localized file stays a member, write that form.
    fileprivate func membershipExceptions(excluding excluded: [AbsolutePath]) -> [String] {
        let memberVariants = Set(resolvedFiles.compactMap { localizedVariant(of: $0.path) })
        var seen = Set<String>()
        return excluded.compactMap { excludedPath -> String? in
            guard excludedPath.isDescendant(of: path) else { return nil }
            let membershipException: String
            if let variant = localizedVariant(of: excludedPath), !memberVariants.contains(variant) {
                membershipException = "/Localized: \(variant)"
            } else {
                membershipException = excludedPath.relative(to: path).pathString
            }
            return seen.insert(membershipException).inserted ? membershipException : nil
        }
    }

    /// The path of a localized file relative to the folder without its `.lproj` component, e.g.
    /// `Sub/Other.strings` for `Sub/en.lproj/Other.strings`.
    private func localizedVariant(of filePath: AbsolutePath) -> String? {
        let components = filePath.relative(to: path).components
        guard let index = components.firstIndex(where: { $0.lowercased().hasSuffix(".lproj") }),
              index < components.count - 1
        else { return nil }
        return (components[..<index] + components[(index + 1)...]).joined(separator: "/")
    }
}
