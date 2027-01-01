import FileSystem
import Foundation
import Path
import struct TSCUtility.Version
import TuistConfig
import TuistCore
import TuistLogging
import TuistSupport
import XcodeGraph

public protocol GraphLinting {
    func lint(graphTraverser: GraphTraversing, configGeneratedProjectOptions: TuistGeneratedProjectOptions) async throws
        -> [LintingIssue]
}

// swiftlint:disable type_body_length
public struct GraphLinter: GraphLinting {
    // MARK: - Attributes

    private let projectLinter: ProjectLinting
    private let staticProductsLinter: StaticProductsGraphLinting
    private let fileSystem: FileSysteming

    // MARK: - Init

    public init() {
        let projectLinter = ProjectLinter()
        let staticProductsLinter = StaticProductsGraphLinter()
        self.init(
            projectLinter: projectLinter,
            staticProductsLinter: staticProductsLinter
        )
    }

    init(
        projectLinter: ProjectLinting,
        staticProductsLinter: StaticProductsGraphLinting,
        fileSystem: FileSysteming = FileSystem()
    ) {
        self.projectLinter = projectLinter
        self.staticProductsLinter = staticProductsLinter
        self.fileSystem = fileSystem
    }

    // MARK: - GraphLinting

    public func lint(
        graphTraverser: GraphTraversing,
        configGeneratedProjectOptions: TuistGeneratedProjectOptions
    ) async throws -> [LintingIssue] {
        var issues: [LintingIssue] = []
        try await issues.append(
            contentsOf: measure("projectLinter.lint") {
                try await graphTraverser.projects.concurrentMap { _, project async throws -> [LintingIssue] in
                    try await projectLinter.lint(project)
                }
                .flatMap { $0 }
            }
        )
        try await issues.append(contentsOf: lintDependencies(
            graphTraverser: graphTraverser,
            configGeneratedProjectOptions: configGeneratedProjectOptions
        ))
        await issues.append(contentsOf: measure("lintMismatchingConfigurations") {
            lintMismatchingConfigurations(graphTraverser: graphTraverser)
        })
        await issues.append(contentsOf: measure("lintWatchBundleIndentifiers") {
            lintWatchBundleIndentifiers(graphTraverser: graphTraverser)
        })
        await issues.append(contentsOf: measure("lintCodeCoverageMode") {
            lintCodeCoverageMode(graphTraverser: graphTraverser)
        })
        await issues.append(contentsOf: measure("lintSchemesUnknownTargets") {
            lintSchemesUnknownTargets(graphTraverser: graphTraverser)
        })
        await issues.append(contentsOf: measure("lintSchemesTestPlanTargets") {
            lintSchemesTestPlanTargets(graphTraverser: graphTraverser)
        })
        await issues.append(contentsOf: measure("lintSchemesRunAction") {
            lintSchemesRunAction(graphTraverser: graphTraverser)
        })
        return issues.promotingWarnings(with: configGeneratedProjectOptions.generationOptions.warningsAsErrors)
    }

    // MARK: - Fileprivate

    /// Times an individual check so the linter's cost is attributable in the session log the same way the graph
    /// mappers that run just before it are.
    private func measure<T>(_ name: String, _ check: () async throws -> T) async rethrows -> T {
        let startedAt = DispatchTime.now().uptimeNanoseconds
        defer {
            let duration = Double(DispatchTime.now().uptimeNanoseconds - startedAt) / 1_000_000_000
            Logger.current.debug("Lint check \(name) finished in \(String(format: "%.3f", duration))s")
        }
        return try await check()
    }

    private func lintSchemesUnknownTargets(graphTraverser: GraphTraversing) -> [LintingIssue] {
        let targets = graphTraverser.targets()
        let localPackageProducts = graphTraverser.consumedLocalPackageProducts()
        return graphTraverser.schemes().compactMap { scheme in
            let nonCodeCoverageDependencies = Set(scheme.nonCodeCoverageTargetDependencies())
            let unknownTargets = scheme
                .targetDependencies()
                .filter { targetReference in
                    if let target = targets[targetReference.projectPath],
                       target.keys.contains(targetReference.name)
                    {
                        return false
                    }
                    // References used exclusively as code coverage targets can point to
                    // products of local Swift packages, which are not part of the graph
                    // but are resolvable by Xcode.
                    if localPackageProducts[targetReference.projectPath]?.contains(targetReference.name) == true,
                       !nonCodeCoverageDependencies.contains(targetReference)
                    {
                        return false
                    }
                    return true
                }

            guard !unknownTargets.isEmpty else { return nil }

            let targetsDescriptionStrings = unknownTargets.map { target in
                target.name + " " + "(\(target.projectPath.relative(to: graphTraverser.path).pathString))"
            }

            return LintingIssue(
                reason: "Cannot find targets \(targetsDescriptionStrings.joined(separator: ", "))  defined in \(scheme.name)",
                severity: .warning,
                category: .schemeTargetNotFound
            )
        }
    }

    /// A test plan's entries are not part of `Scheme.targetDependencies()`, so an entry pointing at
    /// a target that is not in the graph — a typo, or a `containerPath` naming the wrong project —
    /// goes unreported: the tree-shaker drops the entry and the scheme ends up with no test plans
    /// at all. Both plan kinds are linted, since a generated plan's entries are not validated
    /// anywhere else either.
    private func lintSchemesTestPlanTargets(graphTraverser: GraphTraversing) -> [LintingIssue] {
        let localPackages = graphTraverser.projects.values.flatMap(\.packages)
        let localPackagePaths = Set(localPackages.compactMap { package -> AbsolutePath? in
            guard case let .local(path) = package else { return nil }
            return path
        })
        return graphTraverser.schemes().flatMap { scheme in
            (scheme.testAction?.testPlans ?? []).flatMap { testPlan in
                testPlan.testTargets.compactMap { testableTarget -> LintingIssue? in
                    let reference = testableTarget.target
                    // Xcode resolves native package test targets outside Tuist's target graph.
                    if testPlan.kind == .referenced,
                       testableTarget.isPackageContainer == true,
                       localPackagePaths.contains(reference.projectPath)
                    {
                        return nil
                    }
                    guard graphTraverser.target(path: reference.projectPath, name: reference.name) == nil else {
                        return nil
                    }
                    let projectPath = reference.projectPath.relative(to: graphTraverser.path).pathString
                    return LintingIssue(
                        reason: "Test plan \(testPlan.path.basename) references target '\(reference.name)' in project at \(projectPath), which does not exist",
                        severity: .warning,
                        category: .schemeTargetNotFound
                    )
                }
            }
        }
    }

    private func lintSchemesRunAction(graphTraverser: GraphTraversing) -> [LintingIssue] {
        return graphTraverser.schemes().compactMap { scheme in
            guard let runAction = scheme.runAction else { return nil }

            if let filePath = runAction.filePath, let executable = runAction.executable {
                return LintingIssue(
                    reason: "On scheme '\(scheme.name)', filePath ('\(filePath.pathString)') takes precedence over executable ('\(executable.name)').",
                    severity: .warning
                )
            }

            return nil
        }
    }

    private func lintCodeCoverageMode(graphTraverser: GraphTraversing) -> [LintingIssue] {
        switch graphTraverser.workspace.generationOptions.autogeneratedWorkspaceSchemes.codeCoverageMode {
        case .disabled, .all: return []
        case .relevant:
            let targets = graphTraverser.workspace.codeCoverageTargets(projects: Array(graphTraverser.projects.values))

            if targets.isEmpty {
                return [
                    LintingIssue(
                        reason: "Cannot find any any targets configured for code coverage, perhaps you wanted to use `CodeCoverageMode.all`?",
                        severity: .warning
                    ),
                ]
            }

            return []
        case let .targets(targets):
            if targets.isEmpty {
                return [LintingIssue(reason: "List of targets for code coverage is empty", severity: .warning)]
            }

            let nonExistingTargets = targets
                .filter { target in
                    graphTraverser.target(
                        path: target.projectPath,
                        name: target.name
                    ) == nil
                }

            guard !nonExistingTargets.isEmpty else { return [] }

            return nonExistingTargets.map {
                LintingIssue(reason: "Target '\($0.name)' at '\($0.projectPath)' doesn't exist", severity: .error)
            }
        }
    }

    private func lintDependencies(
        graphTraverser: GraphTraversing,
        configGeneratedProjectOptions: TuistGeneratedProjectOptions
    ) async throws -> [LintingIssue] {
        var issues: [LintingIssue] = []

        await issues.append(contentsOf: measure("lintDuplicatedProductNamesInDependencies") {
            lintDuplicatedProductNamesInDependencies(graphTraverser: graphTraverser)
        })
        await issues.append(contentsOf: measure("lintDependencyRelationships") {
            lintDependencyRelationships(graphTraverser: graphTraverser)
        })
        await issues.append(contentsOf: measure("lintLinkableDependencies") {
            lintLinkableDependencies(graphTraverser: graphTraverser)
        })
        await issues.append(contentsOf: measure("staticProductsLinter.lint") {
            staticProductsLinter.lint(
                graphTraverser: graphTraverser,
                configGeneratedProjectOptions: configGeneratedProjectOptions
            )
        })
        try await issues.append(contentsOf: measure("lintPrecompiledFrameworkDependencies") {
            try await lintPrecompiledFrameworkDependencies(graphTraverser: graphTraverser)
        })
        await issues.append(contentsOf: measure("lintPackageDependencies") {
            await lintPackageDependencies(graphTraverser: graphTraverser)
        })
        try await issues.append(contentsOf: measure("lintAppClip") {
            try await lintAppClip(graphTraverser: graphTraverser)
        })

        return issues
    }

    private func lintLinkableDependencies(graphTraverser: GraphTraversing) -> [LintingIssue] {
        let linkableProducts: Set<Product> = [
            .framework,
            .staticFramework,
            .staticLibrary,
            .dynamicLibrary,
        ]

        let dependencyIssues = graphTraverser.dependencies.flatMap { fromDependency, _ -> [LintingIssue] in
            guard case let GraphDependency.target(fromTargetName, fromTargetPath, _) = fromDependency,
                  let fromTarget = graphTraverser.target(path: fromTargetPath, name: fromTargetName) else { return [] }

            guard fromTarget.target.product != .bundle else { return [] }
            let fromPlatforms = fromTarget.target.supportedPlatforms

            let dependencies: [LintingIssue] = graphTraverser.directTargetDependencies(path: fromTargetPath, name: fromTargetName)
                .flatMap { dependentTarget in
                    guard linkableProducts.contains(dependentTarget.target.product) else { return [LintingIssue]() }

                    var requiredPlatforms = fromPlatforms

                    if let condition = dependentTarget.condition {
                        requiredPlatforms.formIntersection(Set(condition.platformFilters.compactMap(\.platform)))
                    }

                    let platformsSupportedByDependency = dependentTarget.target.supportedPlatforms
                    let unaccountedPlatforms = requiredPlatforms.subtracting(platformsSupportedByDependency)

                    if !unaccountedPlatforms.isEmpty {
                        let missingPlatforms = unaccountedPlatforms.map(\.rawValue).joined(separator: ", ")
                        return [LintingIssue(
                            reason: "Target \(fromTargetName) which depends on \(dependentTarget.target.name) does not support the required platforms: \(missingPlatforms). The dependency on \(dependentTarget.target.name) must have a dependency condition constraining to at most: \(platformsSupportedByDependency.map(\.rawValue).joined(separator: ", ")).",
                            severity: .error
                        )]
                    } else {
                        return [LintingIssue]()
                    }
                }

            return dependencies
        }

        return dependencyIssues
    }

    private func lintDuplicatedProductNamesInDependencies(graphTraverser: GraphTraversing) -> [LintingIssue] {
        // Every target walks its own transitive closure, which on a large graph is the most expensive check in
        // the linter. The walks only read the graph, so they run concurrently.
        let targets = graphTraverser.targets().flatMap { projectPath, projectTargets in
            projectTargets.keys.map { TargetReference(projectPath: projectPath, name: $0) }
        }

        let (successors, productNames) = numberedTargetGraph(roots: targets, graphTraverser: graphTraverser)

        return Array(targets.indices).map(context: .concurrent) { root -> [LintingIssue] in
            let target = targets[root]
            // Like `allTargetDependencies`, every target reachable from the root, which itself is only included
            // when a cycle leads back to it.
            var reachable = Set<Int>()
            var pending: [Int] = []
            for successor in successors[root] where reachable.insert(successor).inserted {
                pending.append(successor)
            }
            while let node = pending.popLast() {
                for successor in successors[node] where reachable.insert(successor).inserted {
                    pending.append(successor)
                }
            }

            var seenProductNames: Set<String> = []
            var duplicatedProductNames: Set<String> = []
            for productName in reachable.compactMap({ productNames[$0] }) {
                if seenProductNames.contains(productName) {
                    duplicatedProductNames.insert(productName)
                } else {
                    seenProductNames.insert(productName)
                }
            }
            guard duplicatedProductNames.isEmpty else {
                return [LintingIssue(
                    reason: "The target '\(target.name)' has dependencies with the following duplicated product names: \(duplicatedProductNames.joined(separator: ", "))",
                    severity: .warning,
                    category: .duplicateProductNames
                )]
            }
            return []
        }
        .flatMap { $0 }
    }

    /// The target dependency graph below `roots`, with the targets numbered: `roots` take the first numbers, in order,
    /// followed by every target they reach. Each target's direct target dependencies are listed by number, along with its
    /// product name (`nil` for roots no target depends on, whose product names are not needed).
    ///
    /// The duplicated product names check walks integers instead of calling `allTargetDependencies`, which collects
    /// `GraphTarget` values whose equality compares whole targets and projects, and which dominated the check.
    private func numberedTargetGraph(
        roots: [TargetReference],
        graphTraverser: GraphTraversing
    ) -> (successors: [[Int]], productNames: [String?]) {
        var references = roots
        var numbers = Dictionary(uniqueKeysWithValues: roots.enumerated().map { ($1, $0) })
        var productNames = [String?](repeating: nil, count: roots.count)
        var successors: [[Int]] = []
        // Each pass looks up the direct dependencies of the targets the previous pass discovered, concurrently.
        while successors.count < references.count {
            let directDependencies = Array(references[successors.count...]).map(context: .concurrent) { target in
                graphTraverser.directTargetDependencies(path: target.projectPath, name: target.name).map(\.graphTarget)
            }
            for dependencies in directDependencies {
                successors.append(dependencies.map { dependency in
                    let reference = TargetReference(projectPath: dependency.path, name: dependency.target.name)
                    let number: Int
                    if let existing = numbers[reference] {
                        number = existing
                    } else {
                        number = references.count
                        numbers[reference] = number
                        references.append(reference)
                        productNames.append(nil)
                    }
                    productNames[number] = dependency.target.productNameWithExtension
                    return number
                })
            }
        }
        return (successors, productNames)
    }

    private func lintDependencyRelationships(graphTraverser: GraphTraversing) -> [LintingIssue] {
        let dependencyIssues = graphTraverser.dependencies.flatMap { fromDependency, toDependencies -> [LintingIssue] in
            toDependencies.flatMap { toDependency -> [LintingIssue] in
                guard case let GraphDependency.target(fromTargetName, fromTargetPath, _) = fromDependency else { return [] }
                guard case let GraphDependency.target(toTargetName, toTargetPath, _) = toDependency else { return [] }
                guard let fromTarget = graphTraverser.target(path: fromTargetPath, name: fromTargetName) else { return [] }
                guard let toTarget = graphTraverser.target(path: toTargetPath, name: toTargetName) else { return [] }
                return lintDependency(from: fromTarget, to: toTarget)
            }
        }
        return dependencyIssues
    }

    private func lintDependency(from: GraphTarget, to: GraphTarget) -> [LintingIssue] {
        // The Embed Login Items phase can only reference products of the application's own project, while the application
        // embeds the login item's frameworks from any project, so a login item from another project would ship without it.
        if from.target.product == .app, to.target.product == .loginItem, from.path != to.path {
            return [
                LintingIssue(
                    reason: "Target \(from.target.name) depends on the login item \(to.target.name) from another project. Login items must be defined in the same project as the application that embeds them.",
                    severity: .error
                ),
            ]
        }

        let fromPlatforms = from.target.supportedPlatforms
        let toPlatforms = to.target.supportedPlatforms

        var validLinksCount = 0
        for fromPlatform in fromPlatforms {
            let fromTarget = LintableTarget(
                platform: fromPlatform,
                product: from.target.product
            )

            guard let supportedTargets = GraphLinter.validLinks[fromTarget] else {
                let reason =
                    "Target \(from.target.name) has platform '\(fromPlatform)' and product '\(from.target.product)' which is an invalid or not yet supported combination."
                return [LintingIssue(reason: reason, severity: .error)]
            }

            let toLintTargets = toPlatforms.map {
                LintableTarget(platform: $0, product: to.target.product)
            }

            let validLinks = Set(toLintTargets).intersection(supportedTargets)
            validLinksCount += validLinks.count
        }

        // Need to have at least one valid link based on common platforms
        guard validLinksCount > 0 else {
            let reason =
                "Target \(from.target.name) has platforms '\(fromPlatforms.map(\.caseValue).listed())' and product '\(from.target.product)' and depends on target \(to.target.name) of type '\(to.target.product)' and platforms '\(toPlatforms.map(\.caseValue).listed())' which is an invalid or not yet supported combination."
            return [LintingIssue(reason: reason, severity: .error)]
        }

        return []
    }

    private func lintMismatchingConfigurations(graphTraverser: GraphTraversing) -> [LintingIssue] {
        // The reasons depend only on a root's configurations and each dependency's project, and the targets reachable
        // from a union of roots are the union of the targets reachable from each, so roots that share configurations
        // are traversed together.
        var rootTargetsByConfigurations: [Set<BuildConfiguration>: [GraphTarget]] = [:]
        for project in graphTraverser.rootProjects() {
            rootTargetsByConfigurations[Set(project.settings.configurations.keys), default: []]
                .append(contentsOf: graphTraverser.targets(at: project.path))
        }

        var reasons = Set<String>()
        for (rootProjectConfigurations, rootTargets) in rootTargetsByConfigurations {
            let sortedRootProjectConfigurations = rootProjectConfigurations.sorted()
            var dependencyProjects: [AbsolutePath: Project] = [:]
            for dependency in graphTraverser.allTargetDependencies(traversingFromTargets: rootTargets) {
                dependencyProjects[dependency.project.path] = dependency.project
            }

            for project in dependencyProjects.values {
                let configurations = Set(project.settings.configurations.keys)

                if !rootProjectConfigurations.isSubset(of: configurations) {
                    let sortedConfigurations = configurations.sorted()
                    let reason =
                        "The project '\(project.name)' has missing or mismatching configurations. It has \(sortedConfigurations), other projects have \(sortedRootProjectConfigurations)"
                    reasons.insert(reason)
                }
            }
        }

        return reasons.sorted().map { LintingIssue(reason: $0, severity: .warning, category: .mismatchedConfigurations) }
    }

    /// It verifies setup for packages
    ///
    /// - Parameter graphTraverser: Project graph.
    /// - Returns: Linting issues.
    private func lintPackageDependencies(graphTraverser: GraphTraversing) async -> [LintingIssue] {
        guard graphTraverser.hasPackages else { return [] }

        let version: Version
        do {
            version = try await XcodeController.current.selectedVersion()
        } catch {
            return [LintingIssue(reason: "Could not determine Xcode version", severity: .error)]
        }

        if version.major < 11 {
            let reason =
                "The project contains package dependencies but the selected version of Xcode is not compatible. Need at least 11 but got \(version)"
            return [LintingIssue(reason: reason, severity: .error)]
        }

        return []
    }

    private func lintAppClip(graphTraverser: GraphTraversing) async throws -> [LintingIssue] {
        let apps = graphTraverser.apps()

        let issues = try await apps.concurrentMap { app -> [LintingIssue] in
            let appClips = graphTraverser.directLocalTargetDependencies(path: app.path, name: app.target.name)
                .filter { $0.target.product == .appClip }

            if appClips.count > 1 {
                return [
                    LintingIssue(
                        reason: "\(app) cannot depend on more than one app clip: \(appClips.map(\.target.name).sorted().listed())",
                        severity: .error
                    ),
                ]
            }

            return try await appClips.concurrentMap { appClip -> [LintingIssue] in
                try await lint(appClip: appClip.graphTarget, parentApp: app)
            }
            .flatMap { $0 }
        }
        .flatMap { $0 }

        return issues
    }

    private func lintPrecompiledFrameworkDependencies(graphTraverser: GraphTraversing) async throws -> [LintingIssue] {
        let frameworks = graphTraverser.precompiledFrameworksPaths()

        return try await frameworks
            .concurrentFilter { try await !fileSystem.exists($0) }
            .map { LintingIssue(reason: "Framework not found at path \($0.pathString)", severity: .error) }
    }

    private func lintWatchBundleIndentifiers(graphTraverser: GraphTraversing) -> [LintingIssue] {
        let apps = graphTraverser.apps()

        let issues = apps.flatMap { app -> [LintingIssue] in
            let watchApps = graphTraverser.directLocalTargetDependencies(path: app.path, name: app.target.name)
                .filter { $0.target.product == .watch2App }

            return watchApps.flatMap { watchApp -> [LintingIssue] in
                let watchAppTarget = watchApp.graphTarget
                let watchAppIssues = lint(watchApp: watchAppTarget, parentApp: app)
                let watchExtensions = graphTraverser.directLocalTargetDependencies(
                    path: watchAppTarget.path,
                    name: watchAppTarget.target.name
                )
                .filter { $0.target.product == .watch2Extension }

                let watchExtensionIssues = watchExtensions.flatMap { watchExtension in
                    lint(watchExtension: watchExtension.graphTarget, parentWatchApp: watchAppTarget)
                }
                return watchAppIssues + watchExtensionIssues
            }
        }

        return issues
    }

    private func lint(watchApp: GraphTarget, parentApp: GraphTarget) -> [LintingIssue] {
        guard watchApp.target.bundleId.hasPrefix(parentApp.target.bundleId) else {
            return [
                LintingIssue(reason: """
                Watch app '\(watchApp.target.name)' bundleId: \(
                    watchApp.target
                        .bundleId
                ) isn't prefixed with its parent's app '\(parentApp.target.bundleId)' bundleId '\(
                    parentApp.target
                        .bundleId
                )'
                """, severity: .error),
            ]
        }
        return []
    }

    private func lint(watchExtension: GraphTarget, parentWatchApp: GraphTarget) -> [LintingIssue] {
        guard watchExtension.target.bundleId.hasPrefix(parentWatchApp.target.bundleId) else {
            return [
                LintingIssue(reason: """
                Watch extension '\(watchExtension.target.name)' bundleId: \(
                    watchExtension.target
                        .bundleId
                ) isn't prefixed with its parent's watch app '\(
                    parentWatchApp.target
                        .bundleId
                )' bundleId '\(parentWatchApp.target.bundleId)'
                """, severity: .error),
            ]
        }
        return []
    }

    private func lint(appClip: GraphTarget, parentApp: GraphTarget) async throws -> [LintingIssue] {
        var foundIssues = [LintingIssue]()

        if !appClip.target.bundleId.hasPrefix(parentApp.target.bundleId) {
            foundIssues.append(
                LintingIssue(reason: """
                AppClip '\(appClip.target.name)' bundleId: \(
                    appClip.target
                        .bundleId
                ) isn't prefixed with its parent's app '\(parentApp.target.name)' bundleId '\(
                    parentApp.target
                        .bundleId
                )'
                """, severity: .error)
            )
        }

        if let entitlements = appClip.target.entitlements {
            if case let .file(path: path, configuration: _) = entitlements, try await !fileSystem.exists(path) {
                foundIssues
                    .append(LintingIssue(
                        reason: "The entitlements at path '\(path.pathString)' referenced by target does not exist",
                        severity: .error
                    ))
            }
        } else {
            foundIssues.append(LintingIssue(
                reason: "An AppClip '\(appClip.target.name)' requires its Parent Application Identifiers Entitlement to be set",
                severity: .error
            ))
        }

        return foundIssues
    }

    struct LintableTarget: Equatable, Hashable {
        let platform: XcodeGraph.Platform
        let product: Product
    }

    static let validLinks: [LintableTarget: [LintableTarget]] = [
        // iOS products
        LintableTarget(platform: .iOS, product: .app): [
            LintableTarget(platform: .iOS, product: .staticLibrary),
            LintableTarget(platform: .iOS, product: .dynamicLibrary),
            LintableTarget(platform: .iOS, product: .framework),
            LintableTarget(platform: .iOS, product: .staticFramework),
            LintableTarget(platform: .iOS, product: .bundle),
            LintableTarget(platform: .iOS, product: .appExtension),
            LintableTarget(platform: .iOS, product: .messagesExtension),
            LintableTarget(platform: .iOS, product: .stickerPackExtension),
            LintableTarget(platform: .watchOS, product: .watch2App),
            LintableTarget(platform: .watchOS, product: .app),
            LintableTarget(platform: .iOS, product: .appClip),
            //            LintableTarget(platform: .watchOS, product: .watchApp),
            LintableTarget(platform: .iOS, product: .extensionKitExtension),
            LintableTarget(platform: .macOS, product: .macro),
            LintableTarget(platform: .macOS, product: .bundle),
        ],
        LintableTarget(platform: .iOS, product: .staticLibrary): [
            LintableTarget(platform: .iOS, product: .staticLibrary),
            LintableTarget(platform: .iOS, product: .staticFramework),
            LintableTarget(platform: .iOS, product: .framework),
            LintableTarget(platform: .iOS, product: .bundle),
            LintableTarget(platform: .macOS, product: .macro),
        ],
        LintableTarget(platform: .iOS, product: .staticFramework): [
            LintableTarget(platform: .iOS, product: .staticLibrary),
            LintableTarget(platform: .iOS, product: .staticFramework),
            LintableTarget(platform: .iOS, product: .framework),
            LintableTarget(platform: .iOS, product: .bundle),
            LintableTarget(platform: .macOS, product: .macro),
        ],
        LintableTarget(platform: .iOS, product: .dynamicLibrary): [
            LintableTarget(platform: .iOS, product: .dynamicLibrary),
            LintableTarget(platform: .iOS, product: .bundle),
            LintableTarget(platform: .macOS, product: .macro),
        ],
        LintableTarget(platform: .iOS, product: .framework): [
            LintableTarget(platform: .iOS, product: .framework),
            LintableTarget(platform: .iOS, product: .staticLibrary),
            LintableTarget(platform: .iOS, product: .staticFramework),
            LintableTarget(platform: .iOS, product: .bundle),
            LintableTarget(platform: .macOS, product: .macro),
        ],
        LintableTarget(platform: .iOS, product: .unitTests): [
            LintableTarget(platform: .iOS, product: .app),
            LintableTarget(platform: .iOS, product: .staticLibrary),
            LintableTarget(platform: .iOS, product: .dynamicLibrary),
            LintableTarget(platform: .iOS, product: .framework),
            LintableTarget(platform: .iOS, product: .staticFramework),
            LintableTarget(platform: .iOS, product: .bundle),
            LintableTarget(platform: .iOS, product: .appClip),
            LintableTarget(platform: .macOS, product: .macro),
        ],
        LintableTarget(platform: .iOS, product: .uiTests): [
            LintableTarget(platform: .iOS, product: .app),
            LintableTarget(platform: .iOS, product: .staticLibrary),
            LintableTarget(platform: .iOS, product: .dynamicLibrary),
            LintableTarget(platform: .iOS, product: .framework),
            LintableTarget(platform: .iOS, product: .staticFramework),
            LintableTarget(platform: .iOS, product: .bundle),
            LintableTarget(platform: .iOS, product: .appClip),
            LintableTarget(platform: .macOS, product: .bundle),
            LintableTarget(platform: .macOS, product: .macro),
        ],
        LintableTarget(platform: .iOS, product: .appExtension): [
            LintableTarget(platform: .iOS, product: .staticLibrary),
            LintableTarget(platform: .iOS, product: .dynamicLibrary),
            LintableTarget(platform: .iOS, product: .staticFramework),
            LintableTarget(platform: .iOS, product: .framework),
            LintableTarget(platform: .iOS, product: .bundle),
            LintableTarget(platform: .macOS, product: .macro),
        ],
        LintableTarget(platform: .iOS, product: .appClip): [
            LintableTarget(platform: .iOS, product: .staticLibrary),
            LintableTarget(platform: .iOS, product: .dynamicLibrary),
            LintableTarget(platform: .iOS, product: .framework),
            LintableTarget(platform: .iOS, product: .staticFramework),
            LintableTarget(platform: .iOS, product: .appExtension),
            LintableTarget(platform: .iOS, product: .bundle),
            LintableTarget(platform: .macOS, product: .macro),
        ],
        LintableTarget(platform: .iOS, product: .extensionKitExtension): [
            LintableTarget(platform: .iOS, product: .staticLibrary),
            LintableTarget(platform: .iOS, product: .dynamicLibrary),
            LintableTarget(platform: .iOS, product: .framework),
            LintableTarget(platform: .iOS, product: .staticFramework),
            LintableTarget(platform: .macOS, product: .macro),
        ],
        LintableTarget(platform: .iOS, product: .messagesExtension): [
            LintableTarget(platform: .iOS, product: .staticFramework),
            LintableTarget(platform: .iOS, product: .staticLibrary),
            LintableTarget(platform: .iOS, product: .dynamicLibrary),
            LintableTarget(platform: .iOS, product: .framework),
            LintableTarget(platform: .macOS, product: .macro),
        ],
        LintableTarget(platform: .iOS, product: .stickerPackExtension): [
            LintableTarget(platform: .iOS, product: .staticLibrary),
            LintableTarget(platform: .iOS, product: .dynamicLibrary),
            LintableTarget(platform: .iOS, product: .framework),
            LintableTarget(platform: .macOS, product: .macro),
        ],
        // macOS
        LintableTarget(platform: .macOS, product: .app): [
            LintableTarget(platform: .macOS, product: .staticLibrary),
            LintableTarget(platform: .macOS, product: .dynamicLibrary),
            LintableTarget(platform: .macOS, product: .framework),
            LintableTarget(platform: .macOS, product: .staticFramework),
            LintableTarget(platform: .macOS, product: .appExtension),
            LintableTarget(platform: .macOS, product: .app),
            LintableTarget(platform: .macOS, product: .commandLineTool),
            LintableTarget(platform: .macOS, product: .xpc),
            LintableTarget(platform: .macOS, product: .systemExtension),
            LintableTarget(platform: .macOS, product: .macro),
            LintableTarget(platform: .macOS, product: .extensionKitExtension),
            LintableTarget(platform: .macOS, product: .bundle),
            LintableTarget(platform: .macOS, product: .loginItem),
        ],
        LintableTarget(platform: .macOS, product: .loginItem): [
            LintableTarget(platform: .macOS, product: .staticLibrary),
            LintableTarget(platform: .macOS, product: .dynamicLibrary),
            LintableTarget(platform: .macOS, product: .framework),
            LintableTarget(platform: .macOS, product: .staticFramework),
            LintableTarget(platform: .macOS, product: .xpc),
            LintableTarget(platform: .macOS, product: .macro),
            LintableTarget(platform: .macOS, product: .bundle),
        ],
        LintableTarget(platform: .iOS, product: .bundle): [
            LintableTarget(platform: .iOS, product: .staticLibrary),
            LintableTarget(platform: .iOS, product: .dynamicLibrary),
            LintableTarget(platform: .iOS, product: .framework),
            LintableTarget(platform: .iOS, product: .staticFramework),
        ],
        LintableTarget(platform: .macOS, product: .bundle): [
            LintableTarget(platform: .iOS, product: .app),
            LintableTarget(platform: .iOS, product: .staticLibrary),
            LintableTarget(platform: .iOS, product: .dynamicLibrary),
            LintableTarget(platform: .iOS, product: .staticFramework),
            LintableTarget(platform: .iOS, product: .framework),
            LintableTarget(platform: .macOS, product: .framework),
        ],
        LintableTarget(platform: .macOS, product: .staticLibrary): [
            LintableTarget(platform: .macOS, product: .staticLibrary),
            LintableTarget(platform: .macOS, product: .dynamicLibrary),
            LintableTarget(platform: .macOS, product: .staticFramework),
            LintableTarget(platform: .macOS, product: .framework),
            LintableTarget(platform: .macOS, product: .bundle),
            LintableTarget(platform: .macOS, product: .macro),
        ],
        LintableTarget(platform: .macOS, product: .staticFramework): [
            LintableTarget(platform: .macOS, product: .staticLibrary),
            LintableTarget(platform: .macOS, product: .staticFramework),
            LintableTarget(platform: .macOS, product: .framework),
            LintableTarget(platform: .macOS, product: .bundle),
            LintableTarget(platform: .macOS, product: .macro),
        ],
        LintableTarget(platform: .macOS, product: .dynamicLibrary): [
            LintableTarget(platform: .macOS, product: .dynamicLibrary),
            LintableTarget(platform: .macOS, product: .bundle),
            LintableTarget(platform: .macOS, product: .macro),
        ],
        LintableTarget(platform: .macOS, product: .framework): [
            LintableTarget(platform: .macOS, product: .framework),
            LintableTarget(platform: .macOS, product: .staticLibrary),
            LintableTarget(platform: .macOS, product: .staticFramework),
            LintableTarget(platform: .macOS, product: .bundle),
            LintableTarget(platform: .macOS, product: .macro),
        ],
        LintableTarget(platform: .macOS, product: .unitTests): [
            LintableTarget(platform: .macOS, product: .app),
            LintableTarget(platform: .macOS, product: .loginItem),
            LintableTarget(platform: .macOS, product: .staticLibrary),
            LintableTarget(platform: .macOS, product: .dynamicLibrary),
            LintableTarget(platform: .macOS, product: .framework),
            LintableTarget(platform: .macOS, product: .staticFramework),
            LintableTarget(platform: .macOS, product: .macro),
            LintableTarget(platform: .macOS, product: .commandLineTool),
        ],
        LintableTarget(platform: .macOS, product: .uiTests): [
            LintableTarget(platform: .macOS, product: .app),
            LintableTarget(platform: .macOS, product: .loginItem),
            LintableTarget(platform: .macOS, product: .staticLibrary),
            LintableTarget(platform: .macOS, product: .dynamicLibrary),
            LintableTarget(platform: .macOS, product: .framework),
            LintableTarget(platform: .macOS, product: .bundle),
            LintableTarget(platform: .macOS, product: .staticFramework),
            LintableTarget(platform: .macOS, product: .macro),
        ],
        LintableTarget(platform: .macOS, product: .appExtension): [
            LintableTarget(platform: .macOS, product: .staticLibrary),
            LintableTarget(platform: .macOS, product: .dynamicLibrary),
            LintableTarget(platform: .macOS, product: .framework),
            LintableTarget(platform: .macOS, product: .macro),
        ],
        LintableTarget(platform: .macOS, product: .commandLineTool): [
            LintableTarget(platform: .macOS, product: .staticLibrary),
            LintableTarget(platform: .macOS, product: .dynamicLibrary),
            LintableTarget(platform: .macOS, product: .staticFramework),
            LintableTarget(platform: .macOS, product: .framework),
            LintableTarget(platform: .macOS, product: .macro),
        ],
        LintableTarget(platform: .macOS, product: .xpc): [
            LintableTarget(platform: .macOS, product: .staticLibrary),
            LintableTarget(platform: .macOS, product: .staticFramework),
            LintableTarget(platform: .macOS, product: .dynamicLibrary),
            LintableTarget(platform: .macOS, product: .framework),
            LintableTarget(platform: .macOS, product: .macro),
        ],
        LintableTarget(platform: .macOS, product: .extensionKitExtension): [
            LintableTarget(platform: .macOS, product: .staticLibrary),
            LintableTarget(platform: .macOS, product: .dynamicLibrary),
            LintableTarget(platform: .macOS, product: .framework),
            LintableTarget(platform: .macOS, product: .staticFramework),
            LintableTarget(platform: .macOS, product: .macro),
            LintableTarget(platform: .macOS, product: .xpc),
        ],
        LintableTarget(platform: .tvOS, product: .app): [
            LintableTarget(platform: .tvOS, product: .staticLibrary),
            LintableTarget(platform: .tvOS, product: .dynamicLibrary),
            LintableTarget(platform: .tvOS, product: .framework),
            LintableTarget(platform: .tvOS, product: .staticFramework),
            LintableTarget(platform: .tvOS, product: .bundle),
            LintableTarget(platform: .tvOS, product: .tvTopShelfExtension),
            LintableTarget(platform: .macOS, product: .macro),
        ],
        LintableTarget(platform: .tvOS, product: .uiTests): [
            LintableTarget(platform: .tvOS, product: .app),
            LintableTarget(platform: .tvOS, product: .staticLibrary),
            LintableTarget(platform: .tvOS, product: .dynamicLibrary),
            LintableTarget(platform: .tvOS, product: .framework),
            LintableTarget(platform: .tvOS, product: .staticFramework),
            LintableTarget(platform: .macOS, product: .macro),
        ],
        LintableTarget(platform: .tvOS, product: .staticLibrary): [
            LintableTarget(platform: .tvOS, product: .staticLibrary),
            LintableTarget(platform: .tvOS, product: .staticFramework),
            LintableTarget(platform: .tvOS, product: .framework),
            LintableTarget(platform: .tvOS, product: .bundle),
            LintableTarget(platform: .macOS, product: .macro),
        ],
        LintableTarget(platform: .tvOS, product: .staticFramework): [
            LintableTarget(platform: .tvOS, product: .staticLibrary),
            LintableTarget(platform: .tvOS, product: .staticFramework),
            LintableTarget(platform: .tvOS, product: .framework),
            LintableTarget(platform: .tvOS, product: .bundle),
            LintableTarget(platform: .macOS, product: .macro),
        ],
        LintableTarget(platform: .tvOS, product: .dynamicLibrary): [
            LintableTarget(platform: .tvOS, product: .dynamicLibrary),
            LintableTarget(platform: .tvOS, product: .bundle),
            LintableTarget(platform: .macOS, product: .macro),
        ],
        LintableTarget(platform: .tvOS, product: .framework): [
            LintableTarget(platform: .tvOS, product: .framework),
            LintableTarget(platform: .tvOS, product: .staticLibrary),
            LintableTarget(platform: .tvOS, product: .staticFramework),
            LintableTarget(platform: .tvOS, product: .bundle),
            LintableTarget(platform: .macOS, product: .macro),
        ],
        LintableTarget(platform: .tvOS, product: .unitTests): [
            LintableTarget(platform: .tvOS, product: .app),
            LintableTarget(platform: .tvOS, product: .staticLibrary),
            LintableTarget(platform: .tvOS, product: .dynamicLibrary),
            LintableTarget(platform: .tvOS, product: .framework),
            LintableTarget(platform: .tvOS, product: .staticFramework),
            LintableTarget(platform: .macOS, product: .macro),
        ],
        LintableTarget(platform: .tvOS, product: .tvTopShelfExtension): [
            LintableTarget(platform: .tvOS, product: .staticLibrary),
            LintableTarget(platform: .tvOS, product: .dynamicLibrary),
            LintableTarget(platform: .tvOS, product: .framework),
            LintableTarget(platform: .tvOS, product: .staticFramework),
            LintableTarget(platform: .macOS, product: .macro),
        ],
        LintableTarget(platform: .watchOS, product: .app): [
            LintableTarget(platform: .watchOS, product: .staticLibrary),
            LintableTarget(platform: .watchOS, product: .dynamicLibrary),
            LintableTarget(platform: .watchOS, product: .framework),
            LintableTarget(platform: .watchOS, product: .staticFramework),
            LintableTarget(platform: .watchOS, product: .appExtension),
            LintableTarget(platform: .macOS, product: .macro),
        ],
        LintableTarget(platform: .iOS, product: .watch2AppContainer): [
            LintableTarget(platform: .watchOS, product: .watch2App),
            LintableTarget(platform: .watchOS, product: .app),
        ],
        LintableTarget(platform: .watchOS, product: .watch2App): [
            LintableTarget(platform: .watchOS, product: .watch2Extension),
            LintableTarget(platform: .macOS, product: .macro),
        ],
        LintableTarget(platform: .watchOS, product: .staticLibrary): [
            LintableTarget(platform: .watchOS, product: .staticLibrary),
            LintableTarget(platform: .watchOS, product: .staticFramework),
            LintableTarget(platform: .watchOS, product: .bundle),
            LintableTarget(platform: .macOS, product: .macro),
        ],
        LintableTarget(platform: .watchOS, product: .staticFramework): [
            LintableTarget(platform: .watchOS, product: .staticLibrary),
            LintableTarget(platform: .watchOS, product: .staticFramework),
            LintableTarget(platform: .watchOS, product: .framework),
            LintableTarget(platform: .watchOS, product: .bundle),
            LintableTarget(platform: .macOS, product: .macro),
        ],
        LintableTarget(platform: .watchOS, product: .dynamicLibrary): [
            LintableTarget(platform: .watchOS, product: .dynamicLibrary),
            LintableTarget(platform: .watchOS, product: .bundle),
            LintableTarget(platform: .macOS, product: .macro),
        ],
        LintableTarget(platform: .watchOS, product: .framework): [
            LintableTarget(platform: .watchOS, product: .staticLibrary),
            LintableTarget(platform: .watchOS, product: .framework),
            LintableTarget(platform: .watchOS, product: .staticFramework),
            LintableTarget(platform: .watchOS, product: .bundle),
            LintableTarget(platform: .macOS, product: .macro),
        ],
        LintableTarget(platform: .watchOS, product: .unitTests): [
            LintableTarget(platform: .watchOS, product: .staticLibrary),
            LintableTarget(platform: .watchOS, product: .framework),
            LintableTarget(platform: .watchOS, product: .staticFramework),
            LintableTarget(platform: .watchOS, product: .watch2Extension),
            LintableTarget(platform: .watchOS, product: .app),
            LintableTarget(platform: .macOS, product: .macro),
        ],
        LintableTarget(platform: .watchOS, product: .uiTests): [
            LintableTarget(platform: .watchOS, product: .staticLibrary),
            LintableTarget(platform: .watchOS, product: .framework),
            LintableTarget(platform: .watchOS, product: .staticFramework),
            LintableTarget(platform: .watchOS, product: .watch2App),
            LintableTarget(platform: .watchOS, product: .app),
            LintableTarget(platform: .macOS, product: .macro),
        ],
        LintableTarget(platform: .watchOS, product: .watch2Extension): [
            LintableTarget(platform: .watchOS, product: .staticLibrary),
            LintableTarget(platform: .watchOS, product: .dynamicLibrary),
            LintableTarget(platform: .watchOS, product: .framework),
            LintableTarget(platform: .watchOS, product: .staticFramework),
            LintableTarget(platform: .watchOS, product: .appExtension),
            LintableTarget(platform: .macOS, product: .macro),
        ],

        LintableTarget(platform: .watchOS, product: .appExtension): [
            LintableTarget(platform: .watchOS, product: .staticLibrary),
            LintableTarget(platform: .watchOS, product: .dynamicLibrary),
            LintableTarget(platform: .watchOS, product: .staticFramework),
            LintableTarget(platform: .watchOS, product: .framework),
            LintableTarget(platform: .macOS, product: .macro),
        ],
        LintableTarget(platform: .macOS, product: .systemExtension): [
            LintableTarget(platform: .macOS, product: .staticLibrary),
            LintableTarget(platform: .macOS, product: .dynamicLibrary),
            LintableTarget(platform: .macOS, product: .framework),
            LintableTarget(platform: .macOS, product: .staticFramework),
            LintableTarget(platform: .macOS, product: .macro),
        ],

        // visionOS products
        LintableTarget(platform: .visionOS, product: .app): [
            LintableTarget(platform: .visionOS, product: .staticLibrary),
            LintableTarget(platform: .visionOS, product: .dynamicLibrary),
            LintableTarget(platform: .visionOS, product: .framework),
            LintableTarget(platform: .visionOS, product: .staticFramework),
            LintableTarget(platform: .visionOS, product: .bundle),
            LintableTarget(platform: .visionOS, product: .appExtension),
            LintableTarget(platform: .visionOS, product: .extensionKitExtension),
            LintableTarget(platform: .macOS, product: .macro),
        ],
        LintableTarget(platform: .visionOS, product: .staticLibrary): [
            LintableTarget(platform: .visionOS, product: .staticLibrary),
            LintableTarget(platform: .visionOS, product: .staticFramework),
            LintableTarget(platform: .visionOS, product: .framework),
            LintableTarget(platform: .visionOS, product: .bundle),
            LintableTarget(platform: .macOS, product: .macro),
        ],
        LintableTarget(platform: .visionOS, product: .staticFramework): [
            LintableTarget(platform: .visionOS, product: .staticLibrary),
            LintableTarget(platform: .visionOS, product: .staticFramework),
            LintableTarget(platform: .visionOS, product: .framework),
            LintableTarget(platform: .visionOS, product: .bundle),
            LintableTarget(platform: .macOS, product: .macro),
        ],
        LintableTarget(platform: .visionOS, product: .dynamicLibrary): [
            LintableTarget(platform: .visionOS, product: .dynamicLibrary),
            LintableTarget(platform: .visionOS, product: .bundle),
            LintableTarget(platform: .macOS, product: .macro),
        ],
        LintableTarget(platform: .visionOS, product: .framework): [
            LintableTarget(platform: .visionOS, product: .framework),
            LintableTarget(platform: .visionOS, product: .staticLibrary),
            LintableTarget(platform: .visionOS, product: .staticFramework),
            LintableTarget(platform: .visionOS, product: .bundle),
            LintableTarget(platform: .macOS, product: .macro),
        ],
        LintableTarget(platform: .visionOS, product: .unitTests): [
            LintableTarget(platform: .visionOS, product: .app),
            LintableTarget(platform: .visionOS, product: .staticLibrary),
            LintableTarget(platform: .visionOS, product: .dynamicLibrary),
            LintableTarget(platform: .visionOS, product: .framework),
            LintableTarget(platform: .visionOS, product: .staticFramework),
            LintableTarget(platform: .visionOS, product: .bundle),
            LintableTarget(platform: .macOS, product: .macro),
        ],
        LintableTarget(platform: .visionOS, product: .uiTests): [
            LintableTarget(platform: .visionOS, product: .app),
            LintableTarget(platform: .visionOS, product: .staticLibrary),
            LintableTarget(platform: .visionOS, product: .dynamicLibrary),
            LintableTarget(platform: .visionOS, product: .framework),
            LintableTarget(platform: .visionOS, product: .staticFramework),
            LintableTarget(platform: .visionOS, product: .bundle),
            LintableTarget(platform: .macOS, product: .macro),
        ],
        LintableTarget(platform: .visionOS, product: .appExtension): [
            LintableTarget(platform: .visionOS, product: .staticLibrary),
            LintableTarget(platform: .visionOS, product: .dynamicLibrary),
            LintableTarget(platform: .visionOS, product: .staticFramework),
            LintableTarget(platform: .visionOS, product: .framework),
            LintableTarget(platform: .macOS, product: .macro),
        ],
        LintableTarget(platform: .visionOS, product: .extensionKitExtension): [
            LintableTarget(platform: .visionOS, product: .staticLibrary),
            LintableTarget(platform: .visionOS, product: .dynamicLibrary),
            LintableTarget(platform: .visionOS, product: .framework),
            LintableTarget(platform: .visionOS, product: .staticFramework),
            LintableTarget(platform: .macOS, product: .macro),
        ],
        // Swift Macro
        LintableTarget(platform: .macOS, product: .macro): [
            LintableTarget(platform: .macOS, product: .staticLibrary),
            LintableTarget(platform: .macOS, product: .staticFramework),
        ],
    ]
} // swiftlint:enable type_body_length

#if DEBUG
    public class MockGraphLinter: GraphLinting {
        var invokedLint = false
        var invokedLintCount = 0
        var invokedLintParameters: (graphTraverser: GraphTraversing, configGeneratedProjectOptions: TuistGeneratedProjectOptions)?
        var invokedLintParametersList = [(
            graphTraverser: GraphTraversing,
            configGeneratedProjectOptions: TuistGeneratedProjectOptions
        )]()
        var stubbedLintResult: [LintingIssue]! = []

        public func lint(
            graphTraverser: GraphTraversing,
            configGeneratedProjectOptions: TuistGeneratedProjectOptions
        ) async throws -> [LintingIssue] {
            invokedLint = true
            invokedLintCount += 1
            invokedLintParameters = (graphTraverser, configGeneratedProjectOptions)
            invokedLintParametersList.append((graphTraverser, configGeneratedProjectOptions))
            return stubbedLintResult
        }
    }
#endif
