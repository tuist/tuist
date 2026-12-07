import ProjectDescription
import ProjectDescriptionHelpers

let baseSettings: SettingsDictionary = [:]

func debugSettings() -> SettingsDictionary {
    var settings = baseSettings
    settings["ENABLE_TESTABILITY"] = "YES"
    return settings
}

func inspectBuildPostAction(target: TargetReference) -> ExecutionAction {
    .executionAction(
        title: "Inspect build",
        scriptText: """
        eval "$($HOME/.local/bin/mise activate -C $SRCROOT bash --shims)"

        tuist inspect build
        """,
        target: target
    )
}

func inspectTestPostAction(target: TargetReference) -> ExecutionAction {
    .executionAction(
        title: "Inspect test",
        scriptText: """
        eval "$($HOME/.local/bin/mise activate -C $SRCROOT bash --shims)"

        tuist inspect test
        """,
        target: target
    )
}

func releaseSettings() -> SettingsDictionary {
    baseSettings
}

func launchArgumentsFor(_ module: Module) -> [LaunchArgument] {
    switch module {
    case .tuist:
        return [
            .launchArgument(name: "install", isEnabled: false),
            .launchArgument(name: "generate", isEnabled: false),
            .launchArgument(name: "--no-open", isEnabled: false),
        ]
    default:
        return []
    }
}

// The canary account the acceptance tests sign in with is not set here: scheme variables are baked
// into the .xctestrun that CI uploads between its build and test jobs. CI passes it at test time as
// TEST_RUNNER_TUIST_AUTH_EMAIL and TEST_RUNNER_TUIST_AUTH_PASSWORD from repository secrets. Runs
// without it (fork pull requests) set TEST_RUNNER_TUIST_ACCEPTANCE_SKIP_CANARY=1 to cancel the
// tests that sign in; anywhere else a missing account fails them.
func acceptanceTestsEnvironmentVariables() -> [String: EnvironmentVariable] {
    [
        "TUIST_CONFIG_SRCROOT": "$(SRCROOT)",
        "TUIST_FRAMEWORK_SEARCH_PATHS": "$(FRAMEWORK_SEARCH_PATHS)",
    ]
}

/// Unit test targets whose Swift Testing suites carry `.coverageAttribution`, so each test records
/// its own coverage evidence for test selection. Attribution needs tests that don't overlap in one
/// process, so these targets run serially. They're Swift-Testing-heavy and quick enough to serialize;
/// the slowest targets (TuistGeneratorTests, TuistKitTests, SwifterPMCoreTests) stay parallel.
let serialCoverageAttributionTestTargets: Set<String> = [
    "TuistAndroidTests", "TuistAuthCommandTests", "TuistAutomationTests", "TuistBuildCommandTests",
    "TuistCASAnalyticsTests", "TuistCacheCommandTests", "TuistCITests", "TuistConfigLoaderTests",
    "TuistCoverageCommandTests", "TuistDependenciesTests", "TuistHARTests", "TuistHasherTests",
    "TuistInitCommandTests", "TuistJobSummaryTests", "TuistLoggingTests", "TuistMachineMetricsTests",
    "TuistOIDCTests", "TuistPluginTests", "TuistSnapshotsCommandTests", "TuistTestCommandTests",
    "TuistTestSupportTests", "TuistUserInputReaderTests", "TuistXcodeBuildProductsTests",
    "TuistXcodeProjectOrWorkspacePathLocatorTests", "XcodeGraphMapperTests", "XcodeGraphTests",
    "XcodeMetadataTests",
]

func tuistTestUnitTargets() -> [TestableTarget] {
    var unitTestTargets: [TestableTarget] = Module.allCases.flatMap(\.unitTestTargets).map {
        .testableTarget(
            target: .target($0.name),
            parallelization: serialCoverageAttributionTestTargets.contains($0.name) ? .disabled : .enabled
        )
    }
    if Module.includeEE() {
        unitTestTargets.append(.testableTarget(target: .target("TuistCacheEETests"), parallelization: .enabled))
    }
    return unitTestTargets
}

func schemes() -> [Scheme] {
    var schemes: [Scheme] = [
        .scheme(
            name: "Tuist-Workspace",
            buildAction: .buildAction(
                targets: Module.allCases.flatMap(\.targets).map(\.name).sorted().map {
                    .target($0)
                } + (Module.includeEE() ? [.target("TuistCacheEE"), .target("TuistCacheEETests")] : []),
                postActions: [
                    inspectBuildPostAction(target: "tuist"),
                ],
                runPostActionsOnFailure: true
            ),
            testAction: .targets(
                Module.allCases.flatMap(\.testTargets).map {
                    .testableTarget(target: .target($0.name))
                } + (Module.includeEE() ? [.testableTarget(target: .target("TuistCacheEETests"))] : []),
                postActions: [
                    inspectTestPostAction(target: "tuist"),
                ]
            ),
            runAction: .runAction(
                arguments: .arguments(
                    environmentVariables: acceptanceTestsEnvironmentVariables()
                )
            )
        ),
        .scheme(
            name: "TuistAcceptanceTests",
            buildAction: .buildAction(
                targets: Module.allCases.flatMap(\.acceptanceTestTargets).map(\.name).sorted()
                    .map { .target($0) } + [.target(Module.serverAcceptanceTestsTargetName)]
                    + (Module.includeEE() ? [.target("TuistCacheEEAcceptanceTests")] : []),
                postActions: [
                    inspectBuildPostAction(target: "TuistKitAcceptanceTests"),
                ],
                runPostActionsOnFailure: true
            ),
            testAction: .targets(
                Module.allCases.flatMap(\.acceptanceTestTargets).map {
                    .testableTarget(target: .target($0.name), parallelization: .enabled)
                } + [.testableTarget(target: .target(Module.serverAcceptanceTestsTargetName), parallelization: .enabled)]
                    + (Module.includeEE() ? [.testableTarget(target: .target("TuistCacheEEAcceptanceTests"), parallelization: .enabled)] : []),
                postActions: [
                    inspectTestPostAction(target: "TuistKitAcceptanceTests"),
                ]
            ),
            runAction: .runAction(
                arguments: .arguments(
                    environmentVariables: acceptanceTestsEnvironmentVariables()
                )
            )
        ),
        .scheme(
            name: "TuistUnitTests",
            buildAction: .buildAction(
                targets: Module.allCases.flatMap(\.unitTestTargets).map(\.name).sorted()
                    .map { .target($0) } + (Module.includeEE() ? [.target("TuistCacheEETests")] : []),
                postActions: [
                    inspectBuildPostAction(target: "TuistKitTests"),
                ],
                runPostActionsOnFailure: true
            ),
            testAction: .targets(
                tuistTestUnitTargets(),
                attachDebugger: false,
                postActions: [
                    inspectTestPostAction(target: "TuistKitTests"),
                ],
                options: .options(
                    language: "en"
                )
            ),
            runAction: .runAction(
                arguments: .arguments(
                    environmentVariables: [
                        "TUIST_CONFIG_SRCROOT": "$(SRCROOT)",
                        "TUIST_FRAMEWORK_SEARCH_PATHS": "$(FRAMEWORK_SEARCH_PATHS)",
                    ]
                )
            )
        ),
        .scheme(
            name: "ProjectDescription",
            buildAction: .buildAction(
                targets: [.target(Module.projectDescription.targetName)],
                postActions: [
                    inspectBuildPostAction(target: "tuist"),
                ],
                runPostActionsOnFailure: true
            ),
            testAction: nil,
            runAction: nil
        ),
    ]

    // What .github/workflows/server-production-deployment.yml runs against the freshly deployed
    // canary before promoting to production. Deliberately a chosen set rather than the whole
    // acceptance suite: it has to stay short enough to sit on the promotion path, and broad enough
    // that a change which breaks a headline feature cannot promote green. Add a target here when a
    // feature is important enough that shipping it broken is worse than a slower deploy.
    schemes.append(.scheme(
        name: "TuistServerProductionDeployAcceptanceTests",
        buildAction: .buildAction(
            targets: [.target(Module.serverAcceptanceTestsTargetName)]
                + (Module.includeEE() ? [.target("TuistCacheEEAcceptanceTests")] : []),
            postActions: [
                inspectBuildPostAction(target: TargetReference(stringLiteral: Module.serverAcceptanceTestsTargetName)),
            ],
            runPostActionsOnFailure: true
        ),
        // xcodebuild hands out one xctest worker per target, and Swift Testing parallelises the
        // suites and cases inside each. Two targets therefore run at two workers, which is the
        // ceiling TuistAcceptanceTests already runs at on the same fleet after the worker cap in
        // tuist-project-tests.yml, against the same EE target and the same cases. tuist/tuist#12512 measured the
        // oversubscription that cap exists to prevent, but it measured the whole 207-test suite at
        // 16x concurrency; this plan is 16 tests and does not add a worker beyond that ceiling.
        testAction: .targets(
            [.testableTarget(target: .target(Module.serverAcceptanceTestsTargetName), parallelization: .enabled)]
                + (
                    Module.includeEE()
                        ? [.testableTarget(target: .target("TuistCacheEEAcceptanceTests"), parallelization: .enabled)]
                        : []
                ),
            postActions: [
                inspectTestPostAction(target: TargetReference(stringLiteral: Module.serverAcceptanceTestsTargetName)),
            ],
            // Explicit, so Tuist.swift's `coverage` option doesn't turn it on: this plan sits on the
            // production promotion path, where coverage's overhead buys nothing.
            options: .options(
                language: "en",
                coverage: false
            )
        ),
        runAction: .runAction(
            arguments: .arguments(
                environmentVariables: acceptanceTestsEnvironmentVariables()
            )
        )
    ))

    if Module.includeEE() {
        schemes.append(.scheme(
            name: "TuistCacheEEAcceptanceTests",
            buildAction: .buildAction(
                targets: [.target("TuistCacheEEAcceptanceTests")],
                postActions: [
                    inspectBuildPostAction(target: "TuistCacheEEAcceptanceTests"),
                ],
                runPostActionsOnFailure: true
            ),
            testAction: .targets(
                [.testableTarget(target: .target("TuistCacheEEAcceptanceTests"))],
                postActions: [
                    inspectTestPostAction(target: "TuistCacheEEAcceptanceTests"),
                ],
                options: .options(
                    language: "en"
                )
            ),
            runAction: .runAction(
                arguments: .arguments(
                    environmentVariables: acceptanceTestsEnvironmentVariables()
                )
            )
        ))
        // Not part of TuistAcceptanceTests or the deploy scheme yet: canary doesn't serve coverage-based
        // test selection until the server side deploys.
        schemes.append(.scheme(
            name: "TuistCoverageSelectionAcceptanceTests",
            buildAction: .buildAction(targets: [.target("TuistCoverageSelectionAcceptanceTests")]),
            testAction: .targets(
                [.testableTarget(target: .target("TuistCoverageSelectionAcceptanceTests"))],
                // Explicit, so Tuist.swift's `coverage` option doesn't turn it on.
                options: .options(language: "en", coverage: false)
            ),
            runAction: .runAction(
                arguments: .arguments(
                    environmentVariables: acceptanceTestsEnvironmentVariables()
                )
            )
        ))
        schemes.append(.scheme(
            name: "TuistCacheEEUnitTests",
            buildAction: .buildAction(
                targets: [.target("TuistCacheEETests")],
                postActions: [
                    inspectBuildPostAction(target: "TuistCacheEEUnitTests"),
                ],
                runPostActionsOnFailure: true
            ),
            testAction: .targets(
                [.testableTarget(target: .target("TuistCacheEETests"))],
                postActions: [
                    inspectTestPostAction(target: "TuistCacheEETests"),
                ],
                options: .options(
                    language: "en"
                )
            ),
            runAction: .runAction(
                arguments: .arguments(
                    environmentVariables: [
                        "TUIST_CONFIG_SRCROOT": "$(SRCROOT)",
                        "TUIST_FRAMEWORK_SEARCH_PATHS": "$(FRAMEWORK_SEARCH_PATHS)",
                    ]
                )
            )
        ))
    }
    schemes.append(
        contentsOf: Module.allCases.filter(\.isRunnable).map {
            .scheme(
                name: $0.targetName,
                buildAction: .buildAction(
                    targets: [.target($0.targetName)],
                    postActions: [
                        inspectBuildPostAction(target: TargetReference(stringLiteral: $0.targetName)),
                    ],
                    runPostActionsOnFailure: true
                ),
                runAction: .runAction(
                    executable: .target($0.targetName),
                    arguments: .arguments(
                        environmentVariables: [
                            "TUIST_CONFIG_SRCROOT": "$(SRCROOT)",
                            "TUIST_FRAMEWORK_SEARCH_PATHS": "$(FRAMEWORK_SEARCH_PATHS)",
                        ],
                        launchArguments: launchArgumentsFor($0)
                    )
                )
            )
        }
    )

    schemes.append(
        contentsOf: (Module.allCases
            .compactMap(\.acceptanceTestsTargetName) + [Module.serverAcceptanceTestsTargetName]
            + (Module.includeEE() ? ["TuistCacheEEAcceptanceTests"] : [])
        ).map {
            .scheme(
                name: $0,
                hidden: true,
                buildAction: .buildAction(
                    targets: [.target($0)],
                    postActions: [
                        inspectBuildPostAction(target: TargetReference(stringLiteral: $0)),
                    ],
                    runPostActionsOnFailure: true
                ),
                testAction: .targets(
                    [.testableTarget(target: .target($0))],
                    postActions: [
                        inspectTestPostAction(target: TargetReference(stringLiteral: $0)),
                    ]
                ),
                runAction: .runAction(
                    arguments: .arguments(
                        environmentVariables: acceptanceTestsEnvironmentVariables()
                    )
                )
            )
        }
    )

    schemes.append(.scheme(
        name: "TuistProcessSchemeIntegration",
        buildAction: .buildAction(
            targets: ["TuistProcessSchemeIntegration"],
            postActions: [.executionAction(
                title: "Verify process runners in a scheme post-action",
                scriptText: """
                if [ -n "$TUIST_PROCESS_TEST_OUTPUT" ]; then
                    "$BUILT_PRODUCTS_DIR/TuistProcessSchemeIntegration" post-action "$TUIST_PROCESS_TEST_OUTPUT"
                fi
                """,
                target: "TuistProcessSchemeIntegration"
            )]
        )
    ))

    return schemes
}

let project = Project(
    name: "Tuist",
    options: .options(
        automaticSchemesOptions: .disabled,
        textSettings: .textSettings(usesTabs: false, indentWidth: 4, tabWidth: 4)
    ),
    settings: .settings(
        configurations: [
            .debug(name: "Debug", settings: debugSettings(), xcconfig: nil),
            .release(name: "Release", settings: releaseSettings(), xcconfig: nil),
        ]
    ),
    targets: Module.allTargets() + [.target(
        name: "TuistProcessSchemeIntegration",
        destinations: [.mac],
        product: .commandLineTool,
        bundleId: "dev.tuist.ProcessSchemeIntegration",
        deploymentTargets: .macOS("15.0"),
        buildableFolders: [.folder("cli/Tests/Fixtures/ProcessSchemeIntegration", exceptions: [.exception(excluded: ["*.sh"])])],
        dependencies: [.target(name: "TuistProcess")]
    )],
    schemes: schemes(),
    additionalFiles: []
)
