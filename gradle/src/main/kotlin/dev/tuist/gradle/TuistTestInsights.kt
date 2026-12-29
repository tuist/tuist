package dev.tuist.gradle

import com.google.gson.Gson
import com.google.gson.annotations.SerializedName
import org.gradle.api.file.DirectoryProperty
import org.gradle.api.Plugin
import org.gradle.api.Project
import org.gradle.api.logging.Logging
import org.gradle.api.configuration.BuildFeatures
import org.gradle.api.provider.ListProperty
import org.gradle.api.provider.MapProperty
import org.gradle.api.provider.Property
import org.gradle.api.provider.Provider
import org.gradle.api.services.BuildService
import org.gradle.api.services.BuildServiceParameters
import org.gradle.build.event.BuildEventsListenerRegistry
import org.gradle.tooling.events.FinishEvent
import org.gradle.tooling.events.OperationCompletionListener
import org.gradle.tooling.events.task.TaskFinishEvent
import org.gradle.api.tasks.testing.Test
import org.gradle.api.tasks.testing.TestDescriptor
import org.gradle.api.tasks.testing.TestListener
import org.gradle.api.tasks.testing.TestResult
import java.io.BufferedReader
import java.io.File
import java.io.IOException
import java.io.InputStreamReader
import java.net.HttpURLConnection
import java.net.URI
import java.util.UUID
import org.gradle.api.model.ObjectFactory
import javax.inject.Inject

// --- Data classes ---

data class TestReport(
    val id: String,
    val duration: Long,
    val status: String,
    @SerializedName("is_ci") val isCi: Boolean,
    val scheme: String?,
    @SerializedName("build_system") val buildSystem: String = "gradle",
    @SerializedName("git_branch") val gitBranch: String?,
    @SerializedName("git_commit_sha") val gitCommitSha: String?,
    @SerializedName("git_ref") val gitRef: String?,
    @SerializedName("git_remote_url_origin") val gitRemoteUrlOrigin: String?,
    @SerializedName("gradle_build_id") val gradleBuildId: String? = null,
    @SerializedName("shard_plan_id") val shardPlanId: String? = null,
    @SerializedName("shard_index") val shardIndex: Int? = null,
    @SerializedName("stress_new_tests") val stressNewTests: StressNewTestsReport? = null,
    @SerializedName("base_branch") val baseBranch: String? = null,
    @SerializedName("merge_base_sha") val mergeBaseSha: String? = null,
    @SerializedName("is_pull_request") val isPullRequest: Boolean? = null,
    @SerializedName("pull_request_number") val pullRequestNumber: Int? = null,
    @SerializedName("git_object_format") val gitObjectFormat: String? = null,
    @SerializedName("history_source") val historySource: String? = null,
    @SerializedName("history_fallback_reason") val historyFallbackReason: String? = null,
    @SerializedName("coverage_enabled") val coverageEnabled: Boolean? = null,
    @SerializedName("git_dirty") val gitDirty: Boolean? = null,
    val coverage: CoveragePayload? = null,
    @SerializedName("coverage_evidence") val coverageEvidence: CoverageEvidencePayload? = null,
    @SerializedName("only_test_identifiers") val onlyTestIdentifiers: List<String>? = null,
    @SerializedName("skip_test_identifiers") val skipTestIdentifiers: List<String>? = null,
    @SerializedName("test_impact_run_id") val testImpactRunId: String? = null,
    @SerializedName("test_modules") val testModules: List<TestModule>
)

data class TestModule(
    val name: String,
    val status: String,
    val duration: Long,
    @SerializedName("test_suites") val testSuites: List<TestSuite>,
    @SerializedName("test_cases") val testCases: List<TestCase>
)

data class TestSuite(
    val name: String,
    val status: String,
    val duration: Long
)

data class TestCase(
    val name: String,
    @SerializedName("test_suite_name") val testSuiteName: String?,
    val status: String,
    val duration: Long,
    val failures: List<TestFailure>,
    val repetitions: List<TestCaseRepetition>? = null,
    @SerializedName("is_quarantined") val isQuarantined: Boolean = false
)

data class TestCaseRepetition(
    @SerializedName("repetition_number") val repetitionNumber: Int,
    val name: String,
    val status: String,
    val duration: Long,
    val source: String = "run"
)

data class TestFailure(
    val message: String?,
    val path: String?,
    @SerializedName("line_number") val lineNumber: Int,
    @SerializedName("issue_type") val issueType: String
)

data class TestResponse(val id: String, val url: String?)

// --- Test report collector ---

internal data class TestAttempt(
    val testName: String,
    val className: String?,
    val resultType: TestResult.ResultType,
    val startTime: Long,
    val endTime: Long,
    val exception: Throwable?,
    val isQuarantined: Boolean = false
)

internal class TestReportCollector {
    private val attemptsByModule = mutableMapOf<String, MutableList<TestAttempt>>()

    /**
     * Whether a test case that is not quarantined failed. A test case retried by the test-retry
     * plugin fails only when its last attempt did not pass, unless the plugin's
     * `failOnPassedAfterRetry` asks for a failure on any failed attempt.
     */
    fun hasNonQuarantinedFailures(moduleName: String, failOnPassedAfterRetry: Boolean = false): Boolean {
        val attempts = attemptsByModule[moduleName] ?: return false
        return attempts
            .filter { !it.isQuarantined }
            .groupBy { Pair(it.testName, it.className) }
            .values
            .any { caseAttempts ->
                caseAttempts.any { it.resultType == TestResult.ResultType.FAILURE } &&
                    (failOnPassedAfterRetry || caseAttempts.last().resultType != TestResult.ResultType.SUCCESS)
            }
    }

    fun hasQuarantinedFailures(moduleName: String): Boolean {
        val attempts = attemptsByModule[moduleName] ?: return false
        return attempts.any { it.resultType == TestResult.ResultType.FAILURE && it.isQuarantined }
    }

    fun collectTestResult(
        moduleName: String,
        testName: String,
        className: String?,
        resultType: TestResult.ResultType,
        startTime: Long,
        endTime: Long,
        exception: Throwable?,
        isQuarantined: Boolean = false
    ) {
        attemptsByModule.getOrPut(moduleName) { mutableListOf() }.add(
            TestAttempt(testName, className, resultType, startTime, endTime, exception, isQuarantined)
        )
    }

    /**
     * One entry per test case, with the last attempt's result and the summed duration,
     * which is what the stress gate prices repetitions from.
     */
    fun executedTestCases(): List<ExecutedTestCase> {
        return attemptsByModule.flatMap { (moduleName, attempts) ->
            attempts
                .groupBy { Pair(it.testName, it.className) }
                .map { (key, caseAttempts) ->
                    val last = caseAttempts.last()
                    ExecutedTestCase(
                        moduleName = moduleName,
                        className = key.second,
                        testName = key.first,
                        durationMs = caseAttempts.sumOf { it.endTime - it.startTime },
                        resultType = last.resultType,
                        isQuarantined = caseAttempts.any { it.isQuarantined }
                    )
                }
        }
    }

    fun repetitionResults(): List<StressRepetitionResult> {
        return attemptsByModule.flatMap { (moduleName, attempts) ->
            attempts.map {
                StressRepetitionResult(
                    moduleName = moduleName,
                    className = it.className,
                    testName = it.testName,
                    // A rerun that aborted through an assumption did not fail: it said nothing.
                    // Counting it as a failure would let a test block the build without a
                    // single assertion failing.
                    status = when (it.resultType) {
                        TestResult.ResultType.SUCCESS -> "success"
                        TestResult.ResultType.SKIPPED -> "skipped"
                        else -> "failure"
                    },
                    duration = it.endTime - it.startTime,
                    failureMessage = it.exception?.message
                )
            }
        }
    }

    fun buildReport(
        totalDurationMs: Long,
        isCi: Boolean,
        scheme: String?,
        gitBranch: String?,
        gitCommitSha: String?,
        gitRef: String?,
        gitRemoteUrlOrigin: String?,
        gradleBuildId: String?,
        shardPlanId: String? = null,
        shardIndex: Int? = null,
        stressNewTests: StressNewTestsReport? = null,
        gitHistory: TestRunGitHistory? = null,
        id: String = UUID.randomUUID().toString()
    ): TestReport {
        val testModules = attemptsByModule.map { (moduleName, attempts) ->
            val testCases = buildTestCases(attempts).map { withStressReruns(it, moduleName, stressNewTests) }
            val moduleStatus = if (testCases.any { it.status == "failure" && !it.isQuarantined }) "failure" else "success"
            val moduleDuration = testCases.sumOf { it.duration }

            val testSuites = testCases
                .mapNotNull { case -> case.testSuiteName?.let { it to case } }
                .groupBy({ it.first }, { it.second })
                .map { (suiteName, cases) ->
                    TestSuite(
                        name = suiteName,
                        status = if (cases.any { it.status == "failure" && !it.isQuarantined }) "failure" else "success",
                        duration = cases.sumOf { it.duration }
                    )
                }

            TestModule(
                name = moduleName,
                status = moduleStatus,
                duration = moduleDuration,
                testSuites = testSuites,
                testCases = testCases
            )
        }

        val hasNonQuarantinedFailure = testModules.any { it.status == "failure" }
        val overallStatus = if (hasNonQuarantinedFailure) "failure" else "success"

        return TestReport(
            id = id,
            duration = totalDurationMs,
            status = overallStatus,
            isCi = isCi,
            scheme = scheme,
            buildSystem = "gradle",
            gitBranch = gitBranch,
            gitCommitSha = gitCommitSha,
            gitRef = gitRef,
            gitRemoteUrlOrigin = gitRemoteUrlOrigin,
            gradleBuildId = gradleBuildId,
            shardPlanId = shardPlanId,
            shardIndex = shardIndex,
            stressNewTests = stressNewTests,
            baseBranch = gitHistory?.baseBranch,
            mergeBaseSha = gitHistory?.mergeBaseSha,
            isPullRequest = gitHistory?.isPullRequest,
            pullRequestNumber = gitHistory?.pullRequestNumber,
            gitObjectFormat = gitHistory?.objectFormat,
            historySource = gitHistory?.source,
            historyFallbackReason = gitHistory?.fallbackReason,
            testModules = testModules
        )
    }

    // The gate's reruns are executions of the test case like its retries, so they are
    // reported with it, numbered after its own attempts and tagged so the dashboard can
    // say which were solicited. A rerun's failure is kept on the test case beside the
    // others, which is where the run page reads failures from.
    private fun withStressReruns(testCase: TestCase, moduleName: String, stress: StressNewTestsReport?): TestCase {
        val candidate = stress?.testCases?.firstOrNull {
            it.moduleName == moduleName &&
                it.name == testCase.name &&
                (it.suiteName?.takeIf { s -> s.isNotBlank() }) == testCase.testSuiteName
        } ?: return testCase
        if (candidate.repetitionResults.isEmpty()) return testCase

        val own = testCase.repetitions.orEmpty()
        val reruns = candidate.repetitionResults.mapIndexed { index, result ->
            TestCaseRepetition(
                repetitionNumber = own.size + index + 1,
                name = "Stress ${index + 1}",
                status = result.status,
                duration = result.duration,
                source = "stress"
            )
        }
        val failures = candidate.repetitionResults
            .filter { it.status == "failure" }
            .mapNotNull { it.failure }
            .map { TestFailure(message = it.message, path = null, lineNumber = 0, issueType = it.issueType) }

        return testCase.copy(repetitions = own + reruns, failures = testCase.failures + failures)
    }

    private fun buildTestCases(attempts: List<TestAttempt>): List<TestCase> {
        return attempts
            .groupBy { Pair(it.testName, it.className) }
            .map { (key, attempts) ->
                val (testName, className) = key
                val lastAttempt = attempts.last()
                val finalStatus = mapTestResultType(lastAttempt.resultType)
                val totalDuration = attempts.sumOf { it.endTime - it.startTime }

                val repetitions = if (attempts.size > 1) {
                    attempts.mapIndexed { index, attempt ->
                        // Repetitions only support "success" or "failure" —
                        // the test-retry plugin may report SKIPPED for retried
                        // attempts, so treat anything non-success as failure.
                        val status = if (attempt.resultType == TestResult.ResultType.SUCCESS) "success" else "failure"
                        TestCaseRepetition(
                            repetitionNumber = index + 1,
                            name = if (index == 0) "Run 1" else "Retry $index",
                            status = status,
                            duration = attempt.endTime - attempt.startTime
                        )
                    }
                } else {
                    null
                }

                val failures = if (repetitions != null) {
                    attempts.flatMap { attempt -> mapTestFailures(attempt.resultType, attempt.exception) }
                } else {
                    mapTestFailures(lastAttempt.resultType, lastAttempt.exception)
                }

                TestCase(
                    name = testName,
                    testSuiteName = className,
                    status = finalStatus,
                    duration = totalDuration,
                    failures = failures,
                    repetitions = repetitions,
                    isQuarantined = attempts.any { it.isQuarantined }
                )
            }
    }

    private fun mapTestResultType(resultType: TestResult.ResultType): String {
        return when (resultType) {
            TestResult.ResultType.SUCCESS -> "success"
            TestResult.ResultType.FAILURE -> "failure"
            TestResult.ResultType.SKIPPED -> "skipped"
        }
    }

    private fun isFrameworkFrame(frame: StackTraceElement): Boolean {
        val className = frame.className
        return className.startsWith("org.junit.") ||
            className.startsWith("junit.") ||
            className.startsWith("org.gradle.") ||
            className.startsWith("java.lang.reflect.") ||
            className.startsWith("sun.reflect.") ||
            className.startsWith("jdk.internal.reflect.") ||
            className.startsWith("org.opentest4j.")
    }

    private fun mapTestFailures(
        resultType: TestResult.ResultType,
        exception: Throwable?
    ): List<TestFailure> {
        if (resultType != TestResult.ResultType.FAILURE) return emptyList()

        if (exception == null) return listOf(
            TestFailure(
                message = "Test failed",
                path = null,
                lineNumber = 0,
                issueType = "error_thrown"
            )
        )

        val issueType = if (exception is AssertionError ||
            exception.javaClass.name.contains("AssertionError") ||
            exception.javaClass.name.contains("AssertError") ||
            exception.javaClass.name.contains("ComparisonFailure") ||
            exception is java.lang.AssertionError
        ) {
            "assertion_failure"
        } else {
            "error_thrown"
        }

        val stackTrace = exception.stackTrace ?: emptyArray()
        val userFrame = stackTrace.firstOrNull { frame ->
            !isFrameworkFrame(frame)
        }

        return listOf(
            TestFailure(
                message = exception.message,
                path = userFrame?.fileName,
                lineNumber = userFrame?.lineNumber ?: 0,
                issueType = issueType
            )
        )
    }
}

// --- Build Service ---

abstract class TuistTestInsightsService :
    BuildService<TuistTestInsightsService.Params>,
    OperationCompletionListener,
    AutoCloseable {

    @get:Inject
    abstract val objects: ObjectFactory

    interface Params : BuildServiceParameters {
        val url: Property<String>
        val project: Property<String>
        val useEnvironmentProxy: Property<Boolean>
        val actorId: Property<String>
        val rootProjectName: Property<String>
        val projectDir: DirectoryProperty
        val gitBranch: Property<String>
        val gitCommitSha: Property<String>
        val gitRef: Property<String>
        val gitRemoteUrlOrigin: Property<String>
        val uploadInBackground: Property<Boolean>
        val buildInsights: Property<TuistBuildInsightsService>
        val coverageEnabled: Property<Boolean>
        val coverageEvidence: Property<Boolean>
        /** Every test task of the build and its module, when the build can know them. */
        val coverageTestTasks: MapProperty<String, String>
        /** Each module's directory relative to the root project's. */
        val coverageModuleDirectories: MapProperty<String, String>
        /** The project's coverage paths, relative to the root project (`CoveragePaths.of`). */
        val coveragePaths: ListProperty<String>
        val excludedTaskNames: ListProperty<String>
        val shardPlanId: Property<String>
        val shardIndex: Property<Int>
        /** Whether this build decided a coverage-based test selection and recorded it (`TestSelectionRecord`). */
        val testSelectionRecorded: Property<Boolean>
        /** What the shard's coverage-based selection skipped, as coverage reports it. */
        val shardSelectionSkips: ListProperty<String>
        /** The impact run the shard's plan was created with, which `getShard` returns. */
        val shardTestImpactRunId: Property<String>
        /** The coverage scope the shard's plan's run policy chose, which `getShard` returns. */
        val shardCoverageScope: Property<String>
        /** Whether the build set the coverage scope itself, so the run policy's doesn't apply. */
        val coverageScopeExplicit: Property<Boolean>
    }

    private val logger = Logging.getLogger(TuistTestInsightsService::class.java)
    private val jobSummary by lazy { GitHubActionsJobSummary() }

    internal var gitInfoProvider: GitInfoProvider? = null
    internal var ciDetector: CIDetector = EnvironmentCIDetector()
    internal var shardPlanId: String? = null
    internal var shardIndex: Int? = null
    internal var stressNewTestsReport: StressNewTestsReport? = null

    /**
     * When set, this build is a stress repetition: the results are written here for the
     * parent build to read instead of being reported as a test run of their own.
     */
    internal var stressRepetitionOutput: java.io.File? = null

    private val testTaskPathsByModule = mutableMapOf<String, MutableSet<String>>()
    private val coverageRecords = linkedMapOf<String, CoverageTaskRecord>()
    private val coverageOutcomes = mutableMapOf<String, CoverageTaskOutcome>()

    private val collector = TestReportCollector()
    private var gradleBuildId: String? = null
    private var earliestStartTime: Long = Long.MAX_VALUE
    private var latestEndTime: Long = Long.MIN_VALUE
    @Volatile private var hasTests = false

    @Volatile
    internal var quarantineMap: Map<String, List<TestIdentifier>> = emptyMap()

    @Synchronized
    internal fun hasNonQuarantinedFailures(moduleName: String, failOnPassedAfterRetry: Boolean): Boolean {
        return collector.hasNonQuarantinedFailures(moduleName, failOnPassedAfterRetry)
    }

    @Synchronized
    internal fun hasQuarantinedFailures(moduleName: String): Boolean {
        return collector.hasQuarantinedFailures(moduleName)
    }

    @Synchronized
    internal fun registerTestTask(moduleName: String, taskPath: String) {
        testTaskPathsByModule.getOrPut(moduleName) { linkedSetOf() }.add(taskPath)
    }

    @Synchronized
    internal fun taskPathsByModule(): Map<String, List<String>> =
        testTaskPathsByModule.mapValues { it.value.toList() }

    @Synchronized
    internal fun executedTestCases(): List<ExecutedTestCase> = collector.executedTestCases()

    @Synchronized
    internal fun registerCoverageTask(record: CoverageTaskRecord) {
        coverageRecords[record.taskPath] = record
    }

    /** Classes a test task's TestKit builds ran with the agent, measured with its own classpath. */
    @Synchronized
    internal fun addCoverageClasspath(taskPath: String, files: List<java.io.File>) {
        coverageRecords[taskPath]?.let { coverageRecords[taskPath] = it.copy(classpath = (it.classpath + files).distinct()) }
    }

    private val compiledSources = mutableMapOf<java.io.File, Set<java.io.File>>()

    /** The source files a compile task compiled into each of its output directories. */
    @Synchronized
    internal fun registerCompilation(outputs: Set<java.io.File>, sources: Set<java.io.File>) {
        outputs.forEach { compiledSources[it.absoluteFile.normalize()] = sources }
    }

    private val coverageTestTaskPaths: Set<String> by lazy { parameters.coverageTestTasks.orNull?.keys.orEmpty() }

    // Every listed test task's outcome, beside the recorded ones': a task the build's own
    // configuration skipped (disabled, or an earlier `onlyIf` that said no) never reaches the
    // `onlyIf` that records it, yet it was part of the run.
    @Synchronized
    override fun onFinish(event: FinishEvent) {
        if (event !is TaskFinishEvent) return
        val path = event.descriptor.taskPath
        if (path in coverageRecords || path in coverageTestTaskPaths) coverageOutcomes[path] = CoverageTaskOutcome.of(event)
    }

    // A test task restored from the build cache, or up to date, runs no test, yet the build still
    // reports: a partial run naming its projects as skipped, and the impact run selection recorded.
    // A credential-free report carries no coverage, so such a build has nothing to send.
    private fun hasRestoredCoverage(): Boolean {
        val restored = synchronized(this) {
            coverageEnabled() && coverageRecords.keys.any { coverageOutcomes[it] == CoverageTaskOutcome.RESTORED }
        }
        return restored && try {
            configurationProvider.getConfiguration().token.isNotBlank()
        } catch (_: Exception) {
            false
        }
    }

    private fun coverageEnabled(): Boolean = parameters.coverageEnabled.getOrElse(false)

    // A build whose coverage-based selection left no test to run still reports, as the CLI and Mix
    // do, so its impact run has a test run. Only when the build reached a test task: the selection
    // record outlives the build, and a later build without tests must not report it again.
    private fun selectionRanNothing(): Boolean =
        synchronized(this) { coverageOutcomes.isNotEmpty() } && testSelection()?.testImpactRunId != null

    /**
     * Records that this checkout reported a shard of a plan. A retry of that shard whose test
     * tasks all come back up to date or from the cache runs nothing new, and reporting it again
     * would add an empty report to the shard. The same shard of another plan, such as at a new
     * commit whose assigned suites are unchanged, still reports.
     */
    private fun shardReportMarker(): File? {
        val planId = shardPlanId ?: parameters.shardPlanId.orNull ?: return null
        val index = shardIndex ?: parameters.shardIndex.orNull ?: return null
        if (!planId.all { it.isLetterOrDigit() || it == '-' }) return null
        return File(parameters.projectDir.asFile.get(), ".gradle/tuist/shard-reports/$planId-$index")
    }

    @Synchronized
    internal fun onTestFinished(
        moduleName: String,
        descriptor: TestDescriptor,
        result: TestResult
    ) {
        hasTests = true
        if (gradleBuildId == null) gradleBuildId = parameters.buildInsights.orNull?.buildId
        if (result.startTime < earliestStartTime) earliestStartTime = result.startTime
        if (result.endTime > latestEndTime) latestEndTime = result.endTime
        // The test-retry plugin (org.gradle.test-retry) has a known bug where
        // afterTest reports resultType as SKIPPED instead of the actual result
        // when a test is being retried. Use the counts as a workaround.
        val actualResultType = when {
            result.failedTestCount > 0 -> TestResult.ResultType.FAILURE
            result.successfulTestCount > 0 -> TestResult.ResultType.SUCCESS
            else -> result.resultType
        }
        val quarantinedIds = quarantineMap[moduleName] ?: emptyList()
        val isQuarantined = quarantinedIds.any { it.matches(descriptor.className, descriptor.name) }
        collector.collectTestResult(
            moduleName, descriptor.name, descriptor.className,
            actualResultType, result.startTime, result.endTime, result.exception, isQuarantined
        )
    }

    override fun close() {
        stressRepetitionOutput?.let { output ->
            output.parentFile?.mkdirs()
            output.writer().use { Gson().toJson(StressRepetitionResults(collector.repetitionResults()), it) }
            return
        }

        if (!hasTests && !hasRestoredCoverage() && !selectionRanNothing()) {
            logger.debug("Tuist: No test results collected, skipping test insights upload.")
            return
        }

        if (!hasTests && shardReportMarker()?.isFile == true) {
            logger.lifecycle("Tuist: This shard already reported from this checkout and ran no tests now, so it reports nothing.")
            return
        }

        // GitHub uploads the summary when the step ends, so it must be written before Gradle returns.
        val shouldUploadInBackground = (parameters.uploadInBackground.orNull ?: !ciDetector.isCi()) && !jobSummary.isEnabled &&
            // A JVM that exits with the build kills a background upload.
            ProcessLifetime.outlivesBuild(objects)

        if (shouldUploadInBackground) {
            logger.lifecycle("Tuist: Uploading test insights in the background...")
            Thread({
                try {
                    sendReport()
                } catch (e: Exception) {
                    logger.warn("Tuist: Failed to send test insights: ${e.message}")
                }
            }, "tuist-test-insights-upload").apply {
                isDaemon = false
                start()
            }
        } else {
            try {
                sendReport()
            } catch (e: Exception) {
                logger.warn("Tuist: Failed to send test insights: ${e.message}")
            }
        }
    }

    private val httpClients: TuistHttpClients by lazy {
        TuistHttpClients(useEnvironmentProxy = parameters.useEnvironmentProxy.get())
    }

    private val configurationProvider: ReportConfigurationProvider by lazy {
        ReportConfigurationProvider(
            project = parameters.project.orNull,
            serverUrl = parameters.url.get(),
            projectDir = parameters.projectDir.asFile.get(),
            httpClients = httpClients
        )
    }

    private val httpClient: TuistHttpClient by lazy {
        TuistHttpClient(
            configurationProvider = configurationProvider,
            httpClients = httpClients,
            connectTimeoutMs = 10_000,
            // The CLI's per-request inactivity timeout. The report's body is buffered and sent
            // whole before the response is read, so this is how long the server may take to answer
            // a large run.
            readTimeoutMs = 120_000
        )
    }

    // Collected during execution, never configuration, so the history is not a configuration input.
    // When coverage-based test selection already published this commit's history in this
    // invocation, the report reuses its collection and upload instead of publishing again.
    private val gitHistoryService: GitHistoryService by lazy {
        GitHistoryService(httpClient = httpClient, baseUrl = parameters.url.get())
    }

    private val gitHistoryPublisher: GitHistoryPublisher by lazy {
        testSelection()?.gitHistoryId?.let(GitHistoryHandoff::take)
            ?.takeIf { it.collectedFor(reportGitInfoProvider().commitSha()) }
            ?.let { return@lazy it }
        GitHistoryPublisher(
            collect = {
                gitHistoryService.collect(reportGitInfoProvider(), parameters.projectDir.asFile.get(), ciDetector.isCi(), coverageEnabled())
            },
            // A coverage run stores the commit's files with its history, which selection then reads.
            upload = { gitHistoryService.sync(it, parameters.projectDir.asFile.get(), coverageEnabled(), ciDetector.isCi()) }
        )
    }

    /**
     * Collects the build's Git history and uploads its commits and branch heads, once per build:
     * the stress gate's plan and the run's report read the commit graph, so it goes up before either.
     */
    internal fun publishGitHistory(): CollectedGitHistory? =
        try {
            if (configurationProvider.getConfiguration().token.isBlank()) null else gitHistoryPublisher.publish()
        } catch (e: Exception) {
            logger.info("Tuist: The run's Git history could not be published: ${e.message}")
            null
        }

    private fun sendReport() {
        val totalDurationMs = if (hasTests) latestEndTime - earliestStartTime else 0
        val reportGitInfoProvider = reportGitInfoProvider()
        val isCi = ciDetector.isCi()
        val gitHistory = publishGitHistory()
        val selection = testSelection()
        val coverage = if (coverageEnabled()) measureCoverage(selection?.skipTestIdentifiers.orEmpty(), selection?.coverageScope) else null
        val reportShardPlanId = shardPlanId ?: parameters.shardPlanId.orNull
        val reportShardIndex = shardIndex ?: parameters.shardIndex.orNull

        val baseReport = collector.buildReport(
            totalDurationMs = totalDurationMs,
            isCi = isCi,
            scheme = parameters.rootProjectName.orNull,
            gitBranch = reportGitInfoProvider.branch(),
            gitCommitSha = reportGitInfoProvider.commitSha(),
            gitRef = reportGitInfoProvider.ref(),
            gitRemoteUrlOrigin = reportGitInfoProvider.remoteUrlOrigin(),
            gradleBuildId = gradleBuildId,
            shardPlanId = reportShardPlanId,
            shardIndex = reportShardIndex,
            stressNewTests = stressNewTestsReport,
            gitHistory = gitHistory?.payload
        )
        val report = baseReport.copy(
            coverageEnabled = coverageEnabled(),
            gitDirty = coverage?.dirty,
            coverage = coverage?.result?.coverage,
            coverageEvidence = coverage?.result?.evidence,
            onlyTestIdentifiers = coverage?.result?.onlyTestIdentifiers,
            skipTestIdentifiers = coverage?.result?.skipTestIdentifiers,
            testImpactRunId = selection?.testImpactRunId
        )

        val response = httpClient.execute { config ->
            val baseUrl = ServerUrlResolver.resolve(parameters.url.get(), parameters.projectDir.asFile.get()).trimEnd('/')
            val url = URI(baseUrl).resolve("/api/projects/${config.accountHandle}/${config.projectHandle}/tests")
            // Credential-free reports carry no coverage: earlier servers refuse fields they don't know from them.
            val outgoingReport = if (config.token.isBlank()) report.copy(
                gradleBuildId = null, shardPlanId = null, shardIndex = null, stressNewTests = null,
                gitRemoteUrlOrigin = null, baseBranch = null, mergeBaseSha = null,
                isPullRequest = null, pullRequestNumber = null, gitObjectFormat = null,
                historySource = null, historyFallbackReason = null,
                coverageEnabled = null, gitDirty = null, coverage = null, coverageEvidence = null,
                onlyTestIdentifiers = null, skipTestIdentifiers = null, testImpactRunId = null
            ) else attachCoverage(report, config)
            // Every attempt sends the same report id, and the server stores a replayed id only once
            // (a server that does not deduplicate by id stores the replay as another run).
            httpClient.retrying("Test insights request", replaySafe = true) {
                val connection = httpClient.openConnection(url, config)
                try {
                    connection.requestMethod = "POST"
                    connection.doOutput = true
                    ActorIdentifier.resolve(override = parameters.actorId.orNull)?.let {
                        connection.setRequestProperty(ActorIdentifier.HEADER, it)
                    }

                    connection.writeReport(outgoingReport, config)

                    when (val status = connection.responseCode) {
                        HttpURLConnection.HTTP_OK -> {
                            BufferedReader(InputStreamReader(connection.inputStream, Charsets.UTF_8)).use { reader ->
                                Gson().fromJson(reader, TestResponse::class.java).also { response ->
                                    val dashboardUrl = URI(baseUrl).resolve(
                                        "/${config.accountHandle}/${config.projectHandle}/tests/test-runs/${response.id}"
                                    )
                                    jobSummary.writeTests(report, dashboardUrl.toString())
                                }
                            }
                        }
                        HttpURLConnection.HTTP_UNAUTHORIZED -> throw TokenExpiredException()
                        else -> {
                            val errorBody = try {
                                connection.errorStream?.bufferedReader()?.use { it.readText() }
                            } catch (_: Exception) { null }
                            val message = "Test insights request failed with HTTP $status: ${errorBody ?: "(no response body)"}"
                            if (status in TuistRetry.RETRYABLE_STATUSES) {
                                throw TuistRetry.statusFailure(connection, status) { IOException(message) }
                            }
                            logger.warn("Tuist: $message")
                            null
                        }
                    }
                } finally {
                    connection.disconnect()
                }
            }
        }

        if (response != null) {
            logger.lifecycle("Tuist: Test insights reported successfully (test run ${response.id})")
            shardReportMarker()?.let { marker ->
                runCatching { marker.parentFile.mkdirs(); marker.writeText(response.id) }
                    .onFailure { logger.debug("Tuist: Could not record the shard's report: ${it.message}") }
            }
            // The commit's files unless the history or selection stored them, or, for a server
            // without them, the listing, which it reads only for commits it has coverage of.
            if (coverage != null) uploadCommitFiles(gitHistory, coverage.dirty)
        } else {
            logger.warn("Tuist: Failed to report test insights.")
        }
    }

    /**
     * The coverage-based selection this build applied: an unsharded build's impact run and skips,
     * recorded when it was decided, or a shard's skips and its plan's impact run, as `getShard`
     * returned them.
     */
    private fun testSelection(): TestSelectionRecord.Content? =
        if (parameters.testSelectionRecorded.getOrElse(false)) {
            TestSelectionRecord(parameters.projectDir.asFile.get()).read()
        } else {
            val skips = parameters.shardSelectionSkips.getOrElse(emptyList())
            val runId = parameters.shardTestImpactRunId.orNull
            val scope = parameters.shardCoverageScope.orNull
            if (skips.isEmpty() && runId == null && scope == null) null
            else TestSelectionRecord.Content(testImpactRunId = runId, skipTestIdentifiers = skips, coverageScope = scope)
        }

    private class MeasuredCoverage(val result: CoverageResult?, val dirty: Boolean)

    /** Best effort: a coverage problem is logged and never fails or loses the run. */
    private fun measureCoverage(selectionSkips: List<String>, serverScope: String?): MeasuredCoverage? =
        try {
            val projectDir = parameters.projectDir.asFile.get()
            val repository = CoverageRepository.load(projectDir)
            if (repository == null) {
                logger.warn("Tuist: Coverage is only reported from a Git checkout; ${projectDir.path} is not one.")
                null
            } else {
                // Only changes to tracked files make a run dirty, as for the CLI and selection's check:
                // on CI, untracked files are mostly what the job wrote.
                val dirty = try {
                    ProcessGitRunner(repository.root).capture(listOf("status", "--porcelain", "--untracked-files=no")).isNotBlank()
                } catch (_: Exception) {
                    false
                }
                val (records, outcomes) = synchronized(this) { coverageRecords.values.toList() to coverageOutcomes.toMap() }
                val executed = executedTestCases()
                val rootDirectory = repository.relative(projectDir).orEmpty()
                val moduleDirectories = parameters.coverageModuleDirectories.getOrElse(emptyMap()).mapValues { (_, directory) ->
                    listOf(rootDirectory, directory).filter { it.isNotEmpty() }.joinToString("/")
                }
                val result = GradleCoverage(
                    repository = repository,
                    moduleDirectories = moduleDirectories,
                    records = records,
                    outcomes = outcomes,
                    compiledSources = synchronized(this) { compiledSources.toMap() },
                    testTasks = parameters.coverageTestTasks.orNull,
                    excludedTaskNames = parameters.excludedTaskNames.getOrElse(emptyList()),
                    executedTests = executed
                        .filter { it.resultType != TestResult.ResultType.SKIPPED }
                        .map { CoverageExecutedTest(it.moduleName, it.className, it.testName) },
                    modulesWithFailures = executed
                        .filter { it.resultType == TestResult.ResultType.FAILURE }
                        .map { it.moduleName }
                        .toSet(),
                    sharded = (shardIndex ?: parameters.shardIndex.orNull) != null,
                    selectionSkips = selectionSkips
                ).build()
                val paths = CoveragePaths.repositoryRelative(parameters.coveragePaths.getOrElse(emptyList()), rootDirectory)
                // Scoped to the run, the listener still segments probes, which keeps TestKit builds'
                // coverage, but the report carries the run's coverage alone. Test files stay in the
                // coverage with their blobs either way, so evidence recorded earlier matches the run
                // when it becomes a baseline. The server's run policy chooses the scope when the
                // build didn't.
                val configured = parameters.coverageEvidence.getOrElse(false)
                val explicit = parameters.coverageScopeExplicit.getOrElse(false)
                val recordsEvidence = CoverageSettings.recordsEvidence(configured, explicit, serverScope)
                if (!explicit && serverScope in setOf("test", "run")) {
                    logger.lifecycle(
                        "Tuist: The run " + (if (recordsEvidence) "records what each test executed" else "reports run-level coverage") +
                            ", as the project's branch rules decide."
                    )
                }
                val evidence = result.evidence.takeIf { recordsEvidence }
                MeasuredCoverage(result.copy(coverage = CoveragePaths.within(result.coverage, paths), evidence = evidence), dirty)
            }
        } catch (e: Exception) {
            logger.warn("Tuist: The run's coverage could not be measured: ${e.message}")
            MeasuredCoverage(null, false)
        }

    /**
     * Puts the run's coverage, then its evidence, into the report, each inline when it fits what
     * the report's body limit leaves it and uploaded otherwise, as tuist_ex does. Evidence that
     * cannot be uploaded stays inline: without lines when it does not fit with them (carried
     * coverage then cannot use it), and left out when it does not fit at all.
     */
    private fun attachCoverage(report: TestReport, config: CacheConfiguration): TestReport {
        val uploader = CoverageUploader(httpClient, httpClients, parameters.url.get(), parameters.projectDir.asFile.get())
        val gson = Gson()
        fun budget(report: TestReport) = CoverageUploader.REPORT_LIMIT - gson.toJson(report).toByteArray(Charsets.UTF_8).size

        val coverage = report.coverage?.let {
            try {
                uploader.attach(it, report.id, config, budget(report.copy(coverage = null, coverageEvidence = null)))
            } catch (e: Exception) {
                logger.warn("Tuist: The run's coverage could not be uploaded: ${e.message}")
                null
            }
        }
        val withCoverage = report.copy(coverage = coverage, coverageEvidence = null)
        val evidence = report.coverageEvidence ?: return withCoverage
        val uploaded = try {
            uploader.attachEvidence(evidence, report.id, config, budget(withCoverage))
        } catch (e: Exception) {
            logger.info("Tuist: The run's coverage evidence could not be uploaded: ${e.message}")
            null
        }
        if (uploaded != null) return withCoverage.copy(coverageEvidence = uploaded)

        if (budget(withCoverage.copy(coverageEvidence = evidence)) >= 0) return withCoverage.copy(coverageEvidence = evidence)
        val withoutLines = evidence.copy(scopes = evidence.scopes?.map { it.copy(lines = null) })
        if (budget(withCoverage.copy(coverageEvidence = withoutLines)) < 0) {
            logger.warn("Tuist: The run's coverage evidence is too large to send, so test selection cannot use this run.")
            return withCoverage
        }
        logger.warn(
            "Tuist: The run's coverage evidence is too large to send with lines, so carried coverage cannot use it; " +
                "shard the run to keep them."
        )
        return withCoverage.copy(coverageEvidence = withoutLines)
    }

    private fun uploadCommitFiles(gitHistory: CollectedGitHistory?, dirty: Boolean) {
        try {
            gitHistoryService.uploadCommitFiles(gitHistory, gitHistoryPublisher, parameters.projectDir.asFile.get(), dirty, ciDetector.isCi())
        } catch (e: Exception) {
            logger.info("Tuist: The commit's files could not be uploaded: ${e.message}")
        }
    }

    private fun reportGitInfoProvider(): GitInfoProvider =
        gitInfoProvider ?: GitInfo(
            branch = parameters.gitBranch.orNull,
            commitSha = parameters.gitCommitSha.orNull,
            ref = parameters.gitRef.orNull,
            remoteUrlOrigin = parameters.gitRemoteUrlOrigin.orNull
        )
}

// --- Plugin ---

internal abstract class TuistTestInsightsPlugin @Inject constructor(
    private val eventsListenerRegistry: BuildEventsListenerRegistry,
    private val buildFeatures: BuildFeatures
) : Plugin<Project> {

    internal var ciDetector: CIDetector = EnvironmentCIDetector()

    override fun apply(project: Project) {
        val config = TuistGradleConfig.from(project) ?: return
        @Suppress("UNCHECKED_CAST")
        val buildServiceProvider = project.gradle.sharedServices.registrations
            .findByName("tuistBuildInsights")?.service as? Provider<TuistBuildInsightsService>

        val coverageTestTasks = CoverageTestTasks()
        val serviceProvider = project.gradle.sharedServices.registerIfAbsent(
            "tuistTestInsights",
            TuistTestInsightsService::class.java
        ) {
            val gitInfo = project.providers.of(GitInfoValueSource::class.java) {}.get()
            parameters.url.set(config.url)
            config.project?.let { parameters.project.set(it) }
            parameters.useEnvironmentProxy.set(config.network.proxy)
            config.actorId?.let { parameters.actorId.set(it) }
            parameters.rootProjectName.set(config.rootProjectName)
            parameters.projectDir.set(project.rootDir)
            parameters.gitBranch.set(gitInfo.branch())
            parameters.gitCommitSha.set(gitInfo.commitSha())
            parameters.gitRef.set(gitInfo.ref())
            parameters.gitRemoteUrlOrigin.set(gitInfo.remoteUrlOrigin())
            config.uploadInBackground?.let { parameters.uploadInBackground.set(it) }
            buildServiceProvider?.let { parameters.buildInsights.set(it) }
            parameters.coverageEnabled.set(config.coverageEnabled && config.stressRepetition == null)
            parameters.coverageEvidence.set(config.coverageEvidence)
            parameters.coverageModuleDirectories.set(config.moduleDirectories)
            parameters.coveragePaths.set(CoveragePaths.of(project.gradle, config))
            parameters.excludedTaskNames.set(project.gradle.startParameter.excludedTaskNames.toList())
            config.shard?.let { parameters.shardPlanId.set(it.shardPlanId.toString()) }
            config.shardIndex?.let { parameters.shardIndex.set(it) }
            parameters.coverageTestTasks.set(project.provider { coverageTestTasks.tasks })
            parameters.testSelectionRecorded.set(
                config.testSelection && config.shardIndex == null && config.stressRepetition == null &&
                    TestSelectionSupport.supported(buildFeatures, project.gradle.startParameter.isConfigureOnDemand)
            )
            parameters.shardSelectionSkips.set(config.shard?.skippedTests?.let { TestSelectionSkips.of(it).identifiers }.orEmpty())
            config.shard?.testImpactRunId?.let { parameters.shardTestImpactRunId.set(it.toString()) }
            config.shard?.coverageScope?.let { parameters.shardCoverageScope.set(it) }
            parameters.coverageScopeExplicit.set(config.coverageScopeExplicit)
        }

        val repetition = config.stressRepetition
        val quarantineEnabled = repetition == null && (config.testQuarantineEnabled ?: ciDetector.isCi())
        val coverageEnabled = config.coverageEnabled && repetition == null
        if (repetition == null && project.path == ":") {
            project.tasks.register("tuistCoverageComplete", TuistCoverageCompleteTask::class.java) {
                group = "tuist"
                description = "Tells Tuist that every run of the commit that measures coverage or uploads snapshots has reported."
                serverUrl.set(config.url)
                config.project?.let { tuistProject.set(it) }
                useEnvironmentProxy.set(config.network.proxy)
                rootDirectory.set(project.layout.projectDirectory)
                val commitProperty = project.providers.gradleProperty("tuist.coverage.commit")
                commitSha.set(
                    commitProperty.orElse(project.providers.of(GitInfoValueSource::class.java) {}.map { it.commitSha() ?: "" })
                )
                commitFromCheckout.set(commitProperty.map { false }.orElse(true))
            }
        }
        if (coverageEnabled) {
            TestTaskCoverage.applyJacoco(project)
            TestTaskCoverage.recordCompilations(project, serviceProvider)
            if (project.path == ":") configureCoverageBuild(project, serviceProvider, coverageTestTasks)
        } else if (config.testSelection && repetition == null && project.path == ":") {
            // A build that selects without coverage still reports a run whose selection left no
            // test to run, which needs its test tasks' outcomes.
            configureCoverageBuild(project, serviceProvider, coverageTestTasks)
        }

        val stressEnabled = config.stressNewTestsMode != null && repetition == null
        if (stressEnabled && project.path == ":") {
            project.tasks.register("tuistStressNewTests", TuistStressNewTestsTask::class.java) {
                group = "verification"
                description = "Reruns the test cases this build added and flags any that prove flaky."
                mode.set(config.stressNewTestsMode)
                serverUrl.set(config.url)
                config.project?.let { tuistProject.set(it) }
                useEnvironmentProxy.set(config.network.proxy)
                projectDir.set(project.rootDir)
                gradleUserHomeDir.set(project.gradle.gradleUserHomeDir)
                project.gradle.gradleHomeDir?.let { gradleHomeDir.set(it) }
                insightsService.set(serviceProvider)
                usesService(serviceProvider)
            }
        }
        val quarantineServiceProvider = if (quarantineEnabled) {
            project.gradle.sharedServices.registerIfAbsent(
                "tuistTestQuarantine",
                TuistTestQuarantineBuildService::class.java
            ) {
                parameters.serverUrl.set(config.url)
                config.project?.let { parameters.tuistProject.set(it) }
                parameters.useEnvironmentProxy.set(config.network.proxy)
                parameters.projectDir.set(project.rootDir)
            }
        } else {
            null
        }

        val moduleName = testModuleName(project)
        project.tasks.withType(Test::class.java).configureEach {
            usesService(serviceProvider)
            buildServiceProvider?.let { usesService(it) }
            addTestListener(TuistTestListener(serviceProvider, moduleName))
            if (coverageEnabled) TestTaskCoverage.configure(this, project, moduleName, serviceProvider, config.coverageTestKit)
            val taskPath = path
            doFirst {
                serviceProvider.get().registerTestTask(moduleName, taskPath)
            }

            if (repetition != null) {
                val patterns = repetition.filtersByTaskPath[taskPath].orEmpty()
                outputs.upToDateWhen { false }
                ignoreFailures = true
                filter.isFailOnNoMatchingTests = false
                patterns.forEach { filter.includeTestsMatching(it) }
                doFirst {
                    serviceProvider.get().stressRepetitionOutput = repetition.outputFile
                }
            }

            if (stressEnabled) finalizedBy(":tuistStressNewTests")

            if (quarantineServiceProvider != null) {
                usesService(quarantineServiceProvider)
                ignoreFailures = true
                // The test-retry plugin passes a task whose failed tests passed on retry by
                // setting `ignoreFailures`, which quarantine already set, so its setting is read here.
                val retriedTask = this
                val failOnPassedAfterRetry = project.provider { failOnPassedAfterRetry(retriedTask) }

                doFirst {
                    val testTask = this as Test
                    val quarantinedTests = quarantineServiceProvider.get().getQuarantinedTests()
                    serviceProvider.get().quarantineMap = quarantinedTests.muted
                    val mutedInModule = quarantinedTests.muted[moduleName].orEmpty()
                    val skippedInModule = quarantinedTests.skipped[moduleName].orEmpty()
                    skippedInModule.forEach { id ->
                        val pattern = if (id.suiteName != null) "${id.suiteName}.${id.testName}" else "*.${id.testName}"
                        testTask.filter.excludeTestsMatching(pattern)
                    }
                    if (mutedInModule.isNotEmpty() || skippedInModule.isNotEmpty()) {
                        testTask.logger.lifecycle(
                            "Tuist: Found ${mutedInModule.size + skippedInModule.size} quarantined test(s) " +
                                "in module $moduleName (${mutedInModule.size} muted, ${skippedInModule.size} skipped)"
                        )
                    }
                }

                doLast {
                    val service = serviceProvider.get()
                    if (service.hasNonQuarantinedFailures(moduleName, failOnPassedAfterRetry.get())) {
                        throw org.gradle.api.GradleException("There were failing tests in module $moduleName")
                    } else if (service.hasQuarantinedFailures(moduleName)) {
                        logger.lifecycle("Tuist: All failing tests in module $moduleName are quarantined")
                    }
                }
            }
        }
    }

    /**
     * Subscribes the service to task completions, which say which test tasks executed and which
     * were restored, and lists the build's test tasks, which say which modules a run left out.
     * Listing them reads every project, so a build with Isolated Projects or configuration on
     * demand, where not every project is configured, lists none.
     */
    private fun configureCoverageBuild(
        project: Project,
        serviceProvider: Provider<TuistTestInsightsService>,
        testTasks: CoverageTestTasks
    ) {
        try {
            eventsListenerRegistry.onTaskCompletion(serviceProvider)
        } catch (error: Exception) {
            Logging.getLogger(TuistTestInsightsPlugin::class.java)
                .warn("Tuist: Coverage cannot tell restored test tasks apart on this Gradle version: ${error.message}")
        }
        if (buildFeatures.isolatedProjects.active.get() || project.gradle.startParameter.isConfigureOnDemand) return
        project.gradle.projectsEvaluated {
            testTasks.tasks = project.allprojects.flatMap { candidate ->
                val module = testModuleName(candidate)
                candidate.tasks.withType(Test::class.java).names.filter { hasTestSources(candidate, it) }
                    .map { candidate.absoluteProjectPath(it) to module }
            }.toMap()
        }
    }
}

/**
 * The test-retry plugin's `retry.failOnPassedAfterRetry` for a test task, read reflectively
 * because the plugin is optional; false, its default, when the task has no such extension.
 */
private fun failOnPassedAfterRetry(task: Test): Boolean {
    val extension = task.extensions.findByName("retry") ?: return false
    val property = runCatching { extension.javaClass.getMethod("getFailOnPassedAfterRetry").invoke(extension) }.getOrNull()
    return ((property as? org.gradle.api.provider.Provider<*>)?.orNull as? Boolean) ?: false
}

/**
 * Whether the test task [name] has tests a run could leave out: the `java` plugin creates `test` in
 * every JVM project, and AGP a unit test task per variant, whether or not there are tests. Reads
 * names and source directories only, so no task is realized.
 *
 * A task with a Java source set of its name (`test`, a JVM test suite) has tests when that set holds
 * more than resources. Any other task is decided by the project's other source models, read through
 * reflection so the plugin depends on neither: AGP's `android.sourceSets` and Kotlin's
 * `kotlin.sourceSets`, Multiplatform's included. It has tests when any of their unit test sets
 * (`test`, `testDebug`, `jvmTest`, `androidUnitTest`; not instrumented `androidTest` or
 * `testFixtures`) holds a source file. Without either model, it is taken to have tests.
 */
private fun hasTestSources(project: Project, name: String): Boolean =
    try {
        val sourceSet = project.extensions.findByType(org.gradle.api.tasks.SourceSetContainer::class.java)?.findByName(name)
        when {
            sourceSet != null -> !sourceSet.allSource.minus(sourceSet.resources).isEmpty
            else -> unitTestSourceDirectories(project)?.any { directory ->
                directory.walkTopDown().any { it.isFile && it.extension in TEST_SOURCE_EXTENSIONS }
            } ?: true
        }
    } catch (_: Exception) {
        true
    }

private val TEST_SOURCE_EXTENSIONS = setOf("java", "kt", "groovy", "scala")

/**
 * The project's unit test source directories, existing ones only: those of the Java source sets
 * named after its test tasks (`test`, JVM test suites), and of AGP's and Kotlin's unit test sets.
 */
internal fun testSourceDirectories(project: Project): List<File> =
    try {
        val javaSets = project.extensions.findByType(org.gradle.api.tasks.SourceSetContainer::class.java)
        val fromJava = project.tasks.withType(Test::class.java).names
            .mapNotNull { javaSets?.findByName(it) }
            .flatMap { it.allSource.srcDirs }
        (fromJava + unitTestSourceDirectories(project).orEmpty()).filter { it.isDirectory }.distinct()
    } catch (_: Exception) {
        emptyList()
    }

/** The source directories of the unit test sets of AGP's and Kotlin's models; null when the project has neither. */
private fun unitTestSourceDirectories(project: Project): List<File>? {
    fun call(target: Any, method: String): Any? =
        target.javaClass.methods.firstOrNull { it.name == method && it.parameterCount == 0 }?.invoke(target)
    fun isUnitTestSet(setName: String): Boolean {
        val lower = setName.lowercase()
        return !lower.startsWith("androidtest") && !lower.contains("instrumentedtest") && !lower.startsWith("testfixtures") &&
            (setName == "test" || setName.startsWith("test") || setName.endsWith("Test"))
    }
    val models = listOf("android", "kotlin").mapNotNull { project.extensions.findByName(it) }
    val sets = models.flatMap { model -> (call(model, "getSourceSets") as? Iterable<*>)?.filterNotNull().orEmpty() }
    if (sets.isEmpty()) return null
    return sets.filter { (call(it, "getName") as? String)?.let(::isUnitTestSet) == true }.flatMap { set ->
        listOf("getJava", "getKotlin").flatMap { directories ->
            call(set, directories)?.let { call(it, "getSrcDirs") as? Iterable<*> }?.filterIsInstance<File>().orEmpty()
        }
    }
}

/** Filled once every project is configured; read when configuration ends or the service starts. */
private class CoverageTestTasks {
    @Volatile var tasks: Map<String, String>? = null
}

private class TuistTestListener(
    private val service: Provider<TuistTestInsightsService>,
    private val moduleName: String
) : TestListener, java.io.Serializable {
    override fun beforeSuite(suite: TestDescriptor) = Unit
    override fun afterSuite(suite: TestDescriptor, result: TestResult) = Unit
    override fun beforeTest(testDescriptor: TestDescriptor) = Unit
    override fun afterTest(testDescriptor: TestDescriptor, result: TestResult) {
        service.get().onTestFinished(moduleName, testDescriptor, result)
    }
}
