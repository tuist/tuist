package dev.tuist.gradle

import com.google.gson.JsonObject
import com.google.gson.JsonParser
import okhttp3.mockwebserver.Dispatcher
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.RecordedRequest
import org.gradle.testkit.runner.BuildResult
import org.gradle.testkit.runner.GradleRunner
import org.gradle.testkit.runner.TaskOutcome
import org.junit.jupiter.api.AfterEach
import org.junit.jupiter.api.BeforeEach
import org.junit.jupiter.api.Test
import org.junit.jupiter.api.io.TempDir
import java.io.File
import java.util.concurrent.CopyOnWriteArrayList
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertTrue

/**
 * Runs a two-project Java build with coverage and coverage-based test selection on, through real
 * Gradle builds in a real Git checkout, with the configuration cache: what each kind of run asks
 * Tuist, which tests it runs, and what its report says it left out.
 */
class TuistTestSelectionFunctionalTest {

    @TempDir
    lateinit var tempDir: File

    private lateinit var server: MockWebServer
    private val requests = CopyOnWriteArrayList<Pair<String, String>>()
    private val fixture = GitRepositoryFixture()
    private val apiPath = "/api/projects/test-account/test-project/tests"
    private val selectionPath = "$apiPath/selective-testing/coverage"
    private lateinit var projectDir: File

    @Volatile
    private var baseline = """{"baseline_sha":"BASELINE","reason":null,"diff_cached":true}"""

    @Volatile
    private var runId = "00000000-0000-0000-0000-0000000000a1"

    @Volatile
    private var outcome = selected("""[{"module":":core","suite":"dev.tuist.fixture.CalcTest","name":"multiplies()"},{"module":":app"}]""")

    @Volatile
    private var quarantined = "[]"

    /** Null for a server that predates commit files (404); otherwise what `files/missing` and `missing` say of the head's files. */
    @Volatile
    private var commitFiles: String? = null

    /** The commit files uploads the server received, inflated. */
    private val commitFilesUploads = CopyOnWriteArrayList<ByteArray>()

    @Volatile
    private var shard = """{"download_urls":[],"modules":[],"shard_plan_id":"00000000-0000-0000-0000-0000000000b1","suites":{},"skip":[]}"""

    @BeforeEach
    fun setUp() {
        server = MockWebServer()
        server.dispatcher = object : Dispatcher() {
            override fun dispatch(request: RecordedRequest): MockResponse {
                val path = request.path.orEmpty()
                if (path == "/commit-files-upload") {
                    commitFilesUploads += java.util.zip.InflaterInputStream(request.body.inputStream(), java.util.zip.Inflater(true)).readBytes()
                    requests += path to ""
                    return MockResponse().setResponseCode(200)
                }
                requests += path to request.body.readUtf8()
                val files = commitFiles
                return when {
                    path == "$apiPath/git-history" || path == "$apiPath/git-history/missing" || path.startsWith("$apiPath/git-history/files") ->
                        if (files == null) MockResponse().setResponseCode(404) else commitFilesResponse(path, files)
                    path == "/.well-known/tuist.json" ->
                        MockResponse().setResponseCode(200).setBody("""{"network_trusted_report_publishing":true}""")
                    path == apiPath && request.method == "POST" ->
                        MockResponse().setResponseCode(200).setBody("""{"id":"run-1","url":null}""")
                    path == "$selectionPath/baseline" ->
                        MockResponse().setResponseCode(200).setBody(baseline.replace("BASELINE", head()))
                    path == "$selectionPath/runs" ->
                        if (outcome == "NOT_FOUND") MockResponse().setResponseCode(404).setBody("""{"message":"not found"}""")
                        else MockResponse().setResponseCode(200).setBody(outcome.replace("RUN_ID", runId))
                    path == "$apiPath/coverage/settings" ->
                        MockResponse().setResponseCode(200).setBody("""{"inline_threshold_bytes":5000000}""")
                    path == "$apiPath/git-history/settings" ->
                        MockResponse().setResponseCode(200).setBody(
                            """{"window_days":365,"window_commits":5000,"deepen_budget_seconds":5,"upload_batch_size":500,"commit_file_limit":50000}"""
                        )
                    path == "$apiPath/git-history/commits/missing" || path == "$apiPath/git-history/listings/missing" -> {
                        val shas = JsonParser.parseString(requests.last().second).asJsonObject.getAsJsonArray("shas")
                        MockResponse().setResponseCode(200).setBody("""{"missing":$shas}""")
                    }
                    path.startsWith("$apiPath/git-history/") -> MockResponse().setResponseCode(204)
                    path == "$apiPath/shards" && request.method == "POST" ->
                        MockResponse().setResponseCode(200).setBody(
                            """{"id":"00000000-0000-0000-0000-0000000000b1","reference":"reference","shard_count":1,"shards":[]}"""
                        )
                    path.startsWith("$apiPath/shards/") -> MockResponse().setResponseCode(200).setBody(shard)
                    path.startsWith("$apiPath/test-cases") ->
                        MockResponse().setResponseCode(200).setBody("""{"test_cases":$quarantined}""")
                    else -> MockResponse().setResponseCode(200).setBody("{}")
                }
            }
        }
        server.start()
        projectDir = fixture.init(File(tempDir, "checkout"))
        writeProject()
        fixture.git(projectDir, "remote", "add", "origin", "https://github.com/tuist/selection-fixture.git")
        fixture.git(projectDir, "add", ".")
        fixture.git(projectDir, "commit", "-q", "-m", "Fixture")
    }

    @AfterEach
    fun tearDown() {
        server.shutdown()
    }

    @Test
    fun `a run with selection turned off is a full run, a baseline, and asks nothing`() {
        val result = runner("test", environment = mapOf("TUIST_TEST_SELECTIVE_TESTING" to "false")).build()

        assertEquals(0, selectionRequests(), result.output)
        assertEquals(TaskOutcome.SUCCESS, result.task(":app:test")?.outcome)
        val run = run(result)
        assertEquals(false, run.getAsJsonObject("coverage").get("partial").asBoolean, result.output)
        assertFalse(run.has("test_impact_run_id"), run.toString())
        assertFalse(run.has("skip_test_identifiers"), run.toString())
        // No coverage paths: the whole repository, as before.
        assertFalse(run.getAsJsonObject("coverage").has("paths"), run.toString())
    }

    @Test
    fun `a local build runs every test unless TUIST_TEST_SELECTIVE_TESTING_LOCAL turns selection on`() {
        val local = runner("test", environment = mapOf("CI" to "")).build()

        assertEquals(0, selectionRequests(), local.output)
        assertEquals(listOf("adds()", "multiplies()"), ranTests("core"))
        assertFalse(run(local).has("test_impact_run_id"), run(local).toString())

        val optedIn = runner("test", environment = mapOf("CI" to "", "TUIST_TEST_SELECTIVE_TESTING_LOCAL" to "1")).build()

        assertTrue(selectionRequests() > 0, optedIn.output)
        assertEquals(listOf("adds()"), ranTests("core"))
        assertEquals(runId, run(optedIn).get("test_impact_run_id").asString)
    }

    @Test
    fun `coverage paths scope the reported coverage and go with the selection, those leaving the repository dropped`() {
        writeProject(coveragePaths = listOf("core/**", "!core/src/main/java/dev/tuist/fixture/Calc.java", "../elsewhere/**"))
        fixture.git(projectDir, "commit", "-q", "-am", "Coverage paths")

        val result = runner("test").build()

        val expected = listOf("core/**", "!core/src/main/java/dev/tuist/fixture/Calc.java")
        val runRequest = body("$selectionPath/runs")
        assertEquals(expected, runRequest.getAsJsonArray("paths").map { it.asString }, runRequest.toString())
        val coverage = run(result).getAsJsonObject("coverage")
        assertEquals(expected, coverage.getAsJsonArray("paths").map { it.asString }, coverage.toString())
        // The app's Greeter and the excluded Calc are left out; the core's test code stays.
        assertEquals(
            listOf("core/src/test/java/dev/tuist/fixture/CalcTest.java"),
            coverage.getAsJsonArray("files").map { it.asJsonObject.get("path").asString },
            result.output
        )
    }

    @Test
    fun `a selected run skips what the selection skipped and reports it`() {
        val result = runner("test").build()

        assertTrue(result.output.contains("Tuist: Coverage-based test selection: 1 of 3 tests selected, 2 skipped. TUIST_TEST_SELECTIVE_TESTING=0 runs every test."), result.output)
        assertEquals(TaskOutcome.SUCCESS, result.task(":core:test")?.outcome, result.output)
        assertEquals(TaskOutcome.SKIPPED, result.task(":app:test")?.outcome, result.output)
        assertEquals(listOf("adds()"), ranTests("core"))

        val baselineRequest = body("$selectionPath/baseline")
        assertEquals("gradle", baselineRequest.get("build_system").asString)
        assertEquals(head(), baselineRequest.get("commit_sha").asString)
        assertEquals("selection-fixture", baselineRequest.getAsJsonObject("gradle").get("scheme").asString)
        assertFalse(baselineRequest.has("xcode"), baselineRequest.toString())

        val runRequest = body("$selectionPath/runs")
        assertEquals("gradle", runRequest.get("build_system").asString)
        assertEquals(head(), runRequest.get("baseline_sha").asString)
        assertEquals(listOf(":app", ":core"), runRequest.getAsJsonArray("modules").map { it.asJsonObject.get("name").asString })
        assertEquals("selection-fixture", runRequest.getAsJsonObject("gradle").get("scheme").asString)
        // Repository-relative, as the server matches them.
        assertEquals(listOf("core/src/test/resources/**", "!**/*.md"), runRequest.getAsJsonArray("tracked_files").map { it.asString })
        assertFalse(runRequest.has("paths"), runRequest.toString())
        // The server had the diff, so the run sends none.
        assertFalse(runRequest.has("changed_files"), runRequest.toString())

        val run = run(result)
        assertEquals(runId, run.get("test_impact_run_id").asString)
        assertEquals(true, run.getAsJsonObject("coverage").get("partial").asBoolean, result.output)
        assertEquals(
            listOf(":app", ":core/dev.tuist.fixture.CalcTest/multiplies()"),
            run.getAsJsonArray("skip_test_identifiers").map { it.asString }
        )
        assertFalse(run.has("only_test_identifiers"), run.toString())

        // Selection published the history before its baseline request; the report reuses it.
        val paths = requests.map { it.first }
        assertEquals(1, paths.count { it == "$apiPath/git-history/commits/missing" }, paths.toString())
        assertEquals(1, paths.count { it == "$apiPath/git-history/commits" }, paths.toString())
        assertTrue(paths.indexOf("$apiPath/git-history/commits") < paths.indexOf("$selectionPath/baseline"), paths.toString())
        assertEquals("client", run.get("history_source").asString, run.toString())
    }

    @Test
    fun `a skipped test leaves a selected parameterized test of the same method name running`() {
        val calcTest = File(projectDir, "core/src/test/java/dev/tuist/fixture/CalcTest.java")
        calcTest.writeText(
            calcTest.readText()
                .replace("import org.junit.jupiter.api.Test;", "import org.junit.jupiter.api.Test;\nimport org.junit.jupiter.params.ParameterizedTest;\nimport org.junit.jupiter.params.provider.ValueSource;")
                .replaceAfterLast("}", "")
                .trimEnd().removeSuffix("}") +
                "\n    @ParameterizedTest\n    @ValueSource(ints = {1, 2})\n    void multiplies(int factor) {\n        assertEquals(2 * factor, Calc.multiply(2, factor));\n    }\n}\n"
        )
        fixture.git(projectDir, "commit", "-q", "-am", "Overload multiplies")

        outcome = selected("""[{"module":":core","suite":"dev.tuist.fixture.CalcTest","name":"multiplies()"}]""")
        val result = runner(":core:test").build()

        assertEquals(TaskOutcome.SUCCESS, result.task(":core:test")?.outcome, result.output)
        val ran = ranTests("core")
        assertFalse("multiplies()" in ran, ran.toString())
        assertTrue("adds()" in ran, ran.toString())
        assertEquals(2, ran.count { it.startsWith("[") }, ran.toString())
        assertEquals(
            listOf(":core/dev.tuist.fixture.CalcTest/multiplies()"),
            run(result).getAsJsonArray("skip_test_identifiers").map { it.asString }
        )
    }

    @Test
    fun `a selection that skips every test of a project one by one passes with nothing to run there`() {
        outcome = selected("""[{"module":":core","suite":"dev.tuist.fixture.CalcTest","name":"adds()"},{"module":":core","suite":"dev.tuist.fixture.CalcTest","name":"multiplies()"}]""")

        val result = runner("test").build()

        assertEquals(TaskOutcome.SUCCESS, result.task(":core:test")?.outcome, result.output)
        assertEquals(emptyList(), ranTests("core"))
        assertEquals(TaskOutcome.SUCCESS, result.task(":app:test")?.outcome, result.output)
    }

    @Test
    fun `a run its caller narrowed to tests the selection skipped passes with nothing to run`() {
        val result = runner(":core:test", "--tests", "dev.tuist.fixture.CalcTest.multiplies").build()

        assertEquals(TaskOutcome.SUCCESS, result.task(":core:test")?.outcome, result.output)
        assertEquals(emptyList(), ranTests("core"))
    }

    @Test
    fun `a run whose selection skipped every test still reports its impact run, as the CLI and Mix do`() {
        outcome = selected("""[{"module":":core"},{"module":":app"}]""")
        val result = runner("test").build()

        assertEquals(TaskOutcome.SKIPPED, result.task(":core:test")?.outcome, result.output)
        assertEquals(TaskOutcome.SKIPPED, result.task(":app:test")?.outcome, result.output)
        val run = run(result)
        assertEquals(runId, run.get("test_impact_run_id").asString)
        assertEquals(0, run.getAsJsonArray("test_modules").size())
        assertEquals(listOf(":app", ":core"), run.getAsJsonArray("skip_test_identifiers").map { it.asString })
        assertEquals(true, run.getAsJsonObject("coverage").get("partial").asBoolean)

        // A later build that runs no test task doesn't report that selection again.
        val reports = requests.count { it.first == apiPath }
        val assemble = runner("assemble").build()
        assertEquals(reports, requests.count { it.first == apiPath }, assemble.output)
    }

    @Test
    fun `a dirty checkout sends its uncommitted changes, each test file naming the module that owns it`() {
        File(projectDir, "core/src/main/java/dev/tuist/fixture/Calc.java").appendText("\n")
        File(projectDir, "app/src/test/java/dev/tuist/fixture/app/GreeterTest.java").appendText("\n")
        File(projectDir, "untracked.txt").writeText("Written by the job.\n")

        runner("test").build()

        val request = body("$selectionPath/runs")
        val changed = request.getAsJsonArray("changed_files").map { it.asJsonObject }.associateBy { it.get("path").asString }
        // Production code names no module: its tests are selected by their evidence.
        assertEquals(emptyList(), changed.getValue("core/src/main/java/dev/tuist/fixture/Calc.java").getAsJsonArray("affected_modules").map { it.asString })
        assertEquals(listOf(":app"), changed.getValue("app/src/test/java/dev/tuist/fixture/app/GreeterTest.java").getAsJsonArray("affected_modules").map { it.asString })
        assertTrue(changed.values.all { it.get("dirty").asBoolean }, changed.toString())
        // Untracked files are neither changes nor make the checkout dirty.
        assertFalse("untracked.txt" in changed, changed.toString())
        assertEquals(true, request.get("dirty").asBoolean)
    }

    @Test
    fun `a server that stores commit files resolves the baseline from the files the history uploaded`() {
        commitFiles = "missing"

        val result = runner("test").build()

        // The history upload carried the commit's files, once, so the selection didn't diff.
        assertEquals(1, commitFilesUploads.size, requests.map { it.first }.toString())
        val tree = String(commitFilesUploads.single(), Charsets.UTF_8)
        assertTrue("\tcore/src/main/java/dev/tuist/fixture/Calc.java\u0000" in tree, tree)
        val upload = body("$apiPath/git-history")
        assertEquals(head(), upload.getAsJsonObject("files").get("sha").asString, upload.toString())
        assertEquals(0, requests.count { it.first == "$selectionPath/baseline" }, requests.toString())
        assertEquals(0, requests.count { it.first.startsWith("$apiPath/git-history/files") }, requests.toString())
        val request = body("$selectionPath/runs")
        assertEquals(true, request.get("resolve_baseline").asBoolean, request.toString())
        assertFalse(request.has("baseline_sha") || request.has("changed_files") || request.has("fallback_reason"), request.toString())
        assertFalse(request.has("uncommitted_files"), request.toString())
        assertEquals(runId, run(result).get("test_impact_run_id").asString)
        // The report sent neither the files nor the old listing again.
        assertEquals(0, requests.count { it.first.contains("/git-history/listings") }, requests.toString())
    }

    @Test
    fun `files still being written let the server decide, saying why`() {
        commitFiles = "pending"

        runner("test").build()

        assertTrue(commitFilesUploads.isEmpty())
        val request = body("$selectionPath/runs")
        assertEquals(true, request.get("resolve_baseline").asBoolean, request.toString())
        assertEquals("commit_files_pending", request.get("fallback_reason").asString, request.toString())
    }

    @Test
    fun `a dirty checkout sends every uncommitted change with both blobs, and its fallback names them`() {
        commitFiles = "stored"
        outcome = """{"id":"RUN_ID","outcome":"fallback","reason":"dirty_checkout","matched_path":null}"""
        val calc = File(projectDir, "core/src/main/java/dev/tuist/fixture/Calc.java")
        val headBlob = fixture.git(projectDir, "rev-parse", "HEAD:core/src/main/java/dev/tuist/fixture/Calc.java")
        calc.appendText("\n")
        File(projectDir, "app/src/test/java/dev/tuist/fixture/app/GreeterTest.java").delete()
        File(projectDir, "untracked.txt").writeText("Written by the job.\n")

        val result = runner("test").build()

        val request = body("$selectionPath/runs")
        assertEquals(true, request.get("resolve_baseline").asBoolean, request.toString())
        assertEquals(true, request.get("dirty").asBoolean, request.toString())
        assertFalse(request.has("changed_files"), request.toString())
        val files = request.getAsJsonArray("uncommitted_files").map { it.asJsonObject }.associateBy { it.get("path").asString }
        assertEquals(setOf("app/src/test/java/dev/tuist/fixture/app/GreeterTest.java", "core/src/main/java/dev/tuist/fixture/Calc.java"), files.keys)
        val modified = files.getValue("core/src/main/java/dev/tuist/fixture/Calc.java")
        assertEquals("M", modified.get("status").asString)
        assertEquals(headBlob, modified.get("head_blob").asString)
        assertEquals(fixture.git(projectDir, "hash-object", calc.path), modified.get("blob").asString)
        val deleted = files.getValue("app/src/test/java/dev/tuist/fixture/app/GreeterTest.java")
        assertEquals("D", deleted.get("status").asString)
        assertFalse(deleted.has("blob") && !deleted.get("blob").isJsonNull, deleted.toString())
        assertTrue(
            result.output.contains(
                "Tuist: Coverage-based test selection not applied: dirty_checkout; every test runs. Uncommitted changes in the checkout: " +
                    "app/src/test/java/dev/tuist/fixture/app/GreeterTest.java, core/src/main/java/dev/tuist/fixture/Calc.java."
            ),
            result.output
        )
    }

    @Test
    fun `selection off for the project answers 404 to the runs request`() {
        commitFiles = "stored"
        outcome = "NOT_FOUND"

        val result = runner("test").build()

        assertFalse(result.output.contains("unavailable"), result.output)
        assertFalse(run(result).has("test_impact_run_id"))
    }

    @Test
    fun `untracked files alone keep the checkout clean, so the server's diff is reused`() {
        File(projectDir, "untracked.txt").writeText("Written by the job.\n")

        runner("test").build()

        val request = body("$selectionPath/runs")
        assertEquals(false, request.get("dirty").asBoolean, request.toString())
        assertFalse(request.has("changed_files"), request.toString())
    }

    @Test
    fun `a fallback runs every test under its impact run`() {
        outcome = """{"id":"RUN_ID","outcome":"fallback","reason":"global_input_changed","matched_path":"gradle/libs.versions.toml"}"""

        val result = runner("test").build()

        assertTrue(
            result.output.contains("Tuist: Coverage-based test selection not applied: global_input_changed (gradle/libs.versions.toml); every test runs."),
            result.output
        )
        assertEquals(TaskOutcome.SUCCESS, result.task(":app:test")?.outcome)
        assertEquals(listOf("adds()", "multiplies()"), ranTests("core"))
        val run = run(result)
        assertEquals(runId, run.get("test_impact_run_id").asString)
        assertEquals(false, run.getAsJsonObject("coverage").get("partial").asBoolean)
        assertFalse(run.has("skip_test_identifiers"), run.toString())
    }

    @Test
    fun `a project that doesn't select records no impact run`() {
        baseline = """{"baseline_sha":null,"reason":"not_enabled"}"""

        val result = runner("test").build()

        assertEquals(0, requests.count { it.first == "$selectionPath/runs" }, result.output)
        assertEquals(listOf("adds()", "multiplies()"), ranTests("core"))
        val run = run(result)
        assertFalse(run.has("test_impact_run_id"), run.toString())
        assertEquals(false, run.getAsJsonObject("coverage").get("partial").asBoolean)
    }

    @Test
    fun `an unreachable server leaves every test running`() {
        baseline = "not json"

        val result = runner("test").build()

        assertTrue(result.output.contains("Tuist: Coverage-based test selection is unavailable, every test runs"), result.output)
        assertEquals(listOf("adds()", "multiplies()"), ranTests("core"))
        assertFalse(run(result).has("test_impact_run_id"))
    }

    @Test
    fun `a run with coverage off selects from other runs' evidence and records none`() {
        writeProject(coverage = false)

        val result = runner("test").build()

        assertTrue(result.output.contains("Tuist: Coverage-based test selection: 1 of 3 tests selected, 2 skipped. TUIST_TEST_SELECTIVE_TESTING=0 runs every test."), result.output)
        assertEquals(TaskOutcome.SKIPPED, result.task(":app:test")?.outcome, result.output)
        // The filter is in the listener's jar, which coverage would otherwise load.
        assertEquals(listOf("adds()"), ranTests("core"))
        val run = run(result)
        assertEquals(runId, run.get("test_impact_run_id").asString)
        assertEquals(false, run.get("coverage_enabled").asBoolean, run.toString())
        assertFalse(run.has("coverage"), run.toString())
        assertFalse(run.has("coverage_evidence"), run.toString())

        // A selection that leaves no test to run still reports its impact run.
        outcome = selected("""[{"module":":core"},{"module":":app"}]""")
        runId = "00000000-0000-0000-0000-0000000000a2"
        val skippedEverything = runner("test").build()
        assertEquals(TaskOutcome.SKIPPED, skippedEverything.task(":core:test")?.outcome, skippedEverything.output)
        assertEquals(runId, run(skippedEverything).get("test_impact_run_id").asString)
    }

    @Test
    fun `a run with coverage scoped to the run selects and reports its coverage without evidence`() {
        val result = runner("test", environment = mapOf("TUIST_TEST_COVERAGE_SCOPE" to "run")).build()

        assertTrue(result.output.contains("this build records no evidence"), result.output)
        assertEquals(listOf("adds()"), ranTests("core"))
        val run = run(result)
        assertEquals(runId, run.get("test_impact_run_id").asString)
        assertEquals(true, run.get("coverage_enabled").asBoolean, run.toString())
        assertTrue(run.has("coverage"), run.toString())
        assertFalse(run.has("coverage_evidence"), run.toString())
    }

    @Test
    fun `a build that runs no test task asks nothing`() {
        runner(":core:compileJava").build()

        assertEquals(0, selectionRequests())
    }

    @Test
    fun `quarantined tests still run when selected and stay out of the skipped tests`() {
        outcome = selected("""[{"module":":app"}]""")
        quarantined = """[{"name":"multiplies","module":{"id":"1","name":":core"},"suite":{"id":"2","name":"dev.tuist.fixture.CalcTest"},"state":"skipped"}]"""

        val result = runner("test").build()

        assertEquals(TaskOutcome.SKIPPED, result.task(":app:test")?.outcome, result.output)
        assertEquals(listOf("adds()"), ranTests("core"))
        val run = run(result)
        assertEquals(listOf(":app"), run.getAsJsonArray("skip_test_identifiers").map { it.asString })
        assertEquals(runId, run.get("test_impact_run_id").asString)
    }

    @Test
    fun `an unchanged selection reuses the configuration cache, and test tasks restored or up to date are skipped in their impact run`() {
        runner("test", "--build-cache").build()
        val firstRun = runId

        // The same selection under a new impact run: the configuration cache and the test outputs are reused.
        runId = "00000000-0000-0000-0000-0000000000a2"
        val upToDate = runner("test", "--build-cache").build()
        assertTrue(upToDate.output.contains("Reusing configuration cache"), upToDate.output)
        assertEquals(TaskOutcome.UP_TO_DATE, upToDate.task(":core:test")?.outcome, upToDate.output)
        assertEquals(TaskOutcome.SKIPPED, upToDate.task(":app:test")?.outcome, upToDate.output)
        assertEquals(2, requests.count { it.first == "$selectionPath/runs" }, upToDate.output)
        val restored = run(upToDate)
        assertEquals(runId, restored.get("test_impact_run_id").asString)
        assertTrue(runId != firstRun)
        assertEquals(true, restored.getAsJsonObject("coverage").get("partial").asBoolean)
        assertEquals(
            // :core came back up to date, so its selected test did not run either.
            listOf(":app", ":core", ":core/dev.tuist.fixture.CalcTest/multiplies()"),
            restored.getAsJsonArray("skip_test_identifiers").map { it.asString }
        )

        // From the build cache, after the outputs are gone.
        File(projectDir, "core/build").deleteRecursively()
        runId = "00000000-0000-0000-0000-0000000000a3"
        val fromCache = runner("test", "--build-cache").build()
        assertEquals(TaskOutcome.FROM_CACHE, fromCache.task(":core:test")?.outcome, fromCache.output)
        assertEquals(runId, run(fromCache).get("test_impact_run_id").asString)

        // Another selection configures the build again, and its filter is another cache key.
        outcome = selected("""[{"module":":core","suite":"dev.tuist.fixture.CalcTest","name":"adds()"}]""")
        runId = "00000000-0000-0000-0000-0000000000a4"
        val changed = runner("test", "--build-cache").build()
        assertFalse(changed.output.contains("Reusing configuration cache"), changed.output)
        assertEquals(TaskOutcome.SUCCESS, changed.task(":core:test")?.outcome, changed.output)
        assertEquals(TaskOutcome.SUCCESS, changed.task(":app:test")?.outcome, changed.output)
        assertEquals(listOf("multiplies()"), ranTests("core"))
        // One impact run per invocation, even when the build is configured again.
        assertEquals(4, requests.count { it.first == "$selectionPath/runs" }, changed.output)
        val changedRun = run(changed)
        assertEquals(runId, changedRun.get("test_impact_run_id").asString)
        assertEquals(listOf(":core/dev.tuist.fixture.CalcTest/adds()"), changedRun.getAsJsonArray("skip_test_identifiers").map { it.asString })
    }

    @Test
    fun `a run policy's full run executes test tasks that are up to date or in the build cache, and follows the scope it answers`() {
        outcome = """{"id":"RUN_ID","outcome":"fallback","reason":"run_policy_all_tests","matched_path":null,"coverage_scope":"run"}"""
        // Twice: the first build in a fresh TestKit home writes the listener's jar, which the
        // configuration cache records, so only the build after the second can reuse it.
        runner("test", "--build-cache").build()
        runner("test", "--build-cache").build()

        // Unchanged inputs would leave the tasks up to date, which runs no test and makes the run partial.
        runId = "00000000-0000-0000-0000-0000000000a2"
        val again = runner("test", "--build-cache").build()
        assertTrue(again.output.contains(TestSelectionInvocation.RUN_POLICY_MESSAGE), again.output)
        assertTrue(again.output.contains("Reusing configuration cache"), again.output)
        assertEquals(TaskOutcome.SUCCESS, again.task(":core:test")?.outcome, again.output)
        assertEquals(TaskOutcome.SUCCESS, again.task(":app:test")?.outcome, again.output)
        assertEquals(listOf("adds()", "multiplies()"), ranTests("core"))
        val full = run(again)
        assertEquals(runId, full.get("test_impact_run_id").asString)
        assertEquals(false, full.getAsJsonObject("coverage").get("partial").asBoolean, again.output)
        assertFalse(full.has("skip_test_identifiers"), full.toString())
        // The rules chose run-level coverage over the strategy's default, test-level.
        assertTrue(again.output.contains("Tuist: The run reports run-level coverage, as the project's branch rules decide."), again.output)
        assertFalse(full.has("coverage_evidence"), full.toString())
        // Its test files keep their blobs, so evidence recorded earlier matches it as a baseline.
        val testFile = full.getAsJsonObject("coverage").getAsJsonArray("files").map { it.asJsonObject }
            .single { it.get("path").asString == "core/src/test/java/dev/tuist/fixture/CalcTest.java" }
        assertEquals(true, testFile.get("is_test").asBoolean)
        assertEquals(fixture.git(projectDir, "rev-parse", "HEAD:core/src/test/java/dev/tuist/fixture/CalcTest.java"), testFile.get("git_blob_id").asString)

        // A cache entry is there to load once the outputs are gone, and the task runs anyway.
        File(projectDir, "core/build").deleteRecursively()
        val fromCache = runner("test", "--build-cache").build()
        assertEquals(TaskOutcome.SUCCESS, fromCache.task(":core:test")?.outcome, fromCache.output)
        assertEquals(false, run(fromCache).getAsJsonObject("coverage").get("partial").asBoolean, fromCache.output)

        // A scope the build sets itself wins over the rules'.
        val explicit = runner("test", "--build-cache", environment = mapOf("TUIST_TEST_COVERAGE_SCOPE" to "test")).build()
        assertTrue(run(explicit).has("coverage_evidence"), explicit.output)

        // Any other fallback restores the tasks, as before.
        outcome = """{"id":"RUN_ID","outcome":"fallback","reason":"global_input_changed","matched_path":null}"""
        val other = runner("test", "--build-cache").build()
        assertEquals(TaskOutcome.UP_TO_DATE, other.task(":core:test")?.outcome, other.output)
        assertEquals(true, run(other).getAsJsonObject("coverage").get("partial").asBoolean, other.output)
    }

    @Test
    fun `a shard of a run policy's full run executes its restored test tasks, the catch-all included, and follows the scope`() {
        // A catch-all shard: no modules, every test task.
        shard = """{"download_urls":[],"modules":[],"shard_plan_id":"00000000-0000-0000-0000-0000000000b1","suites":{},"skip":[],""" +
            """"test_impact_run_id":"$runId","test_impact_fallback_reason":"run_policy_all_tests","coverage_scope":"run"}"""
        val environment = mapOf("TUIST_SHARD_INDEX" to "0", "TUIST_SHARD_REFERENCE" to "reference")
        val first = runner("test", "--build-cache", environment = environment).build()
        assertTrue(first.output.contains(TestSelectionInvocation.RUN_POLICY_MESSAGE), first.output)

        val again = runner("test", "--build-cache", environment = environment).build()

        assertEquals(0, selectionRequests(), again.output)
        assertEquals(TaskOutcome.SUCCESS, again.task(":core:test")?.outcome, again.output)
        assertEquals(listOf("adds()", "multiplies()"), ranTests("core"))
        assertEquals(2, requests.count { it.first == apiPath }, again.output)
        val run = run(again)
        assertEquals(runId, run.get("test_impact_run_id").asString)
        assertEquals(false, run.getAsJsonObject("coverage").get("partial").asBoolean, again.output)
        assertFalse(run.has("coverage_evidence"), run.toString())

        // Another fallback's shard restores them, as before.
        shard = shard.replace("run_policy_all_tests", "no_baseline").replace(""","coverage_scope":"run"""", "")
        val other = runner("test", "--build-cache", environment = environment).build()
        assertEquals(TaskOutcome.UP_TO_DATE, other.task(":core:test")?.outcome, other.output)
    }

    @Test
    fun `a shard applies the skipped tests its plan names`() {
        shard = """{"download_urls":[],"modules":[":core"],"shard_plan_id":"00000000-0000-0000-0000-0000000000b1","suites":{":core":["dev.tuist.fixture.CalcTest"]},"skip":[],""" +
            """"skipped_tests":[{"module":":core","suite":"dev.tuist.fixture.CalcTest","name":"multiplies()"}],"test_impact_run_id":"$runId"}"""

        val result = runner("test", environment = mapOf("TUIST_SHARD_INDEX" to "0", "TUIST_SHARD_REFERENCE" to "reference")).build()

        // The plan job selected; the shard asks nothing.
        assertEquals(0, selectionRequests(), result.output)
        assertEquals(listOf("adds()"), ranTests("core"))
        val run = run(result)
        assertEquals("00000000-0000-0000-0000-0000000000b1", run.get("shard_plan_id").asString)
        assertEquals(runId, run.get("test_impact_run_id").asString)
        assertEquals(true, run.getAsJsonObject("coverage").get("partial").asBoolean, result.output)
        assertEquals(listOf(":core/dev.tuist.fixture.CalcTest/multiplies()"), run.getAsJsonArray("skip_test_identifiers").map { it.asString })
    }

    @Test
    fun `the shard plan names the impact run whatever its outcome`() {
        val prepare = runner("tuistPrepareTestShards", "-PtuistShardMax=2", environment = mapOf("TUIST_SHARD_REFERENCE" to "reference")).build()

        assertEquals(1, requests.count { it.first == "$selectionPath/runs" }, prepare.output)
        val plan = body("$apiPath/shards")
        assertEquals(runId, plan.get("test_impact_run_id").asString)

        outcome = """{"id":"RUN_ID","outcome":"fallback","reason":"no_baseline","matched_path":null}"""
        runner("tuistPrepareTestShards", "-PtuistShardMax=2", environment = mapOf("TUIST_SHARD_REFERENCE" to "reference")).build()
        assertEquals(runId, body("$apiPath/shards").get("test_impact_run_id").asString)
    }

    // --- Fixture ---

    private fun selected(skipped: String): String {
        val count = JsonParser.parseString(skipped).asJsonArray.sumOf { entry ->
            when {
                entry.asJsonObject.has("name") -> 1
                else -> if (entry.asJsonObject.get("module").asString == ":app") 1 else 2
            }.toInt()
        }
        return """{"id":"RUN_ID","outcome":"selected","counts":{"requested":3,"selected":${3 - count},"skipped":$count},"skipped_tests":$skipped}"""
    }

    private fun head(): String = fixture.git(projectDir, "rev-parse", "HEAD")

    /**
     * A server that stores commit files: [files] is `missing` (offers an upload, which is written),
     * `pending` (an earlier upload is being written) or `stored`.
     */
    private fun commitFilesResponse(path: String, files: String): MockResponse {
        val target = """[{"sha":"${head()}","bases":[],"storage_key":"key","upload_url":"${server.url("/commit-files-upload")}"}]"""
        val missing = if (files == "missing") target else "[]"
        val pending = if (files == "pending") """["${head()}"]""" else "[]"
        val body = when (path) {
            "$apiPath/git-history/missing" -> """{"missing_commits":[],"missing_files":$missing,"pending_files":$pending}"""
            "$apiPath/git-history/files/missing" -> """{"missing":$missing,"pending":$pending}"""
            "$apiPath/git-history/files" -> """{"status":"written"}"""
            else -> if (files == "missing") """{"files_status":"written"}""" else "{}"
        }
        return MockResponse().setResponseCode(200).setBody(body)
    }

    private fun selectionRequests(): Int = requests.count { it.first.startsWith(selectionPath) }

    /** The tests the module's last test task ran, from its JUnit XML report. */
    private fun ranTests(module: String): List<String> =
        File(projectDir, "$module/build/test-results/test").listFiles { file -> file.extension == "xml" }.orEmpty()
            .flatMap { Regex("<testcase name=\"([^\"]+)\"").findAll(it.readText()).map { match -> match.groupValues[1] }.toList() }
            .sorted()

    private fun run(result: BuildResult? = null): JsonObject {
        val match = requests.lastOrNull { it.first == apiPath }
        assertNotNull(match, "the run was not reported:\n${result?.output}")
        return JsonParser.parseString(match.second).asJsonObject
    }

    private fun body(path: String): JsonObject =
        JsonParser.parseString(requests.last { it.first == path }.second).asJsonObject

    private fun runner(vararg arguments: String, environment: Map<String, String> = emptyMap()): GradleRunner =
        GradleRunner.create()
            .withProjectDir(projectDir)
            .withArguments(arguments.toList() + listOf("--configuration-cache", "--stacktrace"))
            .withPluginClasspath()
            .withEnvironment(
                (
                    System.getenv().filterKeys { key -> key !in ciEnvironmentVariables && !key.startsWith("TUIST_") } +
                        fixture.environment +
                        mapOf(
                            "CI" to "1",
                            "TUIST_URL" to server.url("/").toString().trimEnd('/'),
                            "TUIST_TOKEN" to "test-token"
                        ) + environment
                    ).filterValues { it.isNotEmpty() }
            )

    private fun writeProject(coverage: Boolean = true, coveragePaths: List<String> = emptyList()) {
        val pathsLine = if (coveragePaths.isEmpty()) "" else
            "\n        paths.addAll(listOf(${coveragePaths.joinToString { "\"$it\"" }}))"
        val coverageBlock = if (coverage) "\n    coverage {\n        enabled = true$pathsLine\n    }" else ""
        File(projectDir, ".gitignore").writeText("build/\n.gradle/\n.kotlin/\n")
        File(projectDir, "settings.gradle.kts").writeText(
            """
            plugins {
                id("dev.tuist")
            }

            tuist {
                project = "test-account/test-project"
                uploadInBackground = false
                buildCache {
                    enabled = false
                }$coverageBlock
                selectiveTesting {
                    strategy = "coverage"
                    trackedFiles.addAll(listOf("core/src/test/resources/**", "!**/*.md"))
                }
            }

            buildCache {
                local {
                    directory = File(rootDir, ".gradle/test-build-cache")
                }
            }

            rootProject.name = "selection-fixture"
            include("core", "app")
            """.trimIndent()
        )
        File(projectDir, "build.gradle.kts").writeText("")
        val common = """
            plugins {
                java
            }

            dependencies {
                testImplementation(files(${classpath("junit", "opentest4j", "apiguardian")}))
            }

            plugins.withId("jacoco") {
                dependencies {
                    "jacocoAgent"(files(${classpath("org.jacoco.agent")}))
                }
            }

            tasks.withType<Test>().configureEach {
                useJUnitPlatform()
            }
        """.trimIndent()
        write("core/build.gradle.kts", common)
        write("app/build.gradle.kts", common + "\n\ndependencies {\n    implementation(project(\":core\"))\n}\n")
        write(
            "core/src/main/java/dev/tuist/fixture/Calc.java",
            """
            package dev.tuist.fixture;

            public final class Calc {
                public static int add(int a, int b) {
                    return a + b;
                }

                public static int multiply(int a, int b) {
                    return a * b;
                }
            }
            """.trimIndent()
        )
        write(
            "core/src/test/java/dev/tuist/fixture/CalcTest.java",
            """
            package dev.tuist.fixture;

            import static org.junit.jupiter.api.Assertions.assertEquals;

            import org.junit.jupiter.api.Test;

            public class CalcTest {
                @Test
                void adds() {
                    assertEquals(3, Calc.add(1, 2));
                }

                @Test
                void multiplies() {
                    assertEquals(6, Calc.multiply(2, 3));
                }
            }
            """.trimIndent()
        )
        write(
            "app/src/main/java/dev/tuist/fixture/app/Greeter.java",
            """
            package dev.tuist.fixture.app;

            import dev.tuist.fixture.Calc;

            public final class Greeter {
                public static String greet(String name) {
                    return "Hello " + name + " " + Calc.add(1, 1);
                }
            }
            """.trimIndent()
        )
        write(
            "app/src/test/java/dev/tuist/fixture/app/GreeterTest.java",
            """
            package dev.tuist.fixture.app;

            import static org.junit.jupiter.api.Assertions.assertEquals;

            import org.junit.jupiter.api.Test;

            public class GreeterTest {
                @Test
                void greets() {
                    assertEquals("Hello Tuist 2", Greeter.greet("Tuist"));
                }
            }
            """.trimIndent()
        )
    }

    private fun write(path: String, content: String) {
        val file = File(projectDir, path)
        file.parentFile.mkdirs()
        file.writeText(content)
    }

    private fun classpath(vararg names: String): String =
        System.getProperty("java.class.path")
            .split(File.pathSeparator)
            .filter { entry -> names.any { File(entry).name.startsWith(it) } }
            .joinToString(", ") { "\"${it.replace("\\", "\\\\")}\"" }

    private val ciEnvironmentVariables = setOf(
        "CI", "GITHUB_ACTIONS", "GITHUB_RUN_ID", "GITHUB_REF", "GITHUB_HEAD_REF", "GITHUB_BASE_REF", "GITHUB_SHA",
        "GITLAB_CI", "CI_PIPELINE_ID", "CI_COMMIT_REF_NAME", "CI_MERGE_REQUEST_REF_PATH", "CI_MERGE_REQUEST_IID",
        "CI_MERGE_REQUEST_TARGET_BRANCH_NAME", "CIRCLECI", "CIRCLE_WORKFLOW_ID", "BUILDKITE", "BUILDKITE_BUILD_ID",
        "BUILDKITE_BRANCH", "BUILDKITE_PULL_REQUEST", "BUILDKITE_PULL_REQUEST_BASE_BRANCH", "CM_BUILD_ID", "BITRISE_IO"
    )
}
