import Foundation
import Mockable
import Path
import XcodeGraph

public struct StaticXCFrameworkAppIntentsMetadata: Hashable, Sendable {
    public let frameworkName: String
    public let metadataPath: AbsolutePath

    public init(frameworkName: String, metadataPath: AbsolutePath) {
        self.frameworkName = frameworkName
        self.metadataPath = metadataPath
    }
}

@Mockable
public protocol GraphTraversing {
    /// Graph name
    var name: String { get }

    /// Returns true if the project has package dependencies.
    var hasPackages: Bool { get }

    /// Returns true if the graph has remote packages.
    var hasRemotePackages: Bool { get }

    /// The path to the directory from where the graph has been loaded.
    var path: AbsolutePath { get }

    /// Returns the graph's workspace.
    var workspace: Workspace { get }

    /// Returns the graph projects.
    var projects: [AbsolutePath: Project] { get }

    /// Returns all the targets of the graph.
    func targets() -> [AbsolutePath: [String: Target]]

    /// Dependencies.
    var dependencies: [GraphDependency: Set<GraphDependency>] { get }

    /// Returns all the apps from the graph.
    func apps() -> Set<GraphTarget>

    /// - Returns: All the schemes of the graph
    func schemes() -> [Scheme]

    /// Returns the test targets referenced by a scheme's test action.
    func testTargets(for schemeName: String) -> Set<GraphTarget>

    /// Returns the targets from the project that lives in the directory from which the graph has been loaded.
    func rootTargets() -> Set<GraphTarget>

    /// Returns all the targets of the project.
    func allTargets() -> Set<GraphTarget>

    /// Returns all the targets of the project, topological sorted.
    func allTargetsTopologicalSorted() throws -> [GraphTarget]

    /// Returns all the internal targets, that is, excluding `Dependencies`.
    func allInternalTargets() -> Set<GraphTarget>

    /// - Returns: All the test plans of the graph
    func allTestPlans() -> Set<TestPlan>

    /// Returns the project from which the graph has been loaded.
    func rootProjects() -> Set<Project>

    /// Returns the list of all the pre-compiled frameworks that are part of the graph.
    func precompiledFrameworksPaths() -> Set<AbsolutePath>

    /// Returns all the targets of a given product.
    /// - Parameter product: Product.
    func targets(product: Product) -> Set<GraphTarget>

    /// It returns the target with the given name in the project that is defined in the given directory path.
    /// - Parameters:
    ///   - path: Path to the directory that contains the definition of the project with the target is defined.
    ///   - name: Name of the target.
    func target(path: AbsolutePath, name: String) -> GraphTarget?

    /// It returns the targets of the project defined in the directory at the given path.
    /// - Parameter path: Path to the directory that contains the definition of the project.
    func targets(at path: AbsolutePath) -> Set<GraphTarget>

    /// - Returns: The test plans with the given name.
    func testPlan(name: String) -> TestPlan?

    /// - Returns: All direct and transitive target dependencies
    func allTargetDependencies(path: AbsolutePath, name: String) -> Set<GraphTarget>

    /// - Returns: All direct and transitive target dependencies, traversing from the passed targets
    func allTargetDependencies(traversingFromTargets: [GraphTarget]) -> Set<GraphTarget>

    /// Returns App Intents metadata directories declared by transitive static XCFramework dependencies.
    ///
    /// This is specific to static XCFrameworks because they are the ones that need extra project-generation
    /// help for Xcode's App Intents pipeline. Dynamic frameworks keep their metadata in the normal framework
    /// bundle layout, which Xcode already handles through the regular dependency metadata flow. Static
    /// XCFrameworks, on the other hand, need their metadata surfaced explicitly so Tuist can recreate the
    /// sibling `<Name>.appintents` layout and populate the dependency metadata file lists.
    ///
    /// We traverse through both target and binary edges because static XCFrameworks can depend on
    /// other binaries, and Xcode resolves the final slice from the copied XCFramework graph at build time.
    func staticXCFrameworkAppIntentsMetadata(path: AbsolutePath, name: String) throws -> Set<
        StaticXCFrameworkAppIntentsMetadata
    >

    /// Given a project directory and target name, it returns **all** its direct target dependencies (including external
    /// dependencies).
    /// If you want only direct target dependencies present in the same project as the target, use `directLocalTargetDependencies`
    /// instead.
    /// - Parameters:
    ///   - path: Path to the directory that contains the target's project.
    ///   - name: Target name.
    func directTargetDependencies(path: AbsolutePath, name: String) -> Set<GraphTargetReference>

    /// Given a project directory and target name, it returns direct target dependencies from the **same project only** (same
    /// path).
    /// Excludes dependencies from other projects in the workspace AND external dependencies.
    /// To get all local (non-external) dependencies, use `directNonExternalTargetDependencies`.
    /// - Parameters:
    ///   - path: Path to the directory that contains the project.
    ///   - name: Target name.
    func directLocalTargetDependencies(path: AbsolutePath, name: String) -> Set<GraphTargetReference>

    /// Given a project directory and target name, it returns all its direct target dependencies from local projects (excluding
    /// external dependencies).
    /// This includes dependencies from the same project AND other local projects in the workspace.
    /// To get only dependencies from the same project, use `directLocalTargetDependencies`.
    /// - Parameters:
    ///   - path: Path to the directory that contains the project.
    ///   - name: Target name.
    func directNonExternalTargetDependencies(path: AbsolutePath, name: String) -> Set<GraphTargetReference>

    /// Given a project directory and a target name, it returns all the dependencies that are extensions.
    /// - Parameters:
    ///   - path: Path to the directory that contains the project.
    ///   - name: Target name.
    func appExtensionDependencies(path: AbsolutePath, name: String) -> Set<GraphTargetReference>

    /// Returns the transitive resource bundle dependencies for the given target.
    /// - Parameters:
    ///   - path: Path to the directory where the project that defines the target is located.
    ///   - name: Name of the target.
    func resourceBundleDependencies(path: AbsolutePath, name: String) -> Set<GraphDependencyReference>

    /// Returns the same bundles as `resourceBundleDependencies`, but only the ones produced by a target,
    /// and retaining the project and target that produce each one. `resourceBundleDependencies` reduces a
    /// bundle to its product name, which is not enough to reference the producer across projects.
    /// Precompiled bundles have no producing target and are omitted.
    /// - Parameters:
    ///   - path: Path to the directory where the project that defines the target is located.
    ///   - name: Name of the target.
    func resourceBundleTargetDependencies(path: AbsolutePath, name: String) -> Set<GraphTargetReference>

    /// It returns true if the given target can be compiled for Mac Catalyst. To be able to compile it for Catalyst, itself and
    /// all its
    /// dependencies need to support Mac Catalyst. Otherwise it'll yield a "X not found" error.
    /// - Parameters:
    ///   - path: Path to the directory where the project that defines the target is located.
    ///   - name: Name of the target.
    /// - Returns: True if a given target can be compiled for Mac Catalyst.
    func buildsForMacCatalyst(path: AbsolutePath, name: String) -> Bool

    /// Returns all non-transitive target static dependencies for the given target.
    /// - Parameters:
    ///   - path: Path to the directory where the project that defines the target is located.
    ///   - name: Name of the target.
    func directStaticDependencies(path: AbsolutePath, name: String) -> Set<GraphDependencyReference>

    /// Given a project directory and a target name, it returns an appClips dependency.
    /// - Parameters:
    ///   - path: Path to the directory that contains the project.
    ///   - name: Target name.
    func appClipDependencies(path: AbsolutePath, name: String) -> GraphTargetReference?

    /// Given a project directory and a target name, it returns the list of dependencies that need to be embedded into the target
    /// product.
    /// - Parameters:
    ///   - path: Path to the directory that contains the project.
    ///   - name: Target name.
    func embeddableFrameworks(path: AbsolutePath, name: String) -> Set<GraphDependencyReference>

    /// Given a project directory and a target name, it returns the list of dependencies that need to be linked from the target.
    /// - Parameters:
    ///   - path: Path to the directory that contains the project.
    ///   - name: Target name.
    func linkableDependencies(path: AbsolutePath, name: String) throws -> Set<GraphDependencyReference>

    /// Returns the package products a static target needs built to compile: the ones reachable through its static
    /// dependency chain, including through the xcframeworks of targets replaced with cached binaries.
    /// - Parameters:
    ///   - path: Path to the directory that contains the target's project.
    ///   - name: Name of the target.
    func packageProductsLinkedThroughStaticTargets(path: AbsolutePath, name: String) -> Set<GraphDependencyReference>

    /// Given a project directory and a target name, it returns the list of dependencies that need to be added to the searchable
    /// path from the target.
    /// - Parameters:
    ///   - path: Path to the directory that contains the project.
    ///   - name: Target name.
    func searchablePathDependencies(path: AbsolutePath, name: String) throws -> Set<GraphDependencyReference>

    /// Given a project directory and a target name, it returns a list of dependencies that need to be included in a copy files
    /// build phase
    ///
    /// - Parameters:
    ///   - path: Path to the directory that contains the project.
    ///   - name: Target name
    func copyProductDependencies(path: AbsolutePath, name: String) -> Set<GraphDependencyReference>

    /// Given a project directory and a target name, it returns a list of dependencies that need to be included in a copy
    /// executables build phase
    ///
    /// - Parameters:
    ///   - path: Path to the directory that contains the project.
    ///   - name: Target name
    func executableDependencies(path: AbsolutePath, name: String) -> Set<GraphDependencyReference>

    /// Given a project directory and a target name, it returns the list of header folders that should be exposed to the target.
    /// - Parameters:
    ///   - path: Path to the directory that contains the project.
    ///   - name: Target name
    func librariesPublicHeadersFolders(path: AbsolutePath, name: String) -> Set<AbsolutePath>

    /// Given a project directory and a target name, it returns the list of library folders that should be exposed to the target.
    /// - Parameters:
    ///   - path: Path to the directory that contains the project.
    ///   - name: Target name.
    func librariesSearchPaths(path: AbsolutePath, name: String) throws -> Set<AbsolutePath>

    /// Given a project directory and a target name, it returns the list of foldres with Swift modules that should be expoed to
    /// the target.
    /// - Parameters:
    ///   - path: Path to the directory that contains the project.
    ///   - name: Target name.
    func librariesSwiftIncludePaths(path: AbsolutePath, name: String) -> Set<SwiftIncludePath>

    /// Returns all runpath search paths of the given target
    /// Currently applied only to test targets with no host application
    /// - Parameters:
    ///     - path; Path to the directory where the project that defines the target
    ///     - name: Name of the target
    func runPathSearchPaths(path: AbsolutePath, name: String) -> Set<AbsolutePath>

    /// It returns the host target for the given target.
    /// - Parameters:
    ///     - path; Path to the directory where the project that defines the target
    ///     - name: Name of the target
    func hostTargetFor(path: AbsolutePath, name: String) -> GraphTarget?

    /// For the project at the given path, it returns all the dependencies that should
    /// be referenced from the project. This method is intended to be used when generating
    /// the groups.
    /// - Parameter path: Path to the directory where the project is defined.
    func allProjectDependencies(path: AbsolutePath) throws -> Set<GraphDependencyReference>

    /// Determines whether ENABLE_TESTING_SEARCH_PATHS needs to be enabled
    ///
    /// - Parameters:
    ///   - path: Path to the project tha defines the target.
    ///   - name: Target name.
    /// - Returns: True if the given target needs to have ENABLE_TESTING_SEARCH_PATHS enabled, false otherwise
    func needsEnableTestingSearchPaths(path: AbsolutePath, name: String) -> Bool

    /// Returns true if the given target depends on XCTest.
    /// - Parameters:
    ///   - path: Path to the project tha defines the target.
    ///   - name: Target name.
    func dependsOnXCTest(path: AbsolutePath, name: String) -> Bool

    /// Given a project directory and a target name, it returns all the dependencies that are ExtensionKit extensions.
    /// - Parameters:
    ///   - path: Path to the directory that contains the project.
    ///   - name: Target name.
    func extensionKitExtensionDependencies(path: AbsolutePath, name: String) -> Set<GraphTargetReference>

    /// Given a project directory and a target name, it returns all the dependencies that are login items.
    /// - Parameters:
    ///   - path: Path to the directory that contains the project.
    ///   - name: Target name.
    func loginItemDependencies(path: AbsolutePath, name: String) -> Set<GraphTargetReference>

    /// Given a project and a target name, it returns all the direct target dependencies of the target that represent Swift Macro
    /// executables.
    /// - Parameters:
    ///   - path: Path to the directory that contains the project.
    ///   - name: Target name.
    func directSwiftMacroExecutables(path: AbsolutePath, name: String) -> Set<GraphDependencyReference>

    /// Given a project and a target name, it returns all the direct target dependencies that are a target representing
    /// a Swift Macro
    /// - Parameters:
    ///   - path: Path to the directory that contains the project.
    ///   - name: Target name.
    func directSwiftMacroTargets(path: AbsolutePath, name: String) -> Set<GraphTargetReference>

    /// Given a project and a target name, it returns all the target dependencies that are a target representing
    /// a Swift Macro
    /// - Parameters:
    ///   - path: Path to the directory that contains the project.
    ///   - name: Target name.
    func allSwiftMacroTargets(path: AbsolutePath, name: String) -> Set<GraphTarget>

    /// It returns a set containing the external dependencies that are not referenced by the projects either directly nor
    /// transitively.
    /// - Returns: The list of dependencies.
    func allOrphanExternalTargets() -> Set<GraphTarget>

    /// Returns all the non-external targets of the graph that depend on a external target.
    /// - Returns: A set containing all the targets.
    func targetsWithExternalDependencies() -> Set<GraphTarget>

    /// Returns all the targets that are part of external projects.
    /// - Returns: A set containing all the external project targets
    func allExternalTargets() -> Set<GraphTarget>

    /// External targets (e.g. from packages) might indicate that they support platforms that
    /// they don't really support. To prevent this from causing compilation issues, Tuist cascades
    /// the supported platforms down to the external dependencies.
    /// This function narrows down the platforms of the external dependencies and returns a
    /// dictionary containing the graph target as a key, and the supported platforms as the value.
    /// - Returns: A dictionary with the graph targets as keys, and the platforms that they support
    /// as values
    func externalTargetSupportedPlatforms() -> [GraphTarget: Set<Platform>]

    /// External targets (e.g. from packages) might indicate that they support destinations that
    /// they don't really support. To prevent this from causing compilation issues, Tuist cascades
    /// the supported destinations down to the external dependencies.
    /// This function narrows down the destinations of the external dependencies and returns a
    /// dictionary containing the graph target as a key, and the supported destinations as the value.
    /// - Returns: A dictionary with the graph targets as keys, and the destinations that they support
    /// as values
    func externalTargetSupportedDestinations() -> [GraphTarget: Set<Destination>]

    /// Propagates destinations from production consumers and additional roots with inferred effective destinations.
    func externalTargetSupportedDestinations(including additionalRoots: Set<GraphTarget>) -> [GraphTarget: Set<Destination>]

    /// Given a target's project path and name, it returns its target dependencies that are external.
    /// - Parameters:
    ///   - path: Project path.
    ///   - name: Target name.
    /// - Returns: A set containing all the direct target dependencies that are external.
    func directTargetExternalDependencies(path: AbsolutePath, name: String) -> Set<GraphTargetReference>

    /// Returns all precompiled Swift macro executables used by a target or its transitive dependencies.
    /// - Parameters:
    ///   - path: Path to the directory that contains the project.
    ///   - name: Target name.
    func allPrecompiledSwiftMacroExecutables(path: AbsolutePath, name: String) -> Set<String>

    /// Given a target's project path and name, it returns all XCFramework dependencies that linked by a dynamic XCFramework.
    /// - Parameters:
    ///   - path: Project path.
    ///   - name: Target name.
    func staticObjcXCFrameworksLinkedByDynamicXCFrameworkDependencies(
        path: AbsolutePath,
        name: String
    ) -> Set<GraphDependency>

    /// Given a target's project path and name, it returns all static XCFramework
    /// dependencies with Swift modules that are reached through a dynamic XCFramework.
    /// These need module visibility (FRAMEWORK_SEARCH_PATHS) at the consumer level
    /// but must NOT be relinked, since the dynamic xcframework already absorbed them.
    /// - Parameters:
    ///   - path: Project path.
    ///   - name: Target name.
    func staticXCFrameworksLinkedByDynamicXCFrameworkDependencies(
        path: AbsolutePath,
        name: String
    ) -> Set<GraphDependency>

    /// Static Objective-C xcframeworks (that ship their own module map) reachable in this graph
    /// from the target through targets that no longer exist in `currentGraph`. Used to recover
    /// module visibility after a binary-cache substitution drops the graph edge to the static
    /// xcframework a cached dynamic dependency still imports in its `.swiftmodule`.
    func staticObjcXCFrameworksReachableViaCachedTargets(
        path: AbsolutePath,
        name: String,
        currentGraph: Graph
    ) -> Set<GraphDependency>

    /// Static Swift xcframeworks reachable in this graph from the target through targets
    /// that no longer exist in `currentGraph`. Sister to
    /// `staticObjcXCFrameworksReachableViaCachedTargets` for the Swift-module flavour.
    func staticSwiftXCFrameworksReachableViaCachedTargets(
        path: AbsolutePath,
        name: String,
        currentGraph: Graph
    ) -> Set<GraphDependency>

    /// Given a scheme, it returns the runnable target.
    /// - Parameter scheme: Scheme to check against.
    /// - Returns: The runnable target if any.
    func schemeRunnableTarget(scheme: Scheme) -> GraphTarget?
}

extension GraphTraversing {
    public func apps() -> Set<GraphTarget> {
        targets(product: .app)
    }
}
