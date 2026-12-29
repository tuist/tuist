package dev.tuist.gradle

import dev.tuist.gradle.api.model.Shard
import org.gradle.api.Action
import org.gradle.api.IsolatedAction
import org.gradle.api.Plugin
import org.gradle.api.Project
import org.gradle.api.configuration.BuildFeatures
import org.gradle.api.flow.FlowScope
import org.gradle.api.initialization.Settings
import org.gradle.api.logging.Logger
import org.gradle.api.logging.Logging
import org.gradle.api.tasks.testing.Test
import javax.inject.Inject

/**
 * Main Tuist Gradle Settings Plugin.
 *
 * This plugin integrates Gradle projects with Tuist services including
 * remote build caching and analytics.
 *
 * Usage in settings.gradle.kts:
 * ```
 * plugins {
 *     id("dev.tuist") version "0.22.0"
 * }
 *
 * tuist {
 *     // Optional: if not set, the project is read from tuist.toml
 *     // project = "account/project"
 *
 *     uploadInBackground = true // default: true locally, false on CI
 *
 *     network {
 *         proxy = false
 *     }
 *
 *     buildCache {
 *         enabled = true
 *         push = System.getenv("CI") != null
 *     }
 *
 *     coverage {
 *         enabled = true
 *     }
 *
 *     selectiveTesting {
 *         strategy = "coverage" // optional: skip the tests a change can't affect
 *     }
 * }
 * ```
 */

/**
 * Shared configuration passed from the settings plugin to project-level feature plugins.
 */
data class TuistGradleConfig(
    val url: String,
    val project: String?,
    val network: Network,
    val uploadInBackground: Boolean? = null,
    val testQuarantineEnabled: Boolean? = null,
    val stressNewTestsMode: String? = null,
    val stressRepetition: StressRepetitionContext? = null,
    val customMetadata: BuildCustomMetadata = BuildCustomMetadata(),
    val actorId: String? = null,
    val rootProjectName: String = "",
    val projectPaths: List<String> = listOf(":"),
    val shard: Shard? = null,
    val shardIndex: Int? = null,
    val coverageEnabled: Boolean = false,
    /** Whether a run with coverage reports per-test evidence too: coverage scoped to tests (`coverage { scope }`, `test` by default under the coverage strategy, `TUIST_TEST_COVERAGE_SCOPE`). */
    val coverageEvidence: Boolean = false,
    /** Whether the build set the coverage scope itself, which wins over the one the server's run policy answers. */
    val coverageScopeExplicit: Boolean = false,
    /** Whether coverage also records what the Gradle TestKit builds of tests run (`coverage { testKit }`). */
    val coverageTestKit: Boolean = true,
    /**
     * Whether the build selects its tests by coverage: the `coverage` strategy, with
     * `TUIST_TEST_SELECTIVE_TESTING` not turning it off. Coverage doesn't need to be on: a build
     * without it selects from the evidence other builds recorded.
     */
    val testSelection: Boolean = false,
    /** Each module, named as test insights names it, and its directory relative to the root project's. */
    val moduleDirectories: Map<String, String> = emptyMap(),
    /** The tracked-file patterns `selectiveTesting { trackedFiles }` declares, relative to the root project. */
    val trackedFiles: List<String> = emptyList(),
    /** The coverage paths `coverage { paths }` declares, relative to the root project, without what [CoveragePaths] adds. */
    val coveragePaths: List<String> = emptyList(),
    val snapshots: Snapshots? = null
) {
    data class Network(val proxy: Boolean)

    /** Hosted snapshot testing, when `tuist { snapshots { enabled = true } }`. */
    data class Snapshots(
        val set: String?,
        val directory: String?,
        val failOnChanges: Boolean,
        val diffThreshold: Double?,
        val generatePreviewTests: Boolean,
        val previewPackageTrees: List<String>,
        val includePrivatePreviews: Boolean,
        val previewTheme: String?
    )

    companion object {
        internal const val EXTRA_PROPERTY_KEY = "tuist.config"
        internal const val STRESS_MODE_ENV = "TUIST_TEST_STRESS_NEW_TESTS"
        internal const val STRESS_FILTERS_PROPERTY = "tuist.stressNewTests.filters"
        internal const val STRESS_OUTPUT_PROPERTY = "tuist.stressNewTests.output"

        fun from(settings: Settings, extension: TuistExtension): TuistGradleConfig {
            val coverageEnabled = CoverageSettings.enabled(
                environmentValue = System.getenv(CoverageSettings.ENVIRONMENT_VARIABLE),
                extensionValue = extension.coverage.enabled
            )
            return TuistGradleConfig(
                url = ServerUrlResolver.resolve(
                    extensionUrl = extension.url,
                    projectDir = settings.settingsDir
                ),
                project = extension.project.ifBlank { null },
                network = Network(
                    proxy = EnvironmentProxyResolver.resolve(
                        extensionProxy = extension.network.proxy,
                        projectDir = settings.settingsDir
                    )
                ),
                uploadInBackground = extension.uploadInBackground,
                actorId = extension.buildInsights.actorId,
                testQuarantineEnabled = extension.testQuarantine.enabled,
                stressNewTestsMode = StressNewTestsMode.resolve(
                    environmentValue = System.getenv(STRESS_MODE_ENV),
                    extensionValue = extension.stressNewTests.mode
                ),
                stressRepetition = StressRepetitionContext.from(settings.startParameter.projectProperties),
                customMetadata = BuildCustomMetadata(
                    tags = extension.buildInsights.tags,
                    values = extension.buildInsights.values
                ),
                rootProjectName = settings.rootProject.name,
                projectPaths = projectPaths(settings.rootProject),
                coverageEnabled = coverageEnabled,
                coverageEvidence = CoverageSettings.testScope(
                    environmentValue = System.getenv(CoverageSettings.SCOPE_ENVIRONMENT_VARIABLE),
                    extensionValue = extension.coverage.scope,
                    selectsByCoverage = SelectiveTestingSettings.declaresCoverage(extension.selectiveTesting.strategy)
                ),
                coverageScopeExplicit = CoverageSettings.explicitTestScope(
                    environmentValue = System.getenv(CoverageSettings.SCOPE_ENVIRONMENT_VARIABLE),
                    extensionValue = extension.coverage.scope
                ) != null,
                coverageTestKit = extension.coverage.testKit ?: true,
                testSelection = SelectiveTestingSettings.declaresCoverage(extension.selectiveTesting.strategy) &&
                    !SelectiveTestingSettings.disabledByEnvironment(System.getenv(SelectiveTestingSettings.ENVIRONMENT_VARIABLE)) &&
                    SelectiveTestingSettings.selectsHere(
                        isCi = EnvironmentCIDetector().isCi(),
                        local = extension.selectiveTesting.local,
                        localEnvironmentValue = System.getenv(SelectiveTestingSettings.LOCAL_ENVIRONMENT_VARIABLE)
                    ),
                trackedFiles = extension.selectiveTesting.trackedFiles.toList(),
                coveragePaths = extension.coverage.paths.toList(),
                moduleDirectories = projectDescriptors(settings.rootProject).associate { descriptor ->
                    val module = if (descriptor.path == ":") settings.rootProject.name else descriptor.path
                    module to descriptor.projectDir.relativeTo(settings.rootProject.projectDir).invariantSeparatorsPath
                },
                snapshots = extension.snapshots.takeIf { it.enabled }?.let {
                    Snapshots(
                        set = it.set,
                        directory = it.directory,
                        failOnChanges = it.failOnChanges,
                        diffThreshold = it.diffThreshold,
                        generatePreviewTests = it.previews.generateTests,
                        previewPackageTrees = it.previews.packageTrees.toList(),
                        includePrivatePreviews = it.previews.includePrivatePreviews,
                        previewTheme = it.previews.theme
                    )
                }
            )
        }

        private fun projectPaths(project: org.gradle.api.initialization.ProjectDescriptor): List<String> =
            projectDescriptors(project).map { it.path }

        private fun projectDescriptors(
            project: org.gradle.api.initialization.ProjectDescriptor
        ): List<org.gradle.api.initialization.ProjectDescriptor> =
            listOf(project) + project.children.flatMap(::projectDescriptors)

        fun from(project: org.gradle.api.Project): TuistGradleConfig? =
            project.extensions.extraProperties.let {
                if (it.has(EXTRA_PROPERTY_KEY)) it.get(EXTRA_PROPERTY_KEY) as? TuistGradleConfig else null
            }
    }
}

abstract class TuistPlugin @Inject constructor(
    private val buildFeatures: BuildFeatures,
    private val flowScope: FlowScope
) : Plugin<Settings> {

    private val logger: Logger = Logging.getLogger(TuistPlugin::class.java)

    override fun apply(settings: Settings) {
        if (StressRepetitionContext.from(settings.startParameter.projectProperties) == null) {
            settings.gradle.sharedServices.registerIfAbsent(
                "tuistMachineMetrics",
                TuistMachineMetricsService::class.java
            ) {}.get()
        }

        val extension = settings.extensions.create(
            "tuist",
            TuistExtension::class.java
        )

        settings.buildCache.registerBuildCacheService(
            TuistBuildCache::class.java,
            TuistBuildCacheServiceFactory::class.java
        )

        settings.gradle.settingsEvaluated {
            configure(settings, extension)
        }
    }

    private fun configure(settings: Settings, extension: TuistExtension) {
        val baseConfig = TuistGradleConfig.from(settings, extension)
        val shardIndexValue = settings.providers.environmentVariable("TUIST_SHARD_INDEX").orNull
        val shardIndex = shardIndexValue?.toIntOrNull()
        if (shardIndexValue != null && shardIndex == null && baseConfig.stressRepetition == null) {
            logger.warn("Tuist: TUIST_SHARD_INDEX is not a valid integer: $shardIndexValue")
        }
        val config = if (shardIndex != null && baseConfig.stressRepetition == null) {
            val shard = settings.providers.of(TuistShardValueSource::class.java) {
                parameters.serverUrl.set(baseConfig.url)
                baseConfig.project?.let { parameters.tuistProject.set(it) }
                parameters.useEnvironmentProxy.set(baseConfig.network.proxy)
                parameters.projectDir.set(settings.settingsDir)
                parameters.shardIndex.set(shardIndex)
                parameters.shardReference.set(settings.providers.environmentVariable("TUIST_SHARD_REFERENCE"))
            }.get()
            baseConfig.copy(shard = shard, shardIndex = shardIndex)
        } else baseConfig
        configureBuildCache(settings, config, extension.buildCache)
        configureTestSelection(settings, config, extension)
        settings.gradle.lifecycle.beforeProject(ConfigureTuistProject(config))
        settings.gradle.lifecycle.afterProject(PublishTuistTestModule())
        val projectLabel = config.project ?: "(from tuist.toml)"
        logger.lifecycle("Tuist: Build insights configured for $projectLabel")
        logger.lifecycle("Tuist: Test insights configured for $projectLabel")
        config.stressNewTestsMode?.let { mode ->
            logger.lifecycle("Tuist: Stress-testing new tests configured in $mode mode")
        }
        if (config.coverageEnabled) logger.lifecycle("Tuist: Code coverage configured")
    }

    /**
     * Selects an unsharded build's tests once its task graph is known, so only builds that run test
     * tasks ask, and the filters are configured before execution. A sharded build's plan job
     * selects instead (`tuistPrepareTestShards`), and its shards read their skip lists with their
     * shard. Selection reads every project's test source sets, so it needs every project configured.
     */
    private fun configureTestSelection(settings: Settings, config: TuistGradleConfig, extension: TuistExtension) {
        if (config.stressRepetition != null) return
        if (!config.testSelection) {
            if (!SelectiveTestingSettings.declaresCoverage(extension.selectiveTesting.strategy)) return
            if (SelectiveTestingSettings.disabledByEnvironment(System.getenv(SelectiveTestingSettings.ENVIRONMENT_VARIABLE))) {
                logger.lifecycle("Tuist: Coverage-based test selection is off for this build; every test runs.")
            } else {
                // A local build that doesn't select runs as plain Gradle would, so it says so quietly.
                logger.info(
                    "Tuist: Coverage-based test selection applies on CI; set selectiveTesting { local = true } or " +
                        "${SelectiveTestingSettings.LOCAL_ENVIRONMENT_VARIABLE}=1 to select in local builds."
                )
            }
            return
        }
        if (!TestSelectionSupport.supported(buildFeatures, settings.startParameter.isConfigureOnDemand)) {
            logger.lifecycle(TestSelectionSupport.UNSUPPORTED_MESSAGE)
            return
        }
        logger.lifecycle(
            if (config.coverageEnabled && config.coverageEvidence) "Tuist: Coverage-based test selection configured"
            else "Tuist: Coverage-based test selection configured; this build records no evidence (it needs coverage on and scoped to tests), " +
                "so the tests it passes are selected again until a build that records evidence passes them"
        )
        if (config.shardIndex != null) return
        flowScope.always(TestSelectionDecision.Forget::class.java) {}
        settings.gradle.taskGraph.whenReady {
            val testTasks = allTasks.filterIsInstance<Test>()
            if (testTasks.isEmpty()) return@whenReady
            val modules = testTasks.map { testModuleName(it.project) }.distinct().sorted()
            val testDirectories = ModuleTestDirectories.of(settings.gradle.rootProject)
            val skips = settings.providers.of(TuistTestSelectionValueSource::class.java) {
                parameters.serverUrl.set(config.url)
                config.project?.let { parameters.tuistProject.set(it) }
                parameters.useEnvironmentProxy.set(config.network.proxy)
                parameters.rootDirectory.set(settings.rootDir)
                parameters.rootProjectName.set(config.rootProjectName)
                parameters.modules.set(modules)
                parameters.moduleTestDirectories.set(testDirectories.mapValues { it.value.joinToString("\n") })
                parameters.trackedFiles.set(config.trackedFiles)
                parameters.coveragePaths.set(CoveragePaths.of(settings.gradle, config))
            }.get()
            testTasks.forEach { skips.apply(it, testModuleName(it.project), loadsFilter = !config.coverageEnabled) }
        }
    }

    private fun configureBuildCache(
        settings: Settings,
        config: TuistGradleConfig,
        buildCacheConfig: BuildCacheExtension
    ) {
        if (!buildCacheConfig.enabled) {
            logger.info("Tuist: Build cache is disabled.")
            return
        }

        settings.buildCache {
            remote(TuistBuildCache::class.java) {
                this.project = config.project
                this.url = config.url
                this.projectDir = settings.settingsDir.absolutePath
                this.useEnvironmentProxy = config.network.proxy
                isPush = buildCacheConfig.push
                this.allowInsecureProtocol = buildCacheConfig.allowInsecureProtocol
            }
        }

        val projectLabel = config.project ?: "(from tuist.toml)"
        logger.lifecycle("Tuist: Remote build cache configured for $projectLabel")
    }
}

private class ConfigureTuistProject(private val config: TuistGradleConfig) : IsolatedAction<Project> {
    override fun execute(project: Project) {
        project.extensions.extraProperties.set(TuistGradleConfig.EXTRA_PROPERTY_KEY, config)
        if (config.stressRepetition == null) {
            project.pluginManager.apply(TuistBuildInsightsPlugin::class.java)
            project.pluginManager.apply(TuistPreviewsPlugin::class.java)
        }
        project.pluginManager.apply(TuistTestInsightsPlugin::class.java)
        if (config.stressRepetition == null) {
            project.pluginManager.apply(TuistTestShardingPlugin::class.java)
            if (config.snapshots != null) project.pluginManager.apply(TuistSnapshotsPlugin::class.java)
        }
    }
}

/**
 * Main extension for configuring Tuist integration.
 */
open class TuistExtension {
    /**
     * The project identifier in format "account/project".
     * If not set, the plugin reads it from the tuist.toml file in the project root.
     */
    var project: String = ""

    @Deprecated("No longer used. The plugin resolves auth natively without the Tuist CLI.")
    var executablePath: String? = null

    /**
     * The base URL that points to the Tuist server. Defaults to https://tuist.dev.
     */
    var url: String = "https://tuist.dev"

    /**
     * Whether to upload build insights in the background. When null (default),
     * the upload runs in the background for local builds and in the foreground on CI
     * to ensure it completes before ephemeral agents exit.
     */
    var uploadInBackground: Boolean? = null

    /**
     * Network configuration.
     */
    val network: NetworkSettings = NetworkSettings()

    /**
     * Configure network settings.
     */
    fun network(action: Action<NetworkSettings>) {
        action.execute(network)
    }

    /**
     * Build cache configuration.
     */
    val buildCache: BuildCacheExtension = BuildCacheExtension()

    /**
     * Configure build cache settings.
     */
    fun buildCache(action: Action<BuildCacheExtension>) {
        action.execute(buildCache)
    }

    /**
     * Test quarantine configuration.
     */
    val testQuarantine: TestQuarantineExtension = TestQuarantineExtension()

    /**
     * Configure test quarantine settings.
     */
    fun testQuarantine(action: Action<TestQuarantineExtension>) {
        action.execute(testQuarantine)
    }

    /**
     * Stress gate for newly added tests.
     */
    val stressNewTests: StressNewTestsExtension = StressNewTestsExtension()

    /**
     * Configure the stress gate for newly added tests.
     */
    fun stressNewTests(action: Action<StressNewTestsExtension>) {
        action.execute(stressNewTests)
    }

    /**
     * Selective testing configuration.
     */
    val selectiveTesting: SelectiveTestingExtension = SelectiveTestingExtension()

    /**
     * Configure selective testing.
     */
    fun selectiveTesting(action: Action<SelectiveTestingExtension>) {
        action.execute(selectiveTesting)
    }

    /**
     * Code coverage configuration.
     */
    val coverage: CoverageExtension = CoverageExtension()

    /**
     * Configure code coverage.
     */
    fun coverage(action: Action<CoverageExtension>) {
        action.execute(coverage)
    }

    /**
     * Hosted snapshot testing configuration.
     */
    val snapshots: SnapshotsExtension = SnapshotsExtension()

    /**
     * Configure hosted snapshot testing.
     */
    fun snapshots(action: Action<SnapshotsExtension>) {
        action.execute(snapshots)
    }

    /**
     * Build insight metadata configuration.
     */
    val buildInsights: BuildInsightsExtension = BuildInsightsExtension()

    /**
     * Configure tags and key-value metadata for build insights.
     */
    fun buildInsights(action: Action<BuildInsightsExtension>) {
        action.execute(buildInsights)
    }
}

/**
 * Configuration for Tuist build cache feature.
 */
open class BuildCacheExtension {
    /**
     * Whether the build cache feature is enabled. Defaults to true.
     */
    var enabled: Boolean = true

    /**
     * Whether to push build outputs to the remote cache. Defaults to true.
     */
    var push: Boolean = true

    /**
     * Whether to allow insecure HTTP connections. Defaults to false.
     */
    var allowInsecureProtocol: Boolean = false
}

/**
 * Configuration for Tuist's network behavior.
 */
open class NetworkSettings {
    /**
     * Whether the plugin should use the proxy defined by `HTTPS_PROXY`/`HTTP_PROXY`.
     * When null (default), the plugin reads `[network].proxy` from `tuist.toml`
     * and otherwise falls back to `true`.
     */
    var proxy: Boolean? = null
}

/**
 * Configuration for test quarantine feature.
 * When enabled, quarantined (flaky) tests are automatically excluded from test runs.
 */
open class TestQuarantineExtension {
    /**
     * Whether test quarantine is enabled. When null (default), quarantine is
     * automatically enabled on CI and disabled for local builds.
     */
    var enabled: Boolean? = null
}

/**
 * Configuration for the stress gate for newly added tests. After the test tasks
 * run, the test cases that have never run in CI on the project's default branch
 * are rerun several times each, in a fresh process per repetition, and one that
 * proves flaky is reported (`report`) or fails the build (`enforce`).
 * Absent means off, in every environment; the `TUIST_TEST_STRESS_NEW_TESTS`
 * environment variable overrides the declared mode per invocation.
 */
open class StressNewTestsExtension {
    /**
     * `report` or `enforce`. When null (default), the gate does not run.
     */
    var mode: String? = null
}

/**
 * Configuration for hosted snapshot testing. In a project that applies Paparazzi, Tuist generates
 * a snapshot test for every Compose `@Preview`, and `recordPaparazzi<Variant>` uploads the images
 * with `tuistUploadSnapshots`. Tuist compares them with the baseline, the latest build on the
 * default branch the commit descends from, and the task fails on changes nobody approved yet.
 *
 * Next to each PNG, an optional JSON file with the same name sets its `display_name`, `group`,
 * `tags`, and `diff_threshold`, in the format Sentry's snapshot uploads use.
 */
open class SnapshotsExtension {
    /**
     * Whether snapshots are uploaded. Defaults to false. When on, the record tasks of Roborazzi and
     * Paparazzi upload after they run. With the generated preview tests, the debug unit test tasks
     * also upload in CI, so `./gradlew test` is enough there; `-Ptuist.snapshots=false` turns that
     * off, and `-Ptuist.snapshots=true` turns it on for local runs.
     */
    var enabled: Boolean = false

    /**
     * The snapshot set builds are compared within, such as `android-phone`. Defaults to the
     * Gradle project's path.
     */
    var set: String? = null

    /**
     * The directory with the PNGs to upload, relative to the Gradle project. Defaults to where the
     * generated preview tests write, or to Paparazzi's `src/test/snapshots/images` when
     * [SnapshotPreviewsExtension.generateTests] is off.
     */
    var directory: String? = null

    /** Whether the upload task waits for the comparison and fails on unapproved changes. Defaults to true. */
    var failOnChanges: Boolean = true

    /**
     * The share of an image's pixels, from 0 to 1, that may differ before it counts as changed,
     * for images whose JSON file sets no `diff_threshold`. Defaults to 0.
     */
    var diffThreshold: Double? = null

    /** Snapshot tests generated from Compose `@Preview`s. */
    val previews: SnapshotPreviewsExtension = SnapshotPreviewsExtension()

    fun previews(action: Action<SnapshotPreviewsExtension>) {
        action.execute(previews)
    }
}

/**
 * Generates a Paparazzi test that renders every Compose `@Preview` found with
 * ComposablePreviewScanner, so no one writes snapshot tests by hand.
 */
open class SnapshotPreviewsExtension {
    /** Whether the test is generated in projects that apply Paparazzi. Defaults to true. */
    var generateTests: Boolean = true

    /** The packages scanned for previews. Defaults to the Android namespace. */
    var packageTrees: List<String> = emptyList()

    /** Whether private `@Preview` functions are rendered too. Defaults to false. */
    var includePrivatePreviews: Boolean = false

    /** The Android theme Paparazzi renders previews in. Defaults to Paparazzi's. */
    var theme: String? = null
}

/**
 * Configuration for build insight tags, key-value metadata, and the shared build/test actor claim.
 */
open class BuildInsightsExtension {
    var actorId: String? = null

    @Deprecated("Credential-free reporting is discovered automatically from the self-hosted server.")
    var networkTrustedPublishing: Boolean = false

    private val configuredTags = mutableListOf<String>()
    private val configuredValues = mutableMapOf<String, String>()

    internal val tags: List<String> get() = configuredTags.toList()
    internal val values: Map<String, String> get() = configuredValues.toMap()

    fun tag(value: String) {
        configuredTags.add(value)
    }

    fun value(key: String, value: String) {
        configuredValues[key] = value
    }
}
