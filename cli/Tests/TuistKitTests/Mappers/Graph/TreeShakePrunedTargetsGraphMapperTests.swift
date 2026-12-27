import Foundation
import Path
import TestCoverageAttribution
import Testing
import XcodeGraph
import XCTest
@testable import TuistCore
@testable import TuistKit
@testable import TuistTesting

final class TreeShakePrunedTargetsGraphMapperTests: TuistUnitTestCase {
    var subject: TreeShakePrunedTargetsGraphMapper!

    override func setUp() {
        super.setUp()
        subject = TreeShakePrunedTargetsGraphMapper()
    }

    override func tearDown() {
        subject = nil
        super.tearDown()
    }

    func test_map_removes_projects_when_all_its_targets_are_pruned() throws {
        // Given
        let target = Target.test(metadata: .metadata(tags: ["tuist:prunable"]))
        let project = Project.test(targets: [target])

        let graph = Graph.test(
            path: project.path,
            projects: [project.path: project]
        )

        let expectedGraph = Graph.test(
            path: project.path,
            projects: [:]
        )

        // When
        let (gotGraph, gotSideEffects, _) = try subject.map(graph: graph, environment: MapperEnvironment())

        // Then
        XCTAssertEmpty(gotSideEffects)
        XCTAssertEqual(
            gotGraph,
            expectedGraph
        )
    }

    func test_map_removes_pruned_targets_from_projects() throws {
        // Given
        let firstTarget = Target.test(name: "first")
        let secondTarget = Target.test(name: "second", metadata: .metadata(tags: ["tuist:prunable"]))
        let project = Project.test(targets: [firstTarget, secondTarget])

        let graph = Graph.test(
            path: project.path,
            projects: [project.path: project],
            dependencies: [:]
        )

        // When
        let (gotGraph, gotValueSideEffects, _) = try subject.map(graph: graph, environment: MapperEnvironment())

        // Then
        XCTAssertEmpty(gotValueSideEffects)
        XCTAssertEqual(gotGraph.projects.count, 1)
        let valueTargets = gotGraph.projects.values.flatMap(\.targets.values).sorted()
        XCTAssertEqual(valueTargets.count, 1)
        XCTAssertEqual(valueTargets.first, firstTarget)
    }

    func test_map_removes_project_schemes_with_whose_all_targets_have_been_removed() throws {
        // Given
        let path = try AbsolutePath(validating: "/project")
        let prunedTarget = Target.test(name: "first", metadata: .metadata(tags: ["tuist:prunable"]))
        let keptTarget = Target.test(name: "second")
        let schemes: [Scheme] = [
            .test(buildAction: .test(targets: [.init(projectPath: path, name: prunedTarget.name)])),
        ]
        let project = Project.test(path: path, targets: [prunedTarget, keptTarget], schemes: schemes)

        let graph = Graph.test(
            path: project.path,
            projects: [project.path: project],
            dependencies: [:]
        )

        // When
        let (gotGraph, gotSideEffects, _) = try subject.map(graph: graph, environment: MapperEnvironment())

        // Then
        XCTAssertEmpty(gotSideEffects)
        XCTAssertNotEmpty(gotGraph.projects)
        XCTAssertEmpty(gotGraph.projects.values.flatMap(\.schemes))
    }

    func test_map_clears_run_action_expand_variable_from_target_when_its_target_is_pruned() throws {
        // Given
        let path = try AbsolutePath(validating: "/project")
        let prunedTarget = Target.test(name: "first", metadata: .metadata(tags: ["tuist:prunable"]))
        let keptTarget = Target.test(name: "second", prune: false)
        let schemes: [Scheme] = [
            .test(
                buildAction: .test(targets: [.init(projectPath: path, name: keptTarget.name)]),
                runAction: .test(expandVariableFromTarget: .init(projectPath: path, name: prunedTarget.name))
            ),
        ]
        let project = Project.test(path: path, targets: [prunedTarget, keptTarget], schemes: schemes)

        let graph = Graph.test(
            path: project.path,
            projects: [project.path: project],
            dependencies: [:]
        )

        // When
        let (gotGraph, gotSideEffects, _) = try subject.map(graph: graph, environment: MapperEnvironment())

        // Then
        XCTAssertEmpty(gotSideEffects)
        XCTAssertNotEmpty(gotGraph.projects)
        let gotSchemes = gotGraph.projects.values.flatMap(\.schemes)
        XCTAssertEqual(gotSchemes.count, 1)
        XCTAssertNil(gotSchemes.first?.runAction?.expandVariableFromTarget)
    }

    func test_map_clears_test_action_expand_variable_from_target_when_its_target_is_pruned() throws {
        // Given
        let path = try AbsolutePath(validating: "/project")
        let prunedTarget = Target.test(name: "first", metadata: .metadata(tags: ["tuist:prunable"]))
        let keptTarget = Target.test(name: "second")
        let schemes: [Scheme] = [
            .test(
                buildAction: .test(targets: [.init(projectPath: path, name: keptTarget.name)]),
                testAction: .test(expandVariableFromTarget: .init(projectPath: path, name: prunedTarget.name))
            ),
        ]
        let project = Project.test(path: path, targets: [prunedTarget, keptTarget], schemes: schemes)

        let graph = Graph.test(
            path: project.path,
            projects: [project.path: project],
            dependencies: [:]
        )

        // When
        let (gotGraph, gotSideEffects, _) = try subject.map(graph: graph, environment: MapperEnvironment())

        // Then
        XCTAssertEmpty(gotSideEffects)
        XCTAssertNotEmpty(gotGraph.projects)
        let gotSchemes = gotGraph.projects.values.flatMap(\.schemes)
        XCTAssertEqual(gotSchemes.count, 1)
        XCTAssertNil(gotSchemes.first?.testAction?.expandVariableFromTarget)
    }

    func test_map_drops_scheme_when_clearing_expand_variable_from_target_leaves_it_empty() throws {
        // Given: a scheme whose only content is a pruned expandVariableFromTarget reference.
        // Clearing that reference leaves the scheme with no build targets, no test targets, no
        // test plans, and no run file path — so the scheme is correctly dropped.
        let path = try AbsolutePath(validating: "/project")
        let prunedTarget = Target.test(name: "first", metadata: .metadata(tags: ["tuist:prunable"]))
        let schemes: [Scheme] = [
            .test(
                buildAction: .test(targets: []),
                testAction: .test(
                    targets: [],
                    expandVariableFromTarget: .init(projectPath: path, name: prunedTarget.name)
                ),
                runAction: .test(
                    executable: nil,
                    filePath: nil,
                    expandVariableFromTarget: .init(projectPath: path, name: prunedTarget.name)
                )
            ),
        ]
        let project = Project.test(path: path, targets: [prunedTarget], schemes: schemes)

        let graph = Graph.test(
            path: project.path,
            projects: [project.path: project],
            dependencies: [:]
        )

        // When
        let (gotGraph, gotSideEffects, _) = try subject.map(graph: graph, environment: MapperEnvironment())

        // Then
        XCTAssertEmpty(gotSideEffects)
        XCTAssertEmpty(gotGraph.projects.values.flatMap(\.schemes))
    }

    func test_map_removes_project_schemes_with_test_plans_when_all_targets_were_removed() throws {
        let path = try AbsolutePath(validating: "/project")
        let prunedTarget = Target.test(name: "first", metadata: .metadata(tags: ["tuist:prunable"]))
        let keptTarget = Target.test(name: "second")
        let schemes: [Scheme] = [
            .test(
                buildAction: .test(targets: [.init(projectPath: path, name: prunedTarget.name)]),
                testAction: .test(
                    testPlans: [
                        TestPlan(
                            path: "/Test.xctestplan",
                            testTargets: [
                                .test(
                                    target: TargetReference(
                                        projectPath: path,
                                        name: prunedTarget.name
                                    )
                                ),
                            ],
                            isDefault: true
                        ),
                    ]
                )
            ),
        ]
        let project = Project.test(path: path, targets: [keptTarget, prunedTarget], schemes: schemes)

        let graph = Graph.test(
            path: project.path,
            projects: [project.path: project],
            dependencies: [:]
        )

        // When
        let (gotGraph, gotSideEffects, _) = try subject.map(graph: graph, environment: MapperEnvironment())

        // Then
        XCTAssertEmpty(gotSideEffects)
        XCTAssertNotEmpty(gotGraph.projects)
        XCTAssertEmpty(gotGraph.projects.values.flatMap(\.schemes))
    }

    func test_map_keeps_project_schemes_with_whose_all_targets_have_been_removed_but_have_test_plans() throws {
        let path = try AbsolutePath(validating: "/project")
        let prunedTarget = Target.test(name: "first", metadata: .metadata(tags: ["tuist:prunable"]))
        let keptTarget = Target.test(name: "second")
        let schemes: [Scheme] = [
            .test(
                buildAction: .test(targets: [.init(projectPath: path, name: prunedTarget.name)]),
                testAction: .test(
                    testPlans: [
                        TestPlan(
                            path: "/Test.xctestplan",
                            testTargets: [
                                .test(
                                    target: TargetReference(
                                        projectPath: path,
                                        name: prunedTarget.name
                                    )
                                ),
                                .test(
                                    target: TargetReference(
                                        projectPath: path,
                                        name: keptTarget.name
                                    )
                                ),
                            ],
                            isDefault: true
                        ),
                    ]
                )
            ),
        ]
        let project = Project.test(path: path, targets: [prunedTarget, keptTarget], schemes: schemes)

        let graph = Graph.test(
            path: project.path,
            projects: [project.path: project],
            dependencies: [:]
        )

        // When
        let (gotGraph, gotSideEffects, _) = try subject.map(graph: graph, environment: MapperEnvironment())

        // Then
        XCTAssertEmpty(gotSideEffects)
        XCTAssertNotEmpty(gotGraph.projects)
        XCTAssertEqual(
            gotGraph.projects.values.flatMap(\.schemes),
            [
                .test(
                    buildAction: .test(targets: []),
                    testAction: .test(
                        targets: [],
                        testPlans: [
                            TestPlan(
                                path: "/Test.xctestplan",
                                testTargets: [
                                    .test(
                                        target: TargetReference(
                                            projectPath: path,
                                            name: keptTarget.name
                                        )
                                    ),
                                ],
                                isDefault: true
                            ),
                        ]
                    )
                ),
            ]
        )
    }

    func test_map_keeps_workspace_aggregate_scheme_when_expand_variable_target_is_pruned() throws {
        // Given: an aggregate workspace scheme (e.g. "AllModules") that references test targets
        // from multiple projects and also sets testAction.expandVariableFromTarget to the
        // first-alphabetically test target (a pattern some DSL helpers produce). The first
        // target gets a selective-testing cache hit and is marked prunable, while the other
        // test targets are non-cached and should still run. The scheme must survive so the
        // shard plan can enumerate the non-cached tests.
        let projectAPath = try AbsolutePath(validating: "/ProjectA")
        let projectBPath = try AbsolutePath(validating: "/ProjectB")
        let projectCPath = try AbsolutePath(validating: "/ProjectC")

        let aFramework = Target.test(name: "A", product: .framework)
        let aTests = Target.test(
            name: "ATests",
            product: .unitTests,
            metadata: .metadata(tags: ["tuist:prunable"])
        )
        let bFramework = Target.test(name: "B", product: .framework)
        let bTests = Target.test(name: "BTests", product: .unitTests)
        let cFramework = Target.test(name: "C", product: .framework)
        let cTests = Target.test(name: "CTests", product: .unitTests)

        let projectA = Project.test(path: projectAPath, targets: [aFramework, aTests])
        let projectB = Project.test(path: projectBPath, targets: [bFramework, bTests])
        let projectC = Project.test(path: projectCPath, targets: [cFramework, cTests])

        let allModulesScheme = Scheme.test(
            name: "AllModules",
            testAction: .test(
                targets: [
                    TestableTarget(target: .init(projectPath: projectAPath, name: aTests.name)),
                    TestableTarget(target: .init(projectPath: projectBPath, name: bTests.name)),
                    TestableTarget(target: .init(projectPath: projectCPath, name: cTests.name)),
                ],
                // First-alphabetically test target — this is the exact pattern that triggers
                // the bug when that target has a selective-testing cache hit.
                expandVariableFromTarget: .init(projectPath: projectAPath, name: aTests.name)
            )
        )

        let workspace = Workspace.test(
            projects: [projectAPath, projectBPath, projectCPath],
            schemes: [allModulesScheme]
        )

        let graph = Graph.test(
            path: projectAPath,
            workspace: workspace,
            projects: [
                projectAPath: projectA,
                projectBPath: projectB,
                projectCPath: projectC,
            ],
            dependencies: [:]
        )

        // When
        let (gotGraph, _, _) = try subject.map(graph: graph, environment: MapperEnvironment())

        // Then
        let gotScheme = gotGraph.workspace.schemes.first(where: { $0.name == "AllModules" })
        XCTAssertNotNil(
            gotScheme,
            "AllModules should survive tree-shaking even when its expandVariableFromTarget is pruned"
        )
        XCTAssertEqual(
            gotScheme?.testAction?.targets.map(\.target.name).sorted(),
            ["BTests", "CTests"]
        )
        XCTAssertNil(
            gotScheme?.testAction?.expandVariableFromTarget,
            "The expandVariableFromTarget reference should be cleared rather than dropping the scheme"
        )
    }

    func test_map_removes_the_workspace_projects_that_no_longer_exist() throws {
        // Given
        let path = try AbsolutePath(validating: "/project")
        let removedProjectPath = AbsolutePath.root.appending(component: "Other")
        let target = Target.test(name: "first", metadata: .metadata(tags: ["tuist:prunable"]))
        let schemes: [Scheme] = [
            .test(buildAction: .test(targets: [.init(projectPath: path, name: target.name)])),
        ]
        let project = Project.test(path: path, targets: [target], schemes: schemes)
        let workspace = Workspace.test(
            path: path,
            projects: [project.path, removedProjectPath]
        )

        // Given
        let graph = Graph.test(
            path: project.path,
            workspace: workspace,
            projects: [project.path: project],
            dependencies: [:]
        )

        // When
        let (gotGraph, _, _) = try subject.map(graph: graph, environment: MapperEnvironment())

        // Then
        XCTAssertFalse(gotGraph.workspace.projects.contains(removedProjectPath))
    }

    func test_map_treeshakes_the_workspace_schemes() throws {
        // Given
        let path = try AbsolutePath(validating: "/project")
        let removedProjectPath = AbsolutePath.root.appending(component: "Other")
        let target = Target.test(name: "first", metadata: .metadata(tags: ["tuist:prunable"]))
        let schemes: [Scheme] = [
            .test(buildAction: .test(targets: [.init(projectPath: path, name: target.name)])),
        ]
        let project = Project.test(path: path, targets: [target], schemes: [])
        let workspace = Workspace.test(
            path: path,
            projects: [project.path, removedProjectPath],
            schemes: schemes
        )

        let graph = Graph.test(
            path: project.path,
            workspace: workspace,
            projects: [project.path: project],
            dependencies: [:]
        )

        // When
        let (gotGraph, _, _) = try subject.map(graph: graph, environment: MapperEnvironment())

        // Then
        XCTAssertEmpty(gotGraph.workspace.schemes)
    }

    func test_map_removes_pruned_targets_from_scheme() throws {
        // Given
        let path = try AbsolutePath(validating: "/project")
        let targets = [
            Target.test(name: "first", prune: true),
            Target.test(name: "second", prune: false),
            Target.test(name: "third", prune: true),
        ]
        let scheme = Scheme.test(
            name: "Scheme",
            buildAction: .test(targets: targets.map { TargetReference(projectPath: path, name: $0.name) }),
            testAction: .test(
                targets: targets.map { TestableTarget(target: TargetReference(projectPath: path, name: $0.name)) },
                coverage: true,
                codeCoverageTargets: targets.map { TargetReference(projectPath: path, name: $0.name) }
            )
        )
        let project = Project.test(path: path, targets: targets, schemes: [scheme])
        let graph = Graph.test(
            path: project.path,
            projects: [project.path: project]
        )

        let unprunedTargets = targets.filter { !$0.metadata.tags.contains("tuist:prunable") }
        let schemeWithUnprunedTargets = Scheme.test(
            name: "Scheme",
            buildAction: .test(targets: unprunedTargets.map { TargetReference(projectPath: path, name: $0.name) }),
            testAction: .test(
                targets: unprunedTargets.map { TestableTarget(target: TargetReference(projectPath: path, name: $0.name)) },
                coverage: true,
                codeCoverageTargets: unprunedTargets.map { TargetReference(projectPath: path, name: $0.name) }
            )
        )
        let expectedProject = Project.test(path: path, targets: unprunedTargets, schemes: [schemeWithUnprunedTargets])
        let expectedGraph = Graph.test(
            path: expectedProject.path,
            projects: [expectedProject.path: expectedProject]
        )

        // When
        let (gotGraph, _, _) = try subject.map(graph: graph, environment: MapperEnvironment())

        // Then
        XCTAssertEqual(gotGraph, expectedGraph)
    }

    func test_map_preserves_target_order_in_projects() throws {
        // Given
        let firstTarget = Target.test(name: "Brazil")
        let secondTarget = Target.test(name: "Ghana")
        let thirdTarget = Target.test(name: "Japan")
        let prunedTarget = Target.test(name: "Pruned", metadata: .metadata(tags: ["tuist:prunable"]))
        let project = Project.test(targets: [firstTarget, secondTarget, thirdTarget, prunedTarget])

        let graph = Graph.test(
            path: project.path,
            projects: [project.path: project],
            dependencies: [:]
        )

        let expectedProject = Project.test(targets: [firstTarget, secondTarget, thirdTarget])

        // When
        let (gotGraph, _, _) = try subject.map(graph: graph, environment: MapperEnvironment())

        // Then
        XCTAssertEqual(gotGraph.projects.first?.value, expectedProject)
    }

    func test_map_preserves_schemes_with_no_targets_but_executables() throws {
        // Given
        let project = Project.test(targets: [])
        let executable = try AbsolutePath(validating: "/test/tuist")

        let graph = Graph.test(
            path: project.path,
            workspace: .test(schemes: [
                .test(name: "Tuist", runAction: .test(filePath: executable)),
            ]),
            projects: [project.path: project],
            dependencies: [:]
        )

        // When
        let (gotGraph, _, _) = try subject.map(graph: graph, environment: MapperEnvironment())

        // Then
        XCTAssertEqual(gotGraph.workspace.schemes.count, 1)
        XCTAssertEqual(gotGraph.workspace.schemes.first?.name, "Tuist")
    }

    func test_map_removes_pruned_dependencies() throws {
        // Given
        let frameworkBiOS = Target.test(name: "BiOS", destinations: [.iPhone], product: .framework)
        // This one has been marked to prune by Tuist because it's not needed if we filter down the platforms from the entry-point
        // nodes of the graph.
        let frameworkBtvOS = Target.test(
            name: "BtvOS",
            destinations: [.appleTv],
            product: .framework,
            metadata: .metadata(tags: ["tuist:prunable"])
        )
        let frameworkA = Target.test(name: "A", destinations: [.iPhone], product: .framework, dependencies: [
            .target(name: frameworkBiOS.name, status: .required, condition: nil),
            .target(name: frameworkBtvOS.name, status: .required, condition: nil),
        ])
        let app = Target.test(name: "App", destinations: [.iPhone], product: .app, dependencies: [
            .target(name: frameworkA.name, status: .required, condition: nil),
        ])

        let project = Project.test(targets: [app, frameworkA, frameworkBiOS, frameworkBtvOS])

        let graph = Graph.test(
            path: project.path,
            projects: [project.path: project],
            dependencies: [
                .target(name: app.name, path: project.path): Set([.target(name: frameworkA.name, path: project.path)]),
                .target(name: frameworkA.name, path: project.path): Set([
                    .target(name: frameworkBiOS.name, path: project.path),
                    .target(name: frameworkBtvOS.name, path: project.path),
                ]),
            ],
            dependencyConditions: [
                GraphEdge(
                    from: .target(name: frameworkA.name, path: project.path),
                    to: .target(name: frameworkBiOS.name, path: project.path)
                ): try .test([.ios])!,
                GraphEdge(
                    from: .target(name: frameworkA.name, path: project.path),
                    to: .target(name: frameworkBtvOS.name, path: project.path)
                ): try .test([.tvos])!,
            ]
        )

        // When
        let (gotGraph, _, _) = try subject.map(graph: graph, environment: MapperEnvironment())

        // Then
        let expectedFrameworkBiOS = Target.test(name: "BiOS", destinations: [.iPhone], product: .framework)
        let expectedFrameworkA = Target.test(name: "A", destinations: [.iPhone], product: .framework, dependencies: [
            .target(name: expectedFrameworkBiOS.name, status: .required, condition: nil),
        ])
        let expectedApp = Target.test(name: "App", destinations: [.iPhone], product: .app, dependencies: [
            .target(name: expectedFrameworkA.name, status: .required, condition: nil),
        ])
        let expectedProject = Project.test(targets: [expectedApp, expectedFrameworkA, expectedFrameworkBiOS])

        let expectedGraph = Graph.test(
            path: expectedProject.path,
            projects: [expectedProject.path: expectedProject],
            dependencies: [
                .target(name: app.name, path: project.path): Set([.target(name: frameworkA.name, path: project.path)]),
                .target(name: frameworkA.name, path: project.path): Set([.target(name: frameworkBiOS.name, path: project.path)]),
            ],
            dependencyConditions: [
                GraphEdge(
                    from: .target(name: frameworkA.name, path: project.path),
                    to: .target(name: frameworkBiOS.name, path: project.path)
                ): try .test([.ios])!,
                GraphEdge(
                    from: .target(name: frameworkA.name, path: project.path),
                    to: .target(name: frameworkBtvOS.name, path: project.path)
                ): try .test([.tvos])!,
            ]
        )
        XCTAssertBetterEqual(expectedGraph, gotGraph)
    }

    /// When a pre/post-action's `target` reference names a target being pruned out of the
    /// graph, tree-shake rewrites the reference to a surviving buildable in the same scheme
    /// so the script keeps receiving target-derived env vars.
    func test_map_rewrites_pre_post_action_target_to_surviving_buildable_when_original_is_pruned() throws {
        // Given
        var prunedFramework = Target.test(name: "PrunedFramework", product: .framework)
        prunedFramework.metadata.tags.formUnion(["tuist:prunable"])
        let testTarget = Target.test(name: "FrameworkTests", product: .unitTests)
        let path = try temporaryPath()

        let scheme = Scheme.test(
            name: "FrameworkTests",
            buildAction: .test(
                targets: [TargetReference(projectPath: path, name: testTarget.name)],
                preActions: [
                    ExecutionAction(
                        title: "Pre-action",
                        scriptText: "echo $TARGET_BUILD_DIR",
                        target: TargetReference(projectPath: path, name: prunedFramework.name),
                        shellPath: nil
                    ),
                ],
                postActions: [
                    ExecutionAction(
                        title: "Post-action",
                        scriptText: "echo done",
                        target: TargetReference(projectPath: path, name: prunedFramework.name),
                        shellPath: nil
                    ),
                ]
            ),
            testAction: .test(
                targets: [.test(target: TargetReference(projectPath: path, name: testTarget.name))],
                postActions: [
                    ExecutionAction(
                        title: "Test post-action",
                        scriptText: "echo tested",
                        target: TargetReference(projectPath: path, name: prunedFramework.name),
                        shellPath: nil
                    ),
                ]
            )
        )
        let project = Project.test(path: path, targets: [prunedFramework, testTarget], schemes: [scheme])
        let graph = Graph.test(projects: [project.path: project])

        // When
        let (gotGraph, _, _) = try subject.map(graph: graph, environment: MapperEnvironment())

        // Then
        let survivingScheme = try XCTUnwrap(gotGraph.projects.values.first?.schemes.first)
        let testTargetRef = TargetReference(projectPath: path, name: testTarget.name)

        XCTAssertEqual(
            survivingScheme.buildAction?.preActions.first?.target,
            testTargetRef,
            "Build action pre-action target should be rewritten to the scheme's surviving buildable."
        )
        XCTAssertEqual(
            survivingScheme.buildAction?.postActions.first?.target,
            testTargetRef,
            "Build action post-action target should be rewritten to the scheme's surviving buildable."
        )
        XCTAssertEqual(
            survivingScheme.testAction?.postActions.first?.target,
            testTargetRef,
            "Test action post-action target should be rewritten to the scheme's surviving testable target."
        )
    }

    /// A pre/post-action `target` that names a target not present in the graph (e.g. a typo
    /// in the manifest) must be left alone. Rewriting it would silently swap in another
    /// target's build settings and suppress the existing scheme-target-not-found surface
    /// in the linter / scheme generator.
    func test_map_does_not_rewrite_unresolvable_pre_post_action_target() throws {
        // Given
        var prunedFramework = Target.test(name: "PrunedFramework", product: .framework)
        prunedFramework.metadata.tags.formUnion(["tuist:prunable"])
        let testTarget = Target.test(name: "FrameworkTests", product: .unitTests)
        let path = try temporaryPath()
        let typoRef = TargetReference(projectPath: path, name: "DoesNotExistAnywhere")

        let scheme = Scheme.test(
            name: "FrameworkTests",
            buildAction: .test(
                targets: [TargetReference(projectPath: path, name: testTarget.name)],
                preActions: [
                    ExecutionAction(
                        title: "Pre-action",
                        scriptText: "echo $TARGET_BUILD_DIR",
                        target: typoRef,
                        shellPath: nil
                    ),
                ]
            ),
            testAction: .test(
                targets: [.test(target: TargetReference(projectPath: path, name: testTarget.name))]
            )
        )
        let project = Project.test(path: path, targets: [prunedFramework, testTarget], schemes: [scheme])
        let graph = Graph.test(projects: [project.path: project])

        // When
        let (gotGraph, _, _) = try subject.map(graph: graph, environment: MapperEnvironment())

        // Then
        let survivingScheme = try XCTUnwrap(gotGraph.projects.values.first?.schemes.first)
        XCTAssertEqual(
            survivingScheme.buildAction?.preActions.first?.target,
            typoRef,
            "An unresolvable pre-action target should not be silently rewritten — the existing linter surface should report it."
        )
    }

    /// When the only surviving testable in a scheme lives in a test plan (not in
    /// `testAction.targets`), test-action pre/post-action targets that name a pruned target
    /// should fall back to that test-plan target — not to the build action's first target —
    /// so the script gets test build settings, not arbitrary build-target ones.
    func test_map_rewrites_test_action_target_to_surviving_test_plan_target_when_action_targets_are_empty() throws {
        // Given
        var prunedFramework = Target.test(name: "PrunedFramework", product: .framework)
        prunedFramework.metadata.tags.formUnion(["tuist:prunable"])
        let app = Target.test(name: "App", product: .app)
        let surviveTests = Target.test(name: "SurviveTests", product: .unitTests)
        let path = try temporaryPath()
        let testPlanPath = path.appending(component: "Plan.xctestplan")

        let scheme = Scheme.test(
            name: "Plan",
            buildAction: .test(targets: [TargetReference(projectPath: path, name: app.name)]),
            testAction: .test(
                targets: [],
                postActions: [
                    ExecutionAction(
                        title: "Post-action",
                        scriptText: "echo done",
                        target: TargetReference(projectPath: path, name: prunedFramework.name),
                        shellPath: nil
                    ),
                ],
                testPlans: [
                    TestPlan(
                        path: testPlanPath,
                        testTargets: [
                            .test(target: TargetReference(projectPath: path, name: surviveTests.name)),
                        ],
                        isDefault: true
                    ),
                ]
            )
        )
        let project = Project.test(
            path: path,
            targets: [prunedFramework, app, surviveTests],
            schemes: [scheme]
        )
        let graph = Graph.test(projects: [project.path: project])

        // When
        let (gotGraph, _, _) = try subject.map(graph: graph, environment: MapperEnvironment())

        // Then
        let survivingScheme = try XCTUnwrap(gotGraph.projects.values.first?.schemes.first)
        XCTAssertEqual(
            survivingScheme.testAction?.postActions.first?.target,
            TargetReference(projectPath: path, name: surviveTests.name),
            "Should fall back to the surviving test plan target, not the build action's target."
        )
    }
}

@Suite(.coverageAttribution)
struct TreeShakePrunedTargetsGraphMapperSchemeReparentingTests {
    private let subject = TreeShakePrunedTargetsGraphMapper()

    @Test(arguments: [TestPlan.Kind.referenced, .generated], [false, true])
    func map_only_preserves_unresolved_referenced_plans(kind: TestPlan.Kind, wasPruned: Bool) throws {
        let path: AbsolutePath = "/App"
        let app = Target.test(name: "App", product: .app)
        var tests = Target.test(name: "Tests", product: .unitTests)
        tests.metadata.tags.insert("tuist:prunable")
        let appReference = TargetReference(projectPath: path, name: app.name)
        let testsReference = TargetReference(projectPath: path, name: tests.name)
        let missing = TargetReference(projectPath: path, name: "Missing")
        let plan = TestPlan(
            path: "/App/Plan.xctestplan",
            testTargets: [.test(target: wasPruned ? testsReference : missing)],
            isDefault: true,
            kind: kind
        )
        let scheme = Scheme.test(
            buildAction: .test(targets: [appReference]),
            testAction: .test(
                targets: [],
                preActions: [.init(title: "Pre", scriptText: "echo pre", target: testsReference, shellPath: nil)],
                testPlans: [plan]
            )
        )
        let project = Project.test(path: path, targets: [app, tests], schemes: [scheme])

        let (graph, _, _) = try subject.map(graph: .test(projects: [path: project]), environment: MapperEnvironment())

        let action = try #require(graph.projects[path]?.schemes.first?.testAction)
        #expect(action.testPlans == (kind == .referenced && !wasPruned ? [plan] : []))
        #expect(action.preActions.first?.target == appReference)
    }

    @Test func map_keeps_project_schemes_referencing_kept_targets_when_their_project_is_removed() throws {
        // Given: an aggregate test scheme declared on the app project, whose test action also
        // references test targets from other projects. The app project's only test target gets a
        // selective-testing cache hit and is pruned, emptying the project. The scheme must survive
        // so the non-cached test targets still run.
        let appProjectPath = try AbsolutePath(validating: "/App")
        let featureProjectPath = try AbsolutePath(validating: "/Feature")

        let appTests = Target.test(
            name: "AppTests",
            product: .unitTests,
            metadata: .metadata(tags: ["tuist:prunable"])
        )
        let featureTests = Target.test(name: "FeatureTests", product: .unitTests)

        let appProject = Project.test(
            path: appProjectPath,
            targets: [appTests],
            schemes: [
                Scheme.test(
                    name: "UnitTests",
                    buildAction: nil,
                    testAction: .test(
                        targets: [
                            TestableTarget(target: .init(projectPath: appProjectPath, name: appTests.name)),
                            TestableTarget(target: .init(projectPath: featureProjectPath, name: featureTests.name)),
                        ]
                    ),
                    runAction: nil
                ),
            ]
        )
        let featureProject = Project.test(path: featureProjectPath, targets: [featureTests])

        let graph = Graph.test(
            path: appProjectPath,
            workspace: Workspace.test(projects: [appProjectPath, featureProjectPath]),
            projects: [
                appProjectPath: appProject,
                featureProjectPath: featureProject,
            ],
            dependencies: [:]
        )

        // When
        let (gotGraph, _, _) = try subject.map(graph: graph, environment: MapperEnvironment())

        // Then
        #expect(gotGraph.projects[appProjectPath] == nil)
        let gotScheme = try #require(
            GraphTraverser(graph: gotGraph).schemes().first(where: { $0.name == "UnitTests" }),
            "UnitTests should survive the removal of the project that declared it because it still references kept targets"
        )
        #expect(gotScheme.testAction?.targets.map(\.target.name) == ["FeatureTests"])
    }

    @Test func map_resolves_reparented_scheme_name_collisions_by_project_path() throws {
        // Given: two removed projects that each declare a scheme with the same name, both still
        // referencing kept targets. Only one can live on the workspace, so the winner has to be
        // picked deterministically rather than following the ordering of `graph.projects`.
        let firstProjectPath = try AbsolutePath(validating: "/A")
        let secondProjectPath = try AbsolutePath(validating: "/B")
        let featureProjectPath = try AbsolutePath(validating: "/Feature")

        let firstTests = Target.test(
            name: "ATests",
            product: .unitTests,
            metadata: .metadata(tags: ["tuist:prunable"])
        )
        let secondTests = Target.test(
            name: "BTests",
            product: .unitTests,
            metadata: .metadata(tags: ["tuist:prunable"])
        )
        let featureATests = Target.test(name: "FeatureATests", product: .unitTests)
        let featureBTests = Target.test(name: "FeatureBTests", product: .unitTests)

        func scheme(ownTests: Target, ownPath: AbsolutePath, featureTests: Target) -> Scheme {
            Scheme.test(
                name: "UnitTests",
                buildAction: nil,
                testAction: .test(
                    targets: [
                        TestableTarget(target: .init(projectPath: ownPath, name: ownTests.name)),
                        TestableTarget(target: .init(projectPath: featureProjectPath, name: featureTests.name)),
                    ]
                ),
                runAction: nil
            )
        }

        let firstProject = Project.test(
            path: firstProjectPath,
            targets: [firstTests],
            schemes: [scheme(ownTests: firstTests, ownPath: firstProjectPath, featureTests: featureATests)]
        )
        let secondProject = Project.test(
            path: secondProjectPath,
            targets: [secondTests],
            schemes: [scheme(ownTests: secondTests, ownPath: secondProjectPath, featureTests: featureBTests)]
        )
        let featureProject = Project.test(path: featureProjectPath, targets: [featureATests, featureBTests])

        let graph = Graph.test(
            path: firstProjectPath,
            workspace: Workspace.test(projects: [firstProjectPath, secondProjectPath, featureProjectPath]),
            projects: [
                firstProjectPath: firstProject,
                secondProjectPath: secondProject,
                featureProjectPath: featureProject,
            ],
            dependencies: [:]
        )

        // When
        let (gotGraph, _, _) = try subject.map(graph: graph, environment: MapperEnvironment())

        // Then
        let gotSchemes = gotGraph.workspace.schemes.filter { $0.name == "UnitTests" }
        #expect(gotSchemes.count == 1)
        #expect(gotSchemes.first?.testAction?.targets.map(\.target.name) == ["FeatureATests"])
    }

    @Test func map_prefers_an_existing_workspace_scheme_over_a_reparented_one() throws {
        // Given: the workspace already owns a scheme whose name a removed project's scheme also
        // uses. The workspace scheme is already in its final container and must not be replaced.
        let appProjectPath = try AbsolutePath(validating: "/App")
        let featureProjectPath = try AbsolutePath(validating: "/Feature")

        let appTests = Target.test(
            name: "AppTests",
            product: .unitTests,
            metadata: .metadata(tags: ["tuist:prunable"])
        )
        let featureTests = Target.test(name: "FeatureTests", product: .unitTests)
        let otherFeatureTests = Target.test(name: "OtherFeatureTests", product: .unitTests)

        let appProject = Project.test(
            path: appProjectPath,
            targets: [appTests],
            schemes: [
                Scheme.test(
                    name: "UnitTests",
                    buildAction: nil,
                    testAction: .test(
                        targets: [
                            TestableTarget(target: .init(projectPath: appProjectPath, name: appTests.name)),
                            TestableTarget(target: .init(projectPath: featureProjectPath, name: featureTests.name)),
                        ]
                    ),
                    runAction: nil
                ),
            ]
        )
        let featureProject = Project.test(
            path: featureProjectPath,
            targets: [featureTests, otherFeatureTests]
        )

        let workspaceScheme = Scheme.test(
            name: "UnitTests",
            buildAction: nil,
            testAction: .test(
                targets: [
                    TestableTarget(target: .init(projectPath: featureProjectPath, name: otherFeatureTests.name)),
                ]
            ),
            runAction: nil
        )

        let graph = Graph.test(
            path: appProjectPath,
            workspace: Workspace.test(
                projects: [appProjectPath, featureProjectPath],
                schemes: [workspaceScheme]
            ),
            projects: [
                appProjectPath: appProject,
                featureProjectPath: featureProject,
            ],
            dependencies: [:]
        )

        // When
        let (gotGraph, _, _) = try subject.map(graph: graph, environment: MapperEnvironment())

        // Then
        let gotSchemes = gotGraph.workspace.schemes.filter { $0.name == "UnitTests" }
        #expect(gotSchemes.count == 1)
        #expect(gotSchemes.first?.testAction?.targets.map(\.target.name) == ["OtherFeatureTests"])
    }
}

@Suite(.coverageAttribution)
struct TreeShakePrunedTargetsGraphMapperEmptiedProjectSchemesTests {
    private let subject = TreeShakePrunedTargetsGraphMapper()

    @Test func map_keeps_an_emptied_project_hosting_a_hand_written_test_plan_scheme_that_references_kept_targets() throws {
        // Given: a test-plan-only scheme declared on the app project, whose referenced plan also lists a
        // test target of another project. The app's test target is a selective-testing cache hit, and the
        // app target only reached the plan through it, so the app project loses every target.
        let appProjectPath = try AbsolutePath(validating: "/App")
        let featureProjectPath = try AbsolutePath(validating: "/Feature")

        let app = Target.test(name: "App", product: .app, metadata: .metadata(tags: ["tuist:prunable"]))
        let appTests = Target.test(
            name: "AppTests",
            product: .unitTests,
            metadata: .metadata(tags: ["tuist:prunable"])
        )
        let featureTests = Target.test(name: "FeatureTests", product: .unitTests)
        let testPlanPath = try AbsolutePath(validating: "/App/AllUnitTests.xctestplan")

        let appProject = Project.test(
            path: appProjectPath,
            targets: [app, appTests],
            schemes: [
                Scheme.test(
                    name: "AllUnitTests",
                    buildAction: nil,
                    testAction: .test(
                        targets: [],
                        testPlans: [
                            TestPlan(
                                path: testPlanPath,
                                testTargets: [
                                    .test(target: .init(projectPath: appProjectPath, name: appTests.name)),
                                    .test(target: .init(projectPath: featureProjectPath, name: featureTests.name)),
                                ],
                                isDefault: true
                            ),
                        ]
                    ),
                    runAction: nil
                ),
            ]
        )
        let featureProject = Project.test(path: featureProjectPath, targets: [featureTests])

        let graph = Graph.test(
            path: appProjectPath,
            workspace: Workspace.test(projects: [appProjectPath, featureProjectPath]),
            projects: [
                appProjectPath: appProject,
                featureProjectPath: featureProject,
            ],
            dependencies: [:]
        )

        // When
        let (gotGraph, _, _) = try subject.map(graph: graph, environment: MapperEnvironment())

        // Then
        let gotAppProject = try #require(gotGraph.projects[appProjectPath])
        #expect(gotAppProject.targets.isEmpty)
        #expect(gotAppProject.schemes.map(\.name) == ["AllUnitTests"])
        #expect(
            gotAppProject.schemes.first?.testAction?.testPlans?.first?.testTargets.map(\.target.name) == ["FeatureTests"]
        )
        #expect(Set(gotGraph.workspace.projects) == [appProjectPath, featureProjectPath])
        #expect(gotGraph.workspace.schemes.isEmpty)
    }

    @Test func map_only_rewrites_a_pruned_action_target_of_an_emptied_project_scheme_to_a_target_of_that_project() throws {
        // Given: the scheme of the emptied project runs a pre-action against the app target. Its only
        // surviving test plan target lives in another project, which a project scheme can't reference.
        let appProjectPath = try AbsolutePath(validating: "/App")
        let featureProjectPath = try AbsolutePath(validating: "/Feature")

        let app = Target.test(name: "App", product: .app, metadata: .metadata(tags: ["tuist:prunable"]))
        let featureTests = Target.test(name: "FeatureTests", product: .unitTests)

        let appProject = Project.test(
            path: appProjectPath,
            targets: [app],
            schemes: [
                Scheme.test(
                    name: "AllUnitTests",
                    buildAction: nil,
                    testAction: .test(
                        targets: [],
                        preActions: [
                            ExecutionAction(
                                title: "Pre-action",
                                scriptText: "echo pre",
                                target: .init(projectPath: appProjectPath, name: app.name),
                                shellPath: nil
                            ),
                        ],
                        testPlans: [
                            TestPlan(
                                path: try AbsolutePath(validating: "/App/AllUnitTests.xctestplan"),
                                testTargets: [.test(target: .init(projectPath: featureProjectPath, name: featureTests.name))],
                                isDefault: true
                            ),
                        ]
                    ),
                    runAction: nil
                ),
            ]
        )
        let featureProject = Project.test(path: featureProjectPath, targets: [featureTests])

        let graph = Graph.test(
            path: appProjectPath,
            workspace: Workspace.test(projects: [appProjectPath, featureProjectPath]),
            projects: [
                appProjectPath: appProject,
                featureProjectPath: featureProject,
            ],
            dependencies: [:]
        )

        // When
        let (gotGraph, _, _) = try subject.map(graph: graph, environment: MapperEnvironment())

        // Then
        let gotScheme = try #require(gotGraph.projects[appProjectPath]?.schemes.first)
        let gotPreAction = try #require(gotScheme.testAction?.preActions.first)
        #expect(gotPreAction.scriptText == "echo pre")
        #expect(gotPreAction.target == nil)
    }

    @Test func map_moves_a_generated_test_plan_scheme_of_an_emptied_project_to_the_workspace() throws {
        // Given: Tuist regenerates a generated test plan for the container that ends up owning the scheme,
        // so the scheme can move to the workspace, whose generated plan can reference every project.
        let appProjectPath = try AbsolutePath(validating: "/App")
        let featureProjectPath = try AbsolutePath(validating: "/Feature")

        let app = Target.test(name: "App", product: .app, metadata: .metadata(tags: ["tuist:prunable"]))
        let featureTests = Target.test(name: "FeatureTests", product: .unitTests)

        let appProject = Project.test(
            path: appProjectPath,
            targets: [app],
            schemes: [
                Scheme.test(
                    name: "AllUnitTests",
                    buildAction: nil,
                    testAction: .test(
                        targets: [],
                        preActions: [
                            ExecutionAction(
                                title: "Pre-action",
                                scriptText: "echo pre",
                                target: .init(projectPath: appProjectPath, name: app.name),
                                shellPath: nil
                            ),
                        ],
                        testPlans: [
                            TestPlan(
                                path: try AbsolutePath(validating: "/App/Derived/TestPlans/AllUnitTests.xctestplan"),
                                testTargets: [.test(target: .init(projectPath: featureProjectPath, name: featureTests.name))],
                                isDefault: true,
                                kind: .generated,
                                language: "fr",
                                region: "NZ"
                            ),
                        ]
                    ),
                    runAction: nil
                ),
            ]
        )
        let featureProject = Project.test(path: featureProjectPath, targets: [featureTests])

        let graph = Graph.test(
            path: appProjectPath,
            workspace: Workspace.test(projects: [appProjectPath, featureProjectPath]),
            projects: [
                appProjectPath: appProject,
                featureProjectPath: featureProject,
            ],
            dependencies: [:]
        )

        // When
        let (gotGraph, _, _) = try subject.map(graph: graph, environment: MapperEnvironment())

        // Then
        #expect(gotGraph.projects[appProjectPath] == nil)
        let gotScheme = try #require(gotGraph.workspace.schemes.first(where: { $0.name == "AllUnitTests" }))
        #expect(
            gotScheme.testAction?.preActions.first?.target
                == TargetReference(projectPath: featureProjectPath, name: featureTests.name)
        )
        let gotPlan = try #require(gotScheme.testAction?.testPlans?.first)
        #expect(gotPlan.language == "fr")
        #expect(gotPlan.region == "NZ")
    }

    @Test func map_removes_an_emptied_project_when_none_of_its_schemes_survive() throws {
        // Given
        let appProjectPath = try AbsolutePath(validating: "/App")
        let featureProjectPath = try AbsolutePath(validating: "/Feature")

        let appTests = Target.test(
            name: "AppTests",
            product: .unitTests,
            metadata: .metadata(tags: ["tuist:prunable"])
        )
        let featureTests = Target.test(name: "FeatureTests", product: .unitTests)

        let appProject = Project.test(
            path: appProjectPath,
            targets: [appTests],
            schemes: [
                Scheme.test(
                    name: "AppTests",
                    buildAction: nil,
                    testAction: .test(
                        targets: [TestableTarget(target: .init(projectPath: appProjectPath, name: appTests.name))]
                    ),
                    runAction: nil
                ),
            ]
        )
        let featureProject = Project.test(path: featureProjectPath, targets: [featureTests])

        let graph = Graph.test(
            path: appProjectPath,
            workspace: Workspace.test(projects: [appProjectPath, featureProjectPath]),
            projects: [
                appProjectPath: appProject,
                featureProjectPath: featureProject,
            ],
            dependencies: [:]
        )

        // When
        let (gotGraph, _, _) = try subject.map(graph: graph, environment: MapperEnvironment())

        // Then
        #expect(gotGraph.projects[appProjectPath] == nil)
        #expect(gotGraph.workspace.projects == [featureProjectPath])
        #expect(GraphTraverser(graph: gotGraph).schemes().contains(where: { $0.name == "AppTests" }) == false)
    }

    @Test func map_removes_an_emptied_project_whose_scheme_only_keeps_a_hand_written_test_plan_without_targets() throws {
        // Given: the game project's scheme builds its pruned app and references a hand-written plan that lists
        // no test targets. The project declares a local package that no kept target uses.
        let gameProjectPath = try AbsolutePath(validating: "/Game")
        let featureProjectPath = try AbsolutePath(validating: "/Feature")

        let game = Target.test(name: "Game", product: .app, metadata: .metadata(tags: ["tuist:prunable"]))
        let featureTests = Target.test(name: "FeatureTests", product: .unitTests)

        let gameProject = Project.test(
            path: gameProjectPath,
            targets: [game],
            packages: [.local(path: try AbsolutePath(validating: "/Game/Packages/MissingManifest"))],
            schemes: [
                Scheme.test(
                    name: "Game",
                    buildAction: .test(targets: [.init(projectPath: gameProjectPath, name: game.name)]),
                    testAction: .test(
                        targets: [],
                        testPlans: [
                            TestPlan(
                                path: try AbsolutePath(validating: "/Game/GameTests.xctestplan"),
                                testTargets: [],
                                isDefault: true
                            ),
                        ]
                    ),
                    runAction: nil
                ),
            ]
        )
        let featureProject = Project.test(path: featureProjectPath, targets: [featureTests])

        let graph = Graph.test(
            path: featureProjectPath,
            workspace: Workspace.test(projects: [gameProjectPath, featureProjectPath]),
            projects: [
                gameProjectPath: gameProject,
                featureProjectPath: featureProject,
            ],
            dependencies: [
                .target(name: game.name, path: gameProjectPath): [
                    .packageProduct(path: gameProjectPath, product: "MissingManifest", type: .runtime),
                ],
            ]
        )

        // When
        let (gotGraph, _, _) = try subject.map(graph: graph, environment: MapperEnvironment())

        // Then
        #expect(gotGraph.projects[gameProjectPath] == nil)
        #expect(gotGraph.workspace.projects == [featureProjectPath])
        #expect(GraphTraverser(graph: gotGraph).schemes().contains(where: { $0.name == "Game" }) == false)
    }
}

@Suite(.coverageAttribution)
struct TreeShakePrunedTargetsGraphMapperPackageTests {
    private let subject = TreeShakePrunedTargetsGraphMapper()

    @Test func map_keeps_the_packages_of_a_removed_project_when_a_kept_target_reaches_their_products() throws {
        // Given
        let featureProjectPath = try AbsolutePath(validating: "/Feature")
        let supportProjectPath = try AbsolutePath(validating: "/Support")
        let otherProjectPath = try AbsolutePath(validating: "/Other")
        let feature = Target.test(name: "Feature", product: .staticFramework)
        let support = Target.test(
            name: "Support",
            product: .staticFramework,
            metadata: .metadata(tags: ["tuist:prunable"])
        )
        let other = Target.test(name: "Other", product: .staticFramework, metadata: .metadata(tags: ["tuist:prunable"]))
        let supportPackage = Package.local(config: .init(path: try AbsolutePath(validating: "/LocalPackage")))
        let supportProject = Project.test(
            path: supportProjectPath,
            targets: [support],
            packages: [supportPackage],
            schemes: [.test(
                name: "Support",
                buildAction: .test(targets: [.init(projectPath: supportProjectPath, name: "Support")])
            )]
        )
        let otherProject = Project.test(
            path: otherProjectPath,
            targets: [other],
            packages: [.remote(url: "https://github.com/tuist/other", requirement: .exact("1.0.0"))]
        )
        let supportXCFramework = GraphDependency.testXCFramework(path: "/cache/Support.xcframework", linking: .static)
        let graph = Graph.test(
            path: featureProjectPath,
            workspace: Workspace.test(projects: [featureProjectPath, supportProjectPath, otherProjectPath]),
            projects: [
                featureProjectPath: Project.test(path: featureProjectPath, targets: [feature]),
                supportProjectPath: supportProject,
                otherProjectPath: otherProject,
            ],
            dependencies: [
                .target(name: feature.name, path: featureProjectPath): [supportXCFramework],
                supportXCFramework: [.packageProduct(path: supportProjectPath, product: "Analytics", type: .runtime)],
                .target(name: other.name, path: otherProjectPath): [
                    .packageProduct(path: otherProjectPath, product: "Other", type: .runtime),
                ],
            ]
        )

        // When
        let (gotGraph, _, _) = try subject.map(graph: graph, environment: MapperEnvironment())

        // Then
        let gotSupportProject = try #require(gotGraph.projects[supportProjectPath])
        #expect(gotSupportProject.targets.isEmpty)
        #expect(gotSupportProject.schemes.isEmpty)
        #expect(gotSupportProject.packages == [supportPackage])
        #expect(gotGraph.projects[otherProjectPath] == nil)
        #expect(Set(gotGraph.workspace.projects) == [featureProjectPath, supportProjectPath])
    }
}

@Suite(.coverageAttribution)
struct TreeShakePrunedTargetsGraphMapperBuildForTests {
    private let subject = TreeShakePrunedTargetsGraphMapper()

    @Test
    func map_removes_build_for_options_for_pruned_build_targets() throws {
        let path = try AbsolutePath(validating: "/project")
        let prunedTarget = Target.test(name: "Pruned", metadata: .metadata(tags: ["tuist:prunable"]))
        let keptTarget = Target.test(name: "Kept")
        let prunedTargetReference = TargetReference(projectPath: path, name: prunedTarget.name)
        let keptTargetReference = TargetReference(projectPath: path, name: keptTarget.name)
        let scheme = Scheme.test(
            name: "Scheme",
            buildAction: BuildAction(
                targets: [prunedTargetReference, keptTargetReference],
                buildFor: [
                    prunedTargetReference: [.testing],
                    keptTargetReference: [.running],
                ]
            )
        )
        let project = Project.test(path: path, targets: [prunedTarget, keptTarget], schemes: [scheme])
        let graph = Graph.test(
            path: path,
            projects: [path: project],
            dependencies: [:]
        )

        let (gotGraph, _, _) = try subject.map(graph: graph, environment: MapperEnvironment())

        let gotScheme = try #require(gotGraph.projects[path]?.schemes.first)
        let gotBuildAction = try #require(gotScheme.buildAction)
        #expect(gotBuildAction.targets == [keptTargetReference])
        #expect(gotBuildAction.buildFor == [keptTargetReference: [.running]])
    }
}

@Suite(.coverageAttribution)
struct TreeShakePrunedTargetsGraphMapperExecutableTests {
    private let subject = TreeShakePrunedTargetsGraphMapper()
    private let path = AbsolutePath.root.appending(component: "project")

    @Test(arguments: [false, true])
    func map_clears_pruned_executables_without_changing_surviving_actions(isWorkspaceScheme: Bool) throws {
        let demo = TargetReference(projectPath: path, name: "Demo")
        let library = TargetReference(projectPath: path, name: "Library")
        let unitTests = TargetReference(projectPath: path, name: "LibraryUnitTests")
        let scheme = Scheme(
            name: "Library",
            shared: true,
            hidden: true,
            buildAction: .test(targets: [library]),
            testAction: .test(targets: [TestableTarget(target: unitTests)]),
            runAction: .test(executable: demo),
            profileAction: .test(executable: demo)
        )
        let graph = graph(scheme: scheme, isWorkspaceScheme: isWorkspaceScheme)

        let (gotGraph, _, _) = try subject.map(graph: graph, environment: MapperEnvironment())

        let gotScheme = try #require(
            isWorkspaceScheme ? gotGraph.workspace.schemes.first : gotGraph.projects[path]?.schemes.first
        )
        var expectedScheme = scheme
        expectedScheme.runAction?.executable = nil
        expectedScheme.profileAction?.executable = nil
        #expect(gotScheme == expectedScheme)
        let gotProject = try #require(gotGraph.projects[path])
        #expect(Set(gotProject.targets.keys) == ["Library", "LibraryUnitTests"])
    }

    @Test(arguments: [false, true], ["Library", "Missing", nil] as [String?])
    func map_keeps_executables_that_were_not_pruned(isWorkspaceScheme: Bool, executableName: String?) throws {
        let executable = executableName.map { TargetReference(projectPath: path, name: $0) }
        let scheme = Scheme(
            name: "Library",
            buildAction: .test(targets: [TargetReference(projectPath: path, name: "Library")]),
            runAction: .test(executable: executable),
            profileAction: .test(executable: executable)
        )
        let graph = graph(scheme: scheme, isWorkspaceScheme: isWorkspaceScheme)

        let (gotGraph, _, _) = try subject.map(graph: graph, environment: MapperEnvironment())

        let gotScheme = try #require(
            isWorkspaceScheme ? gotGraph.workspace.schemes.first : gotGraph.projects[path]?.schemes.first
        )
        #expect(gotScheme == scheme)
    }

    @Test(arguments: [false, true])
    func map_keeps_a_file_path_scheme_after_pruning_its_target_executable(isWorkspaceScheme: Bool) throws {
        let filePath = path.appending(component: "runner")
        let scheme = Scheme(
            name: "Runner",
            runAction: .test(executable: TargetReference(projectPath: path, name: "Demo"), filePath: filePath)
        )
        let graph = graph(scheme: scheme, isWorkspaceScheme: isWorkspaceScheme)

        let (gotGraph, _, _) = try subject.map(graph: graph, environment: MapperEnvironment())

        let gotScheme = try #require(
            isWorkspaceScheme ? gotGraph.workspace.schemes.first : gotGraph.projects[path]?.schemes.first
        )
        var expectedScheme = scheme
        expectedScheme.runAction?.executable = nil
        #expect(gotScheme == expectedScheme)
    }

    private func graph(scheme: Scheme, isWorkspaceScheme: Bool) -> Graph {
        let project = Project.test(
            path: path,
            targets: [
                .test(name: "Demo", product: .app, metadata: .metadata(tags: ["tuist:prunable"])),
                .test(name: "Library", product: .framework),
                .test(name: "LibraryUnitTests", product: .unitTests),
            ],
            schemes: isWorkspaceScheme ? [] : [scheme]
        )
        return Graph.test(
            path: path,
            workspace: .test(projects: [path], schemes: isWorkspaceScheme ? [scheme] : []),
            projects: [path: project],
            dependencies: [:]
        )
    }
}

@Suite(.coverageAttribution)
struct GeneratedTestPlanCoveragePruningTests {
    @Test(arguments: [([], true, []), (["Cached"], false, []), (["Cached", "Source"], true, ["Source"])])
    func pruning_does_not_broaden_coverage(
        selection: [String], expectedCoverage: Bool, expectedSelection: [String]
    ) throws {
        let path = try AbsolutePath(validating: "/Project")
        let cached = Target.test(name: "Cached", metadata: .metadata(tags: ["tuist:prunable"]))
        let source = Target.test(name: "Source")
        let tests = Target.test(name: "Tests", product: .unitTests)
        let plan = TestPlan(
            path: path.appending(component: "Plan.xctestplan"),
            testTargets: [.init(target: .init(projectPath: path, name: "Tests"))],
            isDefault: true,
            kind: .generated,
            coverage: true,
            codeCoverageTargets: selection.map { .init(projectPath: path, name: $0) },
            language: "fr",
            region: "NZ"
        )
        let project = Project.test(
            path: path,
            targets: [cached, source, tests],
            schemes: [Scheme(name: "Scheme", testAction: .test(testPlans: [plan]))]
        )

        let (graph, _, _) = try TreeShakePrunedTargetsGraphMapper().map(
            graph: .test(projects: [path: project]), environment: MapperEnvironment()
        )

        let survivingPlan = try #require(graph.projects[path]?.schemes.first?.testAction?.testPlans?.first)
        #expect(survivingPlan.testTargets.map(\.target.name) == ["Tests"])
        #expect(survivingPlan.kind == .generated)
        #expect(survivingPlan.coverage == expectedCoverage)
        #expect(survivingPlan.codeCoverageTargets.map(\.name) == expectedSelection)
        #expect(survivingPlan.language == "fr")
        #expect(survivingPlan.region == "NZ")
    }
}
