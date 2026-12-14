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
        selectiveTesting: .selectiveTesting(strategy: .coverage())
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
            packageManifestEnvironment: .automatic
        )
    )
)
