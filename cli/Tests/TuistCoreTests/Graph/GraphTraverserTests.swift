import FileSystem
import Foundation
import Path
import TestCoverageAttribution
import Testing
import TuistSupport
import XcodeGraph
import XCTest
@testable import TuistCore
@testable import TuistTesting

@Suite(.coverageAttribution)
struct GraphTraverserPackageProductTests {
    @Test func packageProductsLinkedThroughStaticTargetsIncludesDirectAndTransitiveProducts() {
        // Given
        let feature = Target.test(name: "Feature", product: .staticFramework)
        let featureCore = Target.test(name: "FeatureCore", product: .staticFramework)
        let project = Project.test(path: "/path/project", targets: [feature, featureCore])
        let featureDependency = GraphDependency.target(name: feature.name, path: project.path)
        let featureCoreDependency = GraphDependency.target(name: featureCore.name, path: project.path)
        let packageProduct = GraphDependency.packageProduct(
            path: "/path/package",
            product: "SwiftProtobuf",
            type: .runtime
        )
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: [
                featureDependency: [featureCoreDependency],
                featureCoreDependency: [packageProduct],
            ]
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let packageProducts = subject.packageProductsLinkedThroughStaticTargets(
            path: project.path,
            name: feature.name
        )
        let directPackageProducts = subject.packageProductsLinkedThroughStaticTargets(
            path: project.path,
            name: featureCore.name
        )

        // Then
        #expect(packageProducts == [.packageProduct(product: "SwiftProtobuf")])
        #expect(directPackageProducts == [.packageProduct(product: "SwiftProtobuf")])
    }

    @Test func packageProductsLinkedThroughStaticTargetsIncludesProductsBehindCachedXCFrameworks() throws {
        // Given
        let feature = Target.test(name: "Feature", product: .staticFramework)
        let project = Project.test(path: "/path/project", targets: [feature])
        let featureDependency = GraphDependency.target(name: feature.name, path: project.path)
        let staticXCFramework = GraphDependency.testXCFramework(path: "/cache/ServicesMockSupport.xcframework", linking: .static)
        let dynamicXCFramework = GraphDependency.testXCFramework(path: "/cache/Services.xcframework", linking: .dynamic)
        let analytics = GraphDependency.packageProduct(path: "/path/support", product: "Analytics", type: .runtime)
        let networking = GraphDependency.packageProduct(path: "/path/services", product: "Networking", type: .runtime)
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: [
                featureDependency: [staticXCFramework],
                staticXCFramework: [dynamicXCFramework, analytics],
                dynamicXCFramework: [networking],
            ],
            dependencyConditions: [
                GraphEdge(from: featureDependency, to: staticXCFramework): try #require(.when([.ios])),
            ]
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = subject.packageProductsLinkedThroughStaticTargets(path: project.path, name: feature.name)

        // Then
        #expect(got == [
            .packageProduct(product: "Analytics", condition: .when([.ios])),
            .packageProduct(product: "Networking", condition: .when([.ios])),
        ])
    }

    @Test func linkableDependenciesLinksProductsBehindStaticXCFrameworksOnly() throws {
        // Given
        let app = Target.test(name: "App", product: .app)
        let feature = Target.test(name: "Feature", product: .staticFramework)
        let project = Project.test(path: "/path/project", targets: [app, feature])
        let appDependency = GraphDependency.target(name: app.name, path: project.path)
        let featureDependency = GraphDependency.target(name: feature.name, path: project.path)
        let staticXCFramework = GraphDependency.testXCFramework(path: "/cache/ServicesMockSupport.xcframework", linking: .static)
        let dynamicXCFramework = GraphDependency.testXCFramework(path: "/cache/Services.xcframework", linking: .dynamic)
        let analytics = GraphDependency.packageProduct(path: "/path/support", product: "Analytics", type: .runtime)
        let networking = GraphDependency.packageProduct(path: "/path/services", product: "Networking", type: .runtime)
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: [
                appDependency: [featureDependency],
                featureDependency: [staticXCFramework, dynamicXCFramework],
                staticXCFramework: [analytics],
                dynamicXCFramework: [networking],
            ]
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let featurePackageProducts = subject.packageProductsLinkedThroughStaticTargets(
            path: project.path,
            name: feature.name
        )
        let appDependencies = try subject.linkableDependencies(path: project.path, name: app.name)

        // Then
        #expect(featurePackageProducts == [
            .packageProduct(product: "Analytics"),
            .packageProduct(product: "Networking"),
        ])
        #expect(
            appDependencies.filter { if case .packageProduct = $0 { true } else { false } }
                == [.packageProduct(product: "Analytics")]
        )
    }
}

final class GraphTraverserTests: TuistUnitTestCase {
    func test_dependsOnXCTest_when_is_framework() {
        // Given
        let target = Target.test(
            name: "Framework",
            product: .framework
        )
        let project = Project.test(targets: [target])
        let graph = Graph.test(
            projects: [
                project.path: project,
            ]
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = subject.dependsOnXCTest(path: project.path, name: "Framework")

        // Then
        XCTAssertFalse(got)
    }

    func test_dependsOnXCTest_when_is_tests_bundle() {
        // Given
        let target = Target.test(
            name: "UnitTests",
            product: .unitTests
        )
        let project = Project.test(targets: [target])
        let graph = Graph.test(
            projects: [
                project.path: project,
            ]
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = subject.dependsOnXCTest(path: project.path, name: "UnitTests")

        // Then
        XCTAssertTrue(got)
    }

    func test_dependsOnXCTest_when_direct_dependency_is_XCTest_SDK() {
        // Given
        let target = Target.test(
            name: "Framework",
            product: .framework
        )
        let project = Project.test(targets: [target])
        let frameworkTarget = GraphTarget.test(
            path: project.path,
            target: target
        )
        let graph = Graph.test(
            projects: [
                project.path: project,
            ],
            dependencies: [
                .target(name: frameworkTarget.target.name, path: project.path): [
                    .testSDK(name: "XCTest.framework"),
                ],
            ]
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = subject.dependsOnXCTest(path: project.path, name: "Framework")

        // Then
        XCTAssertTrue(got)
    }

    func test_dependsOnXCTest_when_settings_enables_search_paths() {
        // Given
        let target = Target.test(
            name: "Framework",
            product: .framework,
            settings: .test(base: [
                "ENABLE_TESTING_SEARCH_PATHS": "YES",
            ])
        )
        let project = Project.test(targets: [target])
        let graph = Graph.test(
            projects: [
                project.path: project,
            ]
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = subject.dependsOnXCTest(path: project.path, name: "Framework")

        // Then
        XCTAssertTrue(got)
    }

    func test_target() {
        // Given
        let path = AbsolutePath.root
        let app = Target.test(name: "App", product: .app)
        let framework = Target.test(name: "Framework", product: .framework)
        let project = Project.test(path: path, targets: [app, framework])

        // Given: Value Graph
        let graph = Graph.test(
            path: path,
            projects: [path: project]
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = subject.target(path: "/", name: "App")

        // Then
        XCTAssertEqual(got.map(\.target), app)
    }

    func test_targets() {
        // Given
        let path = AbsolutePath.root
        let app = Target.test(name: "App", product: .app)
        let framework = Target.test(name: "Framework", product: .framework)
        let project = Project.test(path: path, targets: [app, framework])

        // When: Value Graph
        let graph = Graph.test(
            path: path,
            projects: [path: project]
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = subject.targets(at: path).sorted()

        // Then
        XCTAssertEqual(got.map(\.target), [app, framework])
    }

    func test_directStaticDependencies() {
        // Given
        let path = AbsolutePath.root
        let framework = Target.test(name: "Framework", product: .framework)
        let staticLibrary = Target.test(name: "StaticLibrary", product: .staticLibrary)
        let project = Project.test(targets: [framework, staticLibrary])
        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(name: framework.name, path: path): Set([.target(name: staticLibrary.name, path: path)]),
        ]

        // Given: Value Graph
        let graph = Graph.test(
            path: path,
            projects: [path: project],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = subject.directStaticDependencies(path: path, name: framework.name).sorted()

        // Then
        XCTAssertEqual(
            got,
            [.product(target: staticLibrary.name, productName: staticLibrary.productNameWithExtension, condition: nil)]
        )
    }

    func test_directLocalTargetDependencies() {
        // Given
        // A -> B -> C
        let a = Target.test(name: "A")
        let b = Target.test(name: "B")
        let c = Target.test(name: "C")
        let project = Project.test(targets: [a, b, c])

        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(name: a.name, path: project.path): Set([.target(name: b.name, path: project.path)]),
            .target(name: b.name, path: project.path): Set([.target(name: c.name, path: project.path)]),
        ]
        // Given: Value Graph
        let graph = Graph.test(
            path: project.path,
            projects: [project.path: project],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = subject.directLocalTargetDependencies(path: project.path, name: a.name).sorted()

        // Then
        XCTAssertEqual(got.map(\.target), [b])
    }

    func test_directLocalTargetDependencies_returnsLocalProjectTargetsOnly() {
        // Given
        // Project A: A1 -> A2
        //               -> (Project B) B1
        // Project B: B1
        let a1 = Target.test(name: "A1")
        let a2 = Target.test(name: "A2")
        let b1 = Target.test(name: "B1")
        let projectA = Project.test(path: "/ProjectA", name: "ProjectA", targets: [a1, a2])
        let projectB = Project.test(path: "/ProjectB", name: "ProjectB", targets: [b1])
        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(name: a1.name, path: projectA.path): Set([
                .target(name: a2.name, path: projectA.path),
                .target(name: b1.name, path: projectB.path),
            ]),
        ]
        // Given: Value Graph
        let graph = Graph.test(
            path: projectA.path,
            projects: [projectA.path: projectA, projectB.path: projectB],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = subject.directLocalTargetDependencies(path: projectA.path, name: a1.name).sorted()

        // Then
        XCTAssertEqual(got.map(\.target), [a2])
    }

    func test_directTargetDependencies_returnsAllTargets() {
        // Given
        // Project A: A1 -> A2
        //               -> (Project B) B1
        // Project B: B1
        let a1 = Target.test(name: "A1")
        let a2 = Target.test(name: "A2")
        let b1 = Target.test(
            name: "B1"
        )
        let projectA = Project.test(path: "/ProjectA", name: "ProjectA", targets: [a1, a2])
        let projectB = Project.test(path: "/ProjectB", name: "ProjectB", targets: [b1])
        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(name: a1.name, path: projectA.path): Set([
                .target(name: a2.name, path: projectA.path),
                .target(name: b1.name, path: projectB.path),
            ]),
        ]
        // Given: Value Graph
        let graph = Graph.test(
            path: projectA.path,
            projects: [projectA.path: projectA, projectB.path: projectB],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = subject.directTargetDependencies(path: projectA.path, name: a1.name).sorted()

        // Then
        XCTAssertEqual(
            got,
            [
                GraphTargetReference(target: GraphTarget(path: projectA.path, target: a2, project: projectA)),
                GraphTargetReference(target: GraphTarget(path: projectB.path, target: b1, project: projectB)),
            ]
        )
    }

    func test_resourceBundleDependencies_returns_an_empty_list_when_a_dependency_can_host_resources() {
        // Given
        // App -> WatchApp -> Bundle
        let app = Target.test(name: "App", platform: .iOS, product: .app)
        let watchApp = Target.test(name: "WatchApp", platform: .iOS, product: .watch2App)
        let bundle = Target.test(name: "Bundle", platform: .iOS, product: .bundle)
        let project = Project.test(targets: [app, watchApp, bundle])

        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(name: app.name, path: project.path): Set([.target(name: watchApp.name, path: project.path)]),
            .target(name: watchApp.name, path: project.path): Set([.target(name: bundle.name, path: project.path)]),
            .target(name: bundle.name, path: project.path): Set([]),
        ]

        // Given: Value Graph
        let graph = Graph.test(
            path: project.path,
            projects: [project.path: project],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = subject.resourceBundleDependencies(path: project.path, name: app.name).sorted()

        // Then
        XCTAssertEqual(got, [])
    }

    func test_resourceBundleDependencies() {
        // Given
        // App -> StaticLibrary -> Bundle
        let app = Target.test(name: "App", product: .app)
        let staticLibrary = Target.test(name: "StaticLibrary", product: .staticLibrary)
        let bundle = Target.test(name: "Bundle", product: .bundle)
        let project = Project.test(targets: [app, staticLibrary, bundle])

        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(name: app.name, path: project.path): Set([.target(name: staticLibrary.name, path: project.path)]),
            .target(name: staticLibrary.name, path: project.path): Set([.target(name: bundle.name, path: project.path)]),
            .target(name: bundle.name, path: project.path): Set([]),
        ]

        // Given: Value Graph
        let graph = Graph.test(
            path: project.path,
            projects: [project.path: project],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = subject.resourceBundleDependencies(path: project.path, name: app.name).sorted()

        // Then
        XCTAssertEqual(got, [
            .product(target: bundle.name, productName: bundle.productNameWithExtension),
        ])
    }

    func test_resourceBundleDependencies_when_app_depends_on_external_static_framework_with_resources_via_dynamic_framework() {
        // Given
        // App -> DynamicFramework -> StaticLibrary (External) -> Bundle
        let app = Target.test(name: "App", product: .app)
        let dynamicFramework = Target.test(name: "DynamicFramework", product: .framework)
        let staticLibrary = Target.test(name: "StaticLibrary", product: .staticLibrary)
        let bundle = Target.test(name: "Bundle", product: .bundle)
        let project = Project.test(targets: [app, dynamicFramework])
        let externalProject = Project.test(
            path: try! AbsolutePath(validating: "/ExternalProject"),
            targets: [staticLibrary, bundle],
            type: .external(hash: nil)
        )

        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(name: app.name, path: project.path): Set([.target(name: dynamicFramework.name, path: project.path)]),
            .target(name: dynamicFramework.name, path: project.path): Set([.target(
                name: staticLibrary.name,
                path: externalProject.path
            )]),
            .target(name: staticLibrary.name, path: externalProject.path): Set([.target(
                name: bundle.name,
                path: externalProject.path
            )]),
            .target(name: bundle.name, path: externalProject.path): Set([]),
        ]

        // Given: Value Graph
        let graph = Graph.test(
            path: project.path,
            projects: [
                project.path: project,
                externalProject.path: externalProject,
            ],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let appBundleDependencies = subject.resourceBundleDependencies(path: project.path, name: app.name).sorted()
        let dynamicFrameworkBundleDependencies = subject.resourceBundleDependencies(
            path: project.path,
            name: dynamicFramework.name
        ).sorted()

        // Then
        XCTAssertEqual(appBundleDependencies, [
            .product(target: bundle.name, productName: bundle.productNameWithExtension),
        ])
        XCTAssertEqual(dynamicFrameworkBundleDependencies, [])
    }

    func test_resourceBundleDependencies_when_app_extension_depends_on_external_static_framework_with_resources() {
        // Given
        // AppExtension -> StaticLibrary (External) -> Bundle
        let appExtension = Target.test(name: "AppExtension", product: .appExtension)
        let staticLibrary = Target.test(name: "StaticLibrary", product: .staticLibrary)
        let bundle = Target.test(name: "Bundle", product: .bundle)
        let project = Project.test(targets: [appExtension])
        let externalProject = Project.test(
            path: try! AbsolutePath(validating: "/ExternalProject"),
            targets: [staticLibrary, bundle],
            type: .external(hash: nil)
        )

        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(name: appExtension.name, path: project.path): Set([.target(
                name: staticLibrary.name,
                path: externalProject.path
            )]),
            .target(name: staticLibrary.name, path: externalProject.path): Set([.target(
                name: bundle.name,
                path: externalProject.path
            )]),
            .target(name: bundle.name, path: externalProject.path): Set([]),
        ]

        // Given: Value Graph
        let graph = Graph.test(
            path: project.path,
            projects: [
                project.path: project,
                externalProject.path: externalProject,
            ],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let appExtensionBundleDependencies = subject.resourceBundleDependencies(path: project.path, name: appExtension.name)
            .sorted()

        // Then
        XCTAssertEqual(appExtensionBundleDependencies, [
            .product(target: bundle.name, productName: bundle.productNameWithExtension),
        ])
    }

    func test_resourceBundleDependencies_when_app_depends_on_login_item_with_external_resources() {
        // Given
        // App -> LoginItem -> StaticLibrary (External) -> Bundle
        let app = Target.test(name: "App", destinations: .macOS, product: .app)
        let loginItem = Target.test(name: "LoginItem", destinations: .macOS, product: .loginItem)
        let staticLibrary = Target.test(name: "StaticLibrary", destinations: .macOS, product: .staticLibrary)
        let bundle = Target.test(name: "Bundle", destinations: .macOS, product: .bundle)
        let project = Project.test(targets: [app, loginItem])
        let externalProject = Project.test(
            path: try! AbsolutePath(validating: "/ExternalProject"),
            targets: [staticLibrary, bundle],
            type: .external(hash: nil)
        )
        let graph = Graph.test(
            path: project.path,
            projects: [
                project.path: project,
                externalProject.path: externalProject,
            ],
            dependencies: [
                .target(name: app.name, path: project.path): [.target(name: loginItem.name, path: project.path)],
                .target(name: loginItem.name, path: project.path): [.target(
                    name: staticLibrary.name,
                    path: externalProject.path
                )],
                .target(name: staticLibrary.name, path: externalProject.path): [.target(
                    name: bundle.name,
                    path: externalProject.path
                )],
                .target(name: bundle.name, path: externalProject.path): [],
            ]
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let appBundles = subject.resourceBundleDependencies(path: project.path, name: app.name)
        let loginItemBundles = subject.resourceBundleDependencies(path: project.path, name: loginItem.name)

        // Then
        XCTAssertTrue(appBundles.isEmpty)
        XCTAssertEqual(loginItemBundles, [
            .product(target: bundle.name, productName: bundle.productNameWithExtension),
        ])
    }

    func test_resourceBundleDependencies_when_the_target_doesnt_support_resources() {
        // Given
        // StaticLibrary -> Bundle
        let staticLibrary = Target.test(name: "StaticLibrary", product: .staticLibrary)
        let bundle = Target.test(name: "Bundle", product: .bundle)
        let project = Project.test(targets: [staticLibrary, bundle])

        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(name: staticLibrary.name, path: project.path): Set([.target(name: bundle.name, path: project.path)]),
            .target(name: bundle.name, path: project.path): Set([]),
        ]

        // Given: Value Graph
        let graph = Graph.test(
            path: project.path,
            projects: [project.path: project],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = subject.resourceBundleDependencies(path: project.path, name: staticLibrary.name).sorted()

        // Then
        XCTAssertEqual(got, [])
    }

    func test_resourceBundleDependencies_fromTargetDependency() {
        // Given
        let bundle = Target.test(name: "Bundle1", product: .bundle)
        let app = Target.test(name: "App", product: .bundle)
        let project = Project.test(path: "/path/a", targets: [bundle, app])

        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(name: app.name, path: project.path): Set([.target(name: bundle.name, path: project.path)]),
            .target(name: bundle.name, path: project.path): Set([]),
        ]

        // Given: Value graph
        let graph = Graph.test(
            path: project.path,
            projects: [project.path: project],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = subject.resourceBundleDependencies(path: project.path, name: app.name).sorted()

        // Then
        XCTAssertEqual(got, [
            .product(target: bundle.name, productName: bundle.productNameWithExtension),
        ])
    }

    func test_resourceBundleDependencies_fromProjectDependency() {
        // Given
        let bundle = Target.test(name: "Bundle1", product: .bundle)
        let projectA = Project.test(path: "/path/a", targets: [bundle])

        let app = Target.test(name: "App", product: .app)
        let projectB = Project.test(path: "/path/b", targets: [app])

        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(name: app.name, path: projectB.path): Set([.target(name: bundle.name, path: projectA.path)]),
            .target(name: bundle.name, path: projectA.path): Set([]),
        ]

        // Given: Value Graph
        let graph = Graph.test(
            path: .root,
            projects: [
                projectA.path: projectA,
                projectB.path: projectB,
            ],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = subject.resourceBundleDependencies(path: projectB.path, name: app.name).sorted()

        // Then
        XCTAssertEqual(got, [
            .product(target: bundle.name, productName: bundle.productNameWithExtension),
        ])
    }

    func test_resourceBundleTargetDependencies_preservesProducerPathWhenTargetNamesCollide() {
        let bundleA = Target.test(name: "ResourceBundle", product: .bundle)
        let staticFramework = Target.test(name: "StaticFramework", product: .staticFramework)
        let projectA = Project.test(path: "/path/a", targets: [bundleA, staticFramework])
        let bundleB = Target.test(name: "ResourceBundle", product: .bundle)
        let projectB = Project.test(path: "/path/b", targets: [bundleB])
        let app = Target.test(name: "App", product: .app)
        let appProject = Project.test(path: "/path/app", targets: [app])

        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(name: app.name, path: appProject.path): [
                .target(name: staticFramework.name, path: projectA.path),
            ],
            .target(name: staticFramework.name, path: projectA.path): [
                .target(name: bundleA.name, path: projectA.path),
            ],
            .target(name: bundleA.name, path: projectA.path): [],
            .target(name: bundleB.name, path: projectB.path): [],
        ]
        let graph = Graph.test(
            path: .root,
            projects: [
                projectA.path: projectA,
                projectB.path: projectB,
                appProject.path: appProject,
            ],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        let got = subject.resourceBundleTargetDependencies(path: appProject.path, name: app.name)

        XCTAssertEqual(got, [
            GraphTargetReference(
                target: GraphTarget(path: projectA.path, target: bundleA, project: projectA),
                condition: nil
            ),
        ])
    }

    func test_resourceBundleDependencies_transitivelyViaSingleStaticFramework() {
        // Given
        let bundle = Target.test(name: "ResourceBundle", product: .bundle)
        let staticFramework = Target.test(name: "StaticFramework", product: .staticFramework)
        let projectA = Project.test(path: "/path/a", targets: [staticFramework, bundle])

        let app = Target.test(name: "App", product: .app)
        let projectB = Project.test(path: "/path/b", targets: [app])

        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(name: staticFramework.name, path: projectA.path): Set([.target(name: bundle.name, path: projectA.path)]),
            .target(name: bundle.name, path: projectA.path): Set([]),
            .target(name: app.name, path: projectB.path): Set([.target(name: staticFramework.name, path: projectA.path)]),
        ]

        // Given: Value Graph
        let graph = Graph.test(
            path: .root,
            projects: [
                projectA.path: projectA,
                projectB.path: projectB,
            ],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = subject.resourceBundleDependencies(path: projectB.path, name: app.name).sorted()

        // Then
        XCTAssertEqual(got, [
            .product(target: bundle.name, productName: bundle.productNameWithExtension),
        ])
    }

    func test_resourceBundleDependencies_transitivelyViaMultipleStaticFrameworks() {
        // Given
        let bundle1 = Target.test(name: "ResourceBundle1", product: .bundle)
        let bundle2 = Target.test(name: "ResourceBundle2", product: .bundle)
        let staticFramework1 = Target.test(name: "StaticFramework1", product: .staticFramework)
        let staticFramework2 = Target.test(name: "StaticFramework2", product: .staticFramework)
        let projectA = Project.test(path: "/path/a", targets: [staticFramework1, staticFramework2, bundle1, bundle2])

        let app = Target.test(name: "App", product: .app)
        let projectB = Project.test(path: "/path/b", targets: [app])

        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(name: bundle1.name, path: projectA.path): Set([]),
            .target(name: bundle2.name, path: projectA.path): Set([]),
            .target(name: staticFramework1.name, path: projectA.path): Set([
                .target(name: bundle1.name, path: projectA.path),
                .target(
                    name: staticFramework2.name,
                    path: projectA.path
                ),
            ]),
            .target(name: staticFramework2.name, path: projectA.path): Set([.target(name: bundle2.name, path: projectA.path)]),
            .target(name: app.name, path: projectB.path): Set([.target(name: staticFramework1.name, path: projectA.path)]),
        ]

        // Given: Value Graph
        let graph = Graph.test(
            path: .root,
            projects: [
                projectA.path: projectA,
                projectB.path: projectB,
            ],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = subject.resourceBundleDependencies(path: projectB.path, name: app.name).sorted()

        // Then
        XCTAssertEqual(got, [
            .product(target: bundle1.name, productName: bundle1.productNameWithExtension),
            .product(target: bundle2.name, productName: bundle2.productNameWithExtension),
        ])
    }

    func test_resourceBundleDependencies_transitivelyToDynamicFramework() {
        // Given
        // App -> Dynamic Framework ----
        //                              |--> Static Framework 2 -> Bundle
        // Static Framework 1 ----------
        //
        let bundle = Target.test(name: "ResourceBundle", product: .bundle)
        let staticFramework1 = Target.test(name: "StaticFramework1", product: .staticFramework)
        let staticFramework2 = Target.test(name: "StaticFramework2", product: .staticFramework)
        let dynamicFramework = Target.test(name: "DynamicFramework", product: .framework)
        let projectA = Project.test(path: "/path/a", targets: [dynamicFramework, staticFramework1, staticFramework2, bundle])
        let app = Target.test(name: "App", product: .app)
        let projectB = Project.test(path: "/path/b", targets: [app])

        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(name: bundle.name, path: projectA.path): Set([]),
            .target(
                name: staticFramework1.name,
                path: projectA.path
            ): Set([.target(name: staticFramework2.name, path: projectA.path)]),
            .target(name: staticFramework2.name, path: projectA.path): Set([.target(name: bundle.name, path: projectA.path)]),
            .target(
                name: dynamicFramework.name,
                path: projectA.path
            ): Set([.target(name: staticFramework2.name, path: projectA.path)]),
            .target(name: app.name, path: projectB.path): Set([.target(name: dynamicFramework.name, path: projectA.path)]),
        ]

        // Given: Value Graph
        let graph = Graph.test(
            path: .root,
            projects: [
                projectA.path: projectA,
                projectB.path: projectB,
            ],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let appResults = subject.resourceBundleDependencies(path: projectB.path, name: app.name).sorted()
        let dynamicFrameworkResults = subject.resourceBundleDependencies(path: projectA.path, name: dynamicFramework.name)
            .sorted()
        let staticFramework1Results = subject.resourceBundleDependencies(path: projectA.path, name: staticFramework1.name)
            .sorted()
        let staticFramework2Results = subject.resourceBundleDependencies(path: projectA.path, name: staticFramework2.name)
            .sorted()

        // Then
        XCTAssertEqual(appResults, [])
        XCTAssertEqual(dynamicFrameworkResults, [
            .product(target: bundle.name, productName: bundle.productNameWithExtension),
        ])
        XCTAssertEqual(staticFramework1Results, [])
        XCTAssertEqual(staticFramework2Results, [])
    }

    func test_resourceBundleDependencies_precompiledResourceBundles_testBundle() {
        // Given
        let bundlePath = try! AbsolutePath(validating: "/path/cache/CachedStaticFrameworkA.bundle")
        let bundle = GraphDependency.bundle(path: bundlePath)
        let cachedFramework = GraphDependency.testFramework(
            path: "/path/cache/CachedStaticFrameworkA.framework",
            linking: .static
        )
        let staticFramework = Target.test(name: "StaticFrameworkB", product: .staticFramework)
        let staticFrameworkProject = Project.test(path: "/path/modules/StaticFrameworkB", targets: [staticFramework])

        let appTests = Target.test(name: "AppTests", product: .unitTests)
        let appProject = Project.test(path: "/path/apps/App", targets: [appTests])

        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(name: appTests.name, path: appProject.path): Set([
                .target(name: staticFramework.name, path: staticFrameworkProject.path),
            ]),
            .target(name: staticFramework.name, path: staticFrameworkProject.path): Set([
                cachedFramework,
            ]),
            cachedFramework: Set([
                bundle,
            ]),
        ]
        let graph = Graph.test(
            path: .root,
            projects: [
                staticFrameworkProject.path: staticFrameworkProject,
                appProject.path: appProject,
            ],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let appTestResults = subject.resourceBundleDependencies(
            path: appProject.path,
            name: appTests.name
        ).sorted()
        let frameworkResults = subject.resourceBundleDependencies(
            path: staticFrameworkProject.path,
            name: staticFramework.name
        ).sorted()

        // Then
        XCTAssertEqual(appTestResults, [
            .bundle(path: bundlePath),
        ])
        XCTAssertEqual(frameworkResults, [])
    }

    func test_resourceBundleDependencies_precompiledResourceBundles_staticFramework() {
        // Given
        let bundlePath = try! AbsolutePath(validating: "/path/cache/CachedStaticFrameworkA.bundle")
        let bundle = GraphDependency.bundle(path: bundlePath)
        let cachedFramework = GraphDependency.testFramework(
            path: "/path/cache/CachedStaticFrameworkA.framework",
            linking: .static
        )
        let staticFramework = Target.test(name: "StaticFrameworkB", product: .staticFramework)
        let staticFrameworkProject = Project.test(path: "/path/modules/StaticFrameworkB", targets: [staticFramework])

        let app = Target.test(name: "App", product: .app)
        let appProject = Project.test(path: "/path/apps/App", targets: [app])

        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(name: app.name, path: appProject.path): Set([
                .target(name: staticFramework.name, path: staticFrameworkProject.path),
            ]),
            .target(name: staticFramework.name, path: staticFrameworkProject.path): Set([
                cachedFramework,
            ]),
            cachedFramework: Set([
                bundle,
            ]),
        ]
        let graph = Graph.test(
            path: .root,
            projects: [
                staticFrameworkProject.path: staticFrameworkProject,
                appProject.path: appProject,
            ],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let appResults = subject.resourceBundleDependencies(
            path: appProject.path,
            name: app.name
        ).sorted()
        let frameworkResults = subject.resourceBundleDependencies(
            path: staticFrameworkProject.path,
            name: staticFramework.name
        ).sorted()

        // Then
        XCTAssertEqual(appResults, [
            .bundle(path: bundlePath),
        ])
        XCTAssertEqual(frameworkResults, [])
    }

    func test_resourceBundleDependencies_precompiledResourceBundles_dynamicFramework() {
        // Given
        let bundlePath = try! AbsolutePath(validating: "/path/cache/CachedStaticFrameworkA.bundle")
        let bundle = GraphDependency.bundle(path: bundlePath)
        let cachedFramework = GraphDependency.testFramework(
            path: "/path/cache/CachedStaticFrameworkA.framework",
            linking: .static
        )
        let dynamicFramework = Target.test(name: "DynamicFrameworkB", product: .framework)
        let dynamicFrameworkProject = Project.test(path: "/path/modules/StaticFrameworkB", targets: [dynamicFramework])

        let app = Target.test(name: "App", product: .app)
        let appProject = Project.test(path: "/path/apps/App", targets: [app])

        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(name: app.name, path: appProject.path): Set([
                .target(name: dynamicFramework.name, path: dynamicFrameworkProject.path),
            ]),
            .target(name: dynamicFramework.name, path: dynamicFrameworkProject.path): Set([
                cachedFramework,
            ]),
            cachedFramework: Set([
                bundle,
            ]),
        ]
        let graph = Graph.test(
            path: .root,
            projects: [
                dynamicFrameworkProject.path: dynamicFrameworkProject,
                appProject.path: appProject,
            ],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let appResults = subject.resourceBundleDependencies(
            path: appProject.path,
            name: app.name
        ).sorted()
        let frameworkResults = subject.resourceBundleDependencies(
            path: dynamicFrameworkProject.path,
            name: dynamicFramework.name
        ).sorted()

        // Then
        XCTAssertEqual(
            appResults, [
                .bundle(path: bundlePath),
            ]
        )
        XCTAssertEqual(
            frameworkResults,
            [
                .bundle(path: bundlePath),
            ]
        )
    }

    func test_containsResources_is_true_when_buildable_folders_contain_resources() {
        let target = Target.test(
            product: .staticFramework,
            resources: .init([]),
            buildableFolders: [
                BuildableFolder(
                    path: "/Sources",
                    exceptions: BuildableFolderExceptions(exceptions: []),
                    resolvedFiles: [
                        BuildableFolderFile(path: "/Sources/File.swift", compilerFlags: nil),
                        BuildableFolderFile(path: "/Sources/greeting.md", compilerFlags: nil),
                    ]
                ),
            ]
        )
        XCTAssertTrue(target.containsResources)
    }

    func test_containsResources_is_false_when_buildable_folders_contain_only_sources() {
        let target = Target.test(
            product: .staticFramework,
            resources: .init([]),
            buildableFolders: [
                BuildableFolder(
                    path: "/Sources",
                    exceptions: BuildableFolderExceptions(exceptions: []),
                    resolvedFiles: [
                        BuildableFolderFile(path: "/Sources/File.swift", compilerFlags: nil),
                        BuildableFolderFile(path: "/Sources/Header.h", compilerFlags: nil),
                    ]
                ),
            ]
        )
        XCTAssertFalse(target.containsResources)
    }

    func test_containsResources_is_true_when_buildable_folders_contain_non_allowlisted_resources() {
        let target = Target.test(
            product: .staticFramework,
            resources: .init([]),
            buildableFolders: [
                BuildableFolder(
                    path: "/Sources",
                    exceptions: BuildableFolderExceptions(exceptions: []),
                    resolvedFiles: [
                        BuildableFolderFile(path: "/Sources/File.swift", compilerFlags: nil),
                        BuildableFolderFile(path: "/Sources/image.jpg", compilerFlags: nil),
                    ]
                ),
            ]
        )
        XCTAssertTrue(target.containsResources)
    }

    func test_resourceBundleDependencies_when_static_framework_has_resources_in_buildable_folders() {
        // Given
        // App -> StaticFramework (buildable folder resources) -> ResourceBundle
        let bundle = Target.test(name: "App_StaticFramework", product: .bundle)
        let staticFramework = Target.test(
            name: "StaticFramework",
            product: .staticFramework,
            resources: .init([]),
            buildableFolders: [
                BuildableFolder(
                    path: "/StaticFramework",
                    exceptions: BuildableFolderExceptions(exceptions: []),
                    resolvedFiles: [
                        BuildableFolderFile(path: "/StaticFramework/File.swift", compilerFlags: nil),
                        BuildableFolderFile(path: "/StaticFramework/image.png", compilerFlags: nil),
                    ]
                ),
            ]
        )
        let app = Target.test(name: "App", product: .app)
        let project = Project.test(targets: [app, staticFramework, bundle])

        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(name: app.name, path: project.path): Set([
                .target(name: staticFramework.name, path: project.path),
            ]),
            .target(name: staticFramework.name, path: project.path): Set([
                .target(name: bundle.name, path: project.path),
            ]),
            .target(name: bundle.name, path: project.path): Set([]),
        ]

        let graph = Graph.test(
            path: project.path,
            projects: [project.path: project],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = subject.resourceBundleDependencies(path: project.path, name: app.name).sorted()

        // Then
        XCTAssertEqual(got, [
            .product(target: bundle.name, productName: bundle.productNameWithExtension),
        ])
    }

    func test_target_from_dependency() {
        // Given
        let app = Target.test(name: "App", product: .app)
        let project = Project.test(targets: [app])

        // Given: Value Graph
        let graph = Graph.test(
            path: project.path,
            projects: [project.path: project],
            dependencies: [.target(name: app.name, path: project.path): Set()]
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = subject.target(path: project.path, name: app.name)

        // Then
        XCTAssertEqual(got?.target, app)
    }

    func test_allDependencies() throws {
        // Given
        // App -> StaticLibrary -> Bundle
        let app = Target.test(name: "App", product: .app)
        let staticLibrary = Target.test(name: "StaticLibrary", product: .staticLibrary, productName: "StaticLibrary")
        let bundle = Target.test(name: "Bundle", product: .bundle)
        let project = Project.test(targets: [app, staticLibrary, bundle])

        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(name: app.name, path: project.path): Set([.target(name: staticLibrary.name, path: project.path)]),
            .target(name: staticLibrary.name, path: project.path): Set([.target(name: bundle.name, path: project.path)]),
            .target(name: bundle.name, path: project.path): Set([]),
        ]

        // Given: Value Graph
        let graph = Graph.test(
            path: project.path,
            projects: [project.path: project],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = try subject.allProjectDependencies(path: project.path).sorted()

        // Then
        XCTAssertEqual(Set(got), Set([
            .testProduct(target: bundle.name, productName: bundle.productNameWithExtension),
            .testProduct(
                target: staticLibrary.name,
                productName: staticLibrary.productNameWithExtension
            ),
        ]))
    }

    func test_filterDependencies_skips_branches() {
        // Given
        // App -> StaticLibrary -> Bundle
        //     |
        //      -> FrameworkA -> FrameworkC
        let app = Target.test(name: "App", product: .app)
        let staticLibrary = Target.test(name: "StaticLibrary", product: .staticLibrary)
        let frameworkA = Target.test(name: "FrameworkA", product: .framework)
        let frameworkB = Target.test(name: "FrameworkB", product: .framework)
        let bundle = Target.test(name: "Bundle", product: .bundle)
        let project = Project.test(targets: [app, staticLibrary, frameworkA, frameworkB, bundle])

        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(name: app.name, path: project.path): Set([
                .target(name: staticLibrary.name, path: project.path),
                .target(name: frameworkA.name, path: project.path),
            ]),
            .target(name: staticLibrary.name, path: project.path): Set([.target(name: bundle.name, path: project.path)]),
            .target(name: bundle.name, path: project.path): Set([]),
            .target(name: frameworkB.name, path: project.path): Set([]),
            .target(name: frameworkA.name, path: project.path): Set([.target(name: frameworkB.name, path: project.path)]),
        ]

        let graph = Graph.test(
            path: project.path,
            projects: [project.path: project],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = subject.filterDependencies(
            from: .target(name: app.name, path: project.path),
            test: { _ in true },
            skip: {
                if case let GraphDependency.target(name, _, _) = $0, name == "FrameworkA" {
                    return true
                } else {
                    return false
                }
            }
        )

        // Then
        XCTAssertEqual(Set(got), Set([
            .target(name: bundle.name, path: project.path),
            .target(name: staticLibrary.name, path: project.path),
            .target(name: frameworkA.name, path: project.path),
        ]))
    }

    func test_appExtensionDependencies_when_dependencyIsAppExtension() throws {
        // Given
        let target = Target.test(name: "Main")
        let dependency = Target.test(name: "AppExtension", product: .appExtension)
        let project = Project.test(targets: [target, dependency])
        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(name: target.name, path: project.path): Set([.target(name: dependency.name, path: project.path)]),
            .target(name: dependency.name, path: project.path): Set([]),
        ]

        // Given: Value Graph
        let graph = Graph.test(
            path: project.path,
            projects: [project.path: project],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = subject.appExtensionDependencies(path: project.path, name: target.name).sorted()

        // Then
        XCTAssertEqual(got.first?.target.name, "AppExtension")
    }

    func test_appExtensionDependencies_when_dependencyIsStickerPackExtension() throws {
        // When
        let target = Target.test(name: "Main")
        let dependency = Target.test(name: "StickerPackExtension", product: .stickerPackExtension)
        let project = Project.test(targets: [target, dependency])
        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(name: target.name, path: project.path): Set([.target(name: dependency.name, path: project.path)]),
            .target(name: dependency.name, path: project.path): Set([]),
        ]

        // Given: Value graph
        let graph = Graph.test(
            path: project.path,
            projects: [project.path: project],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // Given
        let got = subject.appExtensionDependencies(path: project.path, name: target.name).sorted()

        // Then
        XCTAssertEqual(got.first?.target.name, "StickerPackExtension")
    }

    func test_appExtensionDependencies_when_dependencyIsMessageExtension() throws {
        // Given
        let app = Target.test(name: "App", product: .app)
        let messageExtension = Target.test(name: "MessageExtension", product: .messagesExtension)
        let project = Project.test(targets: [app, messageExtension])
        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(name: app.name, path: project.path): Set([.target(name: messageExtension.name, path: project.path)]),
            .target(name: messageExtension.name, path: project.path): Set([]),
        ]

        // Given: Value Graph
        let graph = Graph.test(
            path: project.path,
            projects: [project.path: project],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = subject.appExtensionDependencies(path: project.path, name: app.name).sorted()

        // Then
        XCTAssertEqual(got.map(\.target.name), [
            "MessageExtension",
        ])
    }

    func test_appClipDependencies() throws {
        // Given
        let app = Target.test(name: "app", product: .app)
        let appClip = Target.test(name: "clip", product: .appClip)
        let project = Project.test(targets: [app, appClip])

        // Given: Value graph
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: [.target(
                name: app.name,
                path: project.path
            ): Set(arrayLiteral: .target(name: appClip.name, path: project.path))]
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = subject.appClipDependencies(path: project.path, name: app.name)

        // Then
        let expectedTarget = GraphTarget(path: project.path, target: appClip, project: project)
        XCTAssertEqual(got, GraphTargetReference(target: expectedTarget))
    }

    func test_buildsForMacCatalyst_returns_false_when_someDependenciesCantBuildForMacCatalyst() {
        // Given
        let app = Target.test(name: "app", destinations: [.macCatalyst], product: .app)
        let library = Target.test(name: "library-a", destinations: [.iPhone], product: .dynamicLibrary)
        let transitiveLibrary = Target.test(name: "library-b", destinations: [.iPhone], product: .dynamicLibrary)
        let project = Project.test(targets: [app, library, transitiveLibrary])

        // Given: Value graph
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: [
                .target(
                    name: app.name,
                    path: project.path
                ): Set(arrayLiteral: .target(name: library.name, path: project.path)),
                .target(
                    name: library.name,
                    path: project.path
                ): Set(arrayLiteral: .target(name: transitiveLibrary.name, path: project.path)),
            ]
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = subject.buildsForMacCatalyst(path: project.path, name: app.name)

        // Then
        XCTAssertFalse(got)
    }

    func test_buildsForMacCatalyst_returns_false_when_aTargetDoesntSupportCatalystRegardlessOfItsDependencies() {
        // Given
        let app = Target.test(name: "app", destinations: [.iPhone], product: .app)
        let library = Target.test(name: "library-a", destinations: [.macCatalyst], product: .dynamicLibrary)
        let transitiveLibrary = Target.test(name: "library-b", destinations: [.macCatalyst], product: .dynamicLibrary)
        let project = Project.test(targets: [app, library, transitiveLibrary])

        // Given: Value graph
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: [
                .target(
                    name: app.name,
                    path: project.path
                ): Set(arrayLiteral: .target(name: library.name, path: project.path)),
                .target(
                    name: library.name,
                    path: project.path
                ): Set(arrayLiteral: .target(name: transitiveLibrary.name, path: project.path)),
            ]
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = subject.buildsForMacCatalyst(path: project.path, name: app.name)

        // Then
        XCTAssertFalse(got)
    }

    func test_buildsForMacCatalyst_returns_true_when_aTargetAndItsDependenciesSupportCatalyst() {
        // Given
        let app = Target.test(name: "app", destinations: [.macCatalyst], product: .app)
        let library = Target.test(name: "library-a", destinations: [.macCatalyst], product: .dynamicLibrary)
        let transitiveLibrary = Target.test(name: "library-b", destinations: [.macCatalyst], product: .dynamicLibrary)
        let project = Project.test(targets: [app, library, transitiveLibrary])

        // Given: Value graph
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: [
                .target(
                    name: app.name,
                    path: project.path
                ): Set(arrayLiteral: .target(name: library.name, path: project.path)),
                .target(
                    name: library.name,
                    path: project.path
                ): Set(arrayLiteral: .target(name: transitiveLibrary.name, path: project.path)),
            ]
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = subject.buildsForMacCatalyst(path: project.path, name: app.name)

        // Then
        XCTAssertTrue(got)
    }

    func test_embeddableFrameworks_when_macroExecutableInBetween() throws {
        // Target > Macro XCFramework > Macro Executable > Dynamic SwiftSyntax
        //
        // Having a macro executable that links dynamic dependencies is an scenario that Tuist might support in the future.
        // This test ensures that our graph traverser is accounting for that already.
        // Given
        let target = Target.test(name: "Main", product: .app)
        let precompiledMacro = GraphDependency.testXCFramework(linking: .dynamic)
        let precompiledMacroExecutable = GraphDependency.testMacro()
        let swiftSyntaxDynamicXCFramework = GraphDependency.testXCFramework(linking: .dynamic)

        let project = Project.test(targets: [target])

        // Given: Value Graph
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: [
                .target(
                    name: target.name,
                    path: project.path
                ): Set([precompiledMacro]),
                precompiledMacro: Set([swiftSyntaxDynamicXCFramework]),
                precompiledMacroExecutable: Set([swiftSyntaxDynamicXCFramework]),
            ]
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = subject.embeddableFrameworks(path: project.path, name: target.name).sorted()

        // Then
        XCTAssertEqual(got, [GraphDependencyReference(precompiledMacro)])
    }

    func test_embeddableFrameworks_when_targetIsNotApp() throws {
        // Given
        let target = Target.test(name: "Main", product: .framework)
        let dependency = Target.test(name: "Dependency", product: .framework)
        let project = Project.test(targets: [target, dependency])

        // Given: Value Graph
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: [
                .target(
                    name: target.name,
                    path: project.path
                ): Set(arrayLiteral: .target(name: dependency.name, path: project.path)),
            ]
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = subject.embeddableFrameworks(path: project.path, name: target.name).sorted()

        // Then
        XCTAssertNil(got.first)
    }

    func test_embeddableFrameworks_when_dependencyIsATarget() throws {
        // Given
        let mergeableSettings = Settings.test(base: ["MERGEABLE_LIBRARY": "YES"])
        let target = Target.test(name: "Main")
        let dependencyA = Target.test(name: "DependencyA", product: .framework)
        let dependencyB = Target.test(name: "DependencyB", product: .framework, settings: mergeableSettings)
        let project = Project.test(targets: [target, dependencyA, dependencyB])

        // Given: Value Graph
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: [
                .target(
                    name: target.name,
                    path: project.path
                ): Set(
                    arrayLiteral: .target(name: dependencyA.name, path: project.path),
                    .target(name: dependencyB.name, path: project.path)
                ),
            ]
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = subject.embeddableFrameworks(path: project.path, name: target.name).sorted()

        // Then
        XCTAssertEqual(
            got, [
                .product(target: "DependencyA", productName: "DependencyA.framework"),
                .product(target: "DependencyB", productName: "DependencyB.framework"),
            ]
        )
    }

    func test_embeddableFrameworks_when_appIsMergeableAndDependencyIsATarget() throws {
        // Given
        let target = Target.test(name: "Main", mergedBinaryType: .automatic)
        let dependencyA = Target.test(name: "DependencyA", product: .framework)
        let dependencyB = Target.test(name: "DependencyB", product: .framework, mergeable: true)
        let project = Project.test(targets: [target, dependencyA, dependencyB])

        // Given: Value Graph
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: [
                .target(
                    name: target.name,
                    path: project.path
                ): Set(
                    arrayLiteral: .target(name: dependencyA.name, path: project.path),
                    .target(name: dependencyB.name, path: project.path)
                ),
            ]
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = subject.embeddableFrameworks(path: project.path, name: target.name).sorted()

        // Then
        XCTAssertEqual(got, [.product(target: "DependencyA", productName: "DependencyA.framework")])
    }

    func test_embeddableFrameworks_when_dependencyIsAFramework() throws {
        // Given
        let frameworkPath = try AbsolutePath(validating: "/test/test.framework")
        let target = Target.test(name: "Main", platform: .iOS)
        let project = Project.test(targets: [target])

        // Given: Value Graph
        let frameworkDependency = GraphDependency.testFramework(
            path: frameworkPath,
            binaryPath: frameworkPath.appending(component: "test"),
            dsymPath: nil,
            bcsymbolmapPaths: [],
            linking: .dynamic,
            architectures: [.arm64]
        )
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: [
                .target(name: target.name, path: project.path): Set(arrayLiteral: frameworkDependency),
            ]
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = subject.embeddableFrameworks(path: project.path, name: target.name).sorted()

        // Then
        XCTAssertEqual(got.first, GraphDependencyReference(frameworkDependency))
    }

    func test_embeddableFrameworks_when_transitiveXCFrameworks() throws {
        // Given
        let app = Target.test(name: "App", platform: .iOS, product: .app)
        let project = Project.test(targets: [app])

        // Given: Value Graph
        let cDependency: GraphDependency = .testXCFramework(
            path: "/xcframeworks/c.xcframework",
            infoPlist: .test(libraries: [.test(
                identifier: "id",
                path: try RelativePath(validating: "path"),
                architectures: [.arm64]
            )]),
            linking: .dynamic,
            status: .required
        )
        let dDependency: GraphDependency = .testXCFramework(
            path: "/xcframeworks/d.xcframework",
            infoPlist: .test(libraries: [.test(
                identifier: "id",
                path: try RelativePath(validating: "path"),
                architectures: [.arm64]
            )]),
            linking: .dynamic,
            mergeable: false,
            status: .required
        )
        let eDependency: GraphDependency = .testXCFramework(
            path: "/xcframeworks/e.xcframework",
            infoPlist: .test(libraries: [.test(
                identifier: "id",
                path: try RelativePath(validating: "path"),
                mergeable: true,
                architectures: [.arm64]
            )]),
            linking: .dynamic,
            mergeable: true,
            status: .required
        )
        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(name: app.name, path: project.path): Set(arrayLiteral: cDependency, eDependency),
            cDependency: Set(arrayLiteral: dDependency),
            dDependency: Set(),
            eDependency: Set(),
        ]
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = subject.embeddableFrameworks(path: project.path, name: app.name).sorted()

        // Then
        XCTAssertEqual(got, [
            GraphDependencyReference(cDependency),
            GraphDependencyReference(dDependency),
            GraphDependencyReference(eDependency), // E should be present in the list as it is mergeable but app is not mergeable
        ])
    }

    func test_embeddableFrameworks_when_appMergesDependencies() throws {
        // Given
        let app = Target.test(
            name: "App",
            platform: .iOS,
            product: .app,
            mergedBinaryType: .manual(mergeableDependencies: Set(["e"]))
        )
        let project = Project.test(targets: [app])

        // Given: Value Graph
        let cDependency: GraphDependency = .testXCFramework(
            path: "/xcframeworks/c.xcframework",
            infoPlist: .test(libraries: [.test(
                identifier: "id",
                path: try RelativePath(validating: "c.framework"),
                architectures: [.arm64]
            )]),
            linking: .dynamic,
            mergeable: false,
            status: .required
        )
        let dDependency: GraphDependency = .testXCFramework(
            path: "/xcframeworks/d.xcframework",
            infoPlist: .test(libraries: [.test(
                identifier: "id",
                path: try RelativePath(validating: "d.framework"),
                architectures: [.arm64]
            )]),
            linking: .dynamic,
            mergeable: false,
            status: .required
        )
        let eDependency: GraphDependency = .testXCFramework(
            path: "/xcframeworks/e.xcframework",
            infoPlist: .test(libraries: [.test(
                identifier: "id",
                path: try RelativePath(validating: "e.framework"),
                mergeable: true,
                architectures: [.arm64]
            )]),
            linking: .dynamic,
            mergeable: true,
            status: .required
        )
        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(name: app.name, path: project.path): Set(arrayLiteral: cDependency, eDependency),
            cDependency: Set(arrayLiteral: dDependency),
            dDependency: Set(),
            eDependency: Set(),
        ]
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = subject.embeddableFrameworks(path: project.path, name: app.name).sorted()

        // Then
        XCTAssertEqual(got, [GraphDependencyReference(cDependency), GraphDependencyReference(dDependency)])
        // E should not be present in the list as it is mergeable and app is mergeable
    }

    func test_embeddableFrameworks_when_dependencyIsATransitiveFramework() throws {
        // Given
        let target = Target.test(name: "Main")
        let dependency = Target.test(name: "Dependency", product: .framework)
        let project = Project.test(targets: [target, dependency])

        // Given: Value Graph
        let frameworkDependency = GraphDependency.testFramework(
            path: "/framework.framework",
            binaryPath: "/framework.framework/framework",
            dsymPath: nil,
            bcsymbolmapPaths: [],
            linking: .dynamic,
            architectures: [.arm64]
        )
        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(name: target.name, path: project.path): Set(arrayLiteral: .target(name: dependency.name, path: project.path)),
            .target(name: dependency.name, path: project.path): Set(arrayLiteral: frameworkDependency),
        ]
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = subject.embeddableFrameworks(path: project.path, name: target.name).sorted()

        // Then
        XCTAssertEqual(got, [
            GraphDependencyReference.product(target: "Dependency", productName: "Dependency.framework"),
            GraphDependencyReference(frameworkDependency),
        ])
    }

    func test_embeddableFrameworks_when_precompiledStaticFramework() throws {
        // Given
        let target = Target.test(name: "Main")
        let project = Project.test(targets: [target])

        // Given: Value Graph
        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(name: target.name, path: project.path): Set(arrayLiteral: .testFramework(
                path: "/test/StaticFramework.framework",
                binaryPath: "/test/StaticFramework.framework/StaticFramework",
                dsymPath: nil,
                bcsymbolmapPaths: [],
                linking: .static,
                architectures: [.arm64]
            )),
        ]
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = subject.embeddableFrameworks(path: project.path, name: target.name).sorted()

        // Then
        XCTAssertTrue(got.isEmpty)
    }

    func test_embeddableFrameworks_when_watchExtension() throws {
        // Given
        let frameworkA = Target.test(name: "FrameworkA", product: .framework)
        let frameworkB = Target.test(name: "FrameworkB", product: .framework)
        let watchExtension = Target.test(name: "WatchExtension", product: .watch2Extension)
        let project = Project.test(targets: [watchExtension, frameworkA, frameworkB])

        // Given: Value Graph
        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(
                name: watchExtension.name,
                path: project.path
            ): Set(arrayLiteral: .target(name: frameworkA.name, path: project.path)),
            .target(name: frameworkB.name, path: project.path): Set(),
            .target(
                name: frameworkA.name,
                path: project.path
            ): Set(arrayLiteral: .target(name: frameworkB.name, path: project.path)),
        ]
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = subject.embeddableFrameworks(path: project.path, name: watchExtension.name).sorted()

        // Then
        XCTAssertEqual(got, [
            .product(target: "FrameworkA", productName: "FrameworkA.framework"),
            .product(target: "FrameworkB", productName: "FrameworkB.framework"),
        ])
    }

    func test_embeddableFrameworks_when_macOS_xpc() throws {
        // Given
        let frameworkA = Target.test(name: "FrameworkA", destinations: .macOS, product: .framework)
        let frameworkB = Target.test(name: "FrameworkB", destinations: .macOS, product: .framework)
        let xpc = Target.test(name: "XPC", destinations: .macOS, product: .xpc)
        let project = Project.test(targets: [xpc, frameworkA, frameworkB])

        // Given: Value Graph
        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(
                name: xpc.name,
                path: project.path
            ): Set(arrayLiteral: .target(name: frameworkA.name, path: project.path)),
            .target(name: frameworkB.name, path: project.path): Set(),
            .target(
                name: frameworkA.name,
                path: project.path
            ): Set(arrayLiteral: .target(name: frameworkB.name, path: project.path)),
        ]
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = subject.embeddableFrameworks(path: project.path, name: xpc.name).sorted()

        // Then
        XCTAssertEqual(got, [
            .product(target: "FrameworkA", productName: "FrameworkA.framework"),
            .product(target: "FrameworkB", productName: "FrameworkB.framework"),
        ])
    }

    func test_embeddableDependencies_whenHostedTestTarget() throws {
        // Given
        let framework = Target.test(
            name: "Framework",
            product: .framework
        )

        let app = Target.test(name: "App", product: .app)
        let tests = Target.test(name: "AppTests", product: .unitTests)
        let project = Project.test(path: "/path/", targets: [app, tests, framework])

        // Given: Value Graph
        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(name: app.name, path: project.path): Set(arrayLiteral: .target(name: framework.name, path: project.path)),
            .target(name: framework.name, path: project.path): Set(),
            .target(name: tests.name, path: project.path): Set(arrayLiteral: .target(name: app.name, path: project.path)),
        ]
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = subject.embeddableFrameworks(path: project.path, name: tests.name).sorted()

        // Then
        XCTAssertTrue(got.isEmpty)
    }

    func test_embeddableDependencies_when_nonHostedTestTarget_dynamic_dependencies() throws {
        // Given
        let unitTests = Target.test(name: "AppUnitTests", product: .unitTests)
        let target = Target.test(name: "LocallyBuiltFramework", product: .framework)
        let project = Project.test(path: "/path/a", targets: [unitTests, target])

        // Given: Value Graph
        let precompiledDependency = GraphDependency.testFramework(
            path: "/test/test.framework",
            binaryPath: "/test/test.framework/test",
            dsymPath: nil,
            bcsymbolmapPaths: [],
            linking: .dynamic,
            architectures: [.arm64]
        )
        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(name: target.name, path: project.path): Set(),
            .target(name: unitTests.name, path: project.path): Set(
                arrayLiteral: .target(name: target.name, path: project.path),
                precompiledDependency
            ),
        ]
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = subject.embeddableFrameworks(path: project.path, name: unitTests.name).sorted()

        // Then
        XCTAssertTrue(got.isEmpty)
    }

    func test_embeddableFrameworks_whenHostedTestTarget_transitiveDependencies() throws {
        // Given
        let framework = Target.test(
            name: "Framework",
            product: .framework
        )

        let staticFramework = Target.test(
            name: "StaticFramework",
            product: .framework
        )

        let app = Target.test(name: "App", product: .app)
        let tests = Target.test(name: "AppTests", product: .unitTests)
        let project = Project.test(path: "/path/a", targets: [framework, staticFramework, app, tests])

        // Given: Value Graph
        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(
                name: app.name,
                path: project.path
            ): Set(arrayLiteral: .target(name: staticFramework.name, path: project.path)),
            .target(name: framework.name, path: project.path): Set(),
            .target(
                name: staticFramework.name,
                path: project.path
            ): Set(arrayLiteral: .target(name: framework.name, path: project.path)),
            .target(name: tests.name, path: project.path): Set(
                arrayLiteral: .target(name: app.name, path: project.path),
                .target(name: staticFramework.name, path: project.path)
            ),
        ]
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = subject.embeddableFrameworks(path: project.path, name: tests.name).sorted()

        // Then
        XCTAssertTrue(got.isEmpty)
    }

    func test_embeddableFrameworks_whenHostedTestTarget_withDirectFrameworkNotInHost() throws {
        // Given: Unit test depends on a host app AND a framework that the host does NOT depend on.
        // The framework MUST be embedded in the .xctest bundle — otherwise dyld finds the
        // unsigned framework in BUILT_PRODUCTS_DIR and a hardened host rejects it at launch.
        let featureFramework = Target.test(name: "FeatureA", product: .framework)
        let app = Target.test(name: "SharedTestHost", product: .app)
        let tests = Target.test(name: "FeatureATests", product: .unitTests)
        let hostProject = Project.test(path: "/path/host", targets: [app])
        let featureProject = Project.test(path: "/path/feature", targets: [featureFramework, tests])

        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(name: app.name, path: hostProject.path): Set(),
            .target(name: featureFramework.name, path: featureProject.path): Set(),
            .target(name: tests.name, path: featureProject.path): Set([
                .target(name: app.name, path: hostProject.path),
                .target(name: featureFramework.name, path: featureProject.path),
            ]),
        ]
        let graph = Graph.test(
            projects: [hostProject.path: hostProject, featureProject.path: featureProject],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = subject.embeddableFrameworks(path: featureProject.path, name: tests.name).sorted()

        // Then
        XCTAssertEqual(got, [
            GraphDependencyReference.product(
                target: featureFramework.name,
                productName: featureFramework.productNameWithExtension
            ),
        ])
    }

    func test_embeddableFrameworks_whenUITest_andAppPrecompiledDependencies() throws {
        // Given
        let app = Target.test(name: "App", product: .app)
        let uiTests = Target.test(name: "AppUITests", product: .uiTests)
        let project = Project.test(path: "/path/a", targets: [app, uiTests])

        // Given: Value Graph
        let precompiledDependency = GraphDependency.testFramework(
            path: "/test/test.framework",
            binaryPath: "/test/test.framework/test",
            dsymPath: nil,
            bcsymbolmapPaths: [],
            linking: .dynamic,
            architectures: [.arm64]
        )
        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(name: app.name, path: project.path): Set(arrayLiteral: precompiledDependency),
            .target(name: uiTests.name, path: project.path): Set(arrayLiteral: .target(name: app.name, path: project.path)),
            precompiledDependency: Set(),
        ]
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = subject.embeddableFrameworks(path: project.path, name: uiTests.name).sorted()

        // Then
        XCTAssertTrue(got.isEmpty)
    }

    func test_embeddableFrameworks_when_appExtensionWithFrameworkDependency() throws {
        // Given
        let appExtension = Target.test(name: "AppExtension", product: .appExtension)
        let framework = Target.test(name: "Framework", product: .framework)
        let project = Project.test(targets: [appExtension, framework])
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: [
                .target(name: appExtension.name, path: project.path): Set([.target(name: framework.name, path: project.path)]),
            ]
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = subject.embeddableFrameworks(path: project.path, name: appExtension.name).sorted()

        // Then
        XCTAssertTrue(got.isEmpty)
    }

    func test_embeddableFrameworks_when_appDependsOnLoginItem() throws {
        // Given
        // App ----------> LoginItem -> FrameworkA -> FrameworkB
        // LoginItemUITests ↗        -> Precompiled.xcframework
        let app = Target.test(name: "App", destinations: .macOS, product: .app)
        let loginItem = Target.test(name: "LoginItem", destinations: .macOS, product: .loginItem)
        let uiTests = Target.test(name: "LoginItemUITests", destinations: .macOS, product: .uiTests)
        let frameworkA = Target.test(name: "FrameworkA", destinations: .macOS, product: .framework)
        let frameworkB = Target.test(name: "FrameworkB", destinations: .macOS, product: .framework)
        let project = Project.test(targets: [app, loginItem, uiTests, frameworkA, frameworkB])
        let xcframework: GraphDependency = .testXCFramework(
            path: "/xcframeworks/Precompiled.xcframework",
            linking: .dynamic,
            status: .required
        )
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: [
                .target(name: app.name, path: project.path): [.target(name: loginItem.name, path: project.path)],
                .target(name: uiTests.name, path: project.path): [.target(name: loginItem.name, path: project.path)],
                .target(name: loginItem.name, path: project.path): [
                    .target(name: frameworkA.name, path: project.path),
                    xcframework,
                ],
                .target(name: frameworkA.name, path: project.path): [.target(name: frameworkB.name, path: project.path)],
                .target(name: frameworkB.name, path: project.path): [],
                xcframework: [],
            ]
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let appFrameworks = subject.embeddableFrameworks(path: project.path, name: app.name)
        let loginItemFrameworks = subject.embeddableFrameworks(path: project.path, name: loginItem.name)
        let uiTestsFrameworks = subject.embeddableFrameworks(path: project.path, name: uiTests.name)

        // Then
        XCTAssertEqual(appFrameworks, [
            GraphDependencyReference(xcframework),
            .product(target: "FrameworkA", productName: "FrameworkA.framework"),
            .product(target: "FrameworkB", productName: "FrameworkB.framework"),
        ])
        XCTAssertTrue(loginItemFrameworks.isEmpty)
        XCTAssertTrue(uiTestsFrameworks.isEmpty)
    }

    func test_librariesPublicHeadersFolders() throws {
        // Given
        let target = Target.test(name: "Main")
        let publicHeadersPath = try AbsolutePath(validating: "/test/public/")
        let project = Project.test(targets: [target])

        // Given: Value Graph
        let precompiledDependency = try GraphDependency.testLibrary(
            path: AbsolutePath(validating: "/test/test.a"),
            publicHeaders: publicHeadersPath,
            linking: .static,
            architectures: []
        )
        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(name: target.name, path: project.path): Set(arrayLiteral: precompiledDependency),
        ]
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = subject.librariesPublicHeadersFolders(
            path: project.path,
            name: target.name
        ).sorted()

        // Then
        XCTAssertEqual(got.first, publicHeadersPath)
    }

    func test_librariesPublicHeadersFolders_includesLibraryXCFrameworkHeaders() throws {
        // Given
        let target = Target.test(name: "Main")
        let project = Project.test(targets: [target])
        let dynamicLibraryPath = try AbsolutePath(validating: "/cache/DynamicLibrary.xcframework")
        let staticLibraryPath = try AbsolutePath(validating: "/cache/StaticLibrary.xcframework")
        let dynamicLibrary = GraphDependency.testXCFramework(
            path: dynamicLibraryPath,
            infoPlist: .test(libraries: [
                .test(
                    identifier: "macos-arm64_x86_64",
                    path: try RelativePath(validating: "libDynamicLibrary.dylib"),
                    headersPath: try RelativePath(validating: "Headers"),
                    platform: .macOS,
                    architectures: [.arm64, .x8664]
                ),
            ]),
            linking: .dynamic
        )
        let staticLibrary = GraphDependency.testXCFramework(
            path: staticLibraryPath,
            infoPlist: .test(libraries: [
                .test(
                    identifier: "macos-arm64_x86_64",
                    path: try RelativePath(validating: "libStaticLibrary.a"),
                    headersPath: try RelativePath(validating: "Headers"),
                    platform: .macOS,
                    architectures: [.arm64, .x8664]
                ),
            ]),
            linking: .static
        )
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: [
                .target(name: target.name, path: project.path): Set([dynamicLibrary]),
                dynamicLibrary: Set([staticLibrary]),
                staticLibrary: Set([]),
            ]
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = subject.librariesPublicHeadersFolders(path: project.path, name: target.name).sorted()

        // Then
        XCTAssertEqual(got, [
            dynamicLibraryPath.appending(components: "macos-arm64_x86_64", "Headers"),
            staticLibraryPath.appending(components: "macos-arm64_x86_64", "Headers"),
        ])
    }

    func test_librariesPublicHeadersFolders_excludesHeadersOfXCFrameworksShippingAModuleMap() throws {
        // Given
        // An xcframework that ships a `module.modulemap` per slice. Xcode's `ProcessXCFramework` already
        // exposes the SDK-matching slice's headers (and module map) via `$(BUILT_PRODUCTS_DIR)/include`, so
        // re-adding the slice `Headers` would put a second copy of the module on the search path and the
        // compiler would fail with "redefinition of module". These headers must therefore be excluded.
        let target = Target.test(name: "Main")
        let project = Project.test(targets: [target])
        let xcframeworkPath = try AbsolutePath(validating: "/cache/ModularLibrary.xcframework")
        let xcframework = GraphDependency.testXCFramework(
            path: xcframeworkPath,
            infoPlist: .test(libraries: [
                .test(
                    identifier: "ios-arm64",
                    path: try RelativePath(validating: "libModularLibrary.a"),
                    headersPath: try RelativePath(validating: "Headers"),
                    platform: .iOS,
                    architectures: [.arm64]
                ),
                .test(
                    identifier: "ios-arm64-simulator",
                    path: try RelativePath(validating: "libModularLibrary.a"),
                    headersPath: try RelativePath(validating: "Headers"),
                    platform: .iOS,
                    platformVariant: .simulator,
                    architectures: [.arm64]
                ),
            ]),
            linking: .static,
            moduleMaps: [
                xcframeworkPath.appending(components: "ios-arm64", "Headers", "module.modulemap"),
                xcframeworkPath.appending(components: "ios-arm64-simulator", "Headers", "module.modulemap"),
            ]
        )
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: [
                .target(name: target.name, path: project.path): Set([xcframework]),
                xcframework: Set([]),
            ]
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = subject.librariesPublicHeadersFolders(path: project.path, name: target.name)

        // Then
        XCTAssertEqual(got, [])
    }

    func test_librariesSearchPaths() throws {
        // Given
        let target = Target.test(name: "Main")
        let project = Project.test(targets: [target])

        // Given: Value Graph
        let precompiledDependency = GraphDependency.testLibrary(
            path: "/test/test.a",
            publicHeaders: "/test/public/",
            linking: .static,
            architectures: []
        )
        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(name: target.name, path: project.path): Set(arrayLiteral: precompiledDependency),
        ]
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = try subject.librariesSearchPaths(path: project.path, name: target.name).sorted()

        // Then
        XCTAssertEqual(got, try [AbsolutePath(validating: "/test")])
    }

    func test_linkableDependencies_whenMacros() throws {
        // Given
        let target = Target.test(name: "Main", product: .app)
        let macroXCFramework = GraphDependency.testXCFramework(
            path: .root.appending(component: "Macro.xcframework"),
            linking: .static
        )
        let macroExecutable = GraphDependency.testMacro()
        let swiftSyntax = GraphDependency.testXCFramework(
            path: .root.appending(component: "SwiftSyntax.xcframework"),
            linking: .static
        )
        let project = Project.test(targets: [target])

        // Given: Value Graph
        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(name: target.name, path: project.path): Set([macroXCFramework]),
            macroXCFramework: Set([macroExecutable]),
            macroExecutable: Set([swiftSyntax]),
        ]
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = try subject.linkableDependencies(path: project.path, name: target.name).sorted()

        // Then
        XCTAssertEqual(got.first, GraphDependencyReference(macroXCFramework))
    }

    func test_linkableDependencies_doesntReturnTransitiveStaticPrecompiledBinaries_when_thereAreIntermediatePrecompiledBinariesThatCanLink(
    ) throws {
        // Given
        let target = Target.test(name: "Main")
        let project = Project.test(targets: [target])

        // Given: Value Graph
        let precompiledDynamicFramework = GraphDependency.testFramework(
            path: "/test/test.framework",
            binaryPath: "/test/test.framework/test",
            dsymPath: nil,
            bcsymbolmapPaths: [],
            linking: .dynamic,
            architectures: [.arm64]
        )
        let precompiledTransitiveXCFramework = GraphDependency.testXCFramework(
            path: "/test/b.xcframework",
            linking: .static
        )
        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(name: target.name, path: project.path): Set(arrayLiteral: precompiledDynamicFramework),
            precompiledDynamicFramework: [precompiledTransitiveXCFramework],
        ]
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = try subject.linkableDependencies(path: project.path, name: target.name).sorted()

        // Then
        XCTAssertEqual(got, [GraphDependencyReference(precompiledDynamicFramework)])
    }

    func test_linkableAndEmbeddableDependencies_when_appDependensOnPrecompiledStaticBinaryWithPrecompiledStaticBinaryDependency(
    ) throws {
        // App ---(depends on)---> Precompiled static binary (A) ---> Precompiled static binary (B)

        // Given
        let target = Target.test(name: "Main")
        let project = Project.test(targets: [target])

        // Given: Value Graph
        let dependencyPrecompiledStaticBinaryB = GraphDependency.testFramework(
            path: "/test/StaticFrameworkB.framework",
            binaryPath: "/test/StaticFrameworkB.framework/StaticFrameworkB",
            dsymPath: nil,
            bcsymbolmapPaths: [],
            linking: .static,
            architectures: [.arm64]
        )
        let dependencyPrecompiledStaticBinaryA = GraphDependency.testFramework(
            path: "/test/StaticFrameworkA.framework",
            binaryPath: "/test/StaticFrameworkA.framework/StaticFrameworkA",
            dsymPath: nil,
            bcsymbolmapPaths: [],
            linking: .static,
            architectures: [.arm64]
        )

        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(name: target.name, path: project.path): Set(arrayLiteral: dependencyPrecompiledStaticBinaryA),
            dependencyPrecompiledStaticBinaryA:
                Set(arrayLiteral: dependencyPrecompiledStaticBinaryB),
        ]
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = try subject.linkableDependencies(path: project.path, name: target.name).sorted()

        // Then
        XCTAssertEqual(got, [
            GraphDependencyReference(dependencyPrecompiledStaticBinaryA),
            GraphDependencyReference(dependencyPrecompiledStaticBinaryB),
        ])

        // When
        let embeddable = subject.embeddableFrameworks(path: project.path, name: target.name)

        // Then
        XCTAssertTrue(embeddable.isEmpty)
    }

    func test_linkableAndEmbeddableDependencies_when_appDependensOnPrecompiledDynamicBinaryWithPrecompiledDynamicBinaryDependency(
    ) throws {
        // App ---(depends on)---> Precompiled dynamic binary (A) ----> Precompiled dynamic binary (B)

        // Given
        let target = Target.test(name: "Main")
        let project = Project.test(targets: [target])

        // Given: Value Graph
        let dependencyPrecompiledDynamicBinaryB = GraphDependency.testFramework(
            path: "/test/DynamicFrameworkB.framework",
            binaryPath: "/test/DynamicFrameworkB.framework/DynamicFrameworkB",
            dsymPath: nil,
            bcsymbolmapPaths: [],
            linking: .dynamic,
            architectures: [.arm64]
        )
        let dependencyPrecompiledDynamicBinaryA = GraphDependency.testFramework(
            path: "/test/DynamicFrameworkA.framework",
            binaryPath: "/test/DynamicFrameworkA.framework/DynamicFrameworkA",
            dsymPath: nil,
            bcsymbolmapPaths: [],
            linking: .dynamic,
            architectures: [.arm64]
        )
        let dependencyPrecompiledXCFramework = GraphDependency.testXCFramework(linking: .static)

        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(name: target.name, path: project.path): Set(arrayLiteral: dependencyPrecompiledDynamicBinaryA),
            dependencyPrecompiledDynamicBinaryA:
                Set([dependencyPrecompiledDynamicBinaryB, dependencyPrecompiledXCFramework]),
        ]
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = try subject.linkableDependencies(path: project.path, name: target.name).sorted()

        // Then
        XCTAssertEqual(got, [
            GraphDependencyReference(dependencyPrecompiledDynamicBinaryA),
            GraphDependencyReference(dependencyPrecompiledDynamicBinaryB),
        ])

        // When
        let embeddable = subject.embeddableFrameworks(path: project.path, name: target.name)

        // Then
        XCTAssertEqual(embeddable, [
            GraphDependencyReference(dependencyPrecompiledDynamicBinaryA),
            GraphDependencyReference(dependencyPrecompiledDynamicBinaryB),
        ])
    }

    func test_linkableAndEmbeddableDependencies_when_appDependensOnPrecompiledDynamicXCFrameworkWithStaticXCFrameworkDependency(
    ) async throws {
        // App ---(depends on)---> Dynamic XCFramework ----> Static XCFramework (A) ----> Static XCFramework (B)

        // Given
        let target = Target.test(name: "Main")
        let project = Project.test(targets: [target])
        let staticFrameworkAPath = try temporaryPath()
            .appending(component: "StaticFrameworkA.xcframework")
        let staticFrameworkBPath = try temporaryPath()
            .appending(component: "StaticFrameworkB.xcframework")

        // Given: Value Graph
        let dependencyDynamicXCFramework = GraphDependency.testXCFramework(
            path: "/test/DynamicFramework.xcframework",
            linking: .dynamic
        )
        let dependencyStaticXCFrameworkA = GraphDependency.testXCFramework(
            path: staticFrameworkAPath,
            linking: .static,
            swiftModules: [
                staticFrameworkAPath.appending(component: "StaticFrameworkA.swiftmodule"),
            ]
        )
        let dependencyStaticXCFrameworkB = GraphDependency.testXCFramework(
            path: staticFrameworkBPath,
            linking: .static,
            swiftModules: [
                staticFrameworkBPath.appending(component: "StaticFrameworkB.swiftmodule"),
            ]
        )

        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(name: target.name, path: project.path): Set(arrayLiteral: dependencyDynamicXCFramework),
            dependencyDynamicXCFramework: Set(arrayLiteral: dependencyStaticXCFrameworkA),
            dependencyStaticXCFrameworkA: Set(arrayLiteral: dependencyStaticXCFrameworkB),
        ]
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = try subject.linkableDependencies(path: project.path, name: target.name).sorted()

        // Then: static xcframeworks reached through a dynamic xcframework are NOT relinked
        // at the consumer level. The dynamic xcframework absorbs their symbols at build time;
        // relinking would duplicate symbols and break libraries with global state.
        XCTAssertEqual(got, [
            GraphDependencyReference(dependencyDynamicXCFramework),
        ])

        // When
        let searchablePaths = try subject.searchablePathDependencies(path: project.path, name: target.name)

        // Then: static xcframeworks remain reachable via FRAMEWORK_SEARCH_PATHS so the
        // compiler can resolve `import StaticFrameworkA` / `import StaticFrameworkB`.
        XCTAssertTrue(searchablePaths.contains(GraphDependencyReference(dependencyStaticXCFrameworkA)))
        XCTAssertTrue(searchablePaths.contains(GraphDependencyReference(dependencyStaticXCFrameworkB)))

        // When
        let embeddable = subject.embeddableFrameworks(path: project.path, name: target.name)

        // Then
        XCTAssertBetterEqual(embeddable, [
            GraphDependencyReference(dependencyDynamicXCFramework),
        ])
    }

    func test_linkableDependencies_when_appDependensOnPrecompiledDynamicXCFrameworkWithStaticObjcXCFrameworkDependency(
    ) async throws {
        // App ---(depends on)---> Dynamic XCFramework ----> Static Objective-C XCFramework (A)

        // Given
        let target = Target.test(name: "Main")
        let project = Project.test(targets: [target])
        let staticFrameworkAPath = try temporaryPath()
            .appending(component: "StaticFrameworkA.xcframework")

        // Given: Value Graph
        let dependencyDynamicXCFramework = GraphDependency.testXCFramework(
            path: "/test/DynamicFramework.xcframework",
            linking: .dynamic
        )
        let dependencyStaticXCFrameworkA = GraphDependency.testXCFramework(
            path: staticFrameworkAPath,
            linking: .static
        )
        try await fileSystem.makeDirectory(at: staticFrameworkAPath)
        try await fileSystem.touch(
            staticFrameworkAPath.appending(component: "StaticFrameworkB.modulemap")
        )

        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(name: target.name, path: project.path): Set(arrayLiteral: dependencyDynamicXCFramework),
            dependencyDynamicXCFramework: Set(arrayLiteral: dependencyStaticXCFrameworkA),
        ]
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = try subject.linkableDependencies(path: project.path, name: target.name).sorted()

        // Then
        XCTAssertEqual(got, [
            GraphDependencyReference(dependencyDynamicXCFramework),
        ])
    }

    func test_linkableAndEmbeddableDependencies_when_appAndHostlessUnitTestsDependOnPrecompiledDynamicXCFrameworkWithStaticObjcXCFrameworkDependencies(
    ) throws {
        // App ---------------------> Dynamic XCFramework ---> Static ObjC XCFramework (A) ---> Static ObjC XCFramework (B)
        // Hostless unit tests ----->

        // Given
        let app = Target.test(name: "App", product: .app)
        let tests = Target.test(name: "AppTests", product: .unitTests)
        let project = Project.test(targets: [app, tests])
        let dynamicXCFramework = GraphDependency.testXCFramework(
            path: "/test/DynamicFramework.xcframework",
            linking: .dynamic
        )
        let staticObjcXCFrameworkAPath = try AbsolutePath(validating: "/test/StaticFrameworkA.xcframework")
        let staticObjcXCFrameworkA = GraphDependency.testXCFramework(
            path: staticObjcXCFrameworkAPath,
            linking: .static,
            moduleMaps: [staticObjcXCFrameworkAPath.appending(component: "module.modulemap")]
        )
        let staticObjcXCFrameworkBPath = try AbsolutePath(validating: "/test/StaticFrameworkB.xcframework")
        let staticObjcXCFrameworkB = GraphDependency.testXCFramework(
            path: staticObjcXCFrameworkBPath,
            linking: .static,
            moduleMaps: [staticObjcXCFrameworkBPath.appending(component: "module.modulemap")]
        )
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: [
                .target(name: app.name, path: project.path): [dynamicXCFramework],
                .target(name: tests.name, path: project.path): [dynamicXCFramework],
                dynamicXCFramework: [staticObjcXCFrameworkA],
                staticObjcXCFrameworkA: [staticObjcXCFrameworkB],
                staticObjcXCFrameworkB: [],
            ]
        )
        let subject = GraphTraverser(graph: graph)

        // Then: the dynamic xcframework already contains the static xcframeworks, so neither consumer links them again.
        XCTAssertEqual(
            try subject.linkableDependencies(path: project.path, name: app.name),
            [GraphDependencyReference(dynamicXCFramework)]
        )
        XCTAssertEqual(
            try subject.linkableDependencies(path: project.path, name: tests.name),
            [GraphDependencyReference(dynamicXCFramework)]
        )
        XCTAssertEqual(subject.embeddableFrameworks(path: project.path, name: tests.name), [])
    }

    func test_linkableAndEmbeddableDependencies_when_appDependensOnPrecompiledDynamicXCFrameworkWithStaticXCFrameworkDependencyWithALinkedSystemLibrary(
    ) async throws {
        // App ---(depends on)---> Dynamic XCFramework ----> Static XCFramework (A) ----> libc++.tbd

        // Given
        let target = Target.test(name: "Main")
        let project = Project.test(targets: [target])

        // Given: Value Graph
        let dependencyDynamicXCFramework = GraphDependency.testXCFramework(
            path: "/test/DynamicFramework.xcframework",
            linking: .dynamic
        )
        let staticFrameworkAPath = try temporaryPath()
            .appending(component: "StaticFrameworkA.xcframework")
        let dependencyStaticXCFrameworkA = GraphDependency.testXCFramework(
            path: staticFrameworkAPath,
            linking: .static,
            swiftModules: [
                staticFrameworkAPath.appending(component: "StaticFrameworkA.swiftmodule"),
            ]
        )
        let dependencyLibCpp = GraphDependency.testSDK(
            name: "libc++.tbd",
            path: try AbsolutePath(validating: "/libc++.tbd")
        )

        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(name: target.name, path: project.path): Set(arrayLiteral: dependencyDynamicXCFramework),
            dependencyDynamicXCFramework: Set(arrayLiteral: dependencyStaticXCFrameworkA),
            dependencyStaticXCFrameworkA: Set(arrayLiteral: dependencyLibCpp),
        ]
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = try subject.linkableDependencies(path: project.path, name: target.name).sorted()

        // Then: the static xcframework itself is not relinked, but the system library it
        // declared as a dependency must still be linked at the consumer level (otherwise
        // unresolved system symbols would surface during the consumer's link step).
        XCTAssertBetterEqual(got, [
            .sdk(
                path: try AbsolutePath(validating: "/libc++.tbd"),
                status: .required,
                source: .system,
                condition: nil
            ),
            GraphDependencyReference(dependencyDynamicXCFramework),
        ])

        // When
        let searchablePaths = try subject.searchablePathDependencies(path: project.path, name: target.name)

        // Then
        XCTAssertTrue(searchablePaths.contains(GraphDependencyReference(dependencyStaticXCFrameworkA)))

        // When
        let embeddable = subject.embeddableFrameworks(path: project.path, name: target.name)

        // Then
        XCTAssertBetterEqual(embeddable, [
            GraphDependencyReference(dependencyDynamicXCFramework),
        ])
    }

    func test_linkableAndEmbeddableDependencies_when_appDependensOnPrecompiledStaticBinaryWithPrecompiledDynamicBinaryDependency(
    ) throws {
        // App ---(depends on)---> Precompiled static binary (A) ----> Precompiled dynamic binary (B)

        // Given
        let target = Target.test(name: "Main")
        let project = Project.test(targets: [target])

        // Given: Value Graph
        let dependencyPrecompiledDynamicBinaryB = GraphDependency.testFramework(
            path: "/test/DynamicFrameworkB.framework",
            binaryPath: "/test/DynamicFrameworkB.framework/DynamicFrameworkB",
            dsymPath: nil,
            bcsymbolmapPaths: [],
            linking: .dynamic,
            architectures: [.arm64]
        )
        let dependencyPrecompiledStaticBinaryA = GraphDependency.testFramework(
            path: "/test/StaticFrameworkA.framework",
            binaryPath: "/test/StaticFrameworkA.framework/StaticFrameworkA",
            dsymPath: nil,
            bcsymbolmapPaths: [],
            linking: .static,
            architectures: [.arm64]
        )

        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(name: target.name, path: project.path): Set(arrayLiteral: dependencyPrecompiledStaticBinaryA),
            dependencyPrecompiledStaticBinaryA:
                Set(arrayLiteral: dependencyPrecompiledDynamicBinaryB),
        ]
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = try subject.linkableDependencies(path: project.path, name: target.name).sorted()

        // Then
        XCTAssertEqual(got, [
            GraphDependencyReference(dependencyPrecompiledDynamicBinaryB),
            GraphDependencyReference(dependencyPrecompiledStaticBinaryA),
        ])

        // When
        let embeddable = subject.embeddableFrameworks(path: project.path, name: target.name)

        // Then
        XCTAssertEqual(embeddable, [
            GraphDependencyReference(dependencyPrecompiledDynamicBinaryB),
        ])
    }

    func test_linkableAndEmbeddableDependencies_when_appDependensOnPrecompiledDynamicBinaryWithPrecompiledStaticBinaryDependency(
    ) throws {
        // App ---(depends on)---> Precompiled dynamic binary (A) ----> Precompiled static binary (B)

        // Given
        let target = Target.test(name: "Main")
        let project = Project.test(targets: [target])

        // Given: Value Graph
        let dependencyPrecompiledStaticBinaryB = GraphDependency.testFramework(
            path: "/test/StaticFrameworkB.framework",
            binaryPath: "/test/StaticFrameworkB.framework/StaticFrameworkB",
            dsymPath: nil,
            bcsymbolmapPaths: [],
            linking: .static,
            architectures: [.arm64]
        )
        let dependencyPrecompiledDynamicBinaryA = GraphDependency.testFramework(
            path: "/test/DynamicFrameworkA.framework",
            binaryPath: "/test/DynamicFrameworkA.framework/DynamicFrameworkA",
            dsymPath: nil,
            bcsymbolmapPaths: [],
            linking: .dynamic,
            architectures: [.arm64]
        )

        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(name: target.name, path: project.path): Set(arrayLiteral: dependencyPrecompiledDynamicBinaryA),
            dependencyPrecompiledDynamicBinaryA:
                Set(arrayLiteral: dependencyPrecompiledStaticBinaryB),
        ]
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = try subject.linkableDependencies(path: project.path, name: target.name).sorted()

        // Then
        XCTAssertEqual(got, [
            GraphDependencyReference(dependencyPrecompiledDynamicBinaryA),
        ])

        // When
        let embeddable = subject.embeddableFrameworks(path: project.path, name: target.name)

        // Then
        XCTAssertEqual(embeddable, [
            GraphDependencyReference(dependencyPrecompiledDynamicBinaryA),
        ])
    }

    func test_linkableFrameworks_when_staticFrameworkDependsOnTransitivePrecompiledStaticFramework() throws {
        // Given
        // App
        //  -> StaticFramework (Target .staticFramework)
        //     -> precompiledStaticFrameworkA (Framework .static)
        //        -> precompiledStaticFrameworkB (Framework .static)
        let app = Target.test(name: "App", product: .app)
        let staticFramework = Target.test(name: "StaticFramework", product: .staticFramework)
        let project = Project.test(targets: [app, staticFramework])
        let precompiledStaticFrameworkA = GraphDependency.testFramework(
            path: "/test/StaticFrameworkA.framework",
            binaryPath: "/test/StaticFrameworkA.framework/StaticFrameworkA",
            linking: .static
        )
        let precompiledStaticFrameworkB = GraphDependency.testFramework(
            path: "/test/StaticFrameworkB.framework",
            binaryPath: "/test/StaticFrameworkB.framework/StaticFrameworkB",
            linking: .static
        )

        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(name: app.name, path: project.path): [
                .target(name: staticFramework.name, path: project.path),
            ],
            .target(name: staticFramework.name, path: project.path): [
                precompiledStaticFrameworkA,
            ],
            precompiledStaticFrameworkA: [
                precompiledStaticFrameworkB,
            ],
        ]
        let graph = Graph.test(
            projects: [
                project.path: project,
            ],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let results = try subject.linkableDependencies(path: project.path, name: app.name)

        // Then
        XCTAssertEqual(results.sorted(), [
            .product(
                target: staticFramework.name,
                productName: staticFramework.productNameWithExtension
            ),
            GraphDependencyReference(precompiledStaticFrameworkA),
            GraphDependencyReference(precompiledStaticFrameworkB),
        ])
    }

    func test_linkableDependencies_whenALibraryTarget() throws {
        // Given
        let target = Target.test(name: "Main")
        let dependency = Target.test(name: "Dependency", product: .staticLibrary)
        let project = Project.test(targets: [target, dependency])

        // Given: Value Graph
        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(name: target.name, path: project.path): Set(arrayLiteral: .target(name: dependency.name, path: project.path)),
            .target(name: dependency.name, path: project.path): Set(),
        ]
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = try subject.linkableDependencies(path: project.path, name: target.name).sorted()

        // Then
        XCTAssertEqual(got.first, .product(target: "Dependency", productName: "libDependency.a"))
    }

    func test_linkableDependencies_whenAFrameworkTarget() throws {
        // Given
        let target = Target.test(name: "Main")
        let dependency = Target.test(name: "Dependency", product: .framework)
        let staticDependency = Target.test(name: "StaticDependency", product: .staticLibrary)
        let project = Project.test(targets: [target, dependency, staticDependency])

        // Given: Value Graph
        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(name: target.name, path: project.path): Set(arrayLiteral: .target(name: dependency.name, path: project.path)),
            .target(
                name: dependency.name,
                path: project.path
            ): Set(arrayLiteral: .target(name: staticDependency.name, path: project.path)),
            .target(name: staticDependency.name, path: project.path): Set(),
        ]
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = try subject.linkableDependencies(
            path: project.path,
            name: target.name
        ).sorted()

        // Then
        XCTAssertEqual(got.count, 1)
        XCTAssertEqual(got.first, .product(target: "Dependency", productName: "Dependency.framework"))

        let frameworkGot = try subject.linkableDependencies(path: project.path, name: dependency.name)

        XCTAssertEqual(frameworkGot.count, 1)
        XCTAssertTrue(
            frameworkGot
                .contains(.product(target: "StaticDependency", productName: "libStaticDependency.a"))
        )
    }

    func test_linkableDependencies_transitiveDynamicLibrariesOneStaticHop() throws {
        // Given
        let staticFramework = Target.test(
            name: "StaticFramework",
            product: .staticFramework,
            dependencies: []
        )
        let dynamicFramework = Target.test(
            name: "DynamicFramework",
            product: .framework,
            dependencies: []
        )
        let app = Target.test(name: "App", product: .app)
        let project = Project.test(path: "/path/a", targets: [app, staticFramework, dynamicFramework])

        // Given: Value Graph
        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(
                name: app.name,
                path: project.path
            ): Set(arrayLiteral: .target(name: staticFramework.name, path: project.path)),
            .target(
                name: staticFramework.name,
                path: project.path
            ): Set(arrayLiteral: .target(name: dynamicFramework.name, path: project.path)),
            .target(name: dynamicFramework.name, path: project.path): Set(),
        ]
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = try subject.linkableDependencies(path: project.path, name: app.name).sorted()

        // Then
        XCTAssertEqual(
            got,
            [
                GraphDependencyReference
                    .product(target: "DynamicFramework", productName: "DynamicFramework.framework"),
                GraphDependencyReference.product(
                    target: "StaticFramework",
                    productName: "StaticFramework.framework"
                ),
            ]
        )
    }

    func test_linkableDependencies_transitiveDynamicLibrariesThreeHops() throws {
        // Given
        let dynamicFramework1 = Target.test(
            name: "DynamicFramework1",
            product: .framework,
            dependencies: []
        )
        let dynamicFramework2 = Target.test(
            name: "DynamicFramework2",
            product: .framework,
            dependencies: []
        )
        let staticFramework1 = Target.test(
            name: "StaticFramework1",
            product: .staticLibrary,
            dependencies: []
        )
        let staticFramework2 = Target.test(
            name: "StaticFramework2",
            product: .staticLibrary,
            dependencies: []
        )
        let app = Target.test(name: "App", product: .app)
        let project = Project.test(
            path: "/path/a",
            targets: [app, dynamicFramework1, dynamicFramework2, staticFramework1, staticFramework2]
        )

        // Given: Value Graph
        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(
                name: app.name,
                path: project.path
            ): Set(arrayLiteral: .target(name: dynamicFramework1.name, path: project.path)),
            .target(
                name: dynamicFramework1.name,
                path: project.path
            ): Set(arrayLiteral: .target(name: staticFramework1.name, path: project.path)),
            .target(
                name: staticFramework1.name,
                path: project.path
            ): Set(arrayLiteral: .target(name: staticFramework2.name, path: project.path)),
            .target(
                name: staticFramework2.name,
                path: project.path
            ): Set(arrayLiteral: .target(name: dynamicFramework2.name, path: project.path)),
            .target(name: dynamicFramework2.name, path: project.path): Set(),
        ]
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let appGot = try subject.linkableDependencies(path: project.path, name: app.name).sorted()
        let dynamicFramework1Got = try subject.linkableDependencies(path: project.path, name: dynamicFramework1.name).sorted()

        // Then
        XCTAssertEqual(appGot, [
            GraphDependencyReference.product(
                target: "DynamicFramework1",
                productName: "DynamicFramework1.framework"
            ),
        ])
        XCTAssertEqual(dynamicFramework1Got, [
            GraphDependencyReference.product(
                target: "DynamicFramework2",
                productName: "DynamicFramework2.framework"
            ),
            GraphDependencyReference.product(
                target: "StaticFramework1",
                productName: "libStaticFramework1.a"
            ),
            GraphDependencyReference.product(
                target: "StaticFramework2",
                productName: "libStaticFramework2.a"
            ),
        ])
    }

    func test_linkableDependencies_transitiveDynamicLibrariesCheckNoDuplicatesInParentDynamic() throws {
        // Given
        let dynamicFramework1 = Target.test(
            name: "DynamicFramework1",
            product: .framework,
            dependencies: []
        )
        let dynamicFramework2 = Target.test(
            name: "DynamicFramework2",
            product: .framework,
            dependencies: []
        )
        let dynamicFramework3 = Target.test(
            name: "DynamicFramework3",
            product: .framework,
            dependencies: []
        )
        let staticFramework1 = Target.test(
            name: "StaticFramework1",
            product: .staticLibrary,
            dependencies: []
        )
        let staticFramework2 = Target.test(
            name: "StaticFramework2",
            product: .staticLibrary,
            dependencies: []
        )

        let app = Target.test(name: "App", product: .app)

        let project = Project.test(
            path: "/path/a",
            targets: [app, dynamicFramework1, dynamicFramework2, dynamicFramework3, staticFramework1, staticFramework2]
        )

        // Given: Value Graph
        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(
                name: app.name,
                path: project.path
            ): Set(arrayLiteral: .target(name: dynamicFramework1.name, path: project.path)),
            .target(
                name: dynamicFramework1.name,
                path: project.path
            ): Set(arrayLiteral: .target(name: dynamicFramework2.name, path: project.path)),
            .target(
                name: dynamicFramework2.name,
                path: project.path
            ): Set(arrayLiteral: .target(name: staticFramework1.name, path: project.path)),
            .target(
                name: staticFramework1.name,
                path: project.path
            ): Set(arrayLiteral: .target(name: staticFramework2.name, path: project.path)),
            .target(
                name: staticFramework2.name,
                path: project.path
            ): Set(arrayLiteral: .target(name: dynamicFramework3.name, path: project.path)),
            .target(name: dynamicFramework3.name, path: project.path): Set(),
        ]
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let dynamicFramework1Got = try subject.linkableDependencies(path: project.path, name: dynamicFramework1.name).sorted()

        // Then
        XCTAssertEqual(
            dynamicFramework1Got,
            [
                GraphDependencyReference
                    .product(target: "DynamicFramework2", productName: "DynamicFramework2.framework"),
            ]
        )
    }

    func test_linkableDependencies_transitiveSDKDependenciesStatic() throws {
        // Given
        let staticFrameworkA = Target.test(
            name: "StaticFrameworkA",
            product: .staticFramework,
            dependencies: [.sdk(name: "some.framework", status: .optional)]
        )
        let staticFrameworkB = Target.test(
            name: "StaticFrameworkB",
            product: .staticFramework,
            dependencies: []
        )
        let app = Target.test(name: "App", product: .app)
        let project = Project.test(path: "/path/a", targets: [app, staticFrameworkA, staticFrameworkB])

        // Given: Value Graph
        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(
                name: app.name,
                path: project.path
            ): Set(arrayLiteral: .target(name: staticFrameworkB.name, path: project.path)),
            .target(
                name: staticFrameworkB.name,
                path: project.path
            ): Set(arrayLiteral: .target(name: staticFrameworkA.name, path: project.path)),
            .target(name: staticFrameworkA.name, path: project.path): Set(arrayLiteral: .sdk(
                name: "some.framework",
                path: "/Platforms/iPhoneOS.platform/Developer/SDKs/iPhoneOS.sdk/System/Library/Frameworks/some.framework",
                status: .optional,
                source: .developer
            )),
        ]
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = try subject.linkableDependencies(path: project.path, name: app.name).sorted()

        // Then
        XCTAssertEqual(got.compactMap(sdkDependency), [
            SDKPathAndStatus(name: "some.framework", status: .optional),
        ])
    }

    func test_linkableDependencies_transitiveSDKDependenciesDynamic() throws {
        // Given
        let staticFramework = Target.test(
            name: "StaticFramework",
            product: .staticFramework,
            dependencies: [.sdk(name: "some.framework", status: .optional)]
        )
        let dynamicFramework = Target.test(
            name: "DynamicFramework",
            product: .framework,
            dependencies: []
        )
        let app = Target.test(name: "App", product: .app)
        let project = Project.test(path: "/path/a", targets: [app, staticFramework, dynamicFramework])

        // Given: Value Graph
        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(
                name: app.name,
                path: project.path
            ): Set(arrayLiteral: .target(name: dynamicFramework.name, path: project.path)),
            .target(
                name: dynamicFramework.name,
                path: project.path
            ): Set(arrayLiteral: .target(name: staticFramework.name, path: project.path)),
            .target(name: staticFramework.name, path: project.path): Set(arrayLiteral: .sdk(
                name: "some.framework",
                path: "/Platforms/iPhoneOS.platform/Developer/SDKs/iPhoneOS.sdk/System/Library/Frameworks/some.framework",
                status: .optional,
                source: .developer
            )),
        ]
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let appGot = try subject.linkableDependencies(path: project.path, name: app.name).sorted()
        let dynamicGot = try subject.linkableDependencies(path: project.path, name: dynamicFramework.name).sorted()

        // Then
        XCTAssertEqual(appGot.compactMap(sdkDependency), [])
        XCTAssertEqual(
            dynamicGot.compactMap(sdkDependency),
            [SDKPathAndStatus(name: "some.framework", status: .optional)]
        )
    }

    func test_linkableDependencies_transitiveSDKDependenciesNotDuplicated() throws {
        // Given
        let staticFramework = Target.test(
            name: "StaticFramework",
            product: .staticFramework,
            dependencies: [.sdk(name: "some.framework", status: .optional)]
        )
        let app = Target.test(
            name: "App",
            product: .app,
            dependencies: [.sdk(name: "some.framework", status: .optional)]
        )

        let project = Project.test(path: "/path/a", targets: [app, staticFramework])

        // Given: Value Graph
        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(
                name: app.name,
                path: project.path
            ): Set(arrayLiteral: .target(name: staticFramework.name, path: project.path)),
            .target(name: staticFramework.name, path: project.path): Set(arrayLiteral: .sdk(
                name: "some.framework",
                path: "/Platforms/iPhoneOS.platform/Developer/SDKs/iPhoneOS.sdk/System/Library/Frameworks/some.framework",
                status: .optional,
                source: .developer
            )),
        ]
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = try subject.linkableDependencies(path: project.path, name: app.name).sorted()

        // Then
        XCTAssertEqual(got.compactMap(sdkDependency), [
            SDKPathAndStatus(name: "some.framework", status: .optional),
        ])
    }

    func test_linkableDependencies_transitiveSDKDependenciesImmediateDependencies() throws {
        // Given
        let staticFramework = Target.test(
            name: "StaticFrameworkA",
            product: .staticFramework,
            dependencies: [
                .sdk(name: "thingone.framework", status: .optional),
                .sdk(name: "thingtwo.framework", status: .required),
            ]
        )

        let project = Project.test(path: "/path/a", targets: [staticFramework])

        // Given: Value Graph
        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(name: staticFramework.name, path: project.path): Set(
                arrayLiteral: .sdk(
                    name: "thingone.framework",
                    path: "/Platforms/iPhoneOS.platform/Developer/SDKs/iPhoneOS.sdk/System/Library/Frameworks/thingone.framework",
                    status: .optional,
                    source: .developer
                ),
                .sdk(
                    name: "thingtwo.framework",
                    path: "/Platforms/iPhoneOS.platform/Developer/SDKs/iPhoneOS.sdk/System/Library/Frameworks/thingtwo.framework",
                    status: .required,
                    source: .developer
                )
            ),
        ]
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = try subject.linkableDependencies(path: project.path, name: staticFramework.name).sorted()

        // Then
        XCTAssertEqual(
            got.compactMap(sdkDependency),
            [
                SDKPathAndStatus(name: "thingone.framework", status: .optional),
                SDKPathAndStatus(name: "thingtwo.framework", status: .required),
            ]
        )
    }

    func test_linkableDependencies_NoTransitiveSDKDependenciesForStaticFrameworks() throws {
        // Given
        let staticFrameworkA = Target.test(
            name: "StaticFrameworkA",
            product: .staticFramework,
            dependencies: [.sdk(name: "ThingOne.framework", status: .optional)]
        )
        let staticFrameworkB = Target.test(
            name: "StaticFrameworkB",
            product: .staticFramework,
            dependencies: [.sdk(name: "ThingTwo.framework", status: .optional)]
        )

        let project = Project.test(path: "/path/a", targets: [staticFrameworkA, staticFrameworkB])

        // Given: Value Graph
        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(name: staticFrameworkA.name, path: project.path): Set(
                arrayLiteral: .target(name: staticFrameworkB.name, path: project.path),
                .sdk(
                    name: "ThingOne.framework",
                    path: "/Platforms/iPhoneOS.platform/Developer/SDKs/iPhoneOS.sdk/System/Library/Frameworks/ThingOne.framework",
                    status: .optional,
                    source: .developer
                )
            ),
            .target(name: staticFrameworkB.name, path: project.path): Set(arrayLiteral: .sdk(
                name: "ThingTwo.framework",
                path: "/Platforms/iPhoneOS.platform/Developer/SDKs/iPhoneOS.sdk/System/Library/Frameworks/ThingTwo.framework",
                status: .optional,
                source: .developer
            )),
        ]
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = try subject.linkableDependencies(path: project.path, name: staticFrameworkA.name).sorted()

        // Then
        XCTAssertEqual(
            got.compactMap(sdkDependency),
            [SDKPathAndStatus(name: "ThingOne.framework", status: .optional)]
        )
    }

    func test_linkableDependencies_linksSharedPackageProductOnceAtStaticProductsBoundary() throws {
        // Given
        let app = Target.test(name: "App", product: .app)
        let featureA = Target.test(name: "FeatureA", product: .staticFramework)
        let featureB = Target.test(name: "FeatureB", product: .staticFramework)
        let project = Project.test(path: "/path/project", targets: [app, featureA, featureB])
        let appDependency = GraphDependency.target(name: app.name, path: project.path)
        let featureADependency = GraphDependency.target(name: featureA.name, path: project.path)
        let featureBDependency = GraphDependency.target(name: featureB.name, path: project.path)
        let packageProduct = GraphDependency.packageProduct(
            path: "/path/package",
            product: "SwiftProtobuf",
            type: .runtime
        )
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: [
                appDependency: [featureADependency, featureBDependency],
                featureADependency: [packageProduct],
                featureBDependency: [packageProduct],
            ]
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let appDependencies = try subject.linkableDependencies(path: project.path, name: app.name)
        let featureADependencies = try subject.linkableDependencies(path: project.path, name: featureA.name)
        let featureBDependencies = try subject.linkableDependencies(path: project.path, name: featureB.name)

        // Then
        XCTAssertEqual(
            appDependencies.filter { if case .packageProduct = $0 { true } else { false } },
            [.packageProduct(product: "SwiftProtobuf")]
        )
        XCTAssertFalse(featureADependencies.contains(.packageProduct(product: "SwiftProtobuf")))
        XCTAssertFalse(featureBDependencies.contains(.packageProduct(product: "SwiftProtobuf")))
    }

    func test_linkableDependencies_excludesPackageProductsLinkedByHostedTestApplication() throws {
        // Given
        let app = Target.test(name: "App", product: .app)
        let tests = Target.test(name: "AppTests", product: .unitTests)
        let feature = Target.test(name: "Feature", product: .staticFramework)
        let project = Project.test(path: "/path/project", targets: [app, tests, feature])
        let appDependency = GraphDependency.target(name: app.name, path: project.path)
        let testsDependency = GraphDependency.target(name: tests.name, path: project.path)
        let featureDependency = GraphDependency.target(name: feature.name, path: project.path)
        let packageProduct = GraphDependency.packageProduct(
            path: "/path/package",
            product: "SwiftProtobuf",
            type: .runtime
        )
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: [
                appDependency: [featureDependency],
                testsDependency: [appDependency, featureDependency],
                featureDependency: [packageProduct],
            ]
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let dependencies = try subject.linkableDependencies(path: project.path, name: tests.name)

        // Then
        XCTAssertTrue(dependencies.isEmpty)
    }

    func test_linkableDependencies_preservesPackageProductsUsedOnlyByHostedTests() throws {
        // Given
        let app = Target.test(name: "App", product: .app)
        let tests = Target.test(name: "AppTests", product: .unitTests)
        let feature = Target.test(name: "Feature", product: .staticFramework)
        let testSupport = Target.test(name: "TestSupport", product: .staticFramework)
        let project = Project.test(path: "/path/project", targets: [app, tests, feature, testSupport])
        let appDependency = GraphDependency.target(name: app.name, path: project.path)
        let testsDependency = GraphDependency.target(name: tests.name, path: project.path)
        let featureDependency = GraphDependency.target(name: feature.name, path: project.path)
        let testSupportDependency = GraphDependency.target(name: testSupport.name, path: project.path)
        let sharedPackageProduct = GraphDependency.packageProduct(
            path: "/path/shared-package",
            product: "SwiftProtobuf",
            type: .runtime
        )
        let testPackageProduct = GraphDependency.packageProduct(
            path: "/path/test-package",
            product: "SnapshotTesting",
            type: .runtime
        )
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: [
                appDependency: [featureDependency],
                testsDependency: [appDependency, featureDependency, testSupportDependency],
                featureDependency: [sharedPackageProduct],
                testSupportDependency: [testPackageProduct],
            ]
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let dependencies = try subject.linkableDependencies(path: project.path, name: tests.name)

        // Then
        XCTAssertEqual(
            dependencies,
            [
                .packageProduct(product: "SnapshotTesting"),
                .product(target: testSupport.name, productName: testSupport.productNameWithExtension),
            ]
        )
    }

    func test_linkableDependencies_preservesPackageProductPlatformsNotCoveredByHostedTestApplication() throws {
        // Given
        let app = Target.test(name: "App", destinations: [.iPhone, .mac], product: .app)
        let tests = Target.test(name: "AppTests", destinations: [.iPhone, .mac], product: .unitTests)
        let appFeature = Target.test(name: "AppFeature", product: .staticFramework)
        let testFeature = Target.test(name: "TestFeature", product: .staticFramework)
        let project = Project.test(path: "/path/project", targets: [app, tests, appFeature, testFeature])
        let appDependency = GraphDependency.target(name: app.name, path: project.path)
        let testsDependency = GraphDependency.target(name: tests.name, path: project.path)
        let appFeatureDependency = GraphDependency.target(name: appFeature.name, path: project.path)
        let testFeatureDependency = GraphDependency.target(name: testFeature.name, path: project.path)
        let packageProduct = GraphDependency.packageProduct(
            path: "/path/package",
            product: "SharedPackage",
            type: .runtime
        )
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: [
                appDependency: [appFeatureDependency],
                testsDependency: [appDependency, testFeatureDependency],
                appFeatureDependency: [packageProduct],
                testFeatureDependency: [packageProduct],
            ],
            dependencyConditions: [
                GraphEdge(from: appDependency, to: appFeatureDependency): try XCTUnwrap(.when([.ios])),
                GraphEdge(from: testsDependency, to: testFeatureDependency): try XCTUnwrap(.when([.ios, .macos])),
            ]
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let dependencies = try subject.linkableDependencies(path: project.path, name: tests.name)

        // Then
        XCTAssertTrue(
            dependencies.contains(
                .packageProduct(product: "SharedPackage", condition: .when([.macos]))
            )
        )
        XCTAssertFalse(
            dependencies.contains(
                .packageProduct(product: "SharedPackage", condition: .when([.ios]))
            )
        )
    }

    func test_linkableDependencies_stopsPackageProductPropagationAtDynamicBoundary() throws {
        // Given
        let app = Target.test(name: "App", product: .app)
        let dynamicFeature = Target.test(name: "DynamicFeature", product: .framework)
        let staticFeature = Target.test(name: "StaticFeature", product: .staticFramework)
        let project = Project.test(path: "/path/project", targets: [app, dynamicFeature, staticFeature])
        let appDependency = GraphDependency.target(name: app.name, path: project.path)
        let dynamicFeatureDependency = GraphDependency.target(name: dynamicFeature.name, path: project.path)
        let staticFeatureDependency = GraphDependency.target(name: staticFeature.name, path: project.path)
        let packageProduct = GraphDependency.packageProduct(
            path: "/path/package",
            product: "SwiftProtobuf",
            type: .runtime
        )
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: [
                appDependency: [dynamicFeatureDependency],
                dynamicFeatureDependency: [staticFeatureDependency],
                staticFeatureDependency: [packageProduct],
            ]
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let appDependencies = try subject.linkableDependencies(path: project.path, name: app.name)
        let dynamicFeatureDependencies = try subject.linkableDependencies(path: project.path, name: dynamicFeature.name)

        // Then
        XCTAssertFalse(appDependencies.contains(.packageProduct(product: "SwiftProtobuf")))
        XCTAssertTrue(dynamicFeatureDependencies.contains(.packageProduct(product: "SwiftProtobuf")))
    }

    func test_linkableDependencies_stopsPackageProductPropagationAtDynamicLibraryBoundary() throws {
        // Given
        let app = Target.test(name: "App", product: .app)
        let dynamicLibrary = Target.test(name: "DynamicLibrary", product: .dynamicLibrary)
        let project = Project.test(path: "/path/project", targets: [app, dynamicLibrary])
        let appDependency = GraphDependency.target(name: app.name, path: project.path)
        let dynamicLibraryDependency = GraphDependency.target(name: dynamicLibrary.name, path: project.path)
        let packageProduct = GraphDependency.packageProduct(
            path: "/path/package",
            product: "SwiftProtobuf",
            type: .runtime
        )
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: [
                appDependency: [dynamicLibraryDependency],
                dynamicLibraryDependency: [packageProduct],
            ]
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let appDependencies = try subject.linkableDependencies(path: project.path, name: app.name)

        // Then
        XCTAssertFalse(appDependencies.contains(.packageProduct(product: "SwiftProtobuf")))
    }

    func test_linkableDependencies_combinesPackageProductConditionsOnlyAcrossStaticPaths() throws {
        // Given
        let app = Target.test(name: "App", product: .app)
        let iosFeature = Target.test(name: "iOSFeature", product: .staticFramework)
        let macOSFeature = Target.test(name: "macOSFeature", product: .staticFramework)
        let dynamicFeature = Target.test(name: "DynamicFeature", product: .framework)
        let project = Project.test(path: "/path/project", targets: [app, iosFeature, macOSFeature, dynamicFeature])
        let appDependency = GraphDependency.target(name: app.name, path: project.path)
        let iosFeatureDependency = GraphDependency.target(name: iosFeature.name, path: project.path)
        let macOSFeatureDependency = GraphDependency.target(name: macOSFeature.name, path: project.path)
        let dynamicFeatureDependency = GraphDependency.target(name: dynamicFeature.name, path: project.path)
        let packageProduct = GraphDependency.packageProduct(
            path: "/path/package",
            product: "SharedPackage",
            type: .runtimeEmbedded
        )
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: [
                appDependency: [iosFeatureDependency, macOSFeatureDependency, dynamicFeatureDependency],
                iosFeatureDependency: [packageProduct],
                macOSFeatureDependency: [packageProduct],
                dynamicFeatureDependency: [packageProduct],
            ],
            dependencyConditions: [
                GraphEdge(from: appDependency, to: iosFeatureDependency): try XCTUnwrap(.when([.ios])),
                GraphEdge(from: appDependency, to: macOSFeatureDependency): try XCTUnwrap(.when([.macos])),
                GraphEdge(from: appDependency, to: dynamicFeatureDependency): try XCTUnwrap(.when([.visionos])),
            ]
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let dependencies = try subject.linkableDependencies(path: project.path, name: app.name)

        // Then
        XCTAssertTrue(
            dependencies.contains(
                .packageProduct(
                    product: "SharedPackage",
                    condition: .when([.ios, .macos])
                )
            )
        )
        XCTAssertFalse(
            dependencies.contains(
                .packageProduct(
                    product: "SharedPackage",
                    condition: .when([.visionos])
                )
            )
        )
    }

    func test_linkableDependencies_includeTransitivePrecompiledDependenciesOfStaticFrameworks() throws {
        // Given
        // App > StaticFramework > PrecompiledDynamicFramework
        let app = Target.test(name: "App", product: .app)
        let staticFramework = Target.test(name: "StaticFramework", product: .staticFramework)
        let precompiled = GraphDependency.framework(
            path: "/path/to/frameworks/precompiled.framework",
            binaryPath: "/path/to/frameworks/precompiled.framework/precompiled",
            dsymPath: nil,
            bcsymbolmapPaths: [],
            linking: .dynamic,
            architectures: [.arm64],
            status: .required
        )
        let project = Project.test(path: "/path/project", targets: [app, staticFramework])
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: [
                .target(name: app.name, path: project.path): Set([
                    .target(name: staticFramework.name, path: project.path),
                ]),
                .target(name: staticFramework.name, path: project.path): Set([
                    precompiled,
                ]),
            ]
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let result = try subject.linkableDependencies(path: project.path, name: app.name)

        // Then
        XCTAssertEqual(result.sorted(), [
            .product(target: "StaticFramework", productName: "StaticFramework.framework"),
            .framework(
                path: "/path/to/frameworks/precompiled.framework",
                binaryPath: "/path/to/frameworks/precompiled.framework/precompiled",
                dsymPath: nil,
                bcsymbolmapPaths: [],
                linking: .dynamic,
                architectures: [.arm64],
                product: .framework,
                status: .required
            ),
        ])
    }

    func test_linkableDependencies_doNotIncludeTransitivePrecompiledDependenciesOfDynamicFrameworks() throws {
        // Given
        // App > DynamicFramework > PrecompiledDynamicFramework
        let app = Target.test(name: "App", product: .app)
        let framework = Target.test(name: "DynamicFramework", product: .framework)
        let precompiled = GraphDependency.framework(
            path: "/path/to/frameworks/precompiled.framework",
            binaryPath: "/path/to/frameworks/precompiled.framework/precompiled",
            dsymPath: nil,
            bcsymbolmapPaths: [],
            linking: .dynamic,
            architectures: [.arm64],
            status: .required
        )
        let project = Project.test(path: "/path/project", targets: [app, framework])
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: [
                .target(name: app.name, path: project.path): Set([
                    .target(name: framework.name, path: project.path),
                ]),
                .target(name: framework.name, path: project.path): Set([
                    precompiled,
                ]),
            ]
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let result = try subject.linkableDependencies(path: project.path, name: app.name)

        // Then
        XCTAssertEqual(result.sorted(), [
            .product(target: "DynamicFramework", productName: "DynamicFramework.framework"),
        ])
    }

    func test_linkableDependencies_doNotIncludeTransitivePrecompiledDependenciesOfDynamicFrameworks2() throws {
        // Given
        // App > StaticFramework > DynamicFramework > PrecompiledDynamicFramework
        let app = Target.test(name: "App", product: .app)
        let staticFramework = Target.test(name: "StaticFramework", product: .staticFramework)
        let framework = Target.test(name: "DynamicFramework", product: .framework)
        let precompiled = GraphDependency.framework(
            path: "/path/to/frameworks/precompiled.framework",
            binaryPath: "/path/to/frameworks/precompiled.framework/precompiled",
            dsymPath: nil,
            bcsymbolmapPaths: [],
            linking: .dynamic,
            architectures: [.arm64],
            status: .required
        )
        let project = Project.test(path: "/path/project", targets: [app, staticFramework, framework])
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: [
                .target(name: app.name, path: project.path): Set([
                    .target(name: staticFramework.name, path: project.path),
                ]),
                .target(name: staticFramework.name, path: project.path): Set([
                    .target(name: framework.name, path: project.path),
                ]),
                .target(name: framework.name, path: project.path): Set([
                    precompiled,
                ]),
            ]
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let result = try subject.linkableDependencies(path: project.path, name: app.name)

        // Then
        XCTAssertEqual(result.sorted(), [
            .product(target: "DynamicFramework", productName: "DynamicFramework.framework"),
            .product(target: "StaticFramework", productName: "StaticFramework.framework"),
        ])
    }

    func test_linkableDependencies_when_watchExtension() throws {
        // Given
        let frameworkA = Target.test(name: "FrameworkA", product: .framework)
        let frameworkB = Target.test(name: "FrameworkB", product: .framework)
        let watchExtension = Target.test(name: "WatchExtension", product: .watch2Extension)
        let project = Project.test(targets: [watchExtension, frameworkA, frameworkB])

        // Given: Value Graph
        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(
                name: watchExtension.name,
                path: project.path
            ): Set(arrayLiteral: .target(name: frameworkA.name, path: project.path)),
            .target(
                name: frameworkA.name,
                path: project.path
            ): Set(arrayLiteral: .target(name: frameworkB.name, path: project.path)),
            .target(name: frameworkB.name, path: project.path): Set(),
        ]
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = try subject.linkableDependencies(path: project.path, name: watchExtension.name).sorted()

        // Then
        XCTAssertEqual(got, [
            .product(target: "FrameworkA", productName: "FrameworkA.framework"),
        ])
    }

    func test_linkableDependencies_when_watchExtension_staticDependency() throws {
        // Given
        let frameworkA = Target.test(name: "FrameworkA", product: .staticFramework)
        let frameworkB = Target.test(name: "FrameworkB", product: .framework)
        let watchExtension = Target.test(name: "WatchExtension", product: .watch2Extension)
        let project = Project.test(targets: [watchExtension, frameworkA, frameworkB])

        // Given: Value Graph
        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(
                name: watchExtension.name,
                path: project.path
            ): Set(arrayLiteral: .target(name: frameworkA.name, path: project.path)),
            .target(
                name: frameworkA.name,
                path: project.path
            ): Set(arrayLiteral: .target(name: frameworkB.name, path: project.path)),
            .target(name: frameworkB.name, path: project.path): Set(),
        ]
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = try subject.linkableDependencies(path: project.path, name: watchExtension.name).sorted()

        // Then
        XCTAssertEqual(got, [
            .product(target: "FrameworkA", productName: "FrameworkA.framework"),
            .product(target: "FrameworkB", productName: "FrameworkB.framework"),
        ])
    }

    func test_linkableDependencies_when_appDependsOnLoginItem_staticDependency() throws {
        // Given
        // App -> LoginItem -> StaticFramework
        let app = Target.test(name: "App", destinations: .macOS, product: .app)
        let loginItem = Target.test(name: "LoginItem", destinations: .macOS, product: .loginItem)
        let staticFramework = Target.test(name: "StaticFramework", destinations: .macOS, product: .staticFramework)
        let project = Project.test(targets: [app, loginItem, staticFramework])
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: [
                .target(name: app.name, path: project.path): [.target(name: loginItem.name, path: project.path)],
                .target(name: loginItem.name, path: project.path): [.target(name: staticFramework.name, path: project.path)],
                .target(name: staticFramework.name, path: project.path): [],
            ]
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let appLinkable = try subject.linkableDependencies(path: project.path, name: app.name)
        let loginItemLinkable = try subject.linkableDependencies(path: project.path, name: loginItem.name)

        // Then
        XCTAssertTrue(appLinkable.isEmpty)
        XCTAssertEqual(loginItemLinkable, [
            .product(target: "StaticFramework", productName: "StaticFramework.framework"),
        ])
    }

    func test_linkableDependencies_whenHostedTestTarget_withCommonStaticProducts() throws {
        // Given
        let staticFramework = Target.test(
            name: "StaticFramework",
            product: .staticFramework
        )

        let app = Target.test(name: "App", product: .app)
        let tests = Target.test(name: "AppTests", product: .unitTests)
        let project = Project.test(path: "/path/a", targets: [app, staticFramework, tests])

        // Given: Value Graph
        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(name: app.name, path: project.path): [
                .target(name: staticFramework.name, path: project.path),
            ],
            .target(name: staticFramework.name, path: project.path): [],
            .target(name: tests.name, path: project.path): [
                .target(name: staticFramework.name, path: project.path),
                .target(name: app.name, path: project.path),
            ],
        ]
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = try subject.linkableDependencies(path: project.path, name: tests.name).sorted()

        // Then
        // common static products are not linked in the test target
        // as the are already present in the test host
        XCTAssertTrue(got.isEmpty)
    }

    func test_linkableDependencies_whenAppClipHostedTestTarget_withCommonStaticProducts() throws {
        // Given
        let staticFramework = Target.test(
            name: "StaticFramework",
            product: .staticFramework
        )

        let appClip = Target.test(name: "AppClip", product: .appClip)
        let tests = Target.test(name: "AppClipTests", product: .unitTests)
        let project = Project.test(path: "/path/a", targets: [appClip, staticFramework, tests])
        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(name: appClip.name, path: project.path): [
                .target(name: staticFramework.name, path: project.path),
            ],
            .target(name: staticFramework.name, path: project.path): [],
            .target(name: tests.name, path: project.path): [
                .target(name: staticFramework.name, path: project.path),
                .target(name: appClip.name, path: project.path),
            ],
        ]
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = try subject.linkableDependencies(path: project.path, name: tests.name).sorted()

        // Then
        // common static products are not linked in the test target
        // as the are already present in the test host
        XCTAssertTrue(got.isEmpty)
    }

    func test_linkableDependencies_whenHostedTestTarget_withCommonDynamicProducts() throws {
        // Given
        let framework = Target.test(
            name: "Framework",
            product: .framework
        )

        let app = Target.test(name: "App", product: .app)
        let tests = Target.test(name: "AppTests", product: .unitTests)
        let project = Project.test(path: "/path/a", targets: [app, framework, tests])

        // Given: Value Graph
        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(name: app.name, path: project.path): Set(arrayLiteral: .target(name: framework.name, path: project.path)),
            .target(name: framework.name, path: project.path): Set(),
            .target(name: tests.name, path: project.path): Set(
                arrayLiteral: .target(name: framework.name, path: project.path),
                .target(name: app.name, path: project.path)
            ),
        ]
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = try subject.linkableDependencies(path: project.path, name: tests.name).sorted()

        // Then
        XCTAssertEqual(got, [
            .product(target: "Framework", productName: "Framework.framework"),
        ])
    }

    func test_linkableDependencies_whenHostedTestTarget_doNotIncludeRedundantDependencies() throws {
        // Given
        let framework = Target.test(
            name: "Framework",
            product: .framework
        )

        let app = Target.test(name: "App", product: .app)
        let tests = Target.test(name: "AppTests", product: .unitTests)
        let project = Project.test(path: "/path/a", targets: [app, framework, tests])

        // Given: Value Graph
        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(name: app.name, path: project.path): Set(arrayLiteral: .target(name: framework.name, path: project.path)),
            .target(name: framework.name, path: project.path): Set(),
            .target(name: tests.name, path: project.path): Set(arrayLiteral: .target(name: app.name, path: project.path)),
        ]
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = try subject.linkableDependencies(path: project.path, name: tests.name).sorted()

        // Then
        XCTAssertTrue(got.isEmpty)
    }

    func test_linkableDependencies_when_appClipSDKNode() throws {
        // Given
        let target = Target.test(name: "AppClip", product: .appClip)
        let project = Project.test(path: "/path/a", targets: [target])

        // Given: Value Graph
        let sdkDependency: GraphDependency = .sdk(
            name: "AppClip.framework",
            path: "/Platforms/iPhoneOS.platform/Developer/SDKs/iPhoneOS.sdk/System/Library/Frameworks/AppClip.framework",
            status: .required,
            source: .system
        )

        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(name: target.name, path: project.path): [
                sdkDependency,
            ],
        ]
        var dependencyConditions: [GraphEdge: PlatformCondition] = [:]
        dependencyConditions[(.target(name: target.name, path: project.path), sdkDependency)] = .when([.ios])

        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: dependencies,
            dependencyConditions: dependencyConditions
        )

        let subject = GraphTraverser(graph: graph)

        // When
        let got = try subject.linkableDependencies(path: project.path, name: target.name).sorted()

        // Then
        let path = try SystemFrameworkMetadataProvider().loadMetadata(
            sdkName: "AppClip.framework",
            status: .required,
            platform: .iOS,
            source: .system
        )
        .path
        XCTAssertEqual(
            got, [
                .sdk(path: path, status: .required, source: .system, condition: .when([.ios])),
            ]
        )
    }

    func test_embeddableFrameworks_when_appClipDependsOnDynamicFramework() throws {
        // Given
        let appClipTarget = Target.test(name: "AppClip", product: .appClip)
        let frameworkTarget = Target.test(name: "MyFramework", product: .framework)
        let project = Project.test(path: "/path/a", targets: [appClipTarget, frameworkTarget])

        // Given: Value Graph
        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(name: appClipTarget.name, path: project.path): [
                .target(name: frameworkTarget.name, path: project.path),
            ],
        ]
        let graph = Graph.test(
            projects: [
                project.path: project,
            ],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let result = subject.embeddableFrameworks(path: project.path, name: appClipTarget.name).sorted()

        // Then
        XCTAssertEqual(result, [
            .product(
                target: "MyFramework",
                productName: "MyFramework.framework"
            ),
        ])
    }

    func test_embeddableFrameworks_when_transitiveXCFrameworkWithDifferentStatuses() throws {
        // Given
        // App depends on FrameworkA and FrameworkB
        // FrameworkA depends on XCFramework with .optional status
        // FrameworkB depends on the same XCFramework with .required status
        // The embeddableFrameworks should include the XCFramework with .required status
        let app = Target.test(name: "App", platform: .iOS, product: .app)
        let frameworkA = Target.test(name: "FrameworkA", platform: .iOS, product: .framework)
        let frameworkB = Target.test(name: "FrameworkB", platform: .iOS, product: .framework)
        let project = Project.test(targets: [app, frameworkA, frameworkB])

        let xcframeworkOptional: GraphDependency = .testXCFramework(
            path: "/xcframeworks/shared.xcframework",
            infoPlist: .test(libraries: [.test(
                identifier: "id",
                path: try RelativePath(validating: "path"),
                architectures: [.arm64]
            )]),
            linking: .dynamic,
            status: .optional
        )
        let xcframeworkRequired: GraphDependency = .testXCFramework(
            path: "/xcframeworks/shared.xcframework",
            infoPlist: .test(libraries: [.test(
                identifier: "id",
                path: try RelativePath(validating: "path"),
                architectures: [.arm64]
            )]),
            linking: .dynamic,
            status: .required
        )

        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(name: app.name, path: project.path): [
                .target(name: frameworkA.name, path: project.path),
                .target(name: frameworkB.name, path: project.path),
            ],
            .target(name: frameworkA.name, path: project.path): [xcframeworkOptional],
            .target(name: frameworkB.name, path: project.path): [xcframeworkRequired],
            xcframeworkOptional: [],
            xcframeworkRequired: [],
        ]
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = subject.embeddableFrameworks(path: project.path, name: app.name).sorted()

        // Then
        XCTAssertEqual(got.count, 3)
        let xcframeworks = got.filter {
            if case .xcframework = $0 { return true }
            return false
        }
        XCTAssertEqual(xcframeworks.count, 1)
        switch xcframeworks[0] {
        case let .xcframework(_, _, _, status, _):
            XCTAssertEqual(status, .required)
        default:
            XCTFail("Expected xcframework")
        }
    }

    func test_linkableDependencies_when_dependencyIsAFramework() throws {
        // Given
        let frameworkPath = try AbsolutePath(validating: "/test/test.framework")
        let target = Target.test(name: "Main", platform: .iOS)
        let project = Project.test(targets: [target])

        // Given: Value Graph
        let frameworkDependency = GraphDependency.testFramework(
            path: frameworkPath,
            binaryPath: frameworkPath.appending(component: "test"),
            dsymPath: nil,
            bcsymbolmapPaths: [],
            linking: .dynamic,
            architectures: [.arm64]
        )
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: [
                .target(name: target.name, path: project.path): Set(arrayLiteral: frameworkDependency),
            ]
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = try subject.linkableDependencies(path: project.path, name: target.name)

        // Then
        XCTAssertEqual(got, [
            GraphDependencyReference(frameworkDependency),
        ])
    }

    func test_linkableFrameworks_when_precompiledStaticFramework() throws {
        // Given
        let target = Target.test(name: "Main")
        let project = Project.test(targets: [target])

        // Given: Value Graph
        let frameworkDependency = GraphDependency.testFramework(
            path: "/test/StaticFramework.framework",
            binaryPath: "/test/StaticFramework.framework/StaticFramework",
            dsymPath: nil,
            bcsymbolmapPaths: [],
            linking: .static,
            architectures: [.arm64]
        )
        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(name: target.name, path: project.path): [
                frameworkDependency,
            ],
        ]
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = try subject.linkableDependencies(path: project.path, name: target.name)

        // Then
        XCTAssertEqual(got, [
            GraphDependencyReference(frameworkDependency),
        ])
    }

    func test_when_staticFrameworkDependsOnPrecompiledStaticFramework() throws {
        // Given
        // App > StaticFramework > PrecompiledStaticFramework
        let app = Target.test(name: "App", product: .app)
        let staticFramework = Target.test(name: "StaticFramework", product: .staticFramework)
        let project = Project.test(targets: [app, staticFramework])
        let precompiledStaticFramework = GraphDependency.testFramework(
            path: "/test/PrecompiledStaticFramework.framework",
            binaryPath: "/test/PrecompiledStaticFramework.framework/PrecompiledStaticFramework",
            linking: .static
        )
        let graph = Graph.test(
            projects: [
                project.path: project,
            ],
            dependencies: [
                .target(name: app.name, path: project.path): [
                    .target(name: staticFramework.name, path: project.path),
                ],
                .target(name: staticFramework.name, path: project.path): [
                    precompiledStaticFramework,
                ],
            ]
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let appLinkableProducts = try subject.linkableDependencies(
            path: project.path,
            name: app.name
        )
        let staticFrameworkLinkableProducts = try subject.linkableDependencies(
            path: project.path,
            name: staticFramework.name
        )
        let staticFrameworkCopyProducts = subject.copyProductDependencies(
            path: project.path,
            name: staticFramework.name
        )
        let staticFrameworkSearchPaths = try subject.searchablePathDependencies(
            path: project.path,
            name: staticFramework.name
        )

        // Then
        // To avoid duplicate symbols, the linking only takes place in the final target that supports linking
        // rather than at every intermediate static framework / library target.
        //
        // For precompiled static `.framework`s, ensuring search paths are updated should allow the intermediate
        // static frameworks to see their symbols during compilation.
        XCTAssertEqual(appLinkableProducts.sorted(), [
            .product(
                target: staticFramework.name,
                productName: staticFramework.productNameWithExtension
            ),
            GraphDependencyReference(precompiledStaticFramework),
        ])
        XCTAssertEqual(staticFrameworkLinkableProducts.sorted(), [])
        XCTAssertEqual(staticFrameworkCopyProducts.sorted(), [])
        XCTAssertEqual(staticFrameworkSearchPaths.sorted(), [
            GraphDependencyReference(precompiledStaticFramework),
        ])
    }

    func test_when_staticFrameworkDependsOnPrecompiledStaticLibaryXCFramework() throws {
        // Given
        // App > StaticFramework > PrecompiledStaticXCFramework
        let app = Target.test(name: "App", product: .app)
        let staticFramework = Target.test(name: "StaticFramework", product: .staticFramework)
        let project = Project.test(targets: [app, staticFramework])
        let precompiledStaticXCFramework = GraphDependency.testXCFramework(
            path: "/test/PrecompiledStaticFramework.xcframework",
            linking: .static
        )
        let graph = Graph.test(
            projects: [
                project.path: project,
            ],
            dependencies: [
                .target(name: app.name, path: project.path): [
                    .target(name: staticFramework.name, path: project.path),
                ],
                .target(name: staticFramework.name, path: project.path): [
                    precompiledStaticXCFramework,
                ],
            ]
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let appLinkableProducts = try subject.linkableDependencies(
            path: project.path,
            name: app.name
        )
        let staticFrameworkLinkableProducts = try subject.linkableDependencies(
            path: project.path,
            name: staticFramework.name
        )
        let staticFrameworkCopyProducts = subject.copyProductDependencies(
            path: project.path,
            name: staticFramework.name
        )
        let staticFrameworkSearchPaths = try subject.searchablePathDependencies(
            path: project.path,
            name: staticFramework.name
        )

        // Then
        // To avoid duplicate symbols, the linking only takes place in the final target that supports linking
        // rather than at every intermediate static framework / library target.
        //
        // For precompiled static `.xcframework`s, ensuring they are part of the copy products build phase
        // allows the intermediate static frameworks to see their symbols during compilation.
        XCTAssertEqual(appLinkableProducts.sorted(), [
            .product(
                target: staticFramework.name,
                productName: staticFramework.productNameWithExtension
            ),
            GraphDependencyReference(precompiledStaticXCFramework),
        ])
        XCTAssertEqual(staticFrameworkLinkableProducts.sorted(), [])
        XCTAssertEqual(staticFrameworkCopyProducts.sorted(), [
            GraphDependencyReference(precompiledStaticXCFramework),
        ])
        XCTAssertEqual(staticFrameworkSearchPaths.sorted(), [])
    }

    func test_when_staticFrameworkDependsOnPrecompiledStaticLibary() throws {
        // Given
        // App > StaticFramework > PrecompiledStaticXCFramework
        let app = Target.test(name: "App", product: .app)
        let staticFramework = Target.test(name: "StaticFramework", product: .staticFramework)
        let project = Project.test(targets: [app, staticFramework])
        let precompiledStaticLibrary = GraphDependency.testLibrary(
            path: "/test/PrecompiledStaticLibrary/PrecompiledStaticLibrary.a",
            linking: .static,
            swiftModuleMap: "/test/PrecompiledStaticLibrary/PrecompiledStaticLibrary.swiftmodule"
        )
        let graph = Graph.test(
            projects: [
                project.path: project,
            ],
            dependencies: [
                .target(name: app.name, path: project.path): [
                    .target(name: staticFramework.name, path: project.path),
                ],
                .target(name: staticFramework.name, path: project.path): [
                    precompiledStaticLibrary,
                ],
            ]
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let appLinkableProducts = try subject.linkableDependencies(
            path: project.path,
            name: app.name
        )
        let appLibrarySearchPaths = try subject.librariesSearchPaths(
            path: project.path,
            name: app.name
        )
        let staticFrameworkLinkableProducts = try subject.linkableDependencies(
            path: project.path,
            name: staticFramework.name
        )
        let staticFrameworkCopyProducts = subject.copyProductDependencies(
            path: project.path,
            name: staticFramework.name
        )
        let staticFrameworkLibrarySearchPaths = try subject.librariesSearchPaths(
            path: project.path,
            name: staticFramework.name
        )
        let staticFrameworkSwiftIncludePaths = subject.librariesSwiftIncludePaths(
            path: project.path,
            name: staticFramework.name
        )

        // Then
        // To avoid duplicate symbols, the linking only takes place in the final target that supports linking
        // rather than at every intermediate static framework / library target.
        //
        // For precompiled static library `.a`, ensuring the searc and swift include paths are set
        // allows the intermediate static frameworks to see their symbols during compilation.
        XCTAssertEqual(appLinkableProducts.sorted(), [
            .product(
                target: staticFramework.name,
                productName: staticFramework.productNameWithExtension
            ),
            GraphDependencyReference(precompiledStaticLibrary),
        ])
        XCTAssertEqual(appLibrarySearchPaths.sorted(), [
            "/test/PrecompiledStaticLibrary",
        ])
        XCTAssertEqual(staticFrameworkLinkableProducts.sorted(), [])
        XCTAssertEqual(staticFrameworkCopyProducts.sorted(), [])
        XCTAssertEqual(staticFrameworkLibrarySearchPaths.sorted(), [
            "/test/PrecompiledStaticLibrary",
        ])
        XCTAssertEqual(staticFrameworkSwiftIncludePaths.map(\.path).sorted(), [
            "/test/PrecompiledStaticLibrary",
        ])
    }

    func test_linkableFrameworks_when_transitivePrecompiledStaticFramework() throws {
        // Given
        let unitTests = Target.test(name: "MyStaticFrameworkTests", product: .unitTests)
        let staticFramework = Target.test(name: "MyStaticFramework", product: .staticFramework)
        let precompiledStaticFramework = GraphDependency.testFramework(
            path: "/test/PrecompiledStaticFramework.framework",
            binaryPath: "/test/PrecompiledStaticFramework.framework/PrecompiledStaticFramework",
            linking: .static
        )
        let project = Project.test(targets: [staticFramework, unitTests])
        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(name: unitTests.name, path: project.path): [
                .target(name: staticFramework.name, path: project.path),
            ],
            .target(name: staticFramework.name, path: project.path): [
                precompiledStaticFramework,
            ],
        ]
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = try subject.linkableDependencies(path: project.path, name: unitTests.name)

        // Then
        XCTAssertEqual(got.sorted(), [
            .product(
                target: staticFramework.name,
                productName: staticFramework.productNameWithExtension
            ),
            GraphDependencyReference(precompiledStaticFramework),
        ])
    }

    func test_linkableFrameworks_when_transitivePrecompiledStaticFrameworkLinkedByDynamicFramework() throws {
        // Given
        let unitTests = Target.test(name: "MyDynamicFrameworkTests", product: .unitTests)
        let dynamicFramework = Target.test(name: "MyDynamicFramework", product: .framework)
        let staticFramework = Target.test(name: "MyStaticFramework", product: .staticFramework)
        let precompiledStaticFramework = GraphDependency.testFramework(
            path: "/test/PrecompiledStaticFramework.framework",
            binaryPath: "/test/PrecompiledStaticFramework.framework/PrecompiledStaticFramework",
            linking: .static
        )
        let project = Project.test(targets: [dynamicFramework, staticFramework, unitTests])
        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(name: unitTests.name, path: project.path): [
                .target(name: dynamicFramework.name, path: project.path),
            ],
            .target(name: dynamicFramework.name, path: project.path): [
                .target(name: staticFramework.name, path: project.path),
            ],
            .target(name: staticFramework.name, path: project.path): [
                precompiledStaticFramework,
            ],
        ]
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let frameworkResults = try subject.linkableDependencies(path: project.path, name: dynamicFramework.name)
        let testResults = try subject.linkableDependencies(path: project.path, name: unitTests.name)

        // Then
        XCTAssertEqual(frameworkResults.sorted(), [
            .product(
                target: staticFramework.name,
                productName: staticFramework.productNameWithExtension
            ),
            GraphDependencyReference(precompiledStaticFramework),
        ])
        XCTAssertEqual(testResults.sorted(), [
            .product(
                target: dynamicFramework.name,
                productName: dynamicFramework.productNameWithExtension
            ),
        ])
    }

    func test_linkableFrameworks_when_precompiledStaticFrameworkLinkedByHostApp() throws {
        // Given
        let hostApp = Target.test(name: "App", product: .app)
        let unitTests = Target.test(name: "AppTests", product: .unitTests)
        let precompiledStaticFramework = GraphDependency.testFramework(
            path: "/test/PrecompiledStaticFramework.framework",
            binaryPath: "/test/PrecompiledStaticFramework.framework/PrecompiledStaticFramework",
            linking: .static
        )
        let project = Project.test(targets: [hostApp, unitTests])
        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(name: hostApp.name, path: project.path): [
                precompiledStaticFramework,
            ],
            .target(name: unitTests.name, path: project.path): [
                .target(name: hostApp.name, path: project.path),
                precompiledStaticFramework,
            ],
        ]
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let results = try subject.linkableDependencies(path: project.path, name: unitTests.name)

        // Then
        XCTAssertEqual(results.sorted(), [])
    }

    func test_linkableFrameworks_when_transitivePrecompiledStaticFrameworkLinkedByHostApp() throws {
        // Given
        let hostApp = Target.test(name: "App", product: .app)
        let unitTests = Target.test(name: "MyHostAppTests", product: .unitTests)
        let staticFramework = Target.test(name: "MyStaticFramework", product: .staticFramework)
        let precompiledStaticFramework = GraphDependency.testFramework(
            path: "/test/PrecompiledStaticFramework.framework",
            binaryPath: "/test/PrecompiledStaticFramework.framework/PrecompiledStaticFramework",
            linking: .static
        )
        let project = Project.test(targets: [hostApp, unitTests, staticFramework])
        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(name: hostApp.name, path: project.path): [
                precompiledStaticFramework,
            ],
            .target(name: staticFramework.name, path: project.path): [
                precompiledStaticFramework,
            ],
            .target(name: unitTests.name, path: project.path): [
                .target(name: staticFramework.name, path: project.path),
                .target(name: hostApp.name, path: project.path),
            ],
        ]
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let results = try subject.linkableDependencies(path: project.path, name: unitTests.name)

        // Then
        XCTAssertEqual(results.sorted(), [
            .product(
                target: staticFramework.name,
                productName: staticFramework.productNameWithExtension
            ),
        ])
    }

    func test_searchablePathDependencies_when_transitivePrecompiledStaticFrameworkLinkedByHostApp() throws {
        // Given
        let hostApp = Target.test(name: "App", product: .app)
        let unitTests = Target.test(name: "MyHostAppTests", product: .unitTests)
        let staticFramework = Target.test(name: "MyStaticFramework", product: .staticFramework)
        let precompiledStaticFramework = GraphDependency.testFramework(
            path: "/test/PrecompiledStaticFramework.framework",
            binaryPath: "/test/PrecompiledStaticFramework.framework/PrecompiledStaticFramework",
            linking: .static
        )
        let project = Project.test(targets: [hostApp, unitTests, staticFramework])
        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(name: hostApp.name, path: project.path): [
                precompiledStaticFramework,
            ],
            .target(name: staticFramework.name, path: project.path): [
                precompiledStaticFramework,
            ],
            .target(name: unitTests.name, path: project.path): [
                .target(name: staticFramework.name, path: project.path),
                .target(name: hostApp.name, path: project.path),
            ],
        ]
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let results = try subject.searchablePathDependencies(path: project.path, name: unitTests.name)

        // Then
        XCTAssertEqual(results.sorted(), [
            .product(
                target: staticFramework.name,
                productName: staticFramework.productNameWithExtension
            ),
            GraphDependencyReference(precompiledStaticFramework),
        ])
    }

    func test_searchablePathDependencies_when_transitiveStaticDependenciesThroughDynamicFramework() throws {
        // Given
        let app = Target.test(name: "App", product: .app)
        let dynamicFramework = Target.test(name: "MyDynamicFramework", product: .framework)
        let staticFramework = Target.test(name: "StaticLib", product: .staticFramework)
        let project = Project.test(targets: [app, dynamicFramework, staticFramework])
        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(name: app.name, path: project.path): [
                .target(name: dynamicFramework.name, path: project.path),
            ],
            .target(name: dynamicFramework.name, path: project.path): [
                .target(name: staticFramework.name, path: project.path),
            ],
            .target(name: staticFramework.name, path: project.path): [],
        ]
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let searchablePaths = try subject.searchablePathDependencies(path: project.path, name: app.name)
        let linkableDeps = try subject.linkableDependencies(path: project.path, name: app.name)

        // Then: searchablePathDependencies includes the transitive static dep
        XCTAssertTrue(
            searchablePaths.contains(
                .product(target: staticFramework.name, productName: staticFramework.productNameWithExtension)
            )
        )
        // And: linkableDependencies does NOT include the transitive static dep (it's inside the dynamic framework)
        XCTAssertFalse(
            linkableDeps.contains(
                .product(target: staticFramework.name, productName: staticFramework.productNameWithExtension)
            )
        )
    }

    func test_librariesSwiftIncludePaths() throws {
        // Given
        let target = Target.test(name: "Main")
        let project = Project.test(targets: [target])

        // Given: Value Graph
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: [
                .target(name: target.name, path: project.path): Set([
                    .testLibrary(path: "/test/test.a", swiftModuleMap: "/test/modules/test.swiftmodulemap"),
                    .testLibrary(path: "/test/another.b"),
                ]),
                .testLibrary(path: "/test/test.a", swiftModuleMap: "/test/modules/test.swiftmodulemap"): Set([]),
                .testLibrary(path: "/test/another.b"): Set([]),
            ]
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = subject.librariesSwiftIncludePaths(path: project.path, name: target.name)

        // Then
        XCTAssertEqual(got, [SwiftIncludePath(path: try AbsolutePath(validating: "/test/modules"))])
    }

    func test_librariesSwiftIncludePaths_includesLibraryXCFrameworkSwiftModules() throws {
        // Given
        let target = Target.test(name: "Main", destinations: [.mac])
        let project = Project.test(targets: [target])
        let dynamicLibraryPath = try AbsolutePath(validating: "/cache/DynamicLibrary.xcframework")
        let staticLibraryPath = try AbsolutePath(validating: "/cache/StaticLibrary.xcframework")
        let frameworkPath = try AbsolutePath(validating: "/cache/Framework.xcframework")
        let dynamicLibraryModulePath = dynamicLibraryPath.appending(
            components: "macos-arm64_x86_64",
            "DynamicLibrary.swiftmodule"
        )
        let staticLibraryModulePath = staticLibraryPath.appending(
            components: "macos-arm64_x86_64",
            "StaticLibrary.swiftmodule"
        )
        let dynamicLibrary = GraphDependency.testXCFramework(
            path: dynamicLibraryPath,
            infoPlist: .test(libraries: [
                .test(
                    identifier: "macos-arm64_x86_64",
                    path: try RelativePath(validating: "libDynamicLibrary.dylib"),
                    platform: .macOS,
                    architectures: [.arm64, .x8664]
                ),
            ]),
            linking: .dynamic,
            swiftModules: [
                dynamicLibraryModulePath,
                dynamicLibraryModulePath.appending(component: "arm64-apple-macos.swiftmodule"),
            ]
        )
        let staticLibrary = GraphDependency.testXCFramework(
            path: staticLibraryPath,
            infoPlist: .test(libraries: [
                .test(
                    identifier: "macos-arm64_x86_64",
                    path: try RelativePath(validating: "libStaticLibrary.a"),
                    platform: .macOS,
                    architectures: [.arm64, .x8664]
                ),
            ]),
            linking: .static,
            swiftModules: [
                staticLibraryModulePath,
                staticLibraryModulePath.appending(component: "arm64-apple-macos.swiftmodule"),
            ]
        )
        let framework = GraphDependency.testXCFramework(
            path: frameworkPath,
            infoPlist: .test(libraries: [
                .test(
                    identifier: "macos-arm64_x86_64",
                    path: try RelativePath(validating: "Framework.framework"),
                    platform: .macOS,
                    architectures: [.arm64, .x8664]
                ),
            ]),
            linking: .dynamic,
            swiftModules: [
                frameworkPath.appending(
                    components: "macos-arm64_x86_64",
                    "Framework.framework",
                    "Modules",
                    "Framework.swiftmodule"
                ),
            ]
        )
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: [
                .target(name: target.name, path: project.path): Set([dynamicLibrary, framework]),
                dynamicLibrary: Set([staticLibrary]),
                staticLibrary: Set([]),
                framework: Set([]),
            ]
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = subject.librariesSwiftIncludePaths(path: project.path, name: target.name)

        // Then
        XCTAssertEqual(got, [
            SwiftIncludePath(
                path: dynamicLibraryPath.appending(component: "macos-arm64_x86_64"),
                sdkCondition: "sdk=macosx*"
            ),
            SwiftIncludePath(
                path: staticLibraryPath.appending(component: "macos-arm64_x86_64"),
                sdkCondition: "sdk=macosx*"
            ),
        ])
    }

    func test_librariesSwiftIncludePaths_conditionsLibraryXCFrameworkSlicesBySDK() throws {
        // Given
        let target = Target.test(name: "App", destinations: [.iPhone])
        let project = Project.test(targets: [target])
        let frameworkPath = try AbsolutePath(validating: "/cache/Kit.xcframework")
        let staticLibraryPath = try AbsolutePath(validating: "/Deps/BinaryLib.xcframework")
        let deviceModulePath = staticLibraryPath.appending(components: "ios-arm64", "BinaryLib.swiftmodule")
        let simulatorModulePath = staticLibraryPath.appending(
            components: "ios-arm64_x86_64-simulator",
            "BinaryLib.swiftmodule"
        )
        let framework = GraphDependency.testXCFramework(
            path: frameworkPath,
            infoPlist: .test(libraries: [
                .test(
                    identifier: "ios-arm64",
                    path: try RelativePath(validating: "Kit.framework"),
                    platform: .iOS,
                    architectures: [.arm64]
                ),
            ]),
            linking: .dynamic
        )
        let staticLibrary = GraphDependency.testXCFramework(
            path: staticLibraryPath,
            infoPlist: .test(libraries: [
                .test(
                    identifier: "ios-arm64",
                    path: try RelativePath(validating: "BinaryLib.a"),
                    platform: .iOS,
                    architectures: [.arm64]
                ),
                .test(
                    identifier: "ios-arm64_x86_64-simulator",
                    path: try RelativePath(validating: "BinaryLib.a"),
                    platform: .iOS,
                    platformVariant: .simulator,
                    architectures: [.arm64, .x8664]
                ),
            ]),
            linking: .static,
            swiftModules: [
                deviceModulePath.appending(component: "arm64.swiftinterface"),
                simulatorModulePath.appending(component: "arm64.swiftinterface"),
                simulatorModulePath.appending(component: "x86_64.swiftinterface"),
            ]
        )
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: [
                .target(name: target.name, path: project.path): Set([framework]),
                framework: Set([staticLibrary]),
                staticLibrary: Set([]),
            ]
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = subject.librariesSwiftIncludePaths(path: project.path, name: target.name)

        // Then
        XCTAssertEqual(got, [
            SwiftIncludePath(
                path: staticLibraryPath.appending(component: "ios-arm64"),
                sdkCondition: "sdk=iphoneos*"
            ),
            SwiftIncludePath(
                path: staticLibraryPath.appending(component: "ios-arm64_x86_64-simulator"),
                sdkCondition: "sdk=iphonesimulator*"
            ),
        ])
    }

    func test_librariesSwiftIncludePaths_keepsOnlyTheMacSliceTheTargetBuildsFor() throws {
        // Given
        let macApp = Target.test(name: "MacApp", destinations: [.mac])
        let catalystApp = Target.test(name: "CatalystApp", destinations: [.iPad, .macCatalyst])
        let project = Project.test(targets: [macApp, catalystApp])
        let staticLibraryPath = try AbsolutePath(validating: "/Deps/BinaryLib.xcframework")
        let staticLibrary = GraphDependency.testXCFramework(
            path: staticLibraryPath,
            infoPlist: .test(libraries: [
                .test(
                    identifier: "ios-arm64",
                    path: try RelativePath(validating: "BinaryLib.a"),
                    platform: .iOS,
                    architectures: [.arm64]
                ),
                .test(
                    identifier: "ios-arm64_x86_64-maccatalyst",
                    path: try RelativePath(validating: "BinaryLib.a"),
                    platform: .iOS,
                    platformVariant: .maccatalyst,
                    architectures: [.arm64, .x8664]
                ),
                .test(
                    identifier: "macos-arm64_x86_64",
                    path: try RelativePath(validating: "BinaryLib.a"),
                    platform: .macOS,
                    architectures: [.arm64, .x8664]
                ),
            ]),
            linking: .static,
            swiftModules: ["ios-arm64", "ios-arm64_x86_64-maccatalyst", "macos-arm64_x86_64"].map {
                staticLibraryPath.appending(components: $0, "BinaryLib.swiftmodule", "arm64.swiftinterface")
            }
        )
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: [
                .target(name: macApp.name, path: project.path): Set([staticLibrary]),
                .target(name: catalystApp.name, path: project.path): Set([staticLibrary]),
                staticLibrary: Set([]),
            ]
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let macAppPaths = subject.librariesSwiftIncludePaths(path: project.path, name: macApp.name)
        let catalystAppPaths = subject.librariesSwiftIncludePaths(path: project.path, name: catalystApp.name)

        // Then
        XCTAssertEqual(macAppPaths, [
            SwiftIncludePath(
                path: staticLibraryPath.appending(component: "macos-arm64_x86_64"),
                sdkCondition: "sdk=macosx*"
            ),
        ])
        XCTAssertEqual(catalystAppPaths, [
            SwiftIncludePath(
                path: staticLibraryPath.appending(component: "ios-arm64"),
                sdkCondition: "sdk=iphoneos*"
            ),
            SwiftIncludePath(
                path: staticLibraryPath.appending(component: "ios-arm64_x86_64-maccatalyst"),
                sdkCondition: "sdk=macosx*"
            ),
        ])
    }

    func test_librariesSwiftIncludePaths_leavesSwiftModulesOutsideASliceUnconditioned() throws {
        // Given
        let target = Target.test(name: "App", destinations: [.iPhone])
        let project = Project.test(targets: [target])
        let staticLibraryPath = try AbsolutePath(validating: "/Deps/BinaryLib.xcframework")
        let staticLibrary = GraphDependency.testXCFramework(
            path: staticLibraryPath,
            infoPlist: .test(libraries: [
                .test(
                    identifier: "ios-arm64",
                    path: try RelativePath(validating: "BinaryLib.a"),
                    platform: .iOS,
                    architectures: [.arm64]
                ),
            ]),
            linking: .static,
            swiftModules: [
                staticLibraryPath.appending(components: "Modules", "BinaryLib.swiftmodule", "arm64.swiftinterface"),
            ]
        )
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: [
                .target(name: target.name, path: project.path): Set([staticLibrary]),
                staticLibrary: Set([]),
            ]
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = subject.librariesSwiftIncludePaths(path: project.path, name: target.name)

        // Then
        XCTAssertEqual(got, [SwiftIncludePath(path: staticLibraryPath.appending(component: "Modules"))])
    }

    func test_runPathSearchPaths() throws {
        // Given
        let unitTests = Target.test(name: "AppUnitTests", product: .unitTests)
        let project = Project.test(path: "/path/a", targets: [unitTests])

        // Given: Value Graph
        let precompiledDependency = GraphDependency.testFramework(
            path: "/test/test.famework",
            binaryPath: "/test/test.framework/test",
            dsymPath: nil,
            bcsymbolmapPaths: [],
            linking: .dynamic,
            architectures: [.arm64]
        )
        let precompiledBDependency = GraphDependency.testFramework(
            path: "/test/testb.famework",
            binaryPath: "/test/testb.framework/testb",
            dsymPath: nil,
            bcsymbolmapPaths: [],
            linking: .dynamic,
            architectures: [.arm64]
        )
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: [
                .target(name: unitTests.name, path: project.path): Set([precompiledDependency, precompiledBDependency]),
                precompiledDependency: Set(),
                precompiledBDependency: Set(),
            ]
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = subject.runPathSearchPaths(path: project.path, name: unitTests.name).sorted()

        // Then
        XCTAssertEqual(
            got,
            try [AbsolutePath(validating: "/test")]
        )
    }

    func test_runPathSearchPaths_excludes_xcframeworks_and_keeps_frameworks() throws {
        // Given
        let unitTests = Target.test(name: "AppUnitTests", product: .unitTests)
        let project = Project.test(path: "/path/a", targets: [unitTests])
        let frameworkDependency = GraphDependency.testFramework(
            path: "/frameworks/Framework.framework",
            binaryPath: "/frameworks/Framework.framework/Framework",
            linking: .dynamic
        )
        let xcframeworkDependency = GraphDependency.testXCFramework(
            path: "/binaries/hash-a/Cached.xcframework",
            linking: .dynamic
        )
        let foreignXCFrameworkDependency = GraphDependency.foreignBuildOutput(
            .init(name: "Foreign", path: "/binaries/hash-b/Foreign.xcframework", linking: .dynamic)
        )
        let foreignFrameworkDependency = GraphDependency.foreignBuildOutput(
            .init(name: "ForeignFramework", path: "/foreign/ForeignFramework.framework", linking: .dynamic)
        )
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: [
                .target(name: unitTests.name, path: project.path): Set([
                    frameworkDependency,
                    xcframeworkDependency,
                    foreignXCFrameworkDependency,
                    foreignFrameworkDependency,
                ]),
                frameworkDependency: Set(),
                xcframeworkDependency: Set(),
                foreignXCFrameworkDependency: Set(),
                foreignFrameworkDependency: Set(),
            ]
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = subject.runPathSearchPaths(path: project.path, name: unitTests.name).sorted()

        // Then
        XCTAssertEqual(got, [
            try AbsolutePath(validating: "/foreign"),
            try AbsolutePath(validating: "/frameworks"),
        ])
    }

    func test_runPathSearchPaths_when_unit_tests_with_hosted_target() throws {
        // Given
        let app = Target.test(name: "App", product: .app)
        let unitTests = Target.test(name: "AppUnitTests", product: .unitTests)
        let project = Project.test(path: "/path/a", targets: [unitTests, app])

        // Given: Value Graph
        let precompiledDependency = GraphDependency.testFramework(
            path: "/test/test.famework",
            binaryPath: "/test/test.framework/test",
            dsymPath: nil,
            bcsymbolmapPaths: [],
            linking: .dynamic,
            architectures: [.arm64]
        )
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: [
                .target(
                    name: unitTests.name,
                    path: project.path
                ): Set([precompiledDependency, .target(name: app.name, path: project.path)]),
                .target(name: app.name, path: project.path): Set([]),
                precompiledDependency: Set(),
            ]
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = subject.runPathSearchPaths(path: project.path, name: unitTests.name).sorted()

        // Then
        XCTAssertEmpty(got)
    }

    func test_hostTargetNode_watchApp() {
        // Given
        let app = Target.test(name: "App", platform: .iOS, product: .app)
        let watchApp = Target.test(name: "WatchApp", platform: .watchOS, product: .watch2App)
        let project = Project.test(path: "/path/a", targets: [app, watchApp])

        // Given: Value Graph
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: [
                .target(name: app.name, path: project.path): Set([.target(name: watchApp.name, path: project.path)]),
                .target(name: watchApp.name, path: project.path): Set([]),
            ]
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = subject.hostTargetFor(path: project.path, name: "WatchApp")

        // Then
        XCTAssertEqual(got?.target, app)
    }

    func test_hostTargetNode_watchAppExtension() {
        // Given
        let watchApp = Target.test(name: "WatchApp", platform: .watchOS, product: .watch2App)
        let watchAppExtension = Target.test(name: "WatchAppExtension", platform: .watchOS, product: .watch2Extension)
        let project = Project.test(path: "/path/a", targets: [watchAppExtension, watchApp])

        // Given: Value Graph
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: [
                .target(
                    name: watchApp.name,
                    path: project.path
                ): Set([.target(name: watchAppExtension.name, path: project.path)]),
                .target(name: watchAppExtension.name, path: project.path): Set([]),
            ]
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = subject.hostTargetFor(path: project.path, name: "WatchAppExtension")

        // Then
        XCTAssertEqual(got?.target, watchApp)
    }

    func test_apps() {
        // Given
        let macosApp = Target.test(name: "MacOS", platform: .macOS, product: .app)
        let tvosApp = Target.test(name: "tvOS", platform: .tvOS, product: .app)
        let framework = Target.test(name: "Framework", platform: .iOS, product: .framework)
        let project = Project.test(path: "/project", targets: [macosApp, tvosApp, framework])

        // Given: Value Graph
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: [
                .target(name: macosApp.name, path: project.path): Set(),
                .target(name: tvosApp.name, path: project.path): Set(),
                .target(name: framework.name, path: project.path): Set(),
            ]
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = subject.apps()

        // Then
        XCTAssertEqual(got.count, 2)
        XCTAssertTrue(got.contains(GraphTarget(path: project.path, target: macosApp, project: project)))
        XCTAssertTrue(got.contains(GraphTarget(path: project.path, target: tvosApp, project: project)))
    }

    func test_allTargets_returns_all_the_targets() {
        // Given
        let firstPath = try! AbsolutePath(validating: "/first")
        let secondPath = try! AbsolutePath(validating: "/second")
        let firstTarget = Target.test(name: "first")
        let firstProject = Project.test(path: firstPath, targets: [firstTarget])
        let secondTarget = Target.test(name: "second")
        let secondProject = Project.test(path: secondPath, targets: [secondTarget])

        let graph = Graph.test(
            projects: [
                firstPath: firstProject,
                secondPath: secondProject,
            ]
        )
        let graphTraverser = GraphTraverser(graph: graph)

        // When
        let got = graphTraverser.allTargets().sorted()

        // Then
        XCTAssertEqual(got.count, 2)
        XCTAssertEqual(got.first?.project, firstProject)
        XCTAssertEqual(got.first?.target, firstTarget)
        XCTAssertEqual(got.last?.project, secondProject)
        XCTAssertEqual(got.last?.target, secondTarget)
    }

    func test_hasRemotePackages_when_has_remotePackages() {
        // Given
        let path = try! AbsolutePath(validating: "/project")
        let package = Package.remote(url: "https://git.tuist.io", requirement: .branch("main"))
        let graph = Graph.test(
            packages: [path: ["Test": package]],
            dependencies: [.packageProduct(path: path, product: "Test", type: .runtime): Set()]
        )
        let graphTraverser = GraphTraverser(graph: graph)

        // Then
        XCTAssertTrue(graphTraverser.hasRemotePackages)
    }

    func test_hasRemotePackages_when_doesnt_have_remote_packages() {
        // Given
        let graph = Graph.test()
        let graphTraverser = GraphTraverser(graph: graph)

        // Then
        XCTAssertFalse(graphTraverser.hasRemotePackages)
    }

    func test_extensionKitExtensionDependencies_when_dependencyIsExtensionKitExtension() throws {
        // Given
        let app = Target.test(name: "App", product: .app)
        let extensionKitExtension = Target.test(name: "ExtensionKitExtension", product: .extensionKitExtension)
        let project = Project.test(targets: [app, extensionKitExtension])
        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(name: app.name, path: project.path): Set([.target(name: extensionKitExtension.name, path: project.path)]),
            .target(name: extensionKitExtension.name, path: project.path): Set([]),
        ]

        // Given: Value Graph
        let graph = Graph.test(
            path: project.path,
            projects: [project.path: project],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = subject.extensionKitExtensionDependencies(path: project.path, name: app.name).sorted()

        // Then
        XCTAssertEqual(got.map(\.target.name), [
            "ExtensionKitExtension",
        ])
    }

    func test_loginItemDependencies() throws {
        // Given
        let app = Target.test(name: "App", destinations: .macOS, product: .app)
        let loginItem = Target.test(name: "LoginItem", destinations: .macOS, product: .loginItem)
        let framework = Target.test(name: "Framework", destinations: .macOS, product: .framework)
        let project = Project.test(targets: [app, loginItem, framework])
        let graph = Graph.test(
            path: project.path,
            projects: [project.path: project],
            dependencies: [
                .target(name: app.name, path: project.path): [
                    .target(name: loginItem.name, path: project.path),
                    .target(name: framework.name, path: project.path),
                ],
                .target(name: loginItem.name, path: project.path): [],
                .target(name: framework.name, path: project.path): [],
            ]
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = subject.loginItemDependencies(path: project.path, name: app.name).sorted()

        // Then
        XCTAssertEqual(got.map(\.target.name), ["LoginItem"])
    }

    func test_recursiveDependencies_whet_targetHasRecursiveDependencies() throws {
        let targetC = Target.test(name: "C")
        let targetD = Target.test(name: "D")
        let targetB = Target.test(name: "B")
        let app = Target.test(name: "A", product: .app)
        let project = Project.test(targets: [app, targetB, targetC, targetD])
        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(name: "A", path: project.path): Set([
                .target(name: "B", path: project.path),
                .target(name: "D", path: project.path),
            ]),
            .target(name: "B", path: project.path): Set([
                .target(name: "C", path: project.path),
            ]),
        ]
        let graphTargetB = GraphTarget(path: project.path, target: targetB, project: project)
        let graphTargetC = GraphTarget(path: project.path, target: targetC, project: project)
        let graphTargetD = GraphTarget(path: project.path, target: targetD, project: project)

        // Given: Value Graph
        let graph = Graph.test(
            path: project.path,
            projects: [project.path: project],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got: Set<GraphTarget> = subject.allTargetDependencies(path: project.path, name: "A")

        // Then
        XCTAssertEqual(got.sorted(), [
            graphTargetB,
            graphTargetC,
            graphTargetD,
        ])
    }

    func test_staticXCFrameworkAppIntentsMetadata_returns_direct_and_transitive_static_xcframework_metadata() throws {
        // Given
        let app = Target.test(name: "App", product: .app)
        let feature = Target.test(name: "Feature", product: .framework)
        let project = Project.test(targets: [app, feature])
        let directXCFramework: GraphDependency = .testXCFramework(
            path: "/xcframeworks/direct.xcframework",
            infoPlist: .test(libraries: [.test(
                identifier: "ios-arm64",
                path: try RelativePath(validating: "Direct.framework"),
                architectures: [.arm64]
            )]),
            linking: .static
        )
        let transitiveXCFramework: GraphDependency = .testXCFramework(
            path: "/xcframeworks/transitive.xcframework",
            infoPlist: .test(libraries: [.test(
                identifier: "ios-arm64",
                path: try RelativePath(validating: "Transitive.framework"),
                architectures: [.arm64]
            )]),
            linking: .static
        )
        let dynamicXCFramework: GraphDependency = .testXCFramework(
            path: "/xcframeworks/dynamic.xcframework",
            infoPlist: .test(libraries: [.test(
                identifier: "ios-arm64",
                path: try RelativePath(validating: "Dynamic.framework"),
                architectures: [.arm64]
            )]),
            linking: .dynamic
        )

        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(name: app.name, path: project.path): Set([
                .target(name: feature.name, path: project.path),
                dynamicXCFramework,
            ]),
            .target(name: feature.name, path: project.path): Set([
                directXCFramework,
            ]),
            directXCFramework: Set([
                transitiveXCFramework,
            ]),
        ]
        let graph = Graph.test(
            path: project.path,
            projects: [project.path: project],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = try subject.staticXCFrameworkAppIntentsMetadata(path: project.path, name: app.name)

        // Then
        XCTAssertEqual(got, Set([
            .init(
                frameworkName: "Direct",
                metadataPath: "/xcframeworks/direct.xcframework/ios-arm64/Direct.framework/Metadata.appintents"
            ),
            .init(
                frameworkName: "Transitive",
                metadataPath: "/xcframeworks/transitive.xcframework/ios-arm64/Transitive.framework/Metadata.appintents"
            ),
        ]))
    }

    func test_staticXCFrameworkAppIntentsMetadata_ignores_non_framework_libraries() throws {
        // Given
        let app = Target.test(name: "App", product: .app)
        let project = Project.test(targets: [app])
        let staticLibraryXCFramework: GraphDependency = .testXCFramework(
            path: "/xcframeworks/library.xcframework",
            infoPlist: .test(libraries: [.test(
                identifier: "ios-arm64",
                path: try RelativePath(validating: "libLibrary.a"),
                architectures: [.arm64]
            )]),
            linking: .static
        )
        let graph = Graph.test(
            path: project.path,
            projects: [project.path: project],
            dependencies: [
                .target(name: app.name, path: project.path): Set([
                    staticLibraryXCFramework,
                ]),
            ]
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = try subject.staticXCFrameworkAppIntentsMetadata(path: project.path, name: app.name)

        // Then
        XCTAssertEmpty(got)
    }

    func test_copyProductDependencies_when_targetHasTransitiveStaticXCFrameworks() throws {
        // XCFrameworks are copied into the products directory to let Xcode's compilation process pick the right architecture and
        // platform at build-time. The logic that determines which xcframeworks to include should traverse the .xcframework
        // dependencies
        // and include not only the direct but the transitive dependencies.
        // Given
        let staticLibrary = Target.test(name: "StaticLibrary", product: .staticLibrary)
        let staticFramework = Target.test(name: "StaticFramework", product: .staticFramework)

        let project = Project.test(targets: [staticLibrary])
        let directXCFramework: GraphDependency = .testXCFramework(
            path: "/xcframeworks/direct.xcframework",
            infoPlist: .test(libraries: [.test(
                identifier: "id",
                path: try RelativePath(validating: "path"),
                architectures: [.arm64]
            )]),
            linking: .static,
            mergeable: false,
            status: .required
        )
        let directFramework = GraphDependency.framework(
            path: "/frameworks/direct.framework",
            binaryPath: "/frameworks/direct.framework/direct",
            dsymPath: nil,
            bcsymbolmapPaths: [],
            linking: .static,
            architectures: [.arm64],
            status: .required
        )
        let directFrameworkTarget = GraphDependency.target(name: staticFramework.name, path: project.path)
        let transitiveFrameworkTargetXCFramework: GraphDependency = .testXCFramework(
            path: "/xcframeworks/transitive-framework-target-xcframework.xcframework",
            infoPlist: .test(libraries: [.test(
                identifier: "id",
                path: try RelativePath(validating: "path"),
                architectures: [.arm64]
            )]),
            linking: .static,
            mergeable: false,
            status: .required
        )
        let transitiveXCFramework: GraphDependency = .testXCFramework(
            path: "/xcframeworks/transitive.xcframework",
            infoPlist: .test(libraries: [.test(
                identifier: "id",
                path: try RelativePath(validating: "path"),
                architectures: [.arm64]
            )]),
            linking: .static,
            mergeable: false,
            status: .required
        )
        let frameworkTransitiveXCFramework: GraphDependency = .testXCFramework(
            path: "/xcframeworks/framework-transitive.xcframework",
            infoPlist: .test(libraries: [.test(
                identifier: "id",
                path: try RelativePath(validating: "path"),
                architectures: [.arm64]
            )]),
            linking: .static,
            mergeable: false,
            status: .required
        )

        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(name: staticLibrary.name, path: project.path): Set([
                directXCFramework,
                directFramework,
                directFrameworkTarget,
            ]),
            directFrameworkTarget: Set([transitiveFrameworkTargetXCFramework]),
            directXCFramework: Set([transitiveXCFramework]),
            directFramework: Set([frameworkTransitiveXCFramework]),
        ]

        // Given: Value Graph
        let graph = Graph.test(
            path: project.path,
            projects: [project.path: project],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = subject.copyProductDependencies(path: project.path, name: staticLibrary.name)

        // Then
        XCTAssertEqual(got.sorted(), [
            .xcframework(
                path: "/xcframeworks/direct.xcframework",
                expectedSignature: nil,
                infoPlist: .test(libraries: [.test(
                    identifier: "id",
                    path: try RelativePath(validating: "path"),
                    architectures: [.arm64]
                )]),
                status: .required
            ),
            .xcframework(
                path: "/xcframeworks/transitive.xcframework",
                expectedSignature: nil,
                infoPlist: .test(libraries: [.test(
                    identifier: "id",
                    path: try RelativePath(validating: "path"),
                    architectures: [.arm64]
                )]),
                status: .required
            ),
            .xcframework(
                path: "/xcframeworks/framework-transitive.xcframework",
                expectedSignature: nil,
                infoPlist: .test(libraries: [.test(
                    identifier: "id",
                    path: try RelativePath(validating: "path"),
                    architectures: [.arm64]
                )]),
                status: .required
            ),
        ].sorted())
    }

    func test_copyProductDependencies_when_targetHasDirectStaticDependencies() throws {
        // Given
        let staticLibrary = Target.test(name: "StaticLibrary", destinations: [.iPhone], product: .staticLibrary)
        let aDependency = Target.test(name: "StaticDependency", destinations: [.iPhone], product: .staticLibrary)
        let project = Project.test(targets: [staticLibrary, aDependency])

        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(name: staticLibrary.name, path: project.path): Set([.target(name: aDependency.name, path: project.path)]),
        ]

        // Given: Value Graph
        let graph = Graph.test(
            path: project.path,
            projects: [project.path: project],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = subject.copyProductDependencies(path: project.path, name: staticLibrary.name)

        // Then
        XCTAssertEqual(got.sorted(), [
            .product(target: aDependency.name, productName: aDependency.productNameWithExtension),
        ])
    }

    func test_copyProductDependencies_when_targetHasBundleDependencies() throws {
        // Given
        let app = Target.test(name: "App", destinations: [.iPhone], product: .app)
        let bundle = Target.test(name: "Bundle", destinations: [.iPhone], product: .bundle)
        let project = Project.test(targets: [app, bundle])

        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(name: app.name, path: project.path): Set([.target(name: bundle.name, path: project.path)]),
        ]

        // Given: Value Graph
        let graph = Graph.test(
            path: project.path,
            projects: [project.path: project],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = subject.copyProductDependencies(path: project.path, name: app.name)

        // Then
        XCTAssertEqual(got.sorted(), [
            .product(target: bundle.name, productName: bundle.productNameWithExtension),
        ])
    }

    func test_executableDependencies_when_targetHasExecutableNonLocalDependencies() {
        // Given
        let mainApp = Target.test(name: "App", product: .app)
        let localExecutable = Target.test(name: "LocalExecutable", product: .app)
        let nonLocalExecutable = Target.test(name: "NonLocalExecutable", product: .app)
        let mainProject = Project.test(path: "/mainProject", targets: [mainApp, localExecutable])
        let otherProject = Project.test(path: "/otherProject", targets: [nonLocalExecutable])

        let appDependency = GraphDependency.target(name: mainApp.name, path: mainProject.path)
        let localExecutableDependencyTarget = GraphDependency.target(name: localExecutable.name, path: mainProject.path)
        let nonLocalExecutableDependencyTarget = GraphDependency.target(name: nonLocalExecutable.name, path: otherProject.path)

        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            appDependency: Set([localExecutableDependencyTarget, nonLocalExecutableDependencyTarget]),
        ]

        // Given: Value Graph
        let graph = Graph.test(
            path: mainProject.path,
            projects: [mainProject.path: mainProject, otherProject.path: otherProject],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = subject.executableDependencies(path: mainProject.path, name: mainApp.name)

        // Then
        XCTAssertEqual(got, [
            GraphDependencyReference.product(
                target: nonLocalExecutable.name,
                productName: nonLocalExecutable.productNameWithExtension
            ),
        ])
    }

    func test_platformFilters_transitiveDependencyInheritedPlatformFilter() throws {
        // Given
        let app = Target.test(name: "App", destinations: [.iPad, .iPhone, .mac], product: .app)
        let staticFramework = Target.test(
            name: "StaticFramework",
            destinations: [.iPad, .iPhone],
            product: .staticLibrary
        )

        let project = Project.test(targets: [app, staticFramework])

        let appkGraphDependency: GraphDependency = .target(name: app.name, path: project.path)
        let staticFrameworkGraphDependency: GraphDependency = .target(name: staticFramework.name, path: project.path)
        let sdkGraphDependency: GraphDependency = .testSDK(name: "CoreTelephony.framework")

        let graph = Graph.test(
            path: project.path,
            projects: [project.path: project],
            dependencies: [
                appkGraphDependency: [
                    staticFrameworkGraphDependency,
                ],
                staticFrameworkGraphDependency: [
                    sdkGraphDependency,
                ],
            ],
            dependencyConditions: [
                GraphEdge(from: appkGraphDependency, to: staticFrameworkGraphDependency): try XCTUnwrap(.test([.ios])),
            ]
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let result = subject.combinedCondition(to: sdkGraphDependency, from: appkGraphDependency)

        // Then
        XCTAssertEqual(result, .condition(.when([.ios])))
    }

    /// Given A -> B -> C, if A -> B has a filter of [.ios], and B -> C has a filter of `[.macos]`, A->C should return `nil` for
    /// platform filters
    func test_platformFilters_transitiveDependencyHasNilPlatformFilters_whenDependencyHasDisjointFilters() throws {
        // Given
        let app = Target.test(name: "App", destinations: [.mac], product: .app)
        let staticFramework = Target.test(
            name: "StaticFramework",
            destinations: [.iPad, .iPhone, .mac],
            product: .staticLibrary
        )

        let project = Project.test(targets: [app, staticFramework])

        let appkGraphDependency: GraphDependency = .target(name: app.name, path: project.path)
        let staticFrameworkGraphDependency: GraphDependency = .target(name: staticFramework.name, path: project.path)
        let sdkGraphDependency: GraphDependency = .testSDK(name: "CoreTelephony.framework")

        let graph = Graph.test(
            path: project.path,
            projects: [project.path: project],
            dependencies: [
                appkGraphDependency: [
                    staticFrameworkGraphDependency,
                ],
                staticFrameworkGraphDependency: [
                    sdkGraphDependency,
                ],
            ],
            dependencyConditions: [
                GraphEdge(from: appkGraphDependency, to: staticFrameworkGraphDependency): try XCTUnwrap(.test([.macos])),
                GraphEdge(from: staticFrameworkGraphDependency, to: sdkGraphDependency): try XCTUnwrap(.test([.ios])),
            ]
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let result = subject.combinedCondition(to: sdkGraphDependency, from: appkGraphDependency)

        // Then
        XCTAssertEqual(result, .incompatible)
    }

    func test_platformFilters_transitivePlatformFilter() throws {
        // Given
        let app = Target.test(name: "App", destinations: [.iPad, .iPhone, .mac], product: .app)
        let staticFramework = Target.test(
            name: "StaticFramework",
            destinations: [.iPad, .iPhone, .mac],
            product: .staticLibrary
        )

        let project = Project.test(targets: [app, staticFramework])

        let appkGraphDependency: GraphDependency = .target(name: app.name, path: project.path)
        let staticFrameworkGraphDependency: GraphDependency = .target(name: staticFramework.name, path: project.path)
        let sdkGraphDependency: GraphDependency = .testSDK(name: "CoreTelephony.framework")

        let graph = Graph.test(
            path: project.path,
            projects: [project.path: project],
            dependencies: [
                appkGraphDependency: [
                    staticFrameworkGraphDependency,
                ],
                staticFrameworkGraphDependency: [
                    sdkGraphDependency,
                ],
            ],
            dependencyConditions: [
                GraphEdge(from: staticFrameworkGraphDependency, to: sdkGraphDependency): try XCTUnwrap(.test([.ios])),
            ]
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let result = subject.combinedCondition(to: sdkGraphDependency, from: appkGraphDependency)

        // Then
        XCTAssertEqual(result, .condition(.when([.ios])))
    }

    func test_platformFilters_transitivePlatformFilter_siblingDependenciesDontImpactEachOther() throws {
        // Given
        let app = Target.test(name: "App", destinations: [.iPad, .iPhone, .mac], product: .app)
        let staticFrameworkA = Target.test(
            name: "StaticFrameworkA",
            destinations: [.iPad, .iPhone, .mac],
            product: .staticLibrary
        )

        let staticFrameworkB = Target.test(
            name: "StaticFrameworkB",
            destinations: [.iPad, .iPhone, .mac],
            product: .staticLibrary
        )

        let staticFrameworkC = Target.test(
            name: "StaticFrameworkC",
            destinations: [.iPad, .iPhone, .mac],
            product: .staticLibrary
        )

        let project = Project.test(targets: [app, staticFrameworkA, staticFrameworkB, staticFrameworkC])

        let appkGraphDependency: GraphDependency = .target(name: app.name, path: project.path)
        let staticFrameworkAGraphDependency: GraphDependency = .target(name: staticFrameworkA.name, path: project.path)
        let staticFrameworkBGraphDependency: GraphDependency = .target(name: staticFrameworkB.name, path: project.path)
        let staticFrameworkCGraphDependency: GraphDependency = .target(name: staticFrameworkC.name, path: project.path)
        let sdkGraphDependency: GraphDependency = .testSDK(name: "CoreTelephony.framework")

        let graph = Graph.test(
            path: project.path,
            projects: [project.path: project],
            dependencies: [
                appkGraphDependency: [
                    staticFrameworkAGraphDependency,
                    staticFrameworkBGraphDependency,
                ],
                staticFrameworkAGraphDependency: [
                    sdkGraphDependency,
                ],
                staticFrameworkBGraphDependency: [
                    staticFrameworkCGraphDependency,
                ],
            ],
            dependencyConditions: [
                GraphEdge(from: staticFrameworkAGraphDependency, to: sdkGraphDependency): try XCTUnwrap(.test([.ios])),
            ]
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let appToStaticFilters = subject.combinedCondition(
            to: staticFrameworkCGraphDependency,
            from: appkGraphDependency
        )

        let appToSDKFilters = subject.combinedCondition(
            to: sdkGraphDependency,
            from: appkGraphDependency
        )

        // Then
        XCTAssertEqual(appToStaticFilters, .condition(nil))
        XCTAssertEqual(appToSDKFilters, .condition(.when([.ios])))
    }

    func test_platformFilters_transitivePlatformFilter_noFiltersHaveHigherPrecedence() throws {
        // Given
        let app = Target.test(name: "App", destinations: [.iPad, .iPhone, .mac], product: .app)
        let staticFrameworkA = Target.test(
            name: "StaticFrameworkA",
            destinations: [.iPad, .iPhone, .mac],
            product: .staticLibrary
        )

        let staticFrameworkB = Target.test(
            name: "StaticFrameworkB",
            destinations: [.mac],
            product: .staticLibrary
        )

        let staticFrameworkC = Target.test(
            name: "StaticFrameworkC",
            destinations: [.iPad, .iPhone, .mac],
            product: .staticLibrary
        )

        let project = Project.test(targets: [
            app,
            staticFrameworkA,
            staticFrameworkB,
            staticFrameworkC,
        ])

        let appkGraphDependency: GraphDependency = .target(name: app.name, path: project.path)
        let staticFrameworkAGraphDependency: GraphDependency = .target(name: staticFrameworkA.name, path: project.path)
        let staticFrameworkBGraphDependency: GraphDependency = .target(name: staticFrameworkB.name, path: project.path)
        let staticFrameworkCGraphDependency: GraphDependency = .target(name: staticFrameworkC.name, path: project.path)

        let graph = Graph.test(
            path: project.path,
            projects: [project.path: project],
            dependencies: [
                appkGraphDependency: [
                    staticFrameworkAGraphDependency,
                    staticFrameworkBGraphDependency,
                ],
                staticFrameworkAGraphDependency: [
                    staticFrameworkCGraphDependency,
                ],
                staticFrameworkBGraphDependency: [
                    staticFrameworkCGraphDependency,
                ],
            ],
            dependencyConditions: [
                GraphEdge(from: appkGraphDependency, to: staticFrameworkBGraphDependency): try XCTUnwrap(.test([.macos])),
            ]
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let result = subject.combinedCondition(to: staticFrameworkCGraphDependency, from: appkGraphDependency)

        // Then
        XCTAssertEqual(result, .condition(nil))
    }

    func test_directSwiftMacroExecutables_when_targetHasDirectMacroDependencies() {
        // Given
        let framework = Target.test(name: "StaticFramework", destinations: [.iPhone], product: .staticFramework)
        let macro = Target.test(name: "Macro", destinations: [.mac], product: .macro)
        let project = Project.test(targets: [framework, macro])
        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(name: framework.name, path: project.path): Set([.target(name: macro.name, path: project.path)]),
        ]

        // Given: Value Graph
        let graph = Graph.test(
            path: project.path,
            projects: [project.path: project],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = subject.directSwiftMacroExecutables(path: project.path, name: framework.name)

        // Then
        XCTAssertEqual(got.sorted(), [
            .product(target: macro.name, productName: macro.productNameWithExtension, condition: .when([.macos])),
        ])
    }

    func test_directSwiftMacroExecutables_returns_nothing_when_targetDoesntHaveDirectMacroDependencies() {
        // Given
        let framework = Target.test(name: "StaticFramework", destinations: [.iPhone], product: .staticFramework)
        let project = Project.test(targets: [framework])
        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(name: framework.name, path: project.path): Set([]),
        ]

        // Given: Value Graph
        let graph = Graph.test(
            path: project.path,
            projects: [project.path: project],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = subject.directSwiftMacroExecutables(path: project.path, name: framework.name)

        // Then
        XCTAssertEqual(got.sorted(), [])
    }

    func test_directSwiftMacroTargets_when_targetHasADirectMacroStaticFrameworkDependency() {
        // Given
        let app = Target.test(name: "App", destinations: [.iPhone], product: .app)
        let staticFrameworkMacro = Target.test(name: "StaticFrameworkMacro", destinations: [.iPhone], product: .staticFramework)
        let dynamicFrameworkMacro = Target.test(name: "DynamicFrameworkMacro", destinations: [.iPhone], product: .framework)
        let staticLibraryMacro = Target.test(name: "StaticLibraryMacro", destinations: [.iPhone], product: .staticLibrary)
        let dynamicLibraryMacro = Target.test(name: "DynamicLibraryMacro", destinations: [.iPhone], product: .dynamicLibrary)

        let macro = Target.test(name: "Macro", destinations: [.mac], product: .macro)
        let project = Project.test(targets: [
            app,
            staticFrameworkMacro,
            dynamicFrameworkMacro,
            staticLibraryMacro,
            dynamicLibraryMacro,
            macro,
        ])
        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(name: app.name, path: project.path): Set([
                .target(name: staticFrameworkMacro.name, path: project.path),
                .target(name: dynamicFrameworkMacro.name, path: project.path),
                .target(name: staticLibraryMacro.name, path: project.path),
                .target(name: dynamicLibraryMacro.name, path: project.path),
            ]),
            .target(name: staticFrameworkMacro.name, path: project.path): Set([.target(name: macro.name, path: project.path)]),
            .target(name: dynamicFrameworkMacro.name, path: project.path): Set([.target(name: macro.name, path: project.path)]),
            .target(name: staticLibraryMacro.name, path: project.path): Set([.target(name: macro.name, path: project.path)]),
            .target(name: dynamicLibraryMacro.name, path: project.path): Set([.target(name: macro.name, path: project.path)]),
        ]

        // Given: Value Graph
        let graph = Graph.test(
            path: project.path,
            projects: [project.path: project],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = subject.directSwiftMacroTargets(path: project.path, name: app.name)

        // Then
        XCTAssertEqual(got.sorted(), [
            GraphTargetReference(
                target: GraphTarget(path: project.path, target: dynamicFrameworkMacro, project: project),
                condition: nil
            ),
            GraphTargetReference(
                target: GraphTarget(path: project.path, target: dynamicLibraryMacro, project: project),
                condition: nil
            ),
            GraphTargetReference(
                target: GraphTarget(path: project.path, target: staticFrameworkMacro, project: project),
                condition: nil
            ),
            GraphTargetReference(
                target: GraphTarget(path: project.path, target: staticLibraryMacro, project: project),
                condition: nil
            ),
        ])
    }

    func test_directSwiftMacroTargets_doesntReturnATarget_when_theItDoesntDependOnAMacroExecutable(
    ) {
        // Given
        let app = Target.test(name: "App", destinations: [.iPhone], product: .app)
        let macroFramework = Target.test(name: "StaticFramework", destinations: [.iPhone], product: .staticFramework)
        let project = Project.test(targets: [app, macroFramework])
        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(name: app.name, path: project.path): Set([.target(name: macroFramework.name, path: project.path)]),
            .target(name: macroFramework.name, path: project.path): Set([]),
        ]

        // Given: Value Graph
        let graph = Graph.test(
            path: project.path,
            projects: [project.path: project],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = subject.directSwiftMacroTargets(path: project.path, name: app.name)

        // Then
        XCTAssertEqual(got.sorted(), [])
    }

    func test_allSwiftMacroTargets_returnsTransitiveSwiftMacros() {
        // Given
        let app = Target.test(name: "App", destinations: [.iPhone], product: .app)
        let directMacroFramework = Target.test(name: "DirectMacroFramework", destinations: [.iPhone], product: .staticFramework)
        let directMacro = Target.test(name: "DirectMacro", destinations: [.mac], product: .macro)
        let transitiveMacroLibrary = Target.test(
            name: "TransitiveMacroLibrary",
            destinations: [.iPhone],
            product: .staticLibrary
        )
        let transitiveMacro = Target.test(name: "TransitiveMacro", destinations: [.mac], product: .macro)

        let project = Project.test(targets: [app, directMacroFramework, directMacro, transitiveMacroLibrary, transitiveMacro])
        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(name: app.name, path: project.path): Set([.target(name: directMacroFramework.name, path: project.path)]),
            .target(name: directMacroFramework.name, path: project.path): Set([
                .target(name: directMacro.name, path: project.path),
                .target(name: transitiveMacroLibrary.name, path: project.path),
            ]),
            .target(name: transitiveMacroLibrary.name, path: project.path): Set([.target(
                name: transitiveMacro.name,
                path: project.path
            )]),
        ]

        // Given: Value Graph
        let graph = Graph.test(
            path: project.path,
            projects: [project.path: project],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = subject.allSwiftMacroTargets(path: project.path, name: app.name)
        let gotDirectMacroFramework = subject.allSwiftMacroTargets(path: project.path, name: directMacroFramework.name)

        // Then
        XCTAssertEqual(got.sorted(), [
            GraphTarget(path: project.path, target: directMacroFramework, project: project),
            GraphTarget(path: project.path, target: transitiveMacroLibrary, project: project),
        ])
        XCTAssertEqual(gotDirectMacroFramework.sorted(), [
            GraphTarget(path: project.path, target: directMacroFramework, project: project),
            GraphTarget(path: project.path, target: transitiveMacroLibrary, project: project),
        ])
    }

    func test_directTargetDependenciesWithConditions() throws {
        // Given
        let app = Target.test(name: "App", destinations: [.iPhone], product: .app)
        let framework = Target.test(name: "Framework", destinations: [.iPhone], product: .framework)
        let project = Project.test(targets: [app, framework])
        let appDependency = GraphDependency.target(name: app.name, path: project.path)
        let frameworkDependency = GraphDependency.target(name: framework.name, path: project.path)
        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            appDependency: Set([frameworkDependency]),
            frameworkDependency: Set([]),
        ]
        let platformCondition = try XCTUnwrap(PlatformCondition.test([.ios]))

        // Given: Value Graph
        let graph = Graph.test(
            path: project.path,
            projects: [project.path: project],
            dependencies: dependencies,
            dependencyConditions: [
                GraphEdge(from: appDependency, to: frameworkDependency): platformCondition,
            ]
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = subject.directTargetDependencies(path: project.path, name: app.name)

        // Then
        XCTAssertEqual(got.count, 1)
        let result = try XCTUnwrap(got.first)
        XCTAssertEqual(result.graphTarget, GraphTarget(path: project.path, target: framework, project: project))
        XCTAssertEqual(result.condition, platformCondition)
    }

    /// https://github.com/tuist/tuist/issues/5746
    func test_transitiveTargetDependenciesWhenIntermediateDependenciesHaveConditions() throws {
        // Given
        let app = Target.test(name: "App", destinations: [.iPhone, .mac], product: .app)
        let frameworkA = Target.test(name: "FrameworkA", destinations: [.iPhone, .mac], product: .framework)
        let frameworkB = Target.test(name: "FrameworkB", destinations: [.iPhone], product: .framework)
        let frameworkC = Target.test(name: "FrameworkC", destinations: [.iPhone, .mac], product: .framework)
        let frameworkD = Target.test(name: "FrameworkD", destinations: [.iPhone, .mac], product: .framework)

        let project = Project.test(targets: [app, frameworkA, frameworkB, frameworkC, frameworkD])
        let appDependency = GraphDependency.target(name: app.name, path: project.path)
        let frameworkADependency = GraphDependency.target(name: frameworkA.name, path: project.path)
        let frameworkBDependency = GraphDependency.target(name: frameworkB.name, path: project.path)
        let frameworkCDependency = GraphDependency.target(name: frameworkC.name, path: project.path)
        let frameworkDDependency = GraphDependency.target(name: frameworkD.name, path: project.path)

        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            appDependency: Set([
                frameworkADependency,
                frameworkBDependency,
            ]),
            frameworkADependency: Set([frameworkCDependency]),
            frameworkBDependency: Set([frameworkCDependency]),
            frameworkCDependency: Set([frameworkDDependency]),
        ]
        let platformCondition = try XCTUnwrap(PlatformCondition.test([.ios]))

        // Given: Value Graph
        let graph = Graph.test(
            path: project.path,
            projects: [project.path: project],
            dependencies: dependencies,
            dependencyConditions: [
                GraphEdge(from: frameworkBDependency, to: frameworkCDependency): platformCondition,
            ]
        )

        for _ in 0 ..< 50 {
            let subject = GraphTraverser(graph: graph)

            // When
            let appToFrameworkC = subject.combinedCondition(
                to: frameworkCDependency,
                from: appDependency
            )

            let appToFrameworkD = subject.combinedCondition(
                to: frameworkDDependency,
                from: appDependency
            )

            // Then
            XCTAssertEqual(appToFrameworkC, .condition(nil))
            XCTAssertEqual(appToFrameworkD, .condition(nil))
        }
    }

    func test_orphanExternalDependencies() throws {
        // Given
        let app = Target.test(name: "App", destinations: [.iPhone], product: .app)
        let project = Project.test(path: try! AbsolutePath(validating: "/App"), targets: [app])
        let appDependency = GraphDependency.target(name: app.name, path: project.path)
        let directPackageProduct = Target.test(name: "DirectPackage", destinations: [.iPhone], product: .app)
        let transitivePackageProduct = Target.test(name: "TransitivePackage", destinations: [.iPhone], product: .app)
        let packageDevProduct = Target.test(name: "DevPackage", destinations: [.iPhone], product: .app)
        let packageProject = Project.test(
            path: try! AbsolutePath(validating: "/Package"),
            name: "Package",
            targets: [directPackageProduct, transitivePackageProduct, packageDevProduct],
            type: .external(hash: nil)
        )
        let directPackageProductDependency = GraphDependency.target(name: directPackageProduct.name, path: packageProject.path)
        let transitivePackageProductDependency = GraphDependency.target(
            name: transitivePackageProduct.name,
            path: packageProject.path
        )

        let graph = Graph.test(
            path: project.path,
            projects: [project.path: project, packageProject.path: packageProject],
            dependencies: [
                appDependency: Set([directPackageProductDependency]),
                directPackageProductDependency: Set([transitivePackageProductDependency]),
            ]
        )

        // When
        let got = GraphTraverser(graph: graph).allOrphanExternalTargets()

        // Then
        XCTAssertEqual(got, Set([GraphTarget(path: packageProject.path, target: packageDevProduct, project: packageProject)]))
    }

    func test_orphanExternalDependencies_when_a_dependency_condition_platforms_are_not_used_downstream() throws {
        // Given
        let app = Target.test(name: "App", destinations: [.iPhone], product: .app)
        let project = Project.test(path: try! AbsolutePath(validating: "/App"), targets: [app])
        let appDependency = GraphDependency.target(name: app.name, path: project.path)
        let directPackageProduct = Target.test(
            name: "DirectPackage",
            destinations: [.iPhone],
            product: .app
        )
        let packageProject = Project.test(
            path: try! AbsolutePath(validating: "/Package"),
            name: "Package",
            targets: [directPackageProduct],
            type: .external(hash: nil)
        )
        let directPackageProductDependency = GraphDependency.target(
            name: directPackageProduct.name,
            path: packageProject.path
        )

        let graph = Graph.test(
            path: project.path,
            projects: [project.path: project, packageProject.path: packageProject],
            dependencies: [
                appDependency: Set([directPackageProductDependency]),
            ],
            dependencyConditions: [
                GraphEdge(
                    from: appDependency,
                    to: directPackageProductDependency
                ): try XCTUnwrap(.when([.macos])),
            ]
        )

        // When
        let got = GraphTraverser(graph: graph).allOrphanExternalTargets()

        // Then
        XCTAssertEqual(
            got,
            Set(
                [
                    GraphTarget(
                        path: packageProject.path,
                        target: directPackageProduct,
                        project: packageProject
                    ),
                ]
            )
        )
    }

    func test_targetsWithExternalDependencies() {
        // Given
        let app = Target.test(name: "App", destinations: [.iPhone], product: .app)
        let framework = Target.test(name: "Framework", destinations: [.iPhone], product: .framework)
        let project = Project.test(path: try! AbsolutePath(validating: "/App"), targets: [app, framework])
        let appDependency = GraphDependency.target(name: app.name, path: project.path)
        let frameworkDependency = GraphDependency.target(name: framework.name, path: project.path)

        let directPackageProduct = Target.test(name: "DirectPackage", destinations: [.iPhone], product: .app)
        let packageProject = Project.test(
            path: try! AbsolutePath(validating: "/Package"),
            name: "Package",
            targets: [directPackageProduct],
            type: .external(hash: nil)
        )
        let directPackageProductDependency = GraphDependency.target(name: directPackageProduct.name, path: packageProject.path)

        let graph = Graph.test(
            path: project.path,
            projects: [project.path: project, packageProject.path: packageProject],
            dependencies: [
                appDependency: Set([frameworkDependency]),
                frameworkDependency: Set([directPackageProductDependency]),
            ]
        )

        // When
        let got = GraphTraverser(graph: graph).targetsWithExternalDependencies()

        // Then
        XCTAssertEqual(got, Set([GraphTarget(path: project.path, target: framework, project: project)]))
    }

    func test_allExternalTargets() {
        // Given
        let app = Target.test(name: "App", destinations: [.iPhone], product: .app)
        let framework = Target.test(name: "Framework", destinations: [.iPhone], product: .framework)
        let project = Project.test(path: try! AbsolutePath(validating: "/App"), targets: [app, framework])
        let appDependency = GraphDependency.target(name: app.name, path: project.path)
        let frameworkDependency = GraphDependency.target(name: framework.name, path: project.path)

        let directPackageProduct = Target.test(name: "DirectPackage", destinations: [.iPhone], product: .app)
        let packageProject = Project.test(
            path: try! AbsolutePath(validating: "/Package"),
            name: "Package",
            targets: [directPackageProduct],
            type: .external(hash: nil)
        )
        let directPackageProductDependency = GraphDependency.target(name: directPackageProduct.name, path: packageProject.path)

        let graph = Graph.test(
            path: project.path,
            projects: [project.path: project, packageProject.path: packageProject],
            dependencies: [
                appDependency: Set([frameworkDependency]),
                frameworkDependency: Set([directPackageProductDependency]),
            ]
        )

        // When
        let got = GraphTraverser(graph: graph).allExternalTargets()

        // Then
        XCTAssertEqual(got, Set([GraphTarget(path: packageProject.path, target: directPackageProduct, project: packageProject)]))
    }

    func test_externalTargetSupportedPlatforms_when_external_dependency_without_platform_filter() async throws {
        // Given
        let directory = try temporaryPath()
        let packagesDirectory = directory.appending(component: "Dependencies")

        let appTarget = Target.test(name: "App", destinations: [.iPad, .iPhone])
        let externalPackage = Target.test(
            name: "Package",
            destinations: [.iPad, .iPhone, .appleWatch, .appleTv, .mac],
            product: .framework
        )
        let externalPackageTargetB = Target.test(
            name: "PackageB",
            destinations: [.iPad, .iPhone, .appleWatch, .appleTv, .mac],
            product: .framework
        )

        let project = Project.test(path: directory, targets: [appTarget])
        let externalProject = Project.test(
            path: packagesDirectory,
            targets: [externalPackage, externalPackageTargetB],
            type: .external(hash: nil)
        )

        let appTargetDependency = GraphDependency.target(name: appTarget.name, path: project.path)
        let externalPackageDependency = GraphDependency.target(name: externalPackage.name, path: externalProject.path)
        let externalPackageBDependency = GraphDependency.target(name: externalPackageTargetB.name, path: externalProject.path)

        let graph = Graph.test(
            projects: [
                directory: project,
                packagesDirectory: externalProject,
            ],
            dependencies: [
                appTargetDependency: Set([externalPackageDependency]),
                externalPackageDependency: Set([externalPackageBDependency]),
            ],
            dependencyConditions: [
                GraphEdge(from: externalPackageDependency, to: externalPackageBDependency): .when([.ios, .macos])!,
            ]
        )

        // When
        let got = GraphTraverser(graph: graph).externalTargetSupportedPlatforms()

        // Then
        XCTAssertNil(got[GraphTarget(path: project.path, target: appTarget, project: project)])
        XCTAssertEqual(
            got[GraphTarget(path: externalProject.path, target: externalPackage, project: externalProject)],
            Set([.iOS])
        )
        XCTAssertEqual(
            got[GraphTarget(path: externalProject.path, target: externalPackageTargetB, project: externalProject)],
            Set([.iOS])
        )
    }

    func test_test_externalTargetSupportedPlatforms_when_external_transitive_dependency_without_platform_filter() async throws {
        // Given
        let directory = try temporaryPath()
        let packagesDirectory = directory.appending(component: "Dependencies")

        let appTarget = Target.test(name: "App", destinations: [.iPad, .iPhone])
        let directExternalPackage = Target.test(
            name: "Direct",
            destinations: [.iPad, .iPhone],
            product: .framework
        )
        let transitiveExternalPackage = Target.test(
            name: "Transitive",
            destinations: [.iPad, .iPhone, .appleWatch, .appleTv, .mac, .macWithiPadDesign, .macCatalyst],
            product: .framework
        )

        let project = Project.test(path: directory, targets: [appTarget])
        let externalProject = Project.test(
            path: packagesDirectory,
            targets: [directExternalPackage, transitiveExternalPackage],
            type: .external(hash: nil)
        )

        let appTargetDependency = GraphDependency.target(name: appTarget.name, path: project.path)
        let directExternalPackageDependency = GraphDependency.target(name: directExternalPackage.name, path: externalProject.path)
        let transitiveExternalPackageDependency = GraphDependency.target(
            name: transitiveExternalPackage.name,
            path: externalProject.path
        )

        let graph = Graph.test(
            projects: [
                directory: project,
                packagesDirectory: externalProject,
            ],
            dependencies: [
                appTargetDependency: Set([directExternalPackageDependency]),
                directExternalPackageDependency: Set([transitiveExternalPackageDependency]),
            ]
        )

        // When
        let got = GraphTraverser(graph: graph).externalTargetSupportedPlatforms()

        // Then
        XCTAssertNil(got[GraphTarget(path: project.path, target: appTarget, project: project)])
        XCTAssertEqual(
            got[GraphTarget(path: externalProject.path, target: directExternalPackage, project: externalProject)],
            Set([.iOS])
        )
        XCTAssertEqual(
            got[GraphTarget(path: externalProject.path, target: transitiveExternalPackage, project: externalProject)],
            Set([.iOS])
        )
    }

    func test_externalTargetSupportedPlatforms_when_external_macro_dependency() async throws {
        // Given
        let directory = try temporaryPath()
        let packagesDirectory = directory.appending(component: "Dependencies")

        let appTarget = Target.test(name: "App", destinations: [.iPad, .iPhone])
        let externalMacroFramework = Target.test(
            name: "MacroFramework",
            destinations: [.iPad, .iPhone],
            product: .staticFramework
        )
        let externalMacroExecutable = Target.test(name: "MacroExcutable", destinations: [.mac], product: .macro)

        let project = Project.test(path: directory, targets: [appTarget])
        let externalProject = Project.test(
            path: packagesDirectory,
            targets: [externalMacroFramework, externalMacroExecutable],
            type: .external(hash: nil)
        )

        let appTargetDependency = GraphDependency.target(name: appTarget.name, path: project.path)
        let externalMacroFrameworkDependency = GraphDependency.target(
            name: externalMacroFramework.name,
            path: externalProject.path
        )
        let externalMacroExecutableDependency = GraphDependency.target(
            name: externalMacroExecutable.name,
            path: externalProject.path
        )

        let graph = Graph.test(
            projects: [
                directory: project,
                packagesDirectory: externalProject,
            ],
            dependencies: [
                appTargetDependency: Set([externalMacroFrameworkDependency]),
                externalMacroFrameworkDependency: Set([externalMacroExecutableDependency]),
            ]
        )

        // When
        let got = GraphTraverser(graph: graph).externalTargetSupportedPlatforms()

        // Then
        XCTAssertNil(got[GraphTarget(path: project.path, target: appTarget, project: project)])
        XCTAssertEqual(
            got[GraphTarget(path: externalProject.path, target: externalMacroFramework, project: externalProject)],
            Set([.iOS])
        )
        XCTAssertEqual(
            got[GraphTarget(path: externalProject.path, target: externalMacroExecutable, project: externalProject)],
            Set([.macOS])
        )
    }

    // MARK: - externalTargetSupportedDestinations

    func test_externalTargetSupportedDestinations_filters_catalyst_when_app_does_not_support_it() async throws {
        // Given
        let directory = try temporaryPath()
        let packagesDirectory = directory.appending(component: "Dependencies")

        let appTarget = Target.test(name: "App", destinations: [.iPad, .iPhone])
        let externalPackage = Target.test(
            name: "Package",
            destinations: [.iPad, .iPhone, .macCatalyst],
            product: .framework
        )

        let project = Project.test(path: directory, targets: [appTarget])
        let externalProject = Project.test(
            path: packagesDirectory,
            targets: [externalPackage],
            type: .external(hash: nil)
        )

        let appTargetDependency = GraphDependency.target(name: appTarget.name, path: project.path)
        let externalPackageDependency = GraphDependency.target(name: externalPackage.name, path: externalProject.path)

        let graph = Graph.test(
            projects: [
                directory: project,
                packagesDirectory: externalProject,
            ],
            dependencies: [
                appTargetDependency: Set([externalPackageDependency]),
            ]
        )

        // When
        let got = GraphTraverser(graph: graph).externalTargetSupportedDestinations()

        // Then
        XCTAssertEqual(
            got[GraphTarget(path: externalProject.path, target: externalPackage, project: externalProject)],
            Set([.iPad, .iPhone])
        )
    }

    func test_externalTargetSupportedDestinations_includes_catalyst_when_app_supports_it() async throws {
        // Given
        let directory = try temporaryPath()
        let packagesDirectory = directory.appending(component: "Dependencies")

        let appTarget = Target.test(name: "App", destinations: [.iPad, .iPhone, .macCatalyst])
        let externalPackage = Target.test(
            name: "Package",
            destinations: [.iPad, .iPhone, .macCatalyst, .mac],
            product: .framework
        )

        let project = Project.test(path: directory, targets: [appTarget])
        let externalProject = Project.test(
            path: packagesDirectory,
            targets: [externalPackage],
            type: .external(hash: nil)
        )

        let appTargetDependency = GraphDependency.target(name: appTarget.name, path: project.path)
        let externalPackageDependency = GraphDependency.target(name: externalPackage.name, path: externalProject.path)

        let graph = Graph.test(
            projects: [
                directory: project,
                packagesDirectory: externalProject,
            ],
            dependencies: [
                appTargetDependency: Set([externalPackageDependency]),
            ]
        )

        // When
        let got = GraphTraverser(graph: graph).externalTargetSupportedDestinations()

        // Then
        XCTAssertEqual(
            got[GraphTarget(path: externalProject.path, target: externalPackage, project: externalProject)],
            Set([.iPad, .iPhone, .macCatalyst])
        )
    }

    func test_externalTargetSupportedDestinations_with_platform_condition() async throws {
        // Given
        let directory = try temporaryPath()
        let packagesDirectory = directory.appending(component: "Dependencies")

        let appTarget = Target.test(name: "App", destinations: [.iPad, .iPhone, .appleWatch, .appleTv, .mac])
        let externalPackage = Target.test(
            name: "Package",
            destinations: [.iPhone, .iPad, .appleWatch, .macCatalyst],
            product: .framework
        )

        let project = Project.test(path: directory, targets: [appTarget])
        let externalProject = Project.test(
            path: packagesDirectory,
            targets: [externalPackage],
            type: .external(hash: nil)
        )

        let appTargetDependency = GraphDependency.target(name: appTarget.name, path: project.path)
        let externalPackageDependency = GraphDependency.target(name: externalPackage.name, path: externalProject.path)

        // Only use the external target on iOS
        let dependencyCondition = try XCTUnwrap(PlatformCondition.when([.ios]))

        let graph = Graph.test(
            projects: [
                directory: project,
                packagesDirectory: externalProject,
            ],
            dependencies: [
                appTargetDependency: Set([externalPackageDependency]),
            ],
            dependencyConditions: [
                GraphEdge(from: appTargetDependency, to: externalPackageDependency): dependencyCondition,
            ]
        )

        // When
        let got = GraphTraverser(graph: graph).externalTargetSupportedDestinations()

        // Then
        // Platform condition is .ios, which maps to iPhone and iPad destinations (not macCatalyst which is .catalyst)
        XCTAssertEqual(
            got[GraphTarget(path: externalProject.path, target: externalPackage, project: externalProject)],
            Set([.iPad, .iPhone])
        )
    }

    func test_externalTargetSupportedDestinations_macro_gets_mac_destination() async throws {
        // Given
        let directory = try temporaryPath()
        let packagesDirectory = directory.appending(component: "Dependencies")

        let appTarget = Target.test(name: "App", destinations: [.iPad, .iPhone])
        let externalMacroFramework = Target.test(
            name: "MacroFramework",
            destinations: [.iPad, .iPhone],
            product: .staticFramework
        )
        let externalMacroExecutable = Target.test(name: "MacroExecutable", destinations: [.mac], product: .macro)

        let project = Project.test(path: directory, targets: [appTarget])
        let externalProject = Project.test(
            path: packagesDirectory,
            targets: [externalMacroFramework, externalMacroExecutable],
            type: .external(hash: nil)
        )

        let appTargetDependency = GraphDependency.target(name: appTarget.name, path: project.path)
        let externalMacroFrameworkDependency = GraphDependency.target(
            name: externalMacroFramework.name,
            path: externalProject.path
        )
        let externalMacroExecutableDependency = GraphDependency.target(
            name: externalMacroExecutable.name,
            path: externalProject.path
        )

        let graph = Graph.test(
            projects: [
                directory: project,
                packagesDirectory: externalProject,
            ],
            dependencies: [
                appTargetDependency: Set([externalMacroFrameworkDependency]),
                externalMacroFrameworkDependency: Set([externalMacroExecutableDependency]),
            ]
        )

        // When
        let got = GraphTraverser(graph: graph).externalTargetSupportedDestinations()

        // Then
        XCTAssertEqual(
            got[GraphTarget(path: externalProject.path, target: externalMacroFramework, project: externalProject)],
            Set([.iPad, .iPhone])
        )
        XCTAssertEqual(
            got[GraphTarget(path: externalProject.path, target: externalMacroExecutable, project: externalProject)],
            Set([.mac])
        )
    }

    func test_directTargetExternalDependencies() throws {
        // Given
        let directory = try temporaryPath()
        let packagesDirectory = directory.appending(component: "Dependencies")

        let appTarget = Target.test(name: "App", destinations: [.iPad, .iPhone])
        let externalFramework = Target.test(
            name: "Framework",
            destinations: [.iPad, .iPhone],
            product: .staticFramework
        )

        let project = Project.test(path: directory, targets: [appTarget])
        let externalProject = Project.test(
            path: packagesDirectory,
            targets: [externalFramework],
            type: .external(hash: nil)
        )

        let appTargetDependency = GraphDependency.target(name: appTarget.name, path: project.path)
        let externalFrameworkDependency = GraphDependency.target(
            name: externalFramework.name,
            path: externalProject.path
        )

        let graph = Graph.test(
            projects: [
                directory: project,
                packagesDirectory: externalProject,
            ],
            dependencies: [
                appTargetDependency: Set([externalFrameworkDependency]),
            ]
        )

        // When
        let got = GraphTraverser(graph: graph).directTargetExternalDependencies(path: project.path, name: appTarget.name)

        // Then
        XCTAssertEqual(got, Set([
            GraphTargetReference(target: GraphTarget(
                path: externalProject.path,
                target: externalFramework,
                project: externalProject
            )),
        ]))
    }

    func test_allPrecompiledSwiftMacroExecutables_includesAllXCFrameworkMacros_when_theyAreDirectOrTransitiveDependencies(
    ) throws {
        // Given
        let directory = try temporaryPath()
        let appTarget = Target.test(name: "App", destinations: [.appleWatch])
        let project = Project.test(path: directory, targets: [appTarget])
        let appTargetDependency = GraphDependency.target(name: appTarget.name, path: project.path)
        let precompiledMacroXCFramework = GraphDependency.testXCFramework()
        let macroPath = AbsolutePath.root.appending(components: ["macros", "macro.macro"])
        let precompiledMacroExecutable = GraphDependency.testMacro(path: macroPath)

        let graph = Graph.test(
            projects: [
                directory: project,
            ],
            dependencies: [
                appTargetDependency: Set([precompiledMacroXCFramework]),
                precompiledMacroXCFramework: Set([precompiledMacroExecutable]),
            ]
        )

        // When
        let got = GraphTraverser(graph: graph).allPrecompiledSwiftMacroExecutables(
            path: project.path,
            name: appTarget.name
        )

        XCTAssertEqual(got.sorted(), [
            "\(macroPath.pathString)#\(macroPath.basename.replacingOccurrences(of: ".macro", with: ""))",
        ])
    }

    func test_allPrecompiledSwiftMacroExecutables_excludesSourceMacroTargets(
    ) throws {
        // Given
        let directory = try temporaryPath()
        let appTarget = Target.test(name: "App", destinations: [.appleWatch])
        let directMacroStaticFrameworkTarget = Target.test(
            name: "DirectMacroStaticFramework",
            destinations: [.appleWatch],
            product: .staticFramework
        )
        let directMacroMacroTarget = Target.test(name: "DirectMacro", destinations: [.appleWatch], product: .macro)
        let transitiveMacroStaticFrameworkTarget = Target.test(
            name: "TransitiveMacroStaticFramework",
            destinations: [.appleWatch],
            product: .staticFramework
        )
        let transitiveMacroMacroTarget = Target.test(name: "TransitiveMacro", destinations: [.appleWatch], product: .macro)

        let project = Project.test(
            path: directory,
            targets: [
                appTarget,
                directMacroStaticFrameworkTarget,
                directMacroMacroTarget,
                transitiveMacroMacroTarget,
                transitiveMacroStaticFrameworkTarget,
            ]
        )
        let appTargetDependency = GraphDependency.target(name: appTarget.name, path: project.path)
        let directMacroStaticFrameworkTargetDependency = GraphDependency.target(
            name: directMacroStaticFrameworkTarget.name,
            path: project.path
        )
        let directMacroMacroTargetDependency = GraphDependency.target(name: directMacroMacroTarget.name, path: project.path)
        let transitiveMacroStaticFrameworkTargetDependency = GraphDependency.target(
            name: transitiveMacroStaticFrameworkTarget.name,
            path: project.path
        )
        let transitiveMacroMacroTargetDependency = GraphDependency.target(
            name: transitiveMacroMacroTarget.name,
            path: project.path
        )

        let graph = Graph.test(
            projects: [
                directory: project,
            ],
            dependencies: [
                appTargetDependency: Set([directMacroStaticFrameworkTargetDependency]),
                directMacroStaticFrameworkTargetDependency: Set([
                    directMacroMacroTargetDependency,
                    transitiveMacroStaticFrameworkTargetDependency,
                ]),
                transitiveMacroStaticFrameworkTargetDependency: Set([transitiveMacroMacroTargetDependency]),
            ]
        )

        // When
        let got = GraphTraverser(graph: graph).allPrecompiledSwiftMacroExecutables(
            path: project.path,
            name: appTarget.name
        )

        XCTAssertEqual(got, [])
    }

    func test_allPrecompiledSwiftMacroExecutables_when_staticMacroFrameworkDependsOnPrecompiledMacroExecutable(
    ) throws {
        // Given
        let directory = try temporaryPath()
        let appTarget = Target.test(name: "App", destinations: [.appleWatch])
        let directMacroStaticFrameworkTarget = Target.test(
            name: "DirectMacroStaticFramework",
            destinations: [.appleWatch],
            product: .staticFramework
        )
        let precompiledMacroPath: AbsolutePath = .root.appending(component: "macro.macro")
        let directMacroMacroPrecompiledExecutable = GraphDependency.macro(path: precompiledMacroPath)

        let project = Project.test(path: directory, targets: [appTarget, directMacroStaticFrameworkTarget])
        let appTargetDependency = GraphDependency.target(name: appTarget.name, path: project.path)
        let directMacroStaticFrameworkTargetDependency = GraphDependency.target(
            name: directMacroStaticFrameworkTarget.name,
            path: project.path
        )

        let graph = Graph.test(
            projects: [
                directory: project,
            ],
            dependencies: [
                appTargetDependency: Set([directMacroStaticFrameworkTargetDependency]),
                directMacroStaticFrameworkTargetDependency: Set([
                    directMacroMacroPrecompiledExecutable,
                ]),
            ]
        )

        // When
        let got = GraphTraverser(graph: graph).allPrecompiledSwiftMacroExecutables(
            path: project.path,
            name: appTarget.name
        )

        // Then
        XCTAssertEqual(got.sorted(), [
            "\(precompiledMacroPath.pathString)#\(precompiledMacroPath.basename.replacingOccurrences(of: ".macro", with: ""))",
        ])
    }

    func test_staticObjcXCFrameworksLinkedByDynamicXCFrameworkDependencies_when_appDependensOnPrecompiledDynamicXCFrameworkWithStaticObjcXCFrameworkDependency(
    ) async throws {
        // App ---(depends on)---> Dynamic XCFramework ----> Static Objective-C XCFramework (A)

        // Given
        let target = Target.test(name: "Main")
        let project = Project.test(targets: [target])
        let staticFrameworkAPath = try temporaryPath()
            .appending(component: "StaticFrameworkA.xcframework")

        // Given: Value Graph
        let dependencyDynamicXCFramework = GraphDependency.testXCFramework(
            path: "/test/DynamicFramework.xcframework",
            linking: .dynamic
        )
        let dependencyStaticXCFrameworkA = GraphDependency.testXCFramework(
            path: staticFrameworkAPath,
            linking: .static,
            moduleMaps: [
                staticFrameworkAPath.appending(component: "StaticFrameworkB.modulemap"),
            ]
        )

        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(name: target.name, path: project.path): Set(arrayLiteral: dependencyDynamicXCFramework),
            dependencyDynamicXCFramework: Set(arrayLiteral: dependencyStaticXCFrameworkA),
        ]
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = subject.staticObjcXCFrameworksLinkedByDynamicXCFrameworkDependencies(path: project.path, name: target.name)
            .sorted()

        // Then
        XCTAssertBetterEqual(got, [
            .testXCFramework(
                path: staticFrameworkAPath,
                linking: .static,
                moduleMaps: [
                    staticFrameworkAPath.appending(component: "StaticFrameworkB.modulemap"),
                ]
            ),
        ])
    }

    func test_staticObjcXCFrameworksLinkedByDynamicXCFrameworkDependencies_when_appDependensOnPrecompiledDynamicXCFrameworkWithStaticSwiftXCFrameworkDependency(
    ) async throws {
        // App ---(depends on)---> Dynamic XCFramework ----> Static Swift XCFramework (A)

        // Given
        let target = Target.test(name: "Main")
        let project = Project.test(targets: [target])
        let staticFrameworkAPath = try temporaryPath()
            .appending(component: "StaticFrameworkA.xcframework")

        // Given: Value Graph
        let dependencyDynamicXCFramework = GraphDependency.testXCFramework(
            path: "/test/DynamicFramework.xcframework",
            linking: .dynamic
        )
        let dependencyStaticXCFrameworkA = GraphDependency.testXCFramework(
            path: staticFrameworkAPath,
            linking: .static
        )
        try await fileSystem.makeDirectory(at: staticFrameworkAPath)
        try await fileSystem.touch(
            staticFrameworkAPath.appending(component: "StaticFrameworkB.swiftmodule")
        )

        let dependencies: [GraphDependency: Set<GraphDependency>] = [
            .target(name: target.name, path: project.path): Set(arrayLiteral: dependencyDynamicXCFramework),
            dependencyDynamicXCFramework: Set(arrayLiteral: dependencyStaticXCFrameworkA),
        ]
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: dependencies
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let got = subject.staticObjcXCFrameworksLinkedByDynamicXCFrameworkDependencies(path: project.path, name: target.name)
            .sorted()

        // Then
        XCTAssertEmpty(got)
    }

    func test_testTargets_when_scheme_has_test_targets() {
        // Given
        let appTarget = Target.test(name: "App", product: .app)
        let appTests = Target.test(name: "AppTests", product: .unitTests)
        let otherTests = Target.test(name: "OtherTests", product: .unitTests)
        let project = Project.test(targets: [appTarget, appTests, otherTests])
        let scheme = Scheme.test(
            name: "AppTests",
            testAction: .test(
                targets: [.test(target: TargetReference(projectPath: project.path, name: "AppTests"))]
            )
        )
        let graph = Graph.test(
            workspace: .test(schemes: [scheme]),
            projects: [project.path: project]
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let result = subject.testTargets(for: "AppTests")

        // Then
        XCTAssertEqual(result.map(\.target.name), ["AppTests"])
    }

    func test_testTargets_when_scheme_not_found() {
        // Given
        let graph = Graph.test(projects: [:])
        let subject = GraphTraverser(graph: graph)

        // When
        let result = subject.testTargets(for: "NonExistent")

        // Then
        XCTAssertTrue(result.isEmpty)
    }

    func test_testTargets_when_scheme_has_no_test_action() {
        // Given
        let target = Target.test(name: "App", product: .app)
        let project = Project.test(targets: [target])
        let scheme = Scheme.test(name: "App", testAction: nil)
        let graph = Graph.test(
            workspace: .test(schemes: [scheme]),
            projects: [project.path: project]
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let result = subject.testTargets(for: "App")

        // Then
        XCTAssertTrue(result.isEmpty)
    }

    func test_testTargets_when_scheme_has_test_plans() throws {
        // Given
        let appTarget = Target.test(name: "App", product: .app)
        let appTests = Target.test(name: "AppTests", product: .unitTests)
        let otherTests = Target.test(name: "OtherTests", product: .unitTests)
        let project = Project.test(targets: [appTarget, appTests, otherTests])
        let testPlan = TestPlan(
            path: try AbsolutePath(validating: "/Plans/App.xctestplan"),
            testTargets: [
                .test(target: TargetReference(projectPath: project.path, name: "AppTests")),
            ],
            isDefault: true
        )
        let scheme = Scheme.test(
            name: "App",
            testAction: .test(
                targets: [],
                testPlans: [testPlan]
            )
        )
        let graph = Graph.test(
            workspace: .test(schemes: [scheme]),
            projects: [project.path: project]
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let result = subject.testTargets(for: "App")

        // Then
        XCTAssertEqual(result.map(\.target.name), ["AppTests"])
    }

    func test_testTargets_when_scheme_has_both_test_plans_and_targets() throws {
        // Given
        let appTarget = Target.test(name: "App", product: .app)
        let planTests = Target.test(name: "PlanTests", product: .unitTests)
        let inlineTests = Target.test(name: "InlineTests", product: .unitTests)
        let unrelatedTests = Target.test(name: "UnrelatedTests", product: .unitTests)
        let project = Project.test(targets: [appTarget, planTests, inlineTests, unrelatedTests])
        let testPlan = TestPlan(
            path: try AbsolutePath(validating: "/Plans/App.xctestplan"),
            testTargets: [
                .test(target: TargetReference(projectPath: project.path, name: "PlanTests")),
            ],
            isDefault: true
        )
        let scheme = Scheme.test(
            name: "App",
            testAction: .test(
                targets: [.test(target: TargetReference(projectPath: project.path, name: "InlineTests"))],
                testPlans: [testPlan]
            )
        )
        let graph = Graph.test(
            workspace: .test(schemes: [scheme]),
            projects: [project.path: project]
        )
        let subject = GraphTraverser(graph: graph)

        // When
        let result = subject.testTargets(for: "App")

        // Then
        XCTAssertEqual(Set(result.map(\.target.name)), Set(["PlanTests", "InlineTests"]))
    }

    func test_schemeRunnableTarget_when_no_executable_nor_build_targets() {
        // Given
        let scheme = Scheme.test(buildAction: .test(targets: []), runAction: .test(executable: nil))
        let graph = Graph.test(projects: [:])
        let subject = GraphTraverser(graph: graph)

        // When/Then
        XCTAssertNil(subject.schemeRunnableTarget(scheme: scheme))
    }

    func test_schemeRunnableTarget_when_executable_and_present_target() {
        // Given
        let target = Target.test(name: "App", product: .app)
        let project = Project.test(targets: [target])
        let targetReference = TargetReference(projectPath: project.path, name: "App")
        let scheme = Scheme.test(buildAction: .test(targets: []), runAction: .test(executable: targetReference))
        let graph = Graph.test(projects: [project.path: project])
        let subject = GraphTraverser(graph: graph)

        // When/Then
        XCTAssertEqual(subject.schemeRunnableTarget(scheme: scheme)?.target, target)
    }

    func test_schemeRunnableTarget_when_executable_and_absent_target() {
        // Given
        let project = Project.test(targets: [])
        let targetReference = TargetReference(projectPath: project.path, name: "App")
        let scheme = Scheme.test(buildAction: .test(targets: []), runAction: .test(executable: targetReference))
        let graph = Graph.test(projects: [project.path: project])
        let subject = GraphTraverser(graph: graph)

        // When/Then
        XCTAssertNil(subject.schemeRunnableTarget(scheme: scheme))
    }

    func test_schemeRunnableTarget_when_absent_executable_runnable_build_target_and_present_target() {
        // Given
        let target = Target.test(name: "App", product: .app)
        let project = Project.test(targets: [target])
        let targetReference = TargetReference(projectPath: project.path, name: "App")
        let scheme = Scheme.test(buildAction: .test(targets: [targetReference]), runAction: nil)
        let graph = Graph.test(projects: [project.path: project])
        let subject = GraphTraverser(graph: graph)

        // When/Then
        XCTAssertEqual(subject.schemeRunnableTarget(scheme: scheme)?.target, target)
    }

    func test_schemeRunnableTarget_when_absent_executable_runnable_build_target_and_absent_target() {
        // Given
        let project = Project.test(targets: [])
        let targetReference = TargetReference(projectPath: project.path, name: "App")
        let scheme = Scheme.test(buildAction: .test(targets: [targetReference]), runAction: nil)
        let graph = Graph.test(projects: [project.path: project])
        let subject = GraphTraverser(graph: graph)

        // When/Then
        XCTAssertNil(subject.schemeRunnableTarget(scheme: scheme))
    }

    // MARK: - Helpers

    private func sdkDependency(from dependency: GraphDependencyReference) -> SDKPathAndStatus? {
        switch dependency {
        case let .sdk(path, status, _, _):
            return SDKPathAndStatus(name: path.basename, status: status)
        default:
            return nil
        }
    }
}

private struct SDKPathAndStatus: Equatable {
    var name: String
    var status: LinkingStatus
}

@Suite(.coverageAttribution)
struct GraphTraverserStaticXCFrameworksReachableViaCachedTargetsTests {
    private let projectPath = try! AbsolutePath(validating: "/Project")
    private let renderer = GraphDependency.testXCFramework(
        path: try! AbsolutePath(validating: "/XRendererRustFramework.xcframework"),
        linking: .static,
        moduleMaps: [try! AbsolutePath(validating: "/XRendererRustFramework.xcframework/ios-arm64/Headers/module.modulemap")]
    )

    @Test func excludesStaticXCFrameworksTheTargetLinksItself() {
        // Given
        let graph = Graph.test(
            projects: [projectPath: .test(path: projectPath, targets: [.test(name: "XRendererKit")])],
            dependencies: [
                .target(name: "XRendererKit", path: projectPath): [renderer],
            ]
        )

        // When
        let got = GraphTraverser(graph: graph).staticObjcXCFrameworksReachableViaCachedTargets(
            path: projectPath,
            name: "XRendererKit",
            currentGraph: graph
        )

        // Then
        #expect(got.isEmpty)
    }

    @Test func includesStaticXCFrameworksBehindReplacedTargets() {
        // Given
        let graphWithSources = Graph.test(
            projects: [projectPath: .test(path: projectPath, targets: [.test(name: "App"), .test(name: "XRendererKit")])],
            dependencies: [
                .target(name: "App", path: projectPath): [
                    .target(name: "XRendererKit", path: projectPath),
                    renderer,
                ],
                .target(name: "XRendererKit", path: projectPath): [renderer],
            ]
        )
        let graphWithBinaryCache = Graph.test(
            projects: [projectPath: .test(path: projectPath, targets: [.test(name: "App")])]
        )

        // When
        let got = GraphTraverser(graph: graphWithSources).staticObjcXCFrameworksReachableViaCachedTargets(
            path: projectPath,
            name: "App",
            currentGraph: graphWithBinaryCache
        )

        // Then
        #expect(got == [renderer])
    }

    @Test func includesStaticXCFrameworksBehindReplacedTargetsReachableAlongSeveralPaths() throws {
        for iteration in 0 ..< 50 {
            // Given
            let renderer = GraphDependency.testXCFramework(
                path: try AbsolutePath(validating: "/XRendererRustFramework\(iteration).xcframework"),
                linking: .static,
                moduleMaps: [
                    try AbsolutePath(
                        validating: "/XRendererRustFramework\(iteration).xcframework/ios-arm64/Headers/module.modulemap"
                    ),
                ]
            )
            func target(_ name: String) -> GraphDependency {
                .target(name: "\(name)\(iteration)", path: projectPath)
            }
            let graphWithSources = Graph.test(
                projects: [
                    projectPath: .test(
                        path: projectPath,
                        targets: ["App", "AppExtension", "FeatureKit", "CoreKit", "XRendererKit"]
                            .map { .test(name: "\($0)\(iteration)") }
                    ),
                ],
                dependencies: [
                    target("App"): [target("FeatureKit")],
                    target("AppExtension"): [target("CoreKit")],
                    target("FeatureKit"): [target("CoreKit"), target("XRendererKit")],
                    target("CoreKit"): [target("XRendererKit")],
                    target("XRendererKit"): [renderer],
                ]
            )
            let graphWithBinaryCache = Graph.test(
                projects: [
                    projectPath: .test(
                        path: projectPath,
                        targets: ["App", "AppExtension"].map { .test(name: "\($0)\(iteration)") }
                    ),
                ]
            )
            let subject = GraphTraverser(graph: graphWithSources)

            // When
            let gotApp = subject.staticObjcXCFrameworksReachableViaCachedTargets(
                path: projectPath,
                name: "App\(iteration)",
                currentGraph: graphWithBinaryCache
            )
            let gotAppExtension = subject.staticObjcXCFrameworksReachableViaCachedTargets(
                path: projectPath,
                name: "AppExtension\(iteration)",
                currentGraph: graphWithBinaryCache
            )

            // Then
            #expect(gotApp == [renderer])
            #expect(gotAppExtension == [renderer])
        }
    }
}

@Suite(.coverageAttribution)
struct GraphTraverserTargetsProcessingStaticXCFrameworkTests {
    private let projectPath = try! AbsolutePath(validating: "/Project")

    private func xcframework(_ name: String, linking: BinaryLinking) -> GraphDependency {
        .testXCFramework(path: try! AbsolutePath(validating: "/\(name).xcframework"), linking: linking)
    }

    private func target(_ name: String) -> GraphDependency {
        .target(name: name, path: projectPath)
    }

    /// What `targetsProcessingStaticXCFramework(at:)` replaces: filtering `linkableDependencies` and
    /// `copyProductDependencies` of every target for the xcframework.
    private func targetsProcessingXCFrameworkForwards(
        at path: AbsolutePath,
        graph: Graph
    ) throws -> Set<GraphTargetReference> {
        let subject = GraphTraverser(graph: graph)
        var references = Set<GraphTargetReference>()
        for graphTarget in subject.allTargets() {
            let linked = try subject.linkableDependencies(
                path: graphTarget.path,
                name: graphTarget.target.name,
                shouldExcludeHostAppDependencies: false
            )
            let copied = subject.copyProductDependencies(path: graphTarget.path, name: graphTarget.target.name)
            for case let .xcframework(referencePath, _, _, _, condition) in linked.union(copied)
                where referencePath == path
            {
                references.insert(GraphTargetReference(target: graphTarget, condition: condition))
            }
        }
        return references
    }

    @Test func returnsTheTargetsThatLinkOrCopyTheXCFramework() throws {
        // Given
        let renderer = xcframework("Renderer", linking: .static)
        let cachedStaticFeature = xcframework("CachedStaticFeature", linking: .static)
        let cachedDynamicFeature = xcframework("CachedDynamicFeature", linking: .dynamic)
        let project = Project.test(path: projectPath, targets: [
            .test(name: "App", product: .app),
            .test(name: "AppTests", product: .unitTests),
            .test(name: "DynamicKit", product: .framework),
            .test(name: "StaticKit", product: .staticFramework),
            .test(name: "StaticShim", product: .staticFramework),
            .test(name: "StaticConsumer", product: .staticFramework),
            .test(name: "Tool", product: .commandLineTool),
        ])
        let graph = Graph.test(
            projects: [projectPath: project],
            dependencies: [
                target("App"): [target("StaticKit")],
                target("AppTests"): [target("App"), target("StaticShim")],
                target("DynamicKit"): [renderer],
                target("StaticKit"): [target("StaticShim")],
                target("StaticShim"): [renderer],
                target("StaticConsumer"): [cachedStaticFeature, cachedDynamicFeature],
                target("Tool"): [target("StaticShim")],
                cachedStaticFeature: [renderer],
                cachedDynamicFeature: [renderer],
            ],
            dependencyConditions: [
                GraphEdge(from: target("App"), to: target("StaticKit")): try #require(.when([.ios])),
            ]
        )

        // When
        let got = GraphTraverser(graph: graph).targetsProcessingStaticXCFramework(
            at: try AbsolutePath(validating: "/Renderer.xcframework")
        )

        // Then
        let graphTarget: (String) throws -> GraphTarget = { name in
            try #require(GraphTraverser(graph: graph).target(path: projectPath, name: name))
        }
        #expect(got == [
            GraphTargetReference(target: try graphTarget("App"), condition: .when([.ios])),
            GraphTargetReference(target: try graphTarget("AppTests"), condition: nil),
            GraphTargetReference(target: try graphTarget("DynamicKit"), condition: nil),
            GraphTargetReference(target: try graphTarget("StaticShim"), condition: nil),
            GraphTargetReference(target: try graphTarget("StaticConsumer"), condition: nil),
            GraphTargetReference(target: try graphTarget("Tool"), condition: nil),
        ])
        #expect(got == (try targetsProcessingXCFrameworkForwards(at: "/Renderer.xcframework", graph: graph)))
    }

    @Test func matchesFilteringLinkableAndCopiedDependenciesOfEveryTarget() throws {
        // Given
        let staticXCFrameworks = (0 ..< 4).map { xcframework("Static\($0)", linking: .static) }
        let dynamicXCFramework = xcframework("Dynamic", linking: .dynamic)
        let products: [Product] = [.app, .unitTests, .framework, .staticFramework, .staticLibrary, .bundle, .macro]
        let targets = (0 ..< 21).map { index in
            Target.test(name: "Target\(index)", product: products[index % products.count])
        }
        var dependencies: [GraphDependency: Set<GraphDependency>] = [:]
        var dependencyConditions: [GraphEdge: PlatformCondition] = [:]
        for index in targets.indices {
            let from = target("Target\(index)")
            for offset in [1, 3, 5] where index + offset < targets.count {
                dependencies[from, default: []].insert(target("Target\(index + offset)"))
            }
            dependencies[from, default: []].insert(staticXCFrameworks[index % staticXCFrameworks.count])
            if index % 4 == 0 {
                dependencies[from, default: []].insert(dynamicXCFramework)
            }
            if index % 6 == 0, index + 1 < targets.count {
                dependencyConditions[GraphEdge(from: from, to: target("Target\(index + 1)"))] = try #require(.when([.ios]))
            }
        }
        dependencies[staticXCFrameworks[0]] = [staticXCFrameworks[1], dynamicXCFramework]
        dependencies[dynamicXCFramework] = [staticXCFrameworks[2]]
        dependencies[staticXCFrameworks[1]] = [staticXCFrameworks[3]]
        let graph = Graph.test(
            projects: [projectPath: .test(path: projectPath, targets: targets)],
            dependencies: dependencies,
            dependencyConditions: dependencyConditions
        )
        let subject = GraphTraverser(graph: graph)

        for index in staticXCFrameworks.indices {
            let path = try AbsolutePath(validating: "/Static\(index).xcframework")

            // When
            let got = subject.targetsProcessingStaticXCFramework(at: path)

            // Then
            #expect(!got.isEmpty)
            #expect(got == (try targetsProcessingXCFrameworkForwards(at: path, graph: graph)))
        }
    }
}

@Suite(.coverageAttribution)
struct GraphTraverserOrphanExternalTargetsLinkingStatusTests {
    @Test(arguments: [LinkingStatus.required, .optional, .none])
    func theDependenciesOfAPackageProductAreNotOrphansWhateverTheStatusOfTheEdgeToIt(status: LinkingStatus) throws {
        // Given
        let app = Target.test(name: "App", destinations: [.mac], product: .app)
        let project = Project.test(path: try AbsolutePath(validating: "/App"), targets: [app])
        let product = Target.test(name: "MCP", destinations: [.mac], product: .framework)
        let productDependency = Target.test(name: "Logging", destinations: [.mac], product: .framework)
        let packageProject = Project.test(
            path: try AbsolutePath(validating: "/Package"),
            name: "Package",
            targets: [product, productDependency],
            type: .external(hash: nil)
        )
        let graph = Graph.test(
            path: project.path,
            projects: [project.path: project, packageProject.path: packageProject],
            dependencies: [
                .target(name: app.name, path: project.path): [
                    .target(name: product.name, path: packageProject.path, status: status),
                ],
                .target(name: product.name, path: packageProject.path): [
                    .target(name: productDependency.name, path: packageProject.path),
                ],
            ]
        )

        // When
        let got = GraphTraverser(graph: graph).allOrphanExternalTargets()

        // Then
        #expect(got.isEmpty)
    }
}
