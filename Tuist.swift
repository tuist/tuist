import ProjectDescription

let tuist = Tuist(
    fullHandle: "tuist/tuist",
    testInsights: .testInsights(
        // The CLI and the app compile only these, plus the local Swift packages the CLI adds
        // itself, and their tests read fixtures from `examples/xcode`. The root's files keep the
        // manifests and `.xcode-version` tracked. Other products' Xcode projects (`luft/apple`,
        // for example) then neither show in this coverage nor make selection run everything.
        coverage: .coverage(
            upload: true,
            paths: [
                "*",
                "Tuist/**",
                "cli/**",
                "app/**",
                "swifterpm/**",
                "server/native/xcresult_nif/**",
                "examples/xcode/**",
            ]
        ),
        // Only acceptance tests read the `examples/xcode` fixtures, and they record no evidence,
        // so selection runs them anyway. A fixture's manifests or test plans would otherwise
        // match Xcode's default tracked files and make every unit test run.
        selectiveTesting: .selectiveTesting(strategy: .coverage(trackedFiles: ["!examples/**"]))
    ),
    project: .tuist(
        generationOptions: .options(
            optionalAuthentication: true,
            disableSandbox: true,
            enableCaching: Environment.enableCaching.getBoolean(default: false),
            coverage: .coverage(enabled: true, prefixMapping: true)
        ),
        installOptions: .options(
            passthroughSwiftPackageManagerArguments: [
                "--replace-scm-with-registry",
            ],
            // No manifest of ours reads these. Left visible, they differ between CI
            // and remote builds (the CI provider markers and the tools each installs),
            // so remote builds never reused the manifests and lockfile validation CI's
            // `.build` volume keeps.
            packageManifestEnvironment: .automatic(excluding: [
                "GITHUB_ACTIONS", "RUNNER_*", "ACTIONS_*",
                "PATH", "JAVA_HOME", "MISE_*",
                "TUIST_ENABLE_CACHING", "TUIST_URL",
                // Tuist Runners' per-host and per-job values, for CLIs that keep them.
                "TUIST_RUNNER_*", "TUIST_JOB_*",
            ])
        )
    )
)
