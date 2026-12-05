import Foundation
import Path
import TuistCore
import TuistLogging
import TuistSupport
import XcodeGraph

/// Generates the plumbing that lets targets without a runtime bundle reach their resources via
/// `Bundle.module` — mirroring SwiftPM's shape.
///
/// For each target the mapper, when needed:
///   1. Splits the target's buildable folders and resources between the target itself and a
///      synthesised companion `.bundle` target (for static frameworks and other targets that
///      cannot host their own resources).
///   2. Writes a `TuistBundle+<Target>.swift` accessor into the target's Derived directory so
///      that user code can call `Bundle.module`.
///   3. For Objective-C targets generated from Swift packages, asks Xcode to generate resource
///      accessors with the same build setting as Swift Package Manager.
public struct ResourcesProjectMapper: ProjectMapping {
    private let contentHasher: ContentHashing
    private let buildableFolderChecker: BuildableFolderChecking
    private let bundleAccessorTemplate: BundleAccessorTemplating
    private let partitioner = BuildableFolderResourcePartitioner()

    public init(
        contentHasher: ContentHashing,
        buildableFolderChecker: BuildableFolderChecking = BuildableFolderChecker(),
        bundleAccessorTemplate: BundleAccessorTemplating = BundleAccessorTemplate()
    ) {
        self.contentHasher = contentHasher
        self.buildableFolderChecker = buildableFolderChecker
        self.bundleAccessorTemplate = bundleAccessorTemplate
    }

    public func map(project: Project) async throws -> (Project, [SideEffectDescriptor]) {
        guard !project.options.disableBundleAccessors else {
            return (project, [])
        }
        Logger.current.debug("Transforming project \(project.name): Generating bundles for libraries'")

        var sideEffects: [SideEffectDescriptor] = []
        var targets: [String: Target] = [:]

        for target in project.targets.values {
            let (mappedTargets, targetSideEffects) = try await mapTarget(target, project: project)
            mappedTargets.forEach { targets[$0.name] = $0 }
            sideEffects.append(contentsOf: targetSideEffects)
        }

        var project = project
        project.targets = targets

        return (project, sideEffects)
    }

    public func mapTarget(_ target: Target, project: Project) async throws -> ([Target], [SideEffectDescriptor]) {
        guard try await targetNeedsBundleSynthesis(target, project: project) else {
            return ([target], [])
        }

        let objcResourceAccessorNeeded = targetNeedsObjcResourceAccessor(target)
        let bundleName = "\(project.name)_\(target.name.sanitizedModuleName)"
        let resourceBundleName = objcResourceAccessorNeeded ? bundleName.asLegalCIdentifier : bundleName
        var modifiedTarget = target
        var additionalTargets: [Target] = []
        var sideEffects: [SideEffectDescriptor] = []

        if targetNeedsCompanionBundle(target) {
            let companion = synthesizeCompanionBundle(for: target, bundleName: resourceBundleName, project: project)
            modifiedTarget = companion.modifiedTarget
            additionalTargets.append(companion.bundleTarget)
        }

        if try await targetNeedsSwiftAccessor(target) {
            try appendSwiftBundleAccessor(
                to: &modifiedTarget,
                sideEffects: &sideEffects,
                target: target,
                project: project,
                bundleName: resourceBundleName
            )
            if targetNeedsCompanionBundle(target) {
                modifiedTarget = addingModuleResourceBundleAvailableCondition(to: modifiedTarget)
            }
        }

        if objcResourceAccessorNeeded {
            modifiedTarget = addingObjcResourceAccessorGeneration(to: modifiedTarget)
        }

        return ([modifiedTarget] + additionalTargets, sideEffects)
    }

    // MARK: - Should we map this target?

    private func targetNeedsBundleSynthesis(_ target: Target, project: Project) async throws -> Bool {
        if !target.resources.resources.isEmpty { return true }
        if !target.coreDataModels.isEmpty { return true }
        // `.metal` files are declared by users as sources, but SwiftPM treats them as resources
        // (xcbuildFileTypes) and Xcode compiles them into `default.metallib` — which has to ship
        // inside the resource bundle for `Bundle.module` to resolve it at runtime.
        if target.sources.contains(where: \.path.routesThroughResourceBundle) { return true }
        if try await buildableFolderChecker.containsResources(target.buildableFolders) { return true }
        if buildableFoldersContainBundleResources(target: target, project: project) { return true }
        return false
    }

    private func targetNeedsCompanionBundle(_ target: Target) -> Bool {
        !target.supportsResources || target.product == .staticFramework
    }

    private func targetNeedsSwiftAccessor(_ target: Target) async throws -> Bool {
        let containsSwift = target.sources.contains(where: { $0.path.extension == "swift" })
        let containsSourcesInBuildableFolders = try await buildableFolderChecker
            .containsSources(target.buildableFolders)
        return containsSwift || containsSourcesInBuildableFolders
    }

    private func targetNeedsObjcResourceAccessor(_ target: Target) -> Bool {
        guard target.metadata.tags.contains(TargetTags.swiftPackage) else { return false }
        let containsObjc = target.sources.contains {
            $0.path.extension == "m" || $0.path.extension == "mm"
        }
        let hasBundleResources = !target.resources.resources
            .filter { $0.path.extension != "xcprivacy" }
            .isEmpty
        let needsBundle = !target.supportsResources || target.product == .staticFramework
        return containsObjc && hasBundleResources && needsBundle
    }

    /// Files inside buildable folders that should trip bundle synthesis but aren't caught by
    /// `BuildableFolderChecker.containsResources` (which treats anything in `validSourceExtensions`
    /// as a source): files declared as resource synthesizers, and source-like extensions that
    /// SwiftPM routes through the resource bundle (today: `.metal`).
    private func buildableFoldersContainBundleResources(target: Target, project: Project) -> Bool {
        let synthesizerExtensions = Set(project.resourceSynthesizers.flatMap(\.extensions))
        return target.buildableFolders.contains(where: { folder in
            guard folder.contents == nil else { return false }
            return folder.resolvedFiles.contains(where: { file in
                file.path.routesThroughResourceBundle
                    || synthesizerExtensions.contains(file.path.extension ?? "")
            })
        })
    }

    // MARK: - Companion bundle target

    private struct CompanionBundleResult {
        let modifiedTarget: Target
        let bundleTarget: Target
    }

    private func synthesizeCompanionBundle(
        for target: Target,
        bundleName: String,
        project: Project
    ) -> CompanionBundleResult {
        let partition = partitioner.partition(
            target.buildableFolders,
            explicitCatalogSources: Set(target.sources.compactMap {
                ["xcassets", "xcstrings"].contains($0.path.extension?.lowercased() ?? "") ? $0.path : nil
            }),
            explicitCatalogResources: Set(target.resources.resources.compactMap {
                ["xcassets", "xcstrings"].contains($0.path.extension?.lowercased() ?? "") ? $0.path : nil
            })
        )

        let routing = DeclaredBuildableFolderRouting(
            folders: partition.declaredMixedFolders,
            sourceRootPath: project.sourceRootPath
        )
        let bundleTarget = makeBundleTarget(
            for: target,
            bundleName: bundleName,
            buildableFolders: partition.bundleTargetFolders
        ).appendingListSettings(routing.bundleTargetSettings())

        var modifiedTarget = target

        // Drop source-listed files that SwiftPM routes through the resource bundle (today:
        // `.metal`). The bundle target's `sources` parameter, set in `makeBundleTarget`, picks
        // them up so Xcode compiles them inside the bundle.
        modifiedTarget.sources = target.sources.filter { !$0.path.routesThroughResourceBundle }

        // Asset catalogs (.xcassets) sit on the main target's Sources phase so Xcode generates
        // typed asset symbols, and on the companion bundle's Resources phase so the catalog is
        // actually compiled. Discovered catalogs keep synchronized membership in both targets:
        // swift-build moves source-generating Resources entries into Sources for symbol generation.
        // Explicit declarations take precedence over implicit membership to preserve per-file metadata.
        // A catalog declared as a buildable root still needs its explicit Sources reference.
        //   - https://github.com/swiftlang/swift-build/blob/89af69d6b4effc57993c35181b8726d292749b47/Sources/SWBTaskConstruction/TaskProducers/BuildPhaseTaskProducers/SourcesTaskProducer.swift#L263-L275
        // Explicit `resources` entries mirror SwiftPM's PIF builder:
        //   - https://github.com/swiftlang/swift-package-manager/blob/main/Sources/XCBuildSupport/PIFBuilder.swift#L944-L952
        //   - https://github.com/swiftlang/swift-package-manager/blob/main/Sources/SwiftBuildSupport/PackagePIFProjectBuilder.swift#L347-L353
        appendUniqueSourceFiles(
            paths: target.resources.resources.compactMap { resource in
                guard resource.path.extension?.lowercased() == "xcassets" else { return nil }
                return resource.path
            } + target.buildableFolders.compactMap { folder in
                folder.path.extension?.lowercased() == "xcassets" ? folder.path : nil
            },
            to: &modifiedTarget
        )

        // String catalogs (.xcstrings) stay on the main target's Resources phase, or in its
        // synchronized membership, so swift-build can generate string symbols when enabled.
        // Swift string extraction is independently controlled by SWIFT_EMIT_LOC_STRINGS.
        // The companion bundle compiles the catalog to .strings for `Bundle.module` lookups.
        // `PACKAGE_RESOURCE_BUNDLE_NAME` (set on the main target below) makes swift-build's
        // `XCStringsCompiler.shouldCompileCatalog` skip catalog compilation here, so the catalog
        // is only compiled once, inside the companion bundle.
        //   - https://github.com/swiftlang/swift-build/blob/main/Sources/SWBApplePlatform/XCStringsCompiler.swift
        modifiedTarget.resources.resources = target.resources.resources.filter { $0.path.extension == "xcstrings" }
        modifiedTarget.copyFiles = []
        modifiedTarget.buildableFolders = partition.originalTargetFolders
        modifiedTarget.dependencies.append(.target(
            name: bundleName,
            status: .required,
            condition: .when(target.dependencyPlatformFilters)
        ))

        // `PACKAGE_RESOURCE_BUNDLE_NAME` tells Xcode that a companion bundle target owns the
        // compiled asset catalogs, which suppresses `LinkAssetCatalog` on this target while
        // preserving `GenerateAssetSymbols` for typed resource accessors. Without this,
        // `xcodebuild archive` fails for static targets because `LinkAssetCatalog` references an
        // `UninstalledProducts` path that doesn't exist during archiving.
        //
        // `PACKAGE_RESOURCE_TARGET_KIND = "regular"` identifies the main compilation target,
        // rather than its resource bundle. It does not enable Swift string extraction.
        // Mirrors SwiftPM's PIF builder:
        //   - https://github.com/swiftlang/swift-package-manager/blob/main/Sources/XCBuildSupport/PIFBuilder.swift#L642
        //   - https://github.com/swiftlang/swift-package-manager/blob/main/Sources/SwiftBuildSupport/PackagePIFProjectBuilder%2BModules.swift#L524
        var base = modifiedTarget.settings?.base ?? SettingsDictionary()
        base["PACKAGE_RESOURCE_BUNDLE_NAME"] = .string(bundleName)
        base["PACKAGE_RESOURCE_TARGET_KIND"] = .string("regular")
        // Xcode adds files created after generation to every target sharing a synchronized folder, and this target's
        // exceptions only cover the resources present at generation. Resources belong in the companion bundle (a
        // static product can't ship them), so exclude resource file types here, the way the bundle excludes sources.
        // Excluding by name only adds to the user's exclusions; re-including sources instead would override them.
        if !partition.originalTargetFolders.isEmpty { excludeStaticTargetResources(in: &base) }
        modifiedTarget.settings = modifiedTarget.settings?.with(base: base)
            ?? Settings(base: base, configurations: [:])
        modifiedTarget = modifiedTarget.appendingListSettings(routing.originalTargetSettings())

        return CompanionBundleResult(modifiedTarget: modifiedTarget, bundleTarget: bundleTarget)
    }

    private func makeBundleTarget(
        for target: Target,
        bundleName: String,
        buildableFolders: [BuildableFolder]
    ) -> Target {
        var synthesizedMetadata = target.metadata
        synthesizedMetadata.tags.insert("tuist:synthesized")
        var settings: SettingsDictionary = [
            "CODE_SIGNING_ALLOWED": "NO",
            "SKIP_INSTALL": "YES",
            "GENERATE_MASTER_OBJECT_FILE": "NO",
            "VERSIONING_SYSTEM": "",
            // https://github.com/swiftlang/swift-package-manager/blob/main/Sources/XCBuildSupport/PIFBuilder.swift#L925
            // https://github.com/swiftlang/swift-package-manager/blob/main/Sources/SwiftBuildSupport/PackagePIFProjectBuilder.swift#L225
            "PACKAGE_RESOURCE_TARGET_KIND": "resource",
        ]
        if !buildableFolders.isEmpty {
            // The bundle shares synchronized folders with the static target, and Xcode adds files created after
            // generation to both. Name patterns apply at any depth, so sources added later compile only in the
            // static target. `.metal` stays: it compiles into the bundle.
            let sourceExtensions = Target.validSourceExtensions + Target.validSourceCompatibleFolderExtensions
                + Target.validHeaderExtensions
            settings["EXCLUDED_SOURCE_FILE_NAMES"] = .array(
                ["$(inherited)"] + sourceExtensions.filter { $0 != "metal" }.map { "*.\($0)" }
            )
        }
        return Target(
            name: bundleName,
            destinations: target.destinations,
            product: .bundle,
            productName: bundleName,
            bundleId: "\(target.bundleId).generated.resources",
            deploymentTargets: target.deploymentTargets,
            infoPlist: .extendingDefault(with: [:]),
            settings: Settings(base: settings, configurations: [:]),
            sources: target.sources.filter(\.path.routesThroughResourceBundle),
            resources: target.resources,
            copyFiles: target.copyFiles,
            coreDataModels: target.coreDataModels,
            filesGroup: target.filesGroup,
            metadata: synthesizedMetadata,
            buildableFolders: buildableFolders
        )
    }

    // MARK: - Synthesised accessor files

    private func appendSwiftBundleAccessor(
        to modifiedTarget: inout Target,
        sideEffects: inout [SideEffectDescriptor],
        target: Target,
        project: Project,
        bundleName: String
    ) throws {
        let file = bundleAccessorTemplate.swiftAccessor(target: target, bundleName: bundleName, project: project)
        let hash = try file.contents.map(contentHasher.hash)
        modifiedTarget.sources.append(SourceFile(path: file.path, contentHash: hash))
        sideEffects.append(.file(.init(path: file.path, contents: file.contents, state: .present)))
    }

    /// Foundation's `#bundle` macro expands to `Bundle.module` only when this compilation
    /// condition declares that the module's resources live in a separate resource bundle —
    /// SwiftPM sets it for resource-bearing modules. Without it, the macro falls back to a
    /// DSO-handle lookup that resolves to the main bundle for statically linked code, where
    /// the companion bundle's resources are invisible.
    ///   - https://github.com/swiftlang/swift-foundation/blob/main/Sources/FoundationMacros/BundleMacro.swift
    ///   - https://github.com/swiftlang/swift-package-manager/blob/main/Sources/SwiftBuildSupport/PackagePIFProjectBuilder%2BModules.swift
    private func addingModuleResourceBundleAvailableCondition(to target: Target) -> Target {
        let condition = "SWIFT_MODULE_RESOURCE_BUNDLE_AVAILABLE"
        let key = "SWIFT_ACTIVE_COMPILATION_CONDITIONS"

        func appending(to value: SettingValue?) -> SettingValue {
            switch value {
            case let .array(values):
                guard !values.contains(condition) else { return .array(values) }
                return .array(values + [condition])
            case let .string(value):
                let tokens = value.split(whereSeparator: \.isWhitespace)
                guard !tokens.contains(Substring(condition)) else { return .string(value) }
                return .string("\(value) \(condition)")
            case nil:
                return .array(["$(inherited)", condition])
            }
        }

        var base = target.settings?.base ?? SettingsDictionary()
        base[key] = appending(to: base[key])

        // Configuration-specific values override the base wholesale unless they include
        // $(inherited), so any configuration that defines the setting needs the condition too.
        var configurations = target.settings?.configurations ?? [:]
        for (buildConfiguration, configuration) in configurations {
            guard var configuration, configuration.settings[key] != nil else { continue }
            configuration.settings[key] = appending(to: configuration.settings[key])
            configurations[buildConfiguration] = configuration
        }

        var target = target
        target.settings = target.settings.map {
            Settings(
                base: base,
                baseDebug: $0.baseDebug,
                configurations: configurations,
                defaultSettings: $0.defaultSettings,
                defaultConfiguration: $0.defaultConfiguration
            )
        } ?? Settings(base: base, configurations: [:])
        return target
    }

    private func addingObjcResourceAccessorGeneration(to target: Target) -> Target {
        var target = target
        var settings = target.settings?.base ?? SettingsDictionary()
        settings["GENERATE_RESOURCE_ACCESSORS"] = .string("YES")
        target.settings = target.settings?.with(base: settings)
            ?? Settings(base: settings, configurations: [:])
        return target
    }

    private func appendUniqueSourceFiles(paths: [AbsolutePath], to target: inout Target) {
        guard !paths.isEmpty else { return }

        var existingPaths = Set(target.sources.map(\.path))
        for path in paths where existingPaths.insert(path).inserted {
            target.sources.append(SourceFile(path: path))
        }
    }
}

/// Resource extensions a static target with a companion bundle never needs in its own build phases. Catalogs
/// (`xcassets`, `xcstrings`) and Core Data models drive code generation on the target, and DocC catalogs hold
/// `md` and `tutorial` files, so they stay. Unknown extensions still need `tuist generate` to be routed.
private let staticTargetExcludedResourceExtensions: [String] = {
    let kept: Set<String> = ["xcstrings", "xcassets", "xcdatamodeld", "xcmappingmodel", "md", "tutorial", "bundle", "app"]
    let common = [
        "png", "jpg", "jpeg", "gif", "heic", "webp", "pdf", "svg", "ttf", "otf", "ttc", "woff", "woff2",
        "html", "css", "csv", "xml", "lottie", "caf", "m4a", "aiff", "scn", "usdz", "reality",
    ]
    var seen = Set<String>()
    return (Target.validResourceExtensions + Target.validResourceCompatibleFolderExtensions + common)
        .filter { !kept.contains($0) && seen.insert($0).inserted }
}()

private func excludeStaticTargetResources(in settings: inout SettingsDictionary) {
    let existing: [String] = switch settings["EXCLUDED_SOURCE_FILE_NAMES"] {
    case let .array(values): values
    case let .string(value): [value]
    case .none: ["$(inherited)"]
    }
    settings["EXCLUDED_SOURCE_FILE_NAMES"] = .array(existing + staticTargetExcludedResourceExtensions.map { "*.\($0)" })
}
