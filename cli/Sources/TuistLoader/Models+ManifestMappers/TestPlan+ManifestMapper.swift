import FileSystem
import Foundation
import Path
import ProjectDescription
import TuistAlert
import TuistConstants
import TuistSupport
import XcodeGraph

extension XcodeGraph.TestPlan {
    /// Maps a list of `ProjectDescription.TestPlan` manifests into graph-level `TestPlan` values,
    /// expanding globs for path entries and computing derived paths for generated ones. The first
    /// resolved plan is marked as the default.
    static func from(
        manifests: [ProjectDescription.TestPlan],
        generatorPaths: GeneratorPaths,
        schemeName: String?,
        fileSystem: FileSystem,
        generatedOptions: ProjectDescription.TestActionOptions? = nil
    ) async throws -> [XcodeGraph.TestPlan] {
        let derivedDirectory = generatorPaths.manifestDirectory
            .appending(
                components: Constants.DerivedDirectory.name,
                Constants.DerivedDirectory.testPlans
            )

        var resolved: [XcodeGraph.TestPlan] = []
        for manifest in manifests {
            // swiftlint:disable:next large_tuple
            let generatedPlan: (
                name: String,
                testTargets: [ProjectDescription.TestableTarget],
                path: ProjectDescription.Path?,
                language: SchemeLanguage?,
                region: String?
            )
            switch manifest {
            case let .path(path):
                try await appendPathEntry(
                    path: path,
                    generatorPaths: generatorPaths,
                    schemeName: schemeName,
                    fileSystem: fileSystem,
                    into: &resolved
                )
                continue
            case let .generated(name, testTargets, path):
                generatedPlan = (name, testTargets, path, nil, nil)
            case let .generatedWithLocale(name, testTargets, path, language, region):
                generatedPlan = (name, testTargets, path, language, region)
            }
            let resolvedPath: AbsolutePath = if let explicitPath = generatedPlan.path {
                try generatorPaths.resolve(path: explicitPath)
            } else {
                derivedDirectory.appending(component: "\(generatedPlan.name).xctestplan")
            }
            let targets = try generatedPlan.testTargets.map {
                try TestableTarget.from(manifest: $0, generatorPaths: generatorPaths)
            }
            let coverageTargets = try (generatedOptions?.codeCoverageTargets ?? []).map {
                XcodeGraph.TargetReference(
                    projectPath: try generatorPaths.resolveSchemeActionProjectPath($0.projectPath),
                    name: $0.targetName
                )
            }
            let coverage: Bool?
            switch generatedOptions?.codeCoverage {
            case .enabled: coverage = true
            case .disabled: coverage = false
            case .inherit, .none: coverage = nil
            }
            resolved.append(
                XcodeGraph.TestPlan(
                    path: resolvedPath,
                    testTargets: targets,
                    isDefault: resolved.isEmpty,
                    kind: .generated,
                    coverage: coverage,
                    codeCoverageTargets: coverageTargets,
                    language: generatedPlan.language?.identifier,
                    region: generatedPlan.region
                )
            )
        }

        return resolved
    }

    /// Reads an existing `.xctestplan` file and maps it into the graph model.
    /// `TestPlan.from(manifests:...)` is the normal entry point; this method is exposed for call
    /// sites that already have a resolved path in hand.
    static func from(
        path: AbsolutePath,
        isDefault: Bool,
        generatorPaths: GeneratorPaths
    ) async throws -> XcodeGraph.TestPlan {
        let fileSystem = FileSystem()
        let xcTestPlan: XCTestPlan = try await fileSystem.readJSONFile(at: path, decoder: JSONDecoder())

        var testTargets: [XcodeGraph.TestableTarget] = []
        for testTarget in xcTestPlan.testTargets {
            let containerPath = try generatorPaths.resolve(
                path: .relativeToManifest(relativeContainerPath(from: testTarget.target.containerPath))
            )
            let isProject = containerPath.extension == "xcodeproj"
            let isPackageTarget = if isProject {
                false
            } else {
                try await fileSystem.exists(containerPath.appending(component: Constants.SwiftPackageManager.packageSwiftName))
            }
            testTargets.append(
                TestableTarget(
                    target: TargetReference(
                        projectPath: isProject ? containerPath.removingLastComponent() : containerPath,
                        name: testTarget.target.name
                    ),
                    skipped: !(testTarget.enabled ?? true),
                    isPackageTarget: isPackageTarget
                )
            )
        }

        return XcodeGraph.TestPlan(path: path, testTargets: testTargets, isDefault: isDefault)
    }

    private static func appendPathEntry(
        path: ProjectDescription.Path,
        generatorPaths: GeneratorPaths,
        schemeName: String?,
        fileSystem: FileSystem,
        into resolved: inout [XcodeGraph.TestPlan]
    ) async throws {
        let resolvedPath = try generatorPaths.resolve(path: path)
        let pathString = resolvedPath.pathString

        if pathString.contains("*") {
            let globPathString = String(pathString.dropFirst())
            do {
                let globPaths = try await fileSystem
                    .throwingGlob(directory: .root, include: [globPathString])
                    .collect()
                    .filter { $0.extension == "xctestplan" }
                    .sorted()

                for globPath in globPaths {
                    let testPlan = try await XcodeGraph.TestPlan.from(
                        path: globPath,
                        isDefault: resolved.isEmpty,
                        generatorPaths: generatorPaths
                    )
                    resolved.append(testPlan)
                }
            } catch GlobError.nonExistentDirectory {
                // Skip non-existent glob patterns.
            }
            return
        }

        guard try await fileSystem.exists(resolvedPath) else {
            let schemeContext = schemeName.map { " referenced by the scheme '\($0)'" } ?? ""
            AlertController.current.warning(
                .alert(
                    "Test plan \(resolvedPath.basename) does not exist at \(resolvedPath.pathString)\(schemeContext)"
                )
            )
            return
        }

        guard resolvedPath.extension == "xctestplan" else { return }

        let testPlan = try await XcodeGraph.TestPlan.from(
            path: resolvedPath,
            isDefault: resolved.isEmpty,
            generatorPaths: generatorPaths
        )
        resolved.append(testPlan)
    }

    /// Strips the `container:` prefix from an `.xctestplan` container path, returning the
    /// relative path that follows it. Returns the input unchanged when no prefix is
    /// present.
    private static func relativeContainerPath(from containerPath: String) -> String {
        let prefix = "container:"
        guard containerPath.hasPrefix(prefix) else { return containerPath }
        return String(containerPath.dropFirst(prefix.count))
    }
}
