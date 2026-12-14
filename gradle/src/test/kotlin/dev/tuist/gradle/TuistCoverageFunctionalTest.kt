package dev.tuist.gradle

import com.google.gson.JsonArray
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
import kotlin.test.assertNull
import kotlin.test.assertTrue

/**
 * Runs a two-project Java build with coverage on, through real Gradle builds in a real Git
 * checkout, with the configuration cache: what each kind of run reports as its coverage, its
 * test-scoped evidence and what it left out.
 */
class TuistCoverageFunctionalTest {

    @TempDir
    lateinit var tempDir: File

    private lateinit var server: MockWebServer
    private val requests = CopyOnWriteArrayList<Pair<String, String>>()
    private val fixture = GitRepositoryFixture()
    private val apiPath = "/api/projects/test-account/test-project/tests"
    private val webPath get() = server.url("/test-account/test-project").toString()
    private lateinit var projectDir: File

    @Volatile
    private var quarantined = "[]"

    @Volatile
    private var completionPending = false
    private var completionBody = """{"coverage":"82.5"}"""

    @Volatile
    private var inlineThreshold = 5_000_000

    /** Whether the server hands out an upload for the run's evidence too, as servers since it was added do. */
    @Volatile
    private var evidenceUploads = false

    private val uploads = java.util.concurrent.ConcurrentHashMap<String, ByteArray>()

    @Volatile
    private var shardPlanId = "00000000-0000-0000-0000-000000000001"

    @BeforeEach
    fun setUp() {
        server = MockWebServer()
        server.dispatcher = object : Dispatcher() {
            override fun dispatch(request: RecordedRequest): MockResponse {
                val path = request.path.orEmpty()
                val body = request.body.readByteArray()
                // Credential-free reports arrive as raw DEFLATE.
                val text = if (request.getHeader("Content-Encoding") == "deflate") {
                    java.util.zip.InflaterInputStream(body.inputStream(), java.util.zip.Inflater(true)).readBytes()
                } else body
                requests += path to String(text, Charsets.UTF_8)
                if (path.startsWith("/storage/")) uploads[path] = body
                return when {
                    path == "/.well-known/tuist.json" ->
                        MockResponse().setResponseCode(200).setBody("""{"network_trusted_report_publishing":true}""")
                    path.contains("/api/cache/endpoints") ->
                        MockResponse().setResponseCode(200)
                            .setBody("""{"endpoints":["${server.url("/").toString().trimEnd('/')}"]}""")
                    path == apiPath && request.method == "POST" ->
                        MockResponse().setResponseCode(200).setBody("""{"id":"run-1","url":null}""")
                    path == "$apiPath/coverage/settings" ->
                        MockResponse().setResponseCode(200).setBody("""{"inline_threshold_bytes":$inlineThreshold}""")
                    path == "$apiPath/coverage/uploads" -> {
                        val evidence = if (evidenceUploads) {
                            ""","evidence_storage_key":"runs/run-1/coverage_evidence.ndjson.deflate",""" +
                                """"evidence_upload_url":"${server.url("/storage/evidence")}""""
                        } else {
                            ""
                        }
                        MockResponse().setResponseCode(200).setBody(
                            """{"storage_key":"runs/run-1/coverage.ndjson.deflate","upload_url":"${server.url("/storage/put")}"$evidence}"""
                        )
                    }
                    path == "$apiPath/git-history/settings" ->
                        MockResponse().setResponseCode(200).setBody(
                            """{"window_days":365,"window_commits":5000,"deepen_budget_seconds":5,"upload_batch_size":500,"commit_file_limit":50000}"""
                        )
                    path == "$apiPath/git-history/commits/missing" || path == "$apiPath/git-history/listings/missing" -> {
                        val shas = JsonParser.parseString(requests.last().second).asJsonObject.getAsJsonArray("shas")
                        MockResponse().setResponseCode(200).setBody("""{"missing":$shas}""")
                    }
                    // A server that predates commit files, which gets the listing.
                    path == "$apiPath/git-history/missing" || path.startsWith("$apiPath/git-history/files") ->
                        MockResponse().setResponseCode(404)
                    path.startsWith("$apiPath/git-history/") -> MockResponse().setResponseCode(204)
                    path.startsWith("$apiPath/coverage/commits/") && completionPending ->
                        MockResponse().setResponseCode(202).setBody("""{"message":"No run of the commit gathered coverage yet"}""")
                    path.startsWith("$apiPath/coverage/commits/") ->
                        MockResponse().setResponseCode(200).setBody(completionBody)
                    // A catch-all shard: it runs every test task without a filter.
                    path.startsWith("$apiPath/shards/") ->
                        MockResponse().setResponseCode(200).setBody(
                            """{"download_urls":[],"modules":[],"shard_plan_id":"$shardPlanId","suites":{},"skip":[]}"""
                        )
                    path.startsWith("$apiPath/test-cases") ->
                        MockResponse().setResponseCode(200).setBody("""{"test_cases":$quarantined}""")
                    else -> MockResponse().setResponseCode(200).setBody("{}")
                }
            }
        }
        server.start()
        projectDir = fixture.init(File(tempDir, "checkout"))
        writeProject()
        fixture.git(projectDir, "remote", "add", "origin", "https://github.com/tuist/coverage-fixture.git")
        fixture.git(projectDir, "add", ".")
        fixture.git(projectDir, "commit", "-q", "-m", "Fixture")
    }

    @AfterEach
    fun tearDown() {
        server.shutdown()
    }

    @Test
    fun `a full run reports its coverage and each test's evidence`() {
        val result = runner("test").build()
        val run = run(result)

        assertEquals(true, run.get("coverage_enabled").asBoolean)
        assertEquals(false, run.get("git_dirty").asBoolean)
        assertFalse(run.has("only_test_identifiers"), run.toString())
        assertFalse(run.has("skip_test_identifiers"), run.toString())

        val coverage = run.getAsJsonObject("coverage")
        assertEquals("jacoco", coverage.get("tool").asString)
        assertEquals(false, coverage.get("partial").asBoolean, result.output)

        val calc = file(coverage, "core/src/main/java/dev/tuist/fixture/Calc.java")
        assertEquals(listOf(":core"), calc.getAsJsonArray("targets").map { it.asString })
        assertEquals(false, calc.get("is_test").asBoolean)
        assertEquals(blob("core/src/main/java/dev/tuist/fixture/Calc.java"), calc.get("git_blob_id").asString)
        val lines = lineCounts(calc)
        // `add`, `multiply` and `warmUp` ran; `unused` never did.
        assertEquals(1, lines[line("Calc.java", "return a + b")])
        assertEquals(1, lines[line("Calc.java", "return a * b")])
        assertEquals(0, lines[line("Calc.java", "return -a")])
        assertTrue(calc.getAsJsonArray("functions").any { it.asJsonObject.get("name").asString == "Calc.add(int, int)" })

        val greeter = file(coverage, "app/src/main/java/dev/tuist/fixture/app/Greeter.java")
        assertEquals(listOf(":app"), greeter.getAsJsonArray("targets").map { it.asString })

        val test = file(coverage, "core/src/test/java/dev/tuist/fixture/CalcTest.java")
        assertEquals(true, test.get("is_test").asBoolean)
        assertEquals(0, test.getAsJsonArray("line_numbers").size())

        val evidence = run.getAsJsonObject("coverage_evidence")
        assertEquals("collected", evidence.get("status").asString)
        val calcPath = "core/src/main/java/dev/tuist/fixture/Calc.java"
        // Each test has the lines it ran itself; what the class's @BeforeAll ran is its suite's.
        assertEquals(
            listOf(line("Calc.java", "return a + b")).flatMap { listOf(it, it) },
            scopeLines(evidence, "test", ":core", "dev.tuist.fixture.CalcTest", "adds()", calcPath)
        )
        assertFalse(line("Calc.java", "return a * b") in expand(scopeLines(evidence, "test", ":core", "dev.tuist.fixture.CalcTest", "adds()", calcPath)))
        assertTrue(line("Calc.java", "return a * b") in expand(scopeLines(evidence, "test", ":core", "dev.tuist.fixture.CalcTest", "multiplies()", calcPath)))
        assertTrue(line("Calc.java", "warmed = true") in expand(scopeLines(evidence, "suite", ":core", "dev.tuist.fixture.CalcTest", "", calcPath)))
        assertFalse(line("Calc.java", "warmed = true") in expand(scopeLines(evidence, "test", ":core", "dev.tuist.fixture.CalcTest", "adds()", calcPath)))
        // The app's test runs core's code through it. No scope holds a whole test JVM.
        assertTrue(calcPath in scopePaths(evidence, "test", ":app", "dev.tuist.fixture.app.GreeterTest", "greets()"))
        assertTrue(evidence.getAsJsonArray("scopes").none { it.asJsonObject.get("kind").asString == "target" })
        assertEquals(0, evidence.getAsJsonArray("overlapped_tests").size())

        // A clean checkout's listing follows the run.
        val paths = requests.map { it.first }
        assertTrue(paths.indexOf("$apiPath/git-history/listings") > paths.indexOf(apiPath), paths.toString())
        val listing = body("$apiPath/git-history/listings")
        assertTrue(listing.getAsJsonArray("files").any { it.asJsonObject.get("path").asString == calcPath })
    }

    @Test
    fun `what a test's TestKit build runs counts as the test's coverage`() {
        val pluginPath = "plugin/src/main/java/dev/tuist/fixture/plugin/GreetPlugin.java"
        File(projectDir, "settings.gradle.kts").appendText("\ninclude(\"plugin\")\n")
        write(
            "plugin/build.gradle.kts",
            """
            plugins {
                `java-gradle-plugin`
            }

            dependencies {
                testImplementation(gradleTestKit())
                testImplementation(files(${classpath("junit", "opentest4j", "apiguardian")}))
            }

            plugins.withId("jacoco") {
                dependencies {
                    "jacocoAgent"(files(${classpath("org.jacoco.agent")}))
                }
            }

            // Like the functionalTest source set `gradle init` generates: the tests reach the
            // plugin only through TestKit's plugin classpath.
            sourceSets.test {
                compileClasspath -= sourceSets.main.get().output
                runtimeClasspath -= sourceSets.main.get().output
            }

            gradlePlugin {
                plugins {
                    create("greet") {
                        id = "dev.tuist.fixture.greet"
                        implementationClass = "dev.tuist.fixture.plugin.GreetPlugin"
                    }
                }
            }

            tasks.withType<Test>().configureEach {
                useJUnitPlatform()
            }
            """.trimIndent()
        )
        write(
            pluginPath,
            """
            package dev.tuist.fixture.plugin;

            import org.gradle.api.Plugin;
            import org.gradle.api.Project;

            public final class GreetPlugin implements Plugin<Project> {
                @Override
                public void apply(Project project) {
                    project.getTasks().register("greet", task -> { String name = project.getName(); task.doLast(action -> System.out.println(greeting(name))); });
                }

                static String greeting(String name) {
                    return "Hello from " + name;
                }

                static String unused() {
                    return "never";
                }
            }
            """.trimIndent()
        )
        write(
            "plugin/src/test/java/dev/tuist/fixture/plugin/GreetPluginTest.java",
            """
            package dev.tuist.fixture.plugin;

            import static org.junit.jupiter.api.Assertions.assertTrue;

            import java.io.File;
            import java.nio.file.Files;
            import org.gradle.testkit.runner.BuildResult;
            import org.gradle.testkit.runner.GradleRunner;
            import org.junit.jupiter.api.Test;
            import org.junit.jupiter.api.io.TempDir;

            public class GreetPluginTest {
                @TempDir
                File directory;

                @Test
                void greets() throws Exception {
                    Files.write(new File(directory, "settings.gradle").toPath(), "rootProject.name = 'greeted'".getBytes());
                    Files.write(new File(directory, "build.gradle").toPath(), "plugins { id 'dev.tuist.fixture.greet' }".getBytes());
                    BuildResult result = GradleRunner.create()
                        .withProjectDir(directory)
                        .withPluginClasspath()
                        .withArguments("greet", "--configuration-cache")
                        .build();
                    assertTrue(result.getOutput().contains("Hello from greeted"), result.getOutput());
                }

                @Test
                void touchesNothing() {
                    assertTrue(true);
                }
            }
            """.trimIndent()
        )
        fixture.git(projectDir, "add", ".")
        fixture.git(projectDir, "commit", "-q", "-m", "Fixture plugin")

        val result = runner(":plugin:test").build()
        val run = run(result)

        val coverage = run.getAsJsonObject("coverage")
        val lines = lineCounts(file(coverage, pluginPath))
        assertEquals(1, lines[line("GreetPlugin.java", "return \"Hello from \"")], result.output)
        assertEquals(0, lines[line("GreetPlugin.java", "return \"never\"")])

        val evidence = run.getAsJsonObject("coverage_evidence")
        val greets = expand(scopeLines(evidence, "test", ":plugin", "dev.tuist.fixture.plugin.GreetPluginTest", "greets()", pluginPath))
        assertTrue(line("GreetPlugin.java", "getTasks().register") in greets, greets.toString())
        assertTrue(line("GreetPlugin.java", "return \"Hello from \"") in greets, greets.toString())
        assertFalse(line("GreetPlugin.java", "return \"never\"") in greets, greets.toString())
        assertFalse(pluginPath in scopePaths(evidence, "test", ":plugin", "dev.tuist.fixture.plugin.GreetPluginTest", "touchesNothing()"))
        assertFalse(result.output.contains("does not match the classes"), result.output)

        // Tests that give their builds JVM arguments of their own keep them, so those builds run
        // without the agent, and the plugin's classes are left out rather than read as never run.
        val testPath = File(projectDir, "plugin/src/test/java/dev/tuist/fixture/plugin/GreetPluginTest.java")
        testPath.writeText(
            testPath.readText().replace(
                "Files.write(new File(directory, \"settings.gradle\")",
                "Files.write(new File(directory, \"gradle.properties\").toPath(), \"org.gradle.jvmargs=-Xmx384m -Dfixture=1\\n\".getBytes());\n" +
                    "        Files.write(new File(directory, \"settings.gradle\")"
            )
        )
        val ownArguments = runner(":plugin:test").build()
        assertTrue(ownArguments.output.contains(CoverageListenerArguments.testKitWarning(":plugin:test", listOf("-Xmx384m -Dfixture=1"))), ownArguments.output)
        assertNoPluginCoverage(run(ownArguments), pluginPath)

        // Set on the test task, they reach the builds with the agent.
        File(projectDir, "plugin/build.gradle.kts").appendText(
            "\ntasks.withType<Test>().configureEach {\n    systemProperty(\"org.gradle.jvmargs\", \"-Xmx384m -Dfixture=1\")\n}\n"
        )
        val onTask = runner(":plugin:test").build()
        assertFalse(onTask.output.contains("Coverage leaves out the code that the Gradle TestKit builds"), onTask.output)
        assertTrue(pluginPath in scopePaths(run(onTask).getAsJsonObject("coverage_evidence"), "test", ":plugin", "dev.tuist.fixture.plugin.GreetPluginTest", "greets()"))

        // A test task can leave its tests' TestKit builds out.
        File(projectDir, "plugin/build.gradle.kts").appendText(
            "\ntasks.withType<Test>().configureEach {\n    systemProperty(\"tuist.coverage.testkit\", \"false\")\n}\n"
        )
        assertNoPluginCoverage(run(runner(":plugin:test").build()), pluginPath)
    }

    private fun assertNoPluginCoverage(run: JsonObject, pluginPath: String) {
        assertFalse(pluginPath in scopePaths(run.getAsJsonObject("coverage_evidence"), "test", ":plugin", "dev.tuist.fixture.plugin.GreetPluginTest", "greets()"))
        assertTrue(run.getAsJsonObject("coverage").getAsJsonArray("files").none { it.asJsonObject.get("path").asString == pluginPath })
    }

    @Test
    fun `a test class that shadows a main class counts for its own file`() {
        val mainClock = "core/src/main/java/dev/tuist/fixture/Clock.java"
        val testClock = "core/src/test/java/dev/tuist/fixture/Clock.java"
        write(mainClock, "package dev.tuist.fixture;\n\npublic final class Clock {\n    public static long now() {\n        return System.currentTimeMillis();\n    }\n}\n")
        // The test JVM loads this copy: test classes come first on the test classpath.
        write(testClock, "package dev.tuist.fixture;\n\npublic final class Clock {\n\n\n\n    public static long now() {\n        return 42L;\n    }\n}\n")
        write(
            "core/src/test/java/dev/tuist/fixture/ClockTest.java",
            "package dev.tuist.fixture;\n\nimport static org.junit.jupiter.api.Assertions.assertEquals;\n\nimport org.junit.jupiter.api.Test;\n\n" +
                "public class ClockTest {\n    @Test\n    void ticks() {\n        assertEquals(42L, Clock.now());\n    }\n}\n"
        )
        fixture.git(projectDir, "add", ".")
        fixture.git(projectDir, "commit", "-q", "-m", "Shadowed clock")

        val result = runner("test").build()
        val run = run(result)
        val coverage = run.getAsJsonObject("coverage")

        assertEquals(false, coverage.get("partial").asBoolean, result.output)
        val main = file(coverage, mainClock)
        assertEquals(false, main.get("is_test").asBoolean)
        assertEquals(0, main.get("covered_lines").asInt, main.toString())
        val test = file(coverage, testClock)
        assertEquals(true, test.get("is_test").asBoolean)
        assertTrue(test.get("covered_lines").asInt > 0, test.toString())

        val paths = scopePaths(run.getAsJsonObject("coverage_evidence"), "test", ":core", "dev.tuist.fixture.ClockTest", "ticks()")
        assertTrue(testClock in paths, paths.toString())
        assertFalse(mainClock in paths, paths.toString())
    }

    @Test
    fun `JaCoCo instruments only the repository's classes unless the build script says otherwise`() {
        fun executedClasses(): Set<String> {
            val store = org.jacoco.core.data.ExecutionDataStore()
            GradleCoverage.readExecutionData(File(projectDir, "app/build/jacoco/test.exec").readBytes(), store)
            return store.contents.map { it.name }.toSet()
        }

        runner("cleanTest", "test").build()
        // Again from the configuration cache, which restores the task's JaCoCo settings.
        val reused = runner("cleanTest", "test").build()
        assertTrue(reused.output.contains("Reusing configuration cache"), reused.output)
        val instrumented = executedClasses()
        assertTrue("dev/tuist/fixture/Calc" in instrumented, instrumented.toString())
        assertTrue("dev/tuist/fixture/app/Greeter" in instrumented, instrumented.toString())
        assertTrue(instrumented.none { it.startsWith("org/junit/") }, instrumented.toString())

        File(projectDir, "app/build.gradle.kts").appendText(
            """

            plugins.withId("jacoco") {
                tasks.withType<Test>().configureEach {
                    extensions.configure<JacocoTaskExtension> {
                        includes = listOf("dev.tuist.fixture.app.*", "org.junit.*")
                    }
                }
            }
            """.trimIndent()
        )
        runner("test").build()
        val configured = executedClasses()
        assertTrue("dev/tuist/fixture/app/Greeter" in configured, configured.toString())
        assertFalse("dev/tuist/fixture/Calc" in configured, configured.toString())
        assertTrue(configured.any { it.startsWith("org/junit/") }, configured.toString())
    }

    @Test
    fun `a stand-in in a dependency's package instruments only the repository's classes of that package`() {
        write(
            "core/src/main/java/org/junit/jupiter/api/Stand.java",
            "package org.junit.jupiter.api;\n\npublic final class Stand {\n    public static int touch() {\n        return 1;\n    }\n}\n"
        )
        write(
            "core/src/test/java/dev/tuist/fixture/StandTest.java",
            """
            package dev.tuist.fixture;

            import static org.junit.jupiter.api.Assertions.assertEquals;

            import org.junit.jupiter.api.Stand;
            import org.junit.jupiter.api.Test;

            public class StandTest {
                @Test
                void touches() {
                    assertEquals(1, Stand.touch());
                }
            }
            """.trimIndent()
        )
        fixture.git(projectDir, "add", ".")
        fixture.git(projectDir, "commit", "-q", "-m", "Add a stand-in")

        val result = runner(":core:test", ":app:test").build()

        val store = org.jacoco.core.data.ExecutionDataStore()
        GradleCoverage.readExecutionData(File(projectDir, "core/build/jacoco/test.exec").readBytes(), store)
        val instrumented = store.contents.map { it.name }.toSet()
        assertTrue("org/junit/jupiter/api/Stand" in instrumented, instrumented.toString())
        assertTrue("dev/tuist/fixture/Calc" in instrumented, instrumented.toString())
        assertTrue(instrumented.none { it.startsWith("org/junit/jupiter/api/") && it != "org/junit/jupiter/api/Stand" }, instrumented.toString())
        assertEquals(false, run(result).getAsJsonObject("coverage").get("partial").asBoolean, result.output)
    }

    @Test
    fun `includes too long for the command line reach the test JVM through an argument file`() {
        // Named class by class, as Hilt's `hilt_aggregated_deps` classes are: past the 128 KiB
        // Linux takes in one argument.
        val stands = (0 until 2_000).map { "StandInForAGeneratedModuleWithAQuiteLongName$it" }
        for (stand in stands) {
            write("core/src/main/java/org/junit/jupiter/api/$stand.java", "package org.junit.jupiter.api;\n\npublic final class $stand {}\n")
        }
        write(
            "core/src/main/java/org/junit/jupiter/api/Stand.java",
            "package org.junit.jupiter.api;\n\npublic final class Stand {\n    public static int touch() {\n        return 1;\n    }\n}\n"
        )
        write(
            "core/src/test/java/dev/tuist/fixture/StandTest.java",
            """
            package dev.tuist.fixture;

            import static org.junit.jupiter.api.Assertions.assertEquals;

            import org.junit.jupiter.api.Stand;
            import org.junit.jupiter.api.Test;

            public class StandTest {
                @Test
                void touches() {
                    assertEquals(1, Stand.touch());
                }
            }
            """.trimIndent()
        )
        fixture.git(projectDir, "add", ".")
        fixture.git(projectDir, "commit", "-q", "-m", "Add stand-ins")

        val result = runner(":core:test", ":app:test").build()

        val store = org.jacoco.core.data.ExecutionDataStore()
        GradleCoverage.readExecutionData(File(projectDir, "core/build/jacoco/test.exec").readBytes(), store)
        val instrumented = store.contents.map { it.name }.toSet()
        assertTrue("org/junit/jupiter/api/Stand" in instrumented, instrumented.toString())
        assertTrue(instrumented.none { it.startsWith("org/junit/jupiter/api/") && it != "org/junit/jupiter/api/Stand" }, instrumented.toString())
        val run = run(result)
        assertEquals(false, run.getAsJsonObject("coverage").get("partial").asBoolean, result.output)
        assertTrue(scopePaths(run.getAsJsonObject("coverage_evidence"), "test", ":core", "dev.tuist.fixture.StandTest", "touches()").isNotEmpty(), result.output)
        val argumentFile = File(projectDir, "core/build/tmp/test/jacoco-agent.args")
        assertTrue(argumentFile.isFile)

        // A Gradle whose JaCoCo plugin names its provider otherwise: the package, mostly the
        // repository's, is named whole instead.
        argumentFile.delete()
        File(projectDir, "core/build.gradle.kts").appendText(
            """

            tasks.withType<Test>().configureEach {
                doFirst {
                    val index = jvmArgumentProviders.indexOfFirst { (it as? Named)?.name == "jacocoAgent" }
                    val agent = jvmArgumentProviders[index]
                    jvmArgumentProviders[index] = CommandLineArgumentProvider { agent.asArguments() }
                }
            }
            """.trimIndent()
        )
        runner(":core:cleanTest", ":core:test", ":app:test").build()
        assertFalse(argumentFile.exists())
        val grouped = org.jacoco.core.data.ExecutionDataStore()
        GradleCoverage.readExecutionData(File(projectDir, "core/build/jacoco/test.exec").readBytes(), grouped)
        val groupedNames = grouped.contents.map { it.name }
        assertTrue("org/junit/jupiter/api/Stand" in groupedNames, groupedNames.toString())
        assertTrue(groupedNames.none { it.startsWith("org/junit/platform/") }, groupedNames.toString())
    }

    @Test
    fun `test tasks restored from the build cache, or up to date, ran no test, so the run skips their projects`() {
        runner("test", "--build-cache").build()
        val executed = run()
        assertEquals(false, executed.getAsJsonObject("coverage").get("partial").asBoolean)

        // Up to date: no test runs, and the configuration cache is reused.
        val upToDate = runner("test", "--build-cache").build()
        assertEquals(TaskOutcome.UP_TO_DATE, upToDate.task(":core:test")?.outcome)
        assertTrue(upToDate.output.contains("Reusing configuration cache"), upToDate.output)
        val restored = run(upToDate)
        assertEquals(0, restored.getAsJsonArray("test_modules").size())
        // Nothing ran, so nothing is measured: the projects are skipped and carried from their evidence.
        assertEquals(true, restored.getAsJsonObject("coverage").get("partial").asBoolean)
        assertEquals(listOf(":app", ":core"), restored.getAsJsonArray("skip_test_identifiers").map { it.asString })
        assertEquals(0, restored.getAsJsonObject("coverage").getAsJsonArray("files").size(), restored.toString())
        assertFalse(restored.has("coverage_evidence"), restored.toString())

        // From the build cache, after the outputs are gone.
        File(projectDir, "core/build").deleteRecursively()
        File(projectDir, "app/build").deleteRecursively()
        val fromCache = runner("test", "--build-cache").build()
        assertEquals(TaskOutcome.FROM_CACHE, fromCache.task(":core:test")?.outcome)
        val cached = run(fromCache)
        assertEquals(true, cached.getAsJsonObject("coverage").get("partial").asBoolean)
        assertEquals(listOf(":app", ":core"), cached.getAsJsonArray("skip_test_identifiers").map { it.asString })

        // A run that executes one project again and restores the other measures only the one it ran.
        val mixed = runner("test", ":core:test", "--rerun", "--build-cache").build()
        assertEquals(TaskOutcome.SUCCESS, mixed.task(":core:test")?.outcome, mixed.output)
        assertEquals(TaskOutcome.UP_TO_DATE, mixed.task(":app:test")?.outcome, mixed.output)
        val partial = run(mixed)
        assertEquals(true, partial.getAsJsonObject("coverage").get("partial").asBoolean)
        assertEquals(listOf(":app"), partial.getAsJsonArray("skip_test_identifiers").map { it.asString })
        assertTrue(lineCounts(file(partial.getAsJsonObject("coverage"), "core/src/main/java/dev/tuist/fixture/Calc.java")).values.any { it > 0 })
    }

    @Test
    fun `a credential-free build whose test tasks were all restored reports nothing`() {
        val unsigned = mapOf("TUIST_TOKEN" to "", "TUIST_XDG_CONFIG_HOME" to File(tempDir, "config").path)
        val reports = { requests.count { it.first == apiPath } }

        val executed = runner("test", environment = unsigned).build()
        assertEquals(1, reports(), executed.output)
        assertFalse(run(executed).has("coverage"), run(executed).toString())

        // Up to date: a credential-free report would hold neither tests nor coverage.
        val upToDate = runner("test", environment = unsigned).build()
        assertEquals(TaskOutcome.UP_TO_DATE, upToDate.task(":core:test")?.outcome, upToDate.output)
        assertEquals(1, reports(), upToDate.output)
    }

    @Test
    fun `a shard retried with nothing to run reports once per plan`() {
        val shard = mapOf("TUIST_SHARD_INDEX" to "0", "TUIST_SHARD_REFERENCE" to "reference")
        val reports = { requests.count { it.first == apiPath } }

        val first = runner("test", environment = shard).build()
        assertEquals(TaskOutcome.SUCCESS, first.task(":core:test")?.outcome, first.output)
        assertEquals(1, reports())
        assertEquals(shardPlanId, run(first).get("shard_plan_id").asString)

        // The same shard again: its tests are up to date, so it ran nothing new and stays reported once.
        val retry = runner("test", environment = shard).build()
        assertEquals(TaskOutcome.UP_TO_DATE, retry.task(":core:test")?.outcome, retry.output)
        assertEquals(1, reports(), retry.output)

        // The same shard of another plan, up to date as well, reports that it ran nothing.
        shardPlanId = "00000000-0000-0000-0000-000000000002"
        val nextPlan = runner("test", environment = shard).build()
        assertEquals(TaskOutcome.UP_TO_DATE, nextPlan.task(":core:test")?.outcome, nextPlan.output)
        assertEquals(2, reports(), nextPlan.output)
        val restored = run(nextPlan)
        assertEquals(shardPlanId, restored.get("shard_plan_id").asString)
        assertEquals(true, restored.getAsJsonObject("coverage").get("partial").asBoolean, nextPlan.output)
        assertEquals(listOf(":app", ":core"), restored.getAsJsonArray("skip_test_identifiers").map { it.asString }, nextPlan.output)
    }

    @Test
    fun `a run its caller narrowed with --tests names the tests it ran`() {
        val result = runner(":core:test", "--tests", "dev.tuist.fixture.CalcTest.adds").build()
        val run = run(result)

        assertEquals(true, run.getAsJsonObject("coverage").get("partial").asBoolean)
        assertEquals(listOf(":core/dev.tuist.fixture.CalcTest/adds()"), run.getAsJsonArray("only_test_identifiers").map { it.asString })
        assertFalse(run.has("skip_test_identifiers"), run.toString())
    }

    @Test
    fun `a run of some projects' tests names the projects it ran`() {
        val result = runner(":core:test").build()
        val run = run(result)

        assertEquals(true, run.getAsJsonObject("coverage").get("partial").asBoolean)
        assertEquals(listOf(":core"), run.getAsJsonArray("only_test_identifiers").map { it.asString })
        assertTrue(
            result.output.contains("Tuist: The run's coverage is partial: the build did not run the tests of :app (:app:test)."),
            result.output
        )
    }

    @Test
    fun `a project without test sources has no tests a run can leave out`() {
        File(projectDir, "settings.gradle.kts").appendText("\ninclude(\"lib\")\n")
        write("lib/build.gradle.kts", File(projectDir, "core/build.gradle.kts").readText())
        write("lib/src/main/java/dev/tuist/fixture/lib/Util.java", "package dev.tuist.fixture.lib;\n\npublic final class Util {}\n")
        // Resources alone hold no tests.
        write("lib/src/test/resources/fixture.txt", "fixture\n")
        fixture.git(projectDir, "add", ".")
        fixture.git(projectDir, "commit", "-q", "-m", "Add a project without tests")

        val result = runner(":core:test", ":app:test").build()
        val run = run(result)

        assertEquals(false, run.getAsJsonObject("coverage").get("partial").asBoolean, result.output)
        assertFalse(run.has("only_test_identifiers"), run.toString())
        assertFalse(run.has("skip_test_identifiers"), run.toString())
    }

    @Test
    fun `a project whose source model holds no unit test sources has no tests a run can leave out`() {
        File(projectDir, "settings.gradle.kts").appendText("\ninclude(\"droid\")\n")
        // The shape of AGP's `android.sourceSets`, which the plugin reads without depending on AGP.
        write(
            "droid/build.gradle.kts",
            """
            class Directories(private val dirs: Set<File>) {
                fun getSrcDirs(): Set<File> = dirs
            }

            class AndroidSourceSet(private val setName: String, private val root: File) {
                fun getName(): String = setName
                fun getJava() = Directories(setOf(File(root, "src/${'$'}setName/java")))
                fun getKotlin() = Directories(setOf(File(root, "src/${'$'}setName/kotlin")))
            }

            class Android(private val root: File) {
                fun getSourceSets(): List<AndroidSourceSet> =
                    listOf("main", "test", "testDebug", "androidTest", "testFixtures").map { AndroidSourceSet(it, root) }
            }

            extensions.add("android", Android(projectDir))
            tasks.register<Test>("testDebugUnitTest")
            """.trimIndent()
        )
        write("droid/src/main/kotlin/dev/tuist/droid/Screen.kt", "package dev.tuist.droid\n\nclass Screen\n")
        write("droid/src/androidTest/kotlin/dev/tuist/droid/ScreenTest.kt", "package dev.tuist.droid\n\nclass ScreenTest\n")
        write("droid/src/testFixtures/kotlin/dev/tuist/droid/FakeScreen.kt", "package dev.tuist.droid\n\nclass FakeScreen\n")
        write("droid/src/test/resources/fixture.json", "{}\n")
        fixture.git(projectDir, "add", ".")
        fixture.git(projectDir, "commit", "-q", "-m", "Add a project with instrumented tests only")

        val withoutUnitTests = runner(":core:test", ":app:test").build()
        assertEquals(false, run(withoutUnitTests).getAsJsonObject("coverage").get("partial").asBoolean, withoutUnitTests.output)

        write("droid/src/testDebug/kotlin/dev/tuist/droid/ScreenUnitTest.kt", "package dev.tuist.droid\n\nclass ScreenUnitTest\n")
        fixture.git(projectDir, "add", ".")
        fixture.git(projectDir, "commit", "-q", "-m", "Add a unit test")

        val withUnitTests = runner(":core:test", ":app:test").build()
        assertEquals(true, run(withUnitTests).getAsJsonObject("coverage").get("partial").asBoolean, withUnitTests.output)
        assertTrue(withUnitTests.output.contains("the build did not run the tests of :droid (:droid:testDebugUnitTest)"), withUnitTests.output)
    }

    @Test
    fun `a test task the build itself disables is not something the run left out`() {
        File(projectDir, "app/build.gradle.kts").appendText("\ntasks.test {\n    enabled = false\n}\n")
        fixture.git(projectDir, "commit", "-q", "-am", "Disable app's tests")

        val full = runner("test").build()
        assertEquals(TaskOutcome.SKIPPED, full.task(":app:test")?.outcome, full.output)
        val run = run(full)
        assertEquals(false, run.getAsJsonObject("coverage").get("partial").asBoolean, full.output)
        assertFalse(run.has("only_test_identifiers"), run.toString())
        assertFalse(run.has("skip_test_identifiers"), run.toString())

        // A test task the build never reached is still left out.
        val narrowed = run(runner(":core:test", "--rerun").build())
        assertEquals(true, narrowed.getAsJsonObject("coverage").get("partial").asBoolean)
        assertEquals(listOf(":core"), narrowed.getAsJsonArray("only_test_identifiers").map { it.asString })
    }

    @Test
    fun `a run that excludes a project's tests names the project it skipped`() {
        val run = run(runner("test", "-x", ":app:test").build())

        assertEquals(true, run.getAsJsonObject("coverage").get("partial").asBoolean)
        assertEquals(listOf(":app"), run.getAsJsonArray("skip_test_identifiers").map { it.asString })
        assertFalse(run.has("only_test_identifiers"), run.toString())
    }

    @Test
    fun `quarantined tests leave the run full`() {
        quarantined = """[{"name":"multiplies","module":{"id":"1","name":":core"},"suite":{"id":"2","name":"dev.tuist.fixture.CalcTest"},"state":"skipped"}]"""

        val run = run(runner("test").build())

        assertEquals(false, run.getAsJsonObject("coverage").get("partial").asBoolean)
        assertFalse(run.has("skip_test_identifiers"), run.toString())
        assertFalse(run.has("only_test_identifiers"), run.toString())
        val calc = lineCounts(file(run.getAsJsonObject("coverage"), "core/src/main/java/dev/tuist/fixture/Calc.java"))
        // Only the quarantined test ran it, so it counts as uncovered.
        assertEquals(0, calc[line("Calc.java", "return a * b")])
    }

    @Test
    fun `a run with coverage off says so and reports none`() {
        writeProject(coverage = false)

        val result = runner("test").build()
        val run = run(result)

        assertEquals(false, run.get("coverage_enabled").asBoolean)
        assertFalse(run.has("coverage"), run.toString())
        assertFalse(run.has("coverage_evidence"), run.toString())
        assertFalse(File(projectDir, "core/build/jacoco").exists())
        assertFalse(requests.any { it.first.contains("/git-history/listings") })
    }

    @Test
    fun `the environment turns coverage on for a build that does not`() {
        writeProject(coverage = false)

        val run = run(runner("test", environment = mapOf("TUIST_TEST_COVERAGE" to "1")).build())

        assertEquals(true, run.get("coverage_enabled").asBoolean)
        assertNotNull(run.getAsJsonObject("coverage"))
    }

    @Test
    fun `a dirty checkout reports its coverage as dirty and uploads no listing`() {
        File(projectDir, "core/src/main/java/dev/tuist/fixture/Calc.java").appendText("\n")

        val run = run(runner("test").build())

        assertEquals(true, run.get("git_dirty").asBoolean)
        assertNull(requests.firstOrNull { it.first == "$apiPath/git-history/listings" })
    }

    @Test
    fun `untracked files alone keep the coverage run clean and its listing uploaded`() {
        File(projectDir, "written-by-the-job.txt").writeText("untracked\n")

        val run = run(runner("test").build())

        assertEquals(false, run.get("git_dirty").asBoolean)
        assertNotNull(requests.firstOrNull { it.first == "$apiPath/git-history/listings" })
    }

    @Test
    fun `tests JUnit runs at the same time in one JVM are reported as overlapped, with their target's evidence`() {
        write(
            "core/build.gradle.kts",
            File(projectDir, "core/build.gradle.kts").readText() + """

            tasks.withType<Test>().configureEach {
                systemProperty("junit.jupiter.execution.parallel.enabled", "true")
                systemProperty("junit.jupiter.execution.parallel.mode.default", "concurrent")
                systemProperty("junit.jupiter.execution.parallel.config.strategy", "fixed")
                systemProperty("junit.jupiter.execution.parallel.config.fixed.parallelism", "2")
            }
            """.trimIndent()
        )
        write(
            "core/src/test/java/dev/tuist/fixture/CalcTest.java",
            """
            package dev.tuist.fixture;

            import static org.junit.jupiter.api.Assertions.assertEquals;

            import java.util.concurrent.CyclicBarrier;
            import java.util.concurrent.TimeUnit;
            import org.junit.jupiter.api.Test;

            public class CalcTest {
                // Both tests wait for each other, so they surely run at the same time.
                private static final CyclicBarrier BOTH = new CyclicBarrier(2);

                @Test
                void adds() throws Exception {
                    BOTH.await(30, TimeUnit.SECONDS);
                    assertEquals(3, Calc.add(1, 2));
                }

                @Test
                void multiplies() throws Exception {
                    BOTH.await(30, TimeUnit.SECONDS);
                    assertEquals(6, Calc.multiply(2, 3));
                }
            }
            """.trimIndent()
        )

        val run = run(runner(":core:test").build())
        val evidence = run.getAsJsonObject("coverage_evidence")

        assertEquals(
            setOf("adds()", "multiplies()"),
            evidence.getAsJsonArray("overlapped_tests").map { it.asJsonObject }
                .filter { it.get("suite").asString == "dev.tuist.fixture.CalcTest" }
                .map { it.get("name").asString }.toSet()
        )
        // What ran while they overlapped belongs to no scope.
        assertFalse(evidence.getAsJsonArray("scopes").any { it.asJsonObject.get("kind").asString in setOf("test", "target") })
        // What the overlapped tests ran is still measured.
        val calc = lineCounts(file(run.getAsJsonObject("coverage"), "core/src/main/java/dev/tuist/fixture/Calc.java"))
        assertEquals(1, calc[line("Calc.java", "return a * b")])
    }

    @Test
    fun `coverage that compresses under the inline threshold but inflates past it is uploaded`() {
        val files = run(runner("test").build()).getAsJsonObject("coverage").getAsJsonArray("files")
        val ndjson = files.joinToString("\n") { it.toString() }.toByteArray(Charsets.UTF_8)
        val uncompressed = ndjson.size
        val compressed = CoverageUploader.deflate(ndjson).size
        // Inline, the server would inflate the run's body past the limit the threshold keeps it under.
        inlineThreshold = (compressed + uncompressed) / 2
        assertTrue(compressed < inlineThreshold && inlineThreshold < uncompressed, "compressed $compressed, uncompressed $uncompressed")

        val result = runner("test", "--rerun-tasks").build()
        val coverage = run(result).getAsJsonObject("coverage")

        assertFalse(coverage.has("files"), coverage.toString())
        assertEquals("runs/run-1/coverage.ndjson.deflate", coverage.get("storage_key")?.asString, result.output)
        assertTrue(requests.any { it.first == "/storage/put" }, requests.map { it.first }.toString())
    }

    @Test
    fun `evidence past the inline threshold is uploaded with its lines, and stays inline for servers without evidence uploads`() {
        fun scopes(evidence: JsonObject): Set<JsonObject> {
            val paths = evidence.getAsJsonArray("paths").map { it.asString }
            return evidence.getAsJsonArray("scopes").map { it.asJsonObject.deepCopy() }.onEach { scope ->
                scope.add("files", JsonArray().apply { scope.getAsJsonArray("files").forEach { add(paths[it.asInt]) } })
            }.toSet()
        }
        val baseline = run(runner("test").build()).getAsJsonObject("coverage_evidence")
        assertTrue(baseline.getAsJsonArray("scopes").size() > 0, baseline.toString())

        // A server that predates evidence uploads still takes it inline.
        inlineThreshold = 1
        val older = run(runner("cleanTest", "test").build()).getAsJsonObject("coverage_evidence")
        assertEquals(scopes(baseline), scopes(older))
        assertFalse(uploads.containsKey("/storage/evidence"))

        evidenceUploads = true
        val result = runner("cleanTest", "test").build()
        val evidence = run(result).getAsJsonObject("coverage_evidence")

        assertEquals("runs/run-1/coverage_evidence.ndjson.deflate", evidence.get("storage_key")?.asString, result.output)
        assertFalse(evidence.has("paths"), evidence.toString())
        assertFalse(evidence.has("scopes"), evidence.toString())
        assertEquals("collected", evidence.get("status").asString)
        assertEquals(0, evidence.getAsJsonArray("overlapped_tests").size())
        // One scope per line, shaped as an inline scope but naming its files by path.
        val inflated = java.util.zip.InflaterInputStream(uploads.getValue("/storage/evidence").inputStream(), java.util.zip.Inflater(true))
            .readBytes().toString(Charsets.UTF_8)
        val uploaded = inflated.lines().filter { it.isNotEmpty() }.map { JsonParser.parseString(it).asJsonObject }
        assertEquals(scopes(baseline), uploaded.toSet())
        assertEquals(uploaded.size, uploaded.toSet().size)
    }

    @Test
    fun `tuistCoverageComplete signals the checkout's commit complete`() {
        val head = fixture.git(projectDir, "rev-parse", "HEAD")

        val result = runner("tuistCoverageComplete").build()

        assertTrue(requests.any { it.first == "$apiPath/coverage/commits/$head/complete" }, requests.map { it.first }.toString())
        assertTrue(result.output.contains("Coverage of commit ${head.take(7)} is complete: 82.5%."), result.output)
        assertTrue(result.output.contains("See the commit's coverage at $webPath/tests/coverage/commits/$head\n"), result.output)

        runner("tuistCoverageComplete", "-Ptuist.coverage.commit=0123456789abcdef").build()
        assertTrue(requests.any { it.first == "$apiPath/coverage/commits/0123456789abcdef/complete" })
    }

    @Test
    fun `tuistCoverageComplete reports a partial commit's figure as the dashboard shows it, and says it is partial`() {
        val head = fixture.git(projectDir, "rev-parse", "HEAD")
        // What the runs measured is 88.1%; the figure the dashboard shows, with the left-out
        // tests' files counted, is 52.5%, and it is a lower bound.
        completionBody = """{"coverage":88.1,"partial":true,"partial_schemes":["shop"],"complete":true,""" +
            """"reported":{"kind":"partial","coverage":52.5,"gap_reasons":["selective_skip"]}}"""

        val partial = runner("tuistCoverageComplete").build().output

        assertTrue(
            partial.contains(
                "Coverage of commit ${head.take(7)} is complete: 52.5% (partial: shop). " +
                    "The figure is incomplete, so the actual coverage may be higher."
            ),
            partial
        )
        assertFalse(partial.contains("88.1"), partial)

        // Runs from a dirty checkout don't count, which says why the figure is low.
        completionBody = """{"coverage":40.0,"partial":false,"partial_schemes":[],"complete":true,""" +
            """"reported":{"kind":"partial","coverage":40.0,"gap_reasons":["dirty_run_excluded"]}}"""

        val dirty = runner("tuistCoverageComplete").build().output

        assertTrue(dirty.contains("Coverage of commit ${head.take(7)} is complete: 40.0%. Some runs came from a checkout with uncommitted changes"), dirty)
        assertTrue(
            dirty.contains(
                "may be higher.\n  Keep the checkout clean while the tests run, or keep the files the CI job writes out of it\n" +
                    "  See the commit's coverage at"
            ),
            dirty
        )
        assertFalse(partial.contains("Keep the checkout clean"), partial)

        // A full figure says nothing more.
        completionBody = """{"coverage":70.0,"partial":false,"partial_schemes":[],"complete":true,""" +
            """"reported":{"kind":"measured","coverage":70.0,"gap_reasons":[]}}"""

        val full = runner("tuistCoverageComplete").build().output

        assertTrue(full.contains("Coverage of commit ${head.take(7)} is complete: 70.0%.\n"), full)
    }

    @Test
    fun `tuistCoverageComplete names the commit, how to signal another and the commits list while pending`() {
        completionPending = true
        val head = fixture.git(projectDir, "rev-parse", "HEAD")

        val fromCheckout = runner("tuistCoverageComplete").build().output

        assertTrue(fromCheckout.contains("No run of commit ${head.take(7)}, the checkout's HEAD, has reported coverage yet."), fromCheckout)
        assertTrue(fromCheckout.contains("./gradlew tuistCoverageComplete -Ptuist.coverage.commit=<sha>"), fromCheckout)
        // The commit's own page is a 404 until one of its runs is processed.
        assertTrue(fromCheckout.contains("See the commits your runs reported coverage for at $webPath/tests/coverage/commits\n"), fromCheckout)

        val named = runner("tuistCoverageComplete", "-Ptuist.coverage.commit=0123456789abcdef").build().output

        assertTrue(named.contains("No run of commit 0123456 has reported coverage yet."), named)
    }

    // --- Fixture ---

    private fun run(result: BuildResult? = null): JsonObject {
        val match = requests.lastOrNull { it.first == apiPath }
        assertNotNull(match, "the run was not reported:\n${result?.output}")
        return JsonParser.parseString(match.second).asJsonObject
    }

    private fun body(path: String): JsonObject =
        JsonParser.parseString(requests.last { it.first == path }.second).asJsonObject

    private fun file(coverage: JsonObject, path: String): JsonObject =
        coverage.getAsJsonArray("files").map { it.asJsonObject }.firstOrNull { it.get("path").asString == path }
            ?: error("$path is not in the coverage: ${coverage.getAsJsonArray("files").map { it.asJsonObject.get("path") }}")

    private fun lineCounts(file: JsonObject): Map<Int, Int> =
        file.getAsJsonArray("line_numbers").map { it.asInt }
            .zip(file.getAsJsonArray("execution_counts").map { it.asInt })
            .toMap()

    private fun scope(evidence: JsonObject, kind: String, module: String, suite: String, name: String): JsonObject =
        evidence.getAsJsonArray("scopes").map { it.asJsonObject }.firstOrNull {
            it.get("kind").asString == kind && it.get("module").asString == module &&
                it.get("suite").asString == suite && it.get("name").asString == name
        } ?: error("no $kind scope $module/$suite/$name in ${evidence.getAsJsonArray("scopes")}")

    private fun scopePaths(evidence: JsonObject, kind: String, module: String, suite: String, name: String): List<String> {
        val paths = evidence.getAsJsonArray("paths").map { it.asString }
        return scope(evidence, kind, module, suite, name).getAsJsonArray("files").map { paths[it.asInt] }
    }

    private fun scopeLines(evidence: JsonObject, kind: String, module: String, suite: String, name: String, path: String): List<Int> {
        val scope = scope(evidence, kind, module, suite, name)
        val index = scopePaths(evidence, kind, module, suite, name).indexOf(path)
        assertTrue(index >= 0, "$path is not in the $kind scope $module/$suite/$name")
        return (scope.getAsJsonArray("lines")[index] as JsonArray).map { it.asInt }
    }

    private fun expand(ranges: List<Int>): Set<Int> =
        ranges.chunked(2).flatMap { (from, to) -> (from..to).toList() }.toSet()

    private fun line(fileName: String, text: String): Int =
        projectDir.walkTopDown().first { it.name == fileName }.readLines().indexOfFirst { it.contains(text) } + 1

    private fun blob(path: String): String = fixture.git(projectDir, "rev-parse", "HEAD:$path")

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
                    // An empty value unsets the variable.
                    ).filterValues { it.isNotEmpty() }
            )

    private fun writeProject(coverage: Boolean = true) {
        val coverageBlock = if (coverage) "\n    coverage {\n        enabled = true\n        scope = \"test\"\n    }" else ""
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
            }

            buildCache {
                local {
                    directory = File(rootDir, ".gradle/test-build-cache")
                }
            }

            rootProject.name = "coverage-fixture"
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

            // The agent from the plugin's own test classpath, so the fixture needs no repository.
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
                private static boolean warmed;

                public static void warmUp() {
                    warmed = true;
                }

                public static int add(int a, int b) {
                    return a + b;
                }

                public static int multiply(int a, int b) {
                    return a * b;
                }

                public static int unused(int a) {
                    return -a;
                }
            }
            """.trimIndent()
        )
        write(
            "core/src/test/java/dev/tuist/fixture/CalcTest.java",
            """
            package dev.tuist.fixture;

            import static org.junit.jupiter.api.Assertions.assertEquals;

            import org.junit.jupiter.api.BeforeAll;
            import org.junit.jupiter.api.Test;

            public class CalcTest {
                @BeforeAll
                static void warmUp() {
                    Calc.warmUp();
                }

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
