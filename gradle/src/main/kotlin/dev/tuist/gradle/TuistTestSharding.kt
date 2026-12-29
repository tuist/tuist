package dev.tuist.gradle

import com.google.gson.Gson
import dev.tuist.gradle.api.ShardsApi
import dev.tuist.gradle.api.model.CreateShardPlanParams1
import dev.tuist.gradle.api.model.Shard
import dev.tuist.gradle.api.model.ShardPlan
import okhttp3.OkHttpClient
import org.gradle.api.DefaultTask
import org.gradle.api.IsolatedAction
import org.gradle.api.Plugin
import org.gradle.api.Project
import org.gradle.api.configuration.BuildFeatures
import org.gradle.api.file.ConfigurableFileCollection
import org.gradle.api.file.DirectoryProperty
import org.gradle.api.logging.Logging
import org.gradle.api.provider.ListProperty
import org.gradle.api.provider.MapProperty
import org.gradle.api.provider.Property
import org.gradle.api.provider.Provider
import org.gradle.api.provider.ValueSource
import org.gradle.api.provider.ValueSourceParameters
import org.gradle.api.services.BuildService
import org.gradle.api.tasks.Input
import org.gradle.api.tasks.InputFiles
import org.gradle.api.tasks.Internal
import org.gradle.api.tasks.Optional
import org.gradle.api.tasks.PathSensitive
import org.gradle.api.tasks.PathSensitivity
import org.gradle.api.tasks.TaskAction
import org.gradle.api.tasks.WriteProperties
import org.gradle.api.tasks.testing.Test
import retrofit2.Call
import retrofit2.Retrofit
import retrofit2.converter.gson.GsonConverterFactory
import java.util.UUID
import java.util.Properties
import javax.inject.Inject

class TuistTestShardingService(
    private val shardsApi: ShardsApi,
    private val accountHandle: String,
    private val projectHandle: String,
    private val retryPolicy: RetryPolicy = RetryPolicy()
) {
    private val logger = Logging.getLogger(TuistTestShardingService::class.java)

    constructor(
        baseUrl: String,
        token: String,
        accountHandle: String,
        projectHandle: String,
        httpClients: TuistHttpClients = TuistHttpClients()
    ) : this(
        shardsApi = createShardsApi(baseUrl, token, httpClients),
        accountHandle = accountHandle,
        projectHandle = projectHandle,
        retryPolicy = httpClients.retryPolicy
    )

    fun createShardPlan(
        reference: String,
        modules: List<String>,
        gitBranch: String?,
        shardMax: Int,
        shardMin: Int?,
        shardMaxDuration: Int?,
        gradleBuildId: String? = null,
        testImpactRunId: String? = null
    ): ShardPlan {
        val body = CreateShardPlanParams1(
            reference = reference,
            modules = modules,
            gitBranch = gitBranch,
            shardMin = shardMin,
            shardMax = shardMax,
            shardMaxDuration = shardMaxDuration,
            granularity = CreateShardPlanParams1.Granularity.suite,
            gradleBuildId = gradleBuildId?.let(UUID::fromString),
            testImpactRunId = testImpactRunId?.let(UUID::fromString)
        )

        // Replayable: the server serves the latest plan created for a reference, and a replay
        // creates it from the same request.
        return execute("Shard plan creation", replaySafe = true) {
            shardsApi.createShardPlan(accountHandle, projectHandle, body)
        }
    }

    fun getShard(reference: String, shardIndex: Int): Shard =
        execute("Get shard", replaySafe = true) {
            shardsApi.getShard(accountHandle, projectHandle, reference, shardIndex)
        }

    private fun <T> execute(description: String, replaySafe: Boolean, call: () -> Call<T>): T =
        TuistRetry.run(description, replaySafe, retryPolicy) {
            val response = call().execute()
            if (!response.isSuccessful) {
                throw TuistRetry.statusFailure(response.code(), response.headers()["Retry-After"]) {
                    org.gradle.api.GradleException(
                        "$description failed with HTTP ${response.code()}: ${response.errorBody()?.string() ?: "(no response body)"}"
                    )
                }
            }
            response.body() ?: throw org.gradle.api.GradleException("$description returned empty response.")
        }

    fun deriveReference(): String? {
        System.getenv("GITHUB_RUN_ID")?.let { runId ->
            val attempt = System.getenv("GITHUB_RUN_ATTEMPT") ?: "1"
            return "github-$runId-$attempt"
        }
        System.getenv("CIRCLE_WORKFLOW_ID")?.let { return "circleci-$it" }
        System.getenv("BUILDKITE_BUILD_ID")?.let { return "buildkite-$it" }
        System.getenv("CI_PIPELINE_ID")?.let { return "gitlab-$it" }
        System.getenv("CM_BUILD_ID")?.let { return "codemagic-$it" }
        return null
    }
}

private fun createShardsApi(
    baseUrl: String,
    token: String,
    httpClients: TuistHttpClients = TuistHttpClients()
): ShardsApi {
    // Branch off the shared OkHttp client so the proxy, connection pool and
    // timeouts from [httpClients] are reused. A busy server can take longer
    // than 10 s to plan, and a timeout is never retried.
    val client = httpClients.okHttp.newBuilder()
        .addInterceptor { chain ->
            val request = chain.request().newBuilder()
                .header("Authorization", "Bearer $token")
                .build()
            chain.proceed(request)
        }
        .build()

    return Retrofit.Builder()
        .baseUrl(baseUrl.trimEnd('/') + "/")
        .client(client)
        .addConverterFactory(GsonConverterFactory.create())
        .build()
        .create(ShardsApi::class.java)
}

abstract class TuistShardValueSource : ValueSource<Shard, TuistShardValueSource.Params> {
    interface Params : ValueSourceParameters {
        val serverUrl: Property<String>
        val tuistProject: Property<String>
        val useEnvironmentProxy: Property<Boolean>
        val projectDir: DirectoryProperty
        val shardIndex: Property<Int>
        val shardReference: Property<String>
    }

    override fun obtain(): Shard {
        val httpClients = TuistHttpClients(useEnvironmentProxy = parameters.useEnvironmentProxy.get())
        val config = ServerConfigurationProvider(
            project = parameters.tuistProject.orNull,
            serverUrl = parameters.serverUrl.get(),
            projectDir = parameters.projectDir.asFile.get(),
            httpClients = httpClients
        ).getConfiguration()
        val service = TuistTestShardingService(
            baseUrl = parameters.serverUrl.get(),
            token = config.token,
            accountHandle = config.accountHandle,
            projectHandle = config.projectHandle,
            httpClients = httpClients
        )
        val reference = parameters.shardReference.orNull ?: service.deriveReference()
            ?: throw org.gradle.api.GradleException(
                "Could not derive shard reference. Set TUIST_SHARD_REFERENCE or run in a supported CI environment."
            )
        // Only assignments affect configuration, not expiring artifact download URLs.
        val shard = service.getShard(reference, parameters.shardIndex.get())
        return shard.copy(
            downloadUrls = emptyList(),
            downloadUrl = null,
            // Gradle 8's isolation codec does not preserve Gson's LinkedTreeMap entries.
            suites = shard.suites.mapValues { it.value.toList() }.toMap(),
            skippedTests = shard.skippedTests?.toList()
        )
    }
}

internal class PublishTuistTestModule : IsolatedAction<Project> {
    override fun execute(project: Project) {
        if (TuistGradleConfig.from(project)?.stressRepetition != null) return
        val moduleName = testModuleName(project)
        val descriptor = project.tasks.register("tuistTestModule", WriteProperties::class.java) {
            property("module", moduleName)
            property("testTasks", project.tasks.withType(Test::class.java).names.sorted().joinToString(","))
            destinationFile.set(project.layout.buildDirectory.file("tuist/test-module.properties"))
        }
        project.configurations.consumable("tuistTestModule") {
            outgoing.artifact(descriptor.flatMap { it.destinationFile })
        }
    }
}

abstract class TuistPrepareTestShardsTask : DefaultTask() {

    private enum class CIProvider {
        GITHUB, GITLAB, CIRCLECI, BUILDKITE, CODEMAGIC, BITRISE
    }

    private fun detectCIProvider(env: EnvironmentProvider): CIProvider? {
        if (env.getenv("GITHUB_ACTIONS") != null) return CIProvider.GITHUB
        if (env.getenv("GITLAB_CI") != null) return CIProvider.GITLAB
        if (env.getenv("CIRCLECI") != null) return CIProvider.CIRCLECI
        if (env.getenv("BUILDKITE") != null) return CIProvider.BUILDKITE
        if (env.getenv("CM_BUILD_ID") != null) return CIProvider.CODEMAGIC
        if (env.getenv("BITRISE_IO") != null) return CIProvider.BITRISE
        return null
    }

    /** Maximum number of shards to distribute tests across. */
    @get:Input
    var shardMax: Int = 2

    /** Minimum number of shards. */
    @get:Input
    @get:Optional
    var shardMin: Int? = null

    /** Target maximum duration per shard in milliseconds. */
    @get:Input
    @get:Optional
    var shardMaxDuration: Int? = null

    /** Explicit shard reference. Derived from CI environment variables when not set. */
    @get:Input
    @get:Optional
    var shardReference: String? = null

    @get:Internal
    var serverUrl: String = "https://tuist.dev"

    @get:Internal
    var tuistProject: String? = null

    @get:Input
    var useEnvironmentProxy: Boolean = true

    @get:InputFiles
    @get:PathSensitive(PathSensitivity.NONE)
    abstract val moduleDescriptors: ConfigurableFileCollection

    @get:Input
    @get:Optional
    abstract val testTaskName: Property<String>

    @get:Input
    @get:Optional
    abstract val gitBranch: Property<String>

    @get:Internal
    abstract val rootDirectory: DirectoryProperty

    /** Directory the shard matrix files are written to. */
    @get:Internal
    abstract val outputDirectory: DirectoryProperty

    @get:Internal
    abstract val buildInsightsService: Property<BuildService<*>>

    /** Whether the plan selects its tests by coverage first, and then plans only the suites with selected tests. */
    @get:Input
    @get:Optional
    abstract val testSelection: Property<Boolean>

    @get:Internal
    abstract val rootProjectName: Property<String>

    /** Each module and, joined by newlines, its test source directories relative to the root project's. */
    @get:Internal
    abstract val moduleTestDirectories: MapProperty<String, String>

    @get:Internal
    abstract val trackedFiles: ListProperty<String>

    @get:Internal
    abstract val coveragePaths: ListProperty<String>

    @TaskAction
    fun execute() {
        val shardingService = createShardingService()

        val reference = shardReference
            ?: shardingService.deriveReference()
            ?: throw org.gradle.api.GradleException(
                "Could not derive shard reference. Set TUIST_SHARD_REFERENCE or run in a supported CI environment."
            )

        val requestedTask = testTaskName.orNull
        val modules = moduleDescriptors.files.mapNotNull { file ->
            val properties = Properties().apply { file.inputStream().use { load(it) } }
            val tasks = properties.getProperty("testTasks").split(',').filter { it.isNotEmpty() }
            if (if (requestedTask == null) tasks.isNotEmpty() else requestedTask in tasks) {
                properties.getProperty("module")
            } else null
        }.sorted()
        if (modules.isEmpty()) {
            throw org.gradle.api.GradleException(
                if (requestedTask == null) "No test tasks found." else
                    "No test task named '$requestedTask' found. Set -PtuistShardTestTask to the test task the shards run, for example testDebugUnitTest."
            )
        }
        logger.lifecycle("Tuist: Planning the test suites of ${modules.size} module(s): ${modules.joinToString(", ")}")

        val gradleBuildId = (buildInsightsService.orNull as? TuistBuildInsightsService)?.buildId

        // The decision is made once, here: the shards read their skip lists and the impact run with
        // their shard. Only a selection is planned from; a fallback plans as without one.
        val testImpactRunId = if (testSelection.getOrElse(false)) {
            val outcome = TestSelectionInvocation(
                serverUrl = serverUrl,
                project = tuistProject,
                useEnvironmentProxy = useEnvironmentProxy,
                rootDirectory = rootDirectory.get().asFile,
                rootProjectName = rootProjectName.get(),
                moduleTestDirectories = moduleTestDirectories.get().mapValues { it.value.split('\n').filter(String::isNotEmpty) },
                trackedFiles = trackedFiles.get(),
                coveragePaths = coveragePaths.get()
            ).decide(modules)
            TestSelectionInvocation.log(outcome, logger)
            // Whatever the outcome, as the CLI sends it: the server links a fallback's shards to it too.
            outcome.recordedRunId
        } else null

        val response = shardingService.createShardPlan(
            reference = reference,
            modules = modules,
            gitBranch = gitBranch.orNull,
            shardMax = shardMax,
            shardMin = shardMin,
            shardMaxDuration = shardMaxDuration,
            gradleBuildId = gradleBuildId,
            testImpactRunId = testImpactRunId
        )

        logger.lifecycle("Tuist: Shard plan created — reference=$reference, shards=${response.shardCount}")
        for (shard in response.shards) {
            val targets = shard.testTargets.toMutableList()
            if (shard.index == response.shardCount - 1) targets += "every suite not assigned to another shard"
            logger.lifecycle("Tuist:   Shard ${shard.index}: ${targets.joinToString(", ")} (est. ${shard.estimatedDurationMs}ms)")
        }

        val indices = (0 until response.shardCount).toList()
        writeShardMatrixOutput(indices, reference, response)
    }

    fun writeShardMatrixOutput(
        indices: List<Int>,
        reference: String,
        response: ShardPlan,
        env: EnvironmentProvider = SystemEnvironmentProvider()
    ) {
        when (detectCIProvider(env)) {
            CIProvider.GITHUB -> {
                val matrixJSON = """{"shard":$indices}"""
                java.io.File(env.getenv("GITHUB_OUTPUT")!!).appendText("matrix=$matrixJSON\n")
                logger.lifecycle("Tuist: GitHub Actions matrix output written.")
            }
            CIProvider.GITLAB -> {
                val yaml = buildString {
                    for (index in indices) {
                        appendLine("shard-$index:")
                        appendLine("  extends: .tuist-shard")
                        appendLine("  variables:")
                        appendLine("    TUIST_SHARD_INDEX: \"$index\"")
                        appendLine()
                    }
                }
                val outputFile = outputDirectory.get().asFile.resolve(".tuist-shard-child-pipeline.yml")
                outputFile.writeText(yaml)
                logger.lifecycle("Tuist: GitLab CI child pipeline written to ${outputFile.path}")
            }
            CIProvider.CIRCLECI -> {
                val parameters = mapOf(
                    "shard-indices" to indices.joinToString(","),
                    "shard-count" to indices.size
                )
                val outputFile = outputDirectory.get().asFile.resolve(".tuist-shard-continuation.json")
                outputFile.writeText(Gson().toJson(parameters))
                logger.lifecycle("Tuist: CircleCI continuation parameters written to ${outputFile.path}")
            }
            CIProvider.BUILDKITE -> {
                val yaml = buildString {
                    appendLine("steps:")
                    for (index in indices) {
                        appendLine("  - label: \"Shard #$index\"")
                        appendLine("    env:")
                        appendLine("      TUIST_SHARD_INDEX: \"$index\"")
                        appendLine()
                    }
                }
                val outputFile = outputDirectory.get().asFile.resolve(".tuist-shard-pipeline.yml")
                outputFile.writeText(yaml)
                logger.lifecycle("Tuist: Buildkite pipeline written to ${outputFile.path}")
            }
            CIProvider.CODEMAGIC -> {
                val matrixJSON = """{"shard":$indices}"""
                java.io.File(env.getenv("CM_ENV")!!).appendText("TUIST_SHARD_MATRIX=$matrixJSON\nTUIST_SHARD_COUNT=${indices.size}\n")
                logger.lifecycle("Tuist: Codemagic environment variables written to CM_ENV.")
            }
            CIProvider.BITRISE -> {
                val matrixJSON = """{"shard":$indices,"shard_count":${indices.size}}"""
                val deployDir = env.getenv("BITRISE_DEPLOY_DIR")!!
                java.io.File(deployDir, ".tuist-shard-matrix.json").writeText(matrixJSON)
                logger.lifecycle("Tuist: Bitrise shard matrix written to deploy directory.")
            }
            null -> {
                val matrix = mapOf(
                    "reference" to reference,
                    "shard_count" to response.shardCount,
                    "shards" to response.shards.map { shard ->
                        mapOf(
                            "index" to shard.index,
                            "test_targets" to shard.testTargets,
                            "estimated_duration_ms" to shard.estimatedDurationMs
                        )
                    }
                )
                val outputFile = outputDirectory.get().asFile.resolve(".tuist-shard-matrix.json")
                outputFile.writeText(Gson().toJson(matrix))
                logger.lifecycle("Tuist: Shard matrix written to ${outputFile.path}")
            }
        }
    }

    private fun createShardingService(): TuistTestShardingService {
        val httpClients = TuistHttpClients(useEnvironmentProxy = useEnvironmentProxy)
        val config = ServerConfigurationProvider(
            project = tuistProject,
            serverUrl = serverUrl,
            projectDir = rootDirectory.get().asFile,
            httpClients = httpClients
        ).getConfiguration()
        return TuistTestShardingService(
            baseUrl = serverUrl,
            token = config.token,
            accountHandle = config.accountHandle,
            projectHandle = config.projectHandle,
            httpClients = httpClients
        )
    }
}

/** Filled once every project is configured; read when the plan task's configuration is stored. */
private class ModuleDependents {
    @Volatile var value: Map<String, List<String>> = emptyMap()
}

internal fun testModuleName(project: Project): String =
    if (project.path == ":") project.name else project.path

abstract class TuistTestShardingPlugin @Inject constructor(
    private val buildFeatures: BuildFeatures
) : Plugin<Project> {

    private val logger = Logging.getLogger(TuistTestShardingPlugin::class.java)

    override fun apply(project: Project) {
        val config = TuistGradleConfig.from(project) ?: return
        val providers = project.providers

        if (project.path == ":") {
            val moduleDependencies = project.configurations.dependencyScope("tuistTestModuleDependencies") {
                config.projectPaths.forEach { path ->
                    dependencies.add(project.dependencies.project(mapOf("path" to path, "configuration" to "tuistTestModule")))
                }
            }
            val moduleDescriptors = project.configurations.resolvable("tuistTestModuleDescriptors") {
                extendsFrom(moduleDependencies.get())
            }
            val selects = config.testSelection &&
                TestSelectionSupport.supported(buildFeatures, project.gradle.startParameter.isConfigureOnDemand)
            val dependents = ModuleDependents()
            if (selects) project.gradle.projectsEvaluated { dependents.value = ModuleTestDirectories.of(project) }
            project.tasks.register("tuistPrepareTestShards", TuistPrepareTestShardsTask::class.java) {
                group = "tuist"
                description = "Create a shard plan on the Tuist server from the test suites recorded for the projects' test tasks"
                serverUrl = config.url
                tuistProject = config.project
                useEnvironmentProxy = config.network.proxy
                rootDirectory.set(project.layout.projectDirectory)
                outputDirectory.set(project.layout.projectDirectory)
                this.moduleDescriptors.from(moduleDescriptors)
                testTaskName.set(providers.gradleProperty("tuistShardTestTask"))
                gitBranch.set(providers.of(GitInfoValueSource::class.java) {}.map { it.branch() })
                project.gradle.sharedServices.registrations.findByName("tuistBuildInsights")?.service?.let { service ->
                    buildInsightsService.set(service)
                    usesService(service)
                }
                providers.gradleProperty("tuistShardMax").orNull?.toIntOrNull()?.let { shardMax = it }
                providers.gradleProperty("tuistShardMin").orNull?.toIntOrNull()?.let { shardMin = it }
                providers.gradleProperty("tuistShardMaxDuration").orNull?.toIntOrNull()?.let { shardMaxDuration = it }
                providers.environmentVariable("TUIST_SHARD_REFERENCE").orNull?.let { shardReference = it }
                if (selects) {
                    testSelection.set(true)
                    rootProjectName.set(config.rootProjectName)
                    moduleTestDirectories.set(project.provider { dependents.value.mapValues { it.value.joinToString("\n") } })
                    trackedFiles.set(config.trackedFiles)
                    coveragePaths.set(CoveragePaths.of(project.gradle, config))
                }
            }
        }

        val shard = config.shard ?: return
        val shardIndex = config.shardIndex!!
        if (project.path == ":") logger.lifecycle("Tuist: Test sharding active — shard index $shardIndex")

        val suitesByModule = shard.suites
        // The final shard of a plan selects no modules. It runs every test task, excluding the
        // suites assigned to the other shards, so suites without history still run.
        val isCatchAll = shard.modules.isEmpty()
        // What coverage-based test selection skipped within the shard's work, or that its plan's
        // run policy runs every test, restored test tasks included.
        val selectionSkips = TestSelectionSkips.of(shard)
        if (selectionSkips.runsEveryTest && project.path == ":") logger.lifecycle(TestSelectionInvocation.RUN_POLICY_MESSAGE)
        val skippedSuitesByModule = shard.skip.orEmpty()
            .groupBy({ it.substringBefore("/") }, { it.substringAfter("/") })
        if (isCatchAll) {
            logger.lifecycle(
                "Tuist: Shard $shardIndex runs every test suite except the ${shard.skip.orEmpty().size} " +
                    "assigned to other shards"
            )
        } else {
            logger.lifecycle(
                "Tuist: Shard $shardIndex assigned ${suitesByModule.values.sumOf { it.size }} test suite(s) " +
                    "in ${suitesByModule.size} project(s)"
            )
        }

        @Suppress("UNCHECKED_CAST")
        val insights = project.gradle.sharedServices.registrations
            .findByName("tuistTestInsights")!!.service as Provider<TuistTestInsightsService>

        // Configured rather than set in a task action, so the filter is part of the test task's
        // build cache key and shards cannot load each other's results.
        val moduleName = testModuleName(project)
        val moduleSuites = suitesByModule[moduleName].orEmpty()
        val skippedSuites = skippedSuitesByModule[moduleName].orEmpty()
        project.tasks.withType(Test::class.java).configureEach {
            usesService(insights)
            filter.isFailOnNoMatchingTests = false
            when {
                // Excluding a class also excluded its nested classes up to Gradle 9.2; Gradle 9.9
                // keeps running them, so they are excluded by name too. Including a class still
                // includes them.
                isCatchAll -> skippedSuites.forEach {
                    filter.excludeTestsMatching(it)
                    filter.excludeTestsMatching("$it\$*")
                }
                moduleSuites.isEmpty() -> onlyIf("Tuist shard $shardIndex has no test suites in $moduleName") { false }
                else -> moduleSuites.forEach { filter.includeTestsMatching(it) }
            }
            selectionSkips.apply(this, moduleName, loadsFilter = !(config.coverageEnabled && config.stressRepetition == null))
            doFirst {
                insights.get().apply {
                    shardPlanId = shard.shardPlanId.toString()
                    this.shardIndex = shardIndex
                }
            }
        }

        if (!isCatchAll && project.path == ":" && !buildFeatures.isolatedProjects.active.get()) {
            excludeTestTasksWithoutSuites(project, suitesByModule.keys)
        }
    }

    // Excluded like `-x`, so the test tasks of projects without suites in the shard leave the
    // task graph together with the dependencies only they need, such as test compilation.
    // Gradle resolves excluded task paths after `projectsEvaluated`. Configuration on demand
    // resolves them before configuring any project, so there the test tasks stay in the graph
    // and are skipped.
    private fun excludeTestTasksWithoutSuites(rootProject: Project, modulesWithSuites: Set<String>) {
        val startParameter = rootProject.gradle.startParameter
        if (startParameter.isConfigureOnDemand) return
        rootProject.gradle.projectsEvaluated {
            val excludedTestTasks = rootProject.allprojects
                .filter { testModuleName(it) !in modulesWithSuites }
                .flatMap { project -> project.tasks.withType(Test::class.java).names.map(project::absoluteProjectPath) }
            startParameter.setExcludedTaskNames(startParameter.excludedTaskNames + excludedTestTasks)
        }
    }
}
