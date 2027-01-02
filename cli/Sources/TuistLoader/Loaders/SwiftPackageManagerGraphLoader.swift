import FileSystem
import Foundation
import Path
import ProjectDescription
import TSCUtility
import TuistAlert
import TuistConstants
import TuistCore
import TuistEnvironment
import TuistLogging
import TuistSupport
import XcodeGraph

// MARK: - Swift Package Manager Graph Generator Errors

enum SwiftPackageManagerGraphGeneratorError: FatalError, Equatable {
    /// Thrown when `SwiftPackageManagerWorkspaceState.Dependency.Kind` is not one of the expected values.
    case unsupportedDependencyKind(String)
    /// Thrown when `SwiftPackageManagerWorkspaceState.packageRef.path` is not present in a local swift package.
    case missingPathInLocalSwiftPackage(String)
    /// Thrown when dependencies were not installed before loading the graph SwiftPackageManagerGraph
    case installRequired
    /// Thrown when a dependency's `Package.swift` cannot be loaded from the directory the
    /// workspace state points at. Swift Package Manager reports this against its own working
    /// directory without naming the dependency, so the package and folder are attached here.
    case packageManifestLoadFailed(name: String, path: AbsolutePath, reason: String)

    /// Error type.
    var type: ErrorType {
        switch self {
        case .unsupportedDependencyKind, .missingPathInLocalSwiftPackage:
            return .bug
        case .installRequired, .packageManifestLoadFailed:
            return .abort
        }
    }

    /// Error description.
    var description: String {
        switch self {
        case let .unsupportedDependencyKind(name):
            return "The dependency kind \(name) is not supported."
        case let .missingPathInLocalSwiftPackage(name):
            return "The local package \(name) does not contain the path in the generated `workspace-state.json` file."
        case .installRequired:
            return "We could not find external dependencies. Run `tuist install` before you continue."
        case let .packageManifestLoadFailed(name, path, reason):
            return "We could not load the manifest of the package \(name) at \(path.pathString): \(reason)"
        }
    }
}

// MARK: - Swift Package Manager Graph Generator

/// A protocol that defines an interface to load the `DependenciesGraph` for the `SwiftPackageManager` dependencies.
public protocol SwiftPackageManagerGraphLoading {
    /// - Parameter externalDependencyNames: The products that the workspace's projects depend on with `.external(name:)`.
    func load(
        packagePath: AbsolutePath,
        packageSettings: TuistCore.PackageSettings,
        disableSandbox: Bool,
        swiftPackageManagerArguments: [String],
        externalDependencyNames: Set<String>
    ) async throws -> (TuistLoader.DependenciesGraph, [LintingIssue])
}

public struct SwiftPackageManagerGraphLoader: SwiftPackageManagerGraphLoading { // swiftlint:disable:this type_body_length
    private let swiftPackageManagerController: SwiftPackageManagerControlling
    private let packageInfoMapper: PackageInfoMapping
    private let manifestLoader: ManifestLoading
    private let fileSystem: FileSysteming
    private let contentHasher: ContentHashing
    private let swiftPackageManagerLock: SwiftPackageManagerLock
    private let swiftPackageManagerScratchDirectoryLocator: SwiftPackageManagerScratchDirectoryLocator

    public init(
        swiftPackageManagerController: SwiftPackageManagerControlling = SwiftPackageManagerController(),
        packageInfoMapper: PackageInfoMapping = PackageInfoMapper(),
        manifestLoader: ManifestLoading = ManifestLoader.current,
        fileSystem: FileSysteming = FileSystem(),
        contentHasher: ContentHashing = ContentHasher(),
        swiftPackageManagerLock: SwiftPackageManagerLock = SwiftPackageManagerLock(),
        swiftPackageManagerScratchDirectoryLocator: SwiftPackageManagerScratchDirectoryLocator =
            SwiftPackageManagerScratchDirectoryLocator()
    ) {
        self.swiftPackageManagerController = swiftPackageManagerController
        self.packageInfoMapper = packageInfoMapper
        self.manifestLoader = manifestLoader
        self.fileSystem = fileSystem
        self.contentHasher = contentHasher
        self.swiftPackageManagerLock = swiftPackageManagerLock
        self.swiftPackageManagerScratchDirectoryLocator = swiftPackageManagerScratchDirectoryLocator
    }

    public func load(
        packagePath: AbsolutePath,
        packageSettings: TuistCore.PackageSettings,
        disableSandbox: Bool,
        swiftPackageManagerArguments: [String] = [],
        externalDependencyNames: Set<String> = []
    ) async throws -> (TuistLoader.DependenciesGraph, [LintingIssue]) {
        let scratchDirectory = try await swiftPackageManagerScratchDirectory(
            packagePath: packagePath.parentDirectory,
            arguments: swiftPackageManagerArguments
        )
        // The lock is held only while we read SwiftPM's state files directly.
        // Subprocess invocations of `swift package` happen outside the lock, since each
        // subprocess acquires its own scratch-directory lock — holding our lock around
        // a `swift package` invocation on the same scratch directory deadlocks.
        let workspaceState = try await swiftPackageManagerLock
            .withLock(scratchDirectory: scratchDirectory) {
                let workspacePath = scratchDirectory.appending(component: "workspace-state.json")
                if try await !fileSystem.exists(workspacePath) {
                    throw SwiftPackageManagerGraphGeneratorError.installRequired
                }
                return try JSONDecoder()
                    .decode(SwiftPackageManagerWorkspaceState.self, from: try await fileSystem.readFile(at: workspacePath))
            }
        return try await loadUnsafe(
            packagePath: packagePath,
            packageSettings: packageSettings,
            disableSandbox: disableSandbox,
            scratchDirectory: scratchDirectory,
            workspaceState: workspaceState,
            externalDependencyNames: externalDependencyNames
        )
    }

    // swiftlint:disable:next function_body_length
    private func loadUnsafe(
        packagePath: AbsolutePath,
        packageSettings: TuistCore.PackageSettings,
        disableSandbox: Bool,
        scratchDirectory: AbsolutePath,
        workspaceState: SwiftPackageManagerWorkspaceState,
        externalDependencyNames: Set<String>
    ) async throws -> (TuistLoader.DependenciesGraph, [LintingIssue]) {
        let path = scratchDirectory
        let checkoutsFolder = path.appending(component: "checkouts")
        let packageInfoCache = await SwifterPMPackageInfoCache.load(
            scratchDirectory: scratchDirectory,
            fileSystem: fileSystem
        )

        let rootPackage = if let packageInfoCache,
                             let rootPackageInfo = packageInfoCache.rootPackageInfo(for: packagePath.parentDirectory)
        {
            rootPackageInfo
        } else {
            try await manifestLoader.loadPackage(at: packagePath.parentDirectory, disableSandbox: disableSandbox)
        }

        var packageInfos: [SwiftPackageManagerResolvedPackageInfo] = try await workspaceState.object.dependencies
            .concurrentMap { dependency in
                let name = dependency.packageRef.name
                let packageFolder: AbsolutePath
                let hash: String?
                let resolution: SwifterPMPackageInfoCache.Resolution
                switch dependency.packageRef.kind {
                case "remote", "remoteSourceControl":
                    packageFolder = checkoutsFolder.appending(component: sanitizedSwiftPackageManagerPath(dependency.subpath))
                    hash = dependency.state?.checkoutState?.revision
                    resolution = .revision(hash)
                case "local", "fileSystem", "localSourceControl":
                    // Depending on the swift version, the information is available either in `path` or in `location`
                    guard let path = dependency.packageRef.path ?? dependency.packageRef.location else {
                        throw SwiftPackageManagerGraphGeneratorError.missingPathInLocalSwiftPackage(name)
                    }
                    // Anchor against `scratchDirectory` so swifterpm's relative-path encoding resolves correctly;
                    // absolute paths from older swifterpm output pass through unchanged.
                    packageFolder = try AbsolutePath(
                        validating: sanitizedSwiftPackageManagerPath(path, spelledLike: scratchDirectory),
                        relativeTo: scratchDirectory
                    )
                    hash = nil
                    resolution = .local
                case "registry":
                    let registryFolder = path.appending(try RelativePath(validating: "registry/downloads"))
                    packageFolder = registryFolder.appending(
                        try RelativePath(validating: sanitizedSwiftPackageManagerPath(dependency.subpath))
                    )
                    hash = try dependency.state?.version.map { try contentHasher.hash([dependency.packageRef.identity, $0]) }
                    resolution = .version(dependency.state?.version)
                default:
                    throw SwiftPackageManagerGraphGeneratorError.unsupportedDependencyKind(dependency.packageRef.kind)
                }

                let packageInfo: PackageInfo
                if let packageInfoCache,
                   let cachedPackageInfo = packageInfoCache.packageInfo(for: packageFolder, resolution: resolution)
                {
                    packageInfo = cachedPackageInfo
                } else {
                    do {
                        packageInfo = try await manifestLoader.loadPackage(
                            at: packageFolder,
                            disableSandbox: disableSandbox
                        )
                    } catch {
                        throw SwiftPackageManagerGraphGeneratorError.packageManifestLoadFailed(
                            name: name,
                            path: packageFolder,
                            reason: "\(error)"
                        )
                    }
                }
                let targetToArtifactPaths = try workspaceState.object.artifacts
                    .filter { $0.packageRef.identity == dependency.packageRef.identity }
                    .reduce(into: [:]) { result, artifact in
                        result[artifact.targetName] = try AbsolutePath(
                            validating: sanitizedSwiftPackageManagerPath(artifact.path, spelledLike: scratchDirectory),
                            relativeTo: scratchDirectory
                        )
                    }

                return SwiftPackageManagerResolvedPackageInfo(
                    id: dependency.packageRef.identity.lowercased(),
                    name: name,
                    folder: packageFolder,
                    targetToArtifactPaths: targetToArtifactPaths,
                    info: packageInfo,
                    hash: hash,
                    kind: dependency.packageRef.kind
                )
            }

        // Capture registry identities before deduplication. A registry package that loses deduplication to a
        // local or source-control package must still normalize dependents that reference it by its scoped
        // registry identity.
        let registryIdentities = Set(packageInfos.filter { $0.kind == "registry" }.map(\.id))

        // When the same package appears from multiple sources (e.g. local path, registry, or source control),
        // we keep a single entry to avoid duplicates. Selection is based on the following precedence:
        //
        //   1) Local (path-based)
        //   2) Registry
        //   3) Source Control (SCM)
        //
        // If multiple candidates exist, the highest-precedence source wins and the others are discarded.
        //
        // Packages are grouped by identity rather than by the `name` their manifest declares, since unrelated
        // packages are free to declare the same name (e.g. both `danielgindi/Charts` and forks of it declare
        // `DGCharts`) and merging those would silently drop one package's products.
        //
        // A local package's identity comes from its directory name, so a checkout at `../ios-DesignSystem` doesn't
        // share an identity with the `scope.DesignSystem` registry package it overrides. Local packages therefore also
        // override the remote packages whose identity matches their manifest name.
        //
        // References:
        // - https://github.com/tuist/tuist/pull/7518
        // - https://github.com/tuist/tuist/issues/11867
        // - https://community.tuist.dev/t/swift-package-registry-overriding-local-dependency-in-tuist-generated-project/902
        let localPackageNames = Set(
            packageInfos.filter { Self.isLocalDependencyKind($0.kind) }.map { $0.info.name.lowercased() }
        )
        packageInfos = Dictionary(grouping: packageInfos, by: \.canonicalIdentity)
            .compactMap { _, groupedPackageInfos in
                if let localPackage = groupedPackageInfos.first(where: {
                    Self.isLocalDependencyKind($0.kind)
                }) {
                    return localPackage
                } else if let registryPackage = groupedPackageInfos.first(where: { $0.kind == "registry" }) {
                    return registryPackage
                } else {
                    return groupedPackageInfos.first
                }
            }
            .filter { Self.isLocalDependencyKind($0.kind) || !localPackageNames.contains($0.canonicalIdentity) }

        // Keyed by identity rather than by name: identities are unique across the deduplicated packages, while
        // names are not. The key is only a handle to correlate these dictionaries with each other.
        let packageInfoDictionary = Dictionary(uniqueKeysWithValues: packageInfos.map { ($0.id, $0.info) })
        let packageToFolder = Dictionary(uniqueKeysWithValues: packageInfos.map { ($0.id, $0.folder) })
        let packageToTargetsToArtifactPaths = Dictionary(uniqueKeysWithValues: packageInfos.map {
            ($0.id, $0.targetToArtifactPaths)
        })
        let packagePrebuilts = try mapPackagePrebuilts(
            packageInfos: packageInfos,
            prebuilts: prebuiltsLinkable(
                await prebuiltsForXcodeCompiler(workspaceState.object.prebuilts),
                baseSettings: packageSettings.baseSettings
            ),
            scratchDirectory: scratchDirectory
        )

        var mutablePackageModuleAliases: [String: [String: String]] = [:]

        for packageInfo in packageInfoDictionary.values {
            for target in packageInfo.targets {
                for dependency in target.dependencies {
                    switch dependency {
                    case let .product(
                        name: _,
                        package: packageName,
                        moduleAliases: moduleAliases,
                        condition: _
                    ):
                        guard let moduleAliases else { continue }
                        mutablePackageModuleAliases[
                            packageInfos.first(where: { $0.folder.basename == packageName })?
                                .name ?? packageName
                        ] = moduleAliases
                    default:
                        break
                    }
                }
            }
        }

        let externalDependencies = try await packageInfoMapper.resolveExternalDependencies(
            path: path,
            packagePath: packagePath.parentDirectory,
            packageInfos: packageInfoDictionary,
            packageToFolder: packageToFolder,
            packageToTargetsToArtifactPaths: packageToTargetsToArtifactPaths,
            packageModuleAliases: mutablePackageModuleAliases,
            packageSettings: packageSettings
        )

        let enabledTraitsPerPackage = Self.enabledTraits(
            rootPackageInfo: rootPackage,
            packageInfos: packageInfoDictionary,
            registryIdentities: registryIdentities
        )

        let packageModuleAliases = mutablePackageModuleAliases
        let packageTypes = try Self.packageTypes(
            packageInfos: packageInfos,
            packageToTargetsToArtifactPaths: packageToTargetsToArtifactPaths,
            packagePrebuilts: packagePrebuilts,
            scratchDirectory: scratchDirectory,
            enabledTraits: enabledTraitsPerPackage,
            includeLocalPackageTestTargets: packageSettings.includeLocalPackageTestTargets,
            externalDependencyNames: externalDependencyNames
        )
        let mappedPackageInfos = try await packageInfos.concurrentMap { packageInfo in
            (
                packageInfo: packageInfo,
                hash: packageInfo.hash,
                projectManifest: try await packageInfoMapper.map(
                    packageInfo: packageInfo.info,
                    path: packageInfo.folder,
                    packageType: packageTypes[packageInfo.id]!,
                    packageSettings: packageSettings,
                    packageModuleAliases: packageModuleAliases,
                    packageProducts: externalDependencies.packageProducts,
                    graphTargetNames: externalDependencies.graphTargetNames,
                    enabledTraits: enabledTraitsPerPackage[
                        Self.canonicalIdentity(packageInfo.id, registryIdentities: registryIdentities)
                    ] ?? []
                )
            )
        }
        let externalProjects: [Path: DependenciesGraph.ExternalProject] = mappedPackageInfos
            .reduce(into: [:]) { result, item in
                let (packageInfo, hash, projectManifest) = item
                if let projectManifest {
                    let swiftPackageManagerScratchDirectory: Path? = if Self.isLocalDependencyKind(packageInfo.kind) {
                        nil
                    } else {
                        SwiftPackageManagerPaths
                            .scratchDirectory(containingPackageSource: packageInfo.folder)
                            .map { Path.path($0.pathString) }
                    }
                    result[.path(packageInfo.folder.pathString)] = DependenciesGraph.ExternalProject(
                        manifest: projectManifest,
                        hash: hash,
                        swiftPackageManagerScratchDirectory: swiftPackageManagerScratchDirectory
                    )
                }
            }

        return (
            DependenciesGraph(
                externalDependencies: externalDependencies.products,
                externalProjects: externalProjects
            ),
            []
        )
    }

    private static func isLocalDependencyKind(_ kind: String) -> Bool {
        ["local", "fileSystem", "localSourceControl"].contains(kind)
    }

    private static func packageOrigin(for kind: String) -> PackageType.ExternalOrigin {
        isLocalDependencyKind(kind) ? .local : .remote
    }

    static func enabledTraits(
        rootPackageInfo: PackageInfo,
        packageInfos: [String: PackageInfo],
        registryIdentities: Set<String> = []
    ) -> [String: Set<String>] {
        var result: [String: Set<String>] = [:]

        // Key the package infos by their canonical identity so lookups match
        // regardless of whether a package is resolved through the registry (scoped
        // identity) or source control (package name only).
        //
        // Canonicalization is many-to-one: several keys can collapse into one (e.g.
        // "HummingbirdProject.Hummingbird" and "hummingbird" both normalize to "hummingbird"
        // when the scoped identity is a known registry identity). Deduplication in the loader
        // keeps at most one package per canonical identity, so remaining duplicates are the same
        // package reached through a different source rather than distinct packages.
        let normalizedPackageInfos = packageInfos.reduce(into: [:]) { result, element in
            result[canonicalIdentity(element.key, registryIdentities: registryIdentities)] = element.value
        }

        processTraits(
            from: rootPackageInfo.dependencies,
            enabledTraitsForCurrentPackage: [],
            packageInfos: normalizedPackageInfos,
            registryIdentities: registryIdentities,
            result: &result
        )

        for (packageId, packageInfo) in normalizedPackageInfos {
            let enabledForThisPackage = result[packageId] ?? []
            processTraits(
                from: packageInfo.dependencies,
                enabledTraitsForCurrentPackage: enabledForThisPackage,
                packageInfos: normalizedPackageInfos,
                registryIdentities: registryIdentities,
                result: &result
            )
        }

        return result
    }

    private static func processTraits(
        from dependencies: [PackageDependency],
        enabledTraitsForCurrentPackage: Set<String>,
        packageInfos: [String: PackageInfo],
        registryIdentities: Set<String>,
        result: inout [String: Set<String>]
    ) {
        for dependency in dependencies {
            let enabledTraits = dependency.traits.reduce(into: Set<String>()) { result, trait in
                if let condition = trait.condition {
                    if !condition.isDisjoint(with: enabledTraitsForCurrentPackage) {
                        result.insert(trait.name)
                    }
                } else {
                    result.insert(trait.name)
                }
            }

            let canonicalIdentity = canonicalIdentity(dependency.identity, registryIdentities: registryIdentities)

            let resolvedTraits = resolvedEnabledTraits(
                enabledTraits,
                packageTraits: packageInfos[canonicalIdentity]?.traits ?? []
            )

            guard !resolvedTraits.isEmpty else { continue }
            result[canonicalIdentity, default: []].formUnion(resolvedTraits)
        }
    }

    /// Drops the scope from a scoped registry identity and lowercases the result.
    ///
    /// Registry packages are identified by a scoped identifier in the form
    /// `scope.package-name` while source control and local packages are identified
    /// by the package name alone.
    static func unscopedRegistryIdentity(_ identity: String) -> String {
        let lowercasedIdentity = identity.lowercased()
        return lowercasedIdentity.split(separator: ".").last.map(String.init) ?? lowercasedIdentity
    }

    /// Normalizes a package identity so it can be correlated across sources.
    ///
    /// The identity is always lowercased. When it belongs to a package resolved
    /// through a registry (i.e. it is contained in `registryIdentities`), the registry
    /// scope is dropped so the same package resolves to the same key regardless of the
    /// source it came from. Identities that are not known registry identities are left
    /// untouched so that packages whose names contain dots are not corrupted.
    static func canonicalIdentity(_ identity: String, registryIdentities: Set<String>) -> String {
        let lowercasedIdentity = identity.lowercased()
        guard registryIdentities.contains(lowercasedIdentity) else { return lowercasedIdentity }
        return unscopedRegistryIdentity(lowercasedIdentity)
    }

    private static func resolvedEnabledTraits(
        _ traitNames: some Collection<String>,
        packageTraits: [PackageTrait]
    ) -> Set<String> {
        var resolvedTraitNames = Set(traitNames)

        resolveEnabledTraitNames(
            resolvedTraitNames,
            packageTraits: packageTraits,
            into: &resolvedTraitNames
        )

        return resolvedTraitNames
    }

    private static func resolveEnabledTraitNames(
        _ traitNames: some Collection<String>,
        packageTraits: [PackageTrait],
        into resolvedTraitNames: inout Set<String>
    ) {
        for traitName in traitNames {
            guard let trait = packageTraits.first(where: { $0.name == traitName }) else {
                continue
            }

            for enabledTrait in trait.enabledTraits {
                guard resolvedTraitNames.insert(enabledTrait).inserted else { continue }
                resolveEnabledTraitNames(
                    [enabledTrait],
                    packageTraits: packageTraits,
                    into: &resolvedTraitNames
                )
            }
        }
    }

    private func swiftPackageManagerScratchDirectory(
        packagePath: AbsolutePath,
        arguments: [String]
    ) async throws -> AbsolutePath {
        try swiftPackageManagerScratchDirectoryLocator.locate(
            packagePath: packagePath,
            arguments: arguments,
            environment: Environment.current.variables,
            workingDirectory: try await Environment.current.currentWorkingDirectory()
        )
    }
}

extension SwiftPackageManagerGraphLoader {
    /// Returns the package type of each package. The targets of a package that link SwiftPM's prebuilts depend on the
    /// products of the other packages, so they are planned for every package before any is mapped.
    fileprivate static func packageTypes(
        packageInfos: [SwiftPackageManagerResolvedPackageInfo],
        packageToTargetsToArtifactPaths: [String: [String: AbsolutePath]],
        packagePrebuilts: [String: [String: SwiftPackageManagerPrebuilt]],
        scratchDirectory: AbsolutePath,
        enabledTraits: [String: Set<String>],
        includeLocalPackageTestTargets: Bool,
        externalDependencyNames: Set<String>
    ) throws -> [String: PackageType] {
        let packageTypes = Dictionary(uniqueKeysWithValues: packageInfos.map { packageInfo in
            (
                packageInfo.id,
                PackageType.external(
                    origin: packageOrigin(for: packageInfo.kind),
                    artifactPaths: packageToTargetsToArtifactPaths[packageInfo.id] ?? [:],
                    packagePrebuilts: packagePrebuilts,
                    derivedXCFrameworksPath: scratchDirectory.appending(
                        components: Constants.DerivedDirectory.dependenciesDerivedDirectory,
                        Constants.DerivedDirectory.dependenciesXCFrameworkDirectory
                    )
                )
            )
        })
        let prebuiltTargets = try PackageInfoMapper.prebuiltTargets(
            packageInfos: Dictionary(uniqueKeysWithValues: packageInfos.map { ($0.id, $0.info) }),
            packageTypes: packageTypes,
            enabledTraits: enabledTraits,
            includeLocalPackageTestTargets: includeLocalPackageTestTargets,
            externalDependencyNames: externalDependencyNames
        )
        return packageTypes.reduce(into: [:]) { result, packageType in
            result[packageType.key] = packageType.value.withPrebuiltTargets(prebuiltTargets[packageType.key] ?? [:])
        }
    }
}

private struct SwiftPackageManagerResolvedPackageInfo {
    /// The Swift Package Manager identity of the package, lowercased.
    let id: String
    /// The name the package's manifest declares. Not unique across packages.
    let name: String
    let folder: AbsolutePath
    let targetToArtifactPaths: [String: AbsolutePath]
    let info: PackageInfo
    let hash: String?
    let kind: String

    /// The identity under which the same package resolved from different sources collapses into a single entry.
    ///
    /// Registry packages are identified by a scoped identifier in the form `scope.package-name`, while source
    /// control and local packages are identified by the package name alone, so the scope is dropped to let the
    /// two match.
    var canonicalIdentity: String {
        guard kind == "registry" else { return id }
        return SwiftPackageManagerGraphLoader.unscopedRegistryIdentity(id)
    }
}

/// SwiftPM records the prebuilts of the `swift` that `tuist install` resolved with, in a directory named after that
/// compiler's tag (`<tag>-<platform>-<library>`), and their binary modules only load in that compiler. When it isn't the
/// one Xcode builds with, for example when swiftly's `swift` comes first in `PATH`, linking them fails the build with
/// "found incompatible module", so those packages keep their source products. Toolchains whose tag can't be determined
/// keep the prebuilts unchecked, like SwifterPM does when it carries them over.
private func prebuiltsForXcodeCompiler(
    _ prebuilts: [SwiftPackageManagerWorkspaceState.Prebuilt]
) async -> [SwiftPackageManagerWorkspaceState.Prebuilt] {
    guard !prebuilts.isEmpty,
          let swiftlangVersion = try? await SwiftVersionProvider.current.swiftlangVersion()
    else { return prebuilts }
    let compilerTag = "swiftlang-\(swiftlangVersion)"
    var compatible: [SwiftPackageManagerWorkspaceState.Prebuilt] = []
    var incompatibleDirectories: [String] = []
    for prebuilt in prebuilts {
        let directoryName = sanitizedSwiftPackageManagerPath(prebuilt.path).split(separator: "/").last.map(String.init) ?? ""
        // SwiftPM 6.1 names directories after the language version only (`6.1-MacroSupport-macos_aarch64`), so those
        // can't be checked and are kept, as before the check.
        let hasCompilerTag = directoryName.hasPrefix("swiftlang-") || directoryName.hasPrefix("swift-")
        if !hasCompilerTag || directoryName.hasPrefix("\(compilerTag)-") {
            compatible.append(prebuilt)
        } else {
            incompatibleDirectories.append(directoryName)
        }
    }
    if !incompatibleDirectories.isEmpty {
        AlertController.current.warning(.alert(
            "SwiftPM's prebuilt libraries \(incompatibleDirectories.sorted().joined(separator: ", ")) were built for another Swift compiler than Xcode's (\(compilerTag)), so those packages build from source. Run 'tuist install' with Xcode's Swift toolchain, for example without swiftly's 'swift' first in PATH, to use them."
        ))
    }
    return compatible
}

/// SwiftPM's swift-syntax prebuilt is one archive, `libMacroSupport.a`, that also holds `SwiftSyntaxMacrosTestSupport`.
/// `-ObjC` and `-all_load` make the linker load its members regardless of use, so when the package settings pass either
/// to every package target, each macro links the test support and fails on its XCTest references. Those packages keep
/// their source products, whose macros link only the swift-syntax modules they import.
private func prebuiltsLinkable(
    _ prebuilts: [SwiftPackageManagerWorkspaceState.Prebuilt],
    baseSettings: XcodeGraph.Settings
) -> [SwiftPackageManagerWorkspaceState.Prebuilt] {
    let settings = [baseSettings.base, baseSettings.baseDebug] + baseSettings.configurations.values.compactMap { $0?.settings }
    let linkerFlags = settings.flatMap { settings -> [String] in
        switch settings["OTHER_LDFLAGS"] {
        case let .string(value): [value]
        case let .array(values): values
        case nil: []
        }
    }
    .flatMap { $0.split(whereSeparator: \.isWhitespace).map(String.init) }
    guard !prebuilts.isEmpty,
          let loadingFlag = linkerFlags.first(where: { ["-ObjC", "-all_load"].contains($0) })
    else { return prebuilts }
    AlertController.current.warning(.alert(
        "The package settings pass '\(loadingFlag)' to the linker, which makes macros load all of SwiftPM's prebuilt swift-syntax library, including its XCTest support, so macros build swift-syntax from source. To use the prebuilt, move '\(loadingFlag)' from 'PackageSettings.baseSettings' to the targets that link the packages, such as your app."
    ))
    return []
}

private func mapPackagePrebuilts(
    packageInfos: [SwiftPackageManagerResolvedPackageInfo],
    prebuilts: [SwiftPackageManagerWorkspaceState.Prebuilt],
    scratchDirectory: AbsolutePath
) throws -> [String: [String: SwiftPackageManagerPrebuilt]] {
    try packageInfos.reduce(into: [:]) { result, packageInfo in
        let packagePrebuilts = prebuilts.filter { $0.identity.lowercased() == packageInfo.id.lowercased() }
        guard !packagePrebuilts.isEmpty else { return }

        let packageKeys = Set([
            packageInfo.id,
            packageInfo.name,
            packageInfo.name.lowercased(),
            packageInfo.folder.basename,
            packageInfo.folder.basename.lowercased(),
        ])

        for prebuilt in packagePrebuilts {
            let mappedPrebuilt = SwiftPackageManagerPrebuilt(
                identity: prebuilt.identity,
                version: prebuilt.version,
                libraryName: prebuilt.libraryName,
                path: try AbsolutePath(
                    validating: sanitizedSwiftPackageManagerPath(prebuilt.path, spelledLike: scratchDirectory),
                    relativeTo: scratchDirectory
                ),
                checkoutPath: try prebuilt.checkoutPath
                    .map {
                        try AbsolutePath(
                            validating: sanitizedSwiftPackageManagerPath($0, spelledLike: scratchDirectory),
                            relativeTo: scratchDirectory
                        )
                    },
                products: prebuilt.products,
                includePath: try prebuilt.includePath?.map {
                    try RelativePath(validating: sanitizedSwiftPackageManagerPath($0))
                },
                cModules: prebuilt.cModules
            )

            for packageKey in packageKeys {
                for product in prebuilt.products {
                    result[packageKey, default: [:]][product] = mappedPrebuilt
                }
            }
        }
    }
}

private struct SwifterPMPackageInfoCache {
    /// A checkout can change version without its `Package.swift` becoming newer than the cached entry.
    enum Resolution {
        case revision(String?)
        case version(String?)
        case local
    }

    private struct Index: Decodable {
        let schemaVersion: Int
        let root: Entry
        let packages: [Entry]

        enum CodingKeys: String, CodingKey {
            case schemaVersion = "schema_version"
            case root
            case packages
        }
    }

    private struct Entry: Decodable {
        let kind: String
        let version: String?
        let revision: String?
        let packagePath: String
        let packageInfoPath: String

        enum CodingKeys: String, CodingKey {
            case kind
            case version
            case revision
            case packagePath = "package_path"
            case packageInfoPath = "package_info_path"
        }
    }

    private struct CachedPackageInfo {
        let packagePath: AbsolutePath
        let version: String?
        let revision: String?
        let packageInfo: PackageInfo
    }

    private let root: CachedPackageInfo?
    private let packagesByPath: [String: CachedPackageInfo]

    /// schema_version 1: paths in the index are absolute strings (older swifterpm output).
    /// schema_version 2: paths are relative to `scratchDirectory` so `.build/` is portable
    /// across hosts. `AbsolutePath(validating:relativeTo:)` accepts either form, so both
    /// schemas are handled by the same code path.
    private static let supportedSchemaVersions: Set<Int> = [1, 2]

    static func load(
        scratchDirectory: AbsolutePath,
        fileSystem: FileSysteming
    ) async -> SwifterPMPackageInfoCache? {
        let cacheDirectory = scratchDirectory.appending(components: "swifterpm", "package-info")
        let indexPath = cacheDirectory.appending(component: "index.json")
        guard (try? await fileSystem.exists(indexPath)) == true,
              let indexData = try? await fileSystem.readFile(at: indexPath),
              let index = try? JSONDecoder().decode(Index.self, from: indexData),
              supportedSchemaVersions.contains(index.schemaVersion)
        else {
            return nil
        }

        let root = await cachedPackageInfo(
            for: index.root,
            scratchDirectory: scratchDirectory,
            fileSystem: fileSystem
        )
        var packagesByPath: [String: CachedPackageInfo] = [:]
        for entry in index.packages {
            guard let cachedPackageInfo = await cachedPackageInfo(
                for: entry,
                scratchDirectory: scratchDirectory,
                fileSystem: fileSystem
            ) else {
                continue
            }
            packagesByPath[normalizedPackagePath(cachedPackageInfo.packagePath.pathString)] = cachedPackageInfo
        }

        return SwifterPMPackageInfoCache(
            root: root,
            packagesByPath: packagesByPath
        )
    }

    func rootPackageInfo(for packagePath: AbsolutePath) -> PackageInfo? {
        guard let root,
              Self.normalizedPackagePath(root.packagePath.pathString)
              == Self.normalizedPackagePath(packagePath.pathString)
        else {
            return nil
        }
        return root.packageInfo
    }

    func packageInfo(for packagePath: AbsolutePath, resolution: Resolution) -> PackageInfo? {
        guard let cachedPackageInfo = packagesByPath[Self.normalizedPackagePath(packagePath.pathString)] else {
            return nil
        }
        switch resolution {
        case let .revision(revision):
            guard revision != nil, cachedPackageInfo.revision == revision else { return nil }
        case let .version(version):
            guard version != nil, cachedPackageInfo.version == version else { return nil }
        case .local:
            break
        }
        return cachedPackageInfo.packageInfo
    }

    private static func cachedPackageInfo(
        for entry: Entry,
        scratchDirectory: AbsolutePath,
        fileSystem: FileSysteming
    ) async -> CachedPackageInfo? {
        guard let packagePath = absolutePath(entry.packagePath, scratchDirectory: scratchDirectory),
              let packageInfoPath = absolutePath(entry.packageInfoPath, scratchDirectory: scratchDirectory),
              await isFreshPackageInfo(
                  kind: entry.kind,
                  packageInfoPath: packageInfoPath,
                  packagePath: packagePath,
                  fileSystem: fileSystem
              ),
              let data = try? await fileSystem.readFile(at: packageInfoPath),
              let packageInfo = try? JSONDecoder().decode(PackageInfo.self, from: data)
        else {
            return nil
        }

        return CachedPackageInfo(
            packagePath: packagePath,
            version: entry.version,
            revision: entry.revision,
            packageInfo: packageInfo
        )
    }

    private static func isFreshPackageInfo(
        kind: String,
        packageInfoPath: AbsolutePath,
        packagePath: AbsolutePath,
        fileSystem: FileSysteming
    ) async -> Bool {
        do {
            guard let packageInfoDate = try await fileSystem.fileMetadata(at: packageInfoPath)?.lastModificationDate
            else {
                return false
            }

            guard let manifestDate = try await fileSystem.fileMetadata(
                at: packagePath.appending(component: "Package.swift")
            )?.lastModificationDate
            else {
                return kind == "registry"
            }

            return packageInfoDate >= manifestDate
        } catch {
            return false
        }
    }

    private static func absolutePath(_ path: String, scratchDirectory: AbsolutePath) -> AbsolutePath? {
        try? AbsolutePath(
            validating: normalizedPackagePath(path),
            relativeTo: scratchDirectory
        )
    }

    /// A lookup key that matches either spelling of a temporary directory (see `sanitizedSwiftPackageManagerPath`).
    private static func normalizedPackagePath(_ path: String) -> String {
        let path = sanitizedSwiftPackageManagerPath(path)
        return path.hasPrefix("/private/var/") ? String(path.dropFirst("/private".count)) : path
    }
}

private func sanitizedSwiftPackageManagerPath(_ path: String) -> String {
    String(path.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) })
}

/// On macOS `/var` and `/tmp` are symlinks into `/private`, so a directory under them has two spellings. SwiftPM keeps
/// the spelling it is given, as `AbsolutePath` normalizes lexically, but some recorded paths are real paths, so a
/// workspace state can mix both. Tuist relativizes paths lexically too, and a relative path between the two spellings
/// crosses the symlink, which clang and Xcode resolve to a directory that doesn't exist. Spelling absolute paths like the
/// scratch directory, which the checkouts and Tuist's own paths derive from, keeps them comparable.
private func sanitizedSwiftPackageManagerPath(_ path: String, spelledLike scratchDirectory: AbsolutePath) -> String {
    let path = sanitizedSwiftPackageManagerPath(path)
    let scratchDirectory = scratchDirectory.pathString
    for directory in ["/var", "/tmp"] {
        let realDirectory = "/private\(directory)"
        if scratchDirectory.hasPrefix("\(realDirectory)/"), path.hasPrefix("\(directory)/") {
            return "/private\(path)"
        }
        if scratchDirectory.hasPrefix("\(directory)/"), path.hasPrefix("\(realDirectory)/") {
            return String(path.dropFirst("/private".count))
        }
    }
    return path
}

extension ProjectDescription.Platform {
    /// Maps a XcodeGraph.Platform instance into a  ProjectDescription.Platform instance.
    /// - Parameters:
    ///   - graph: Graph representation of platform model.
    static func from(graph: XcodeGraph.Platform) -> ProjectDescription.Platform {
        switch graph {
        case .macOS:
            return .macOS
        case .iOS:
            return .iOS
        case .tvOS:
            return .tvOS
        case .watchOS:
            return .watchOS
        case .visionOS:
            return .visionOS
        }
    }
}
