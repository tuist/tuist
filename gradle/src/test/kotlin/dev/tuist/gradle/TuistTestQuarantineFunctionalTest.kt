package dev.tuist.gradle

import okhttp3.mockwebserver.Dispatcher
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.RecordedRequest
import org.gradle.testkit.runner.BuildResult
import org.gradle.testkit.runner.GradleRunner
import org.junit.jupiter.api.AfterEach
import org.junit.jupiter.api.BeforeEach
import org.junit.jupiter.api.Test
import org.junit.jupiter.api.io.TempDir
import java.io.File
import kotlin.test.assertTrue

/**
 * Quarantine sets `ignoreFailures` on test tasks and fails them itself, so it has to agree with
 * the test-retry plugin on what a test that failed and then passed on retry means.
 */
class TuistTestQuarantineFunctionalTest {

    @TempDir
    lateinit var projectDir: File

    private lateinit var server: MockWebServer

    @BeforeEach
    fun setUp() {
        server = MockWebServer()
        server.dispatcher = object : Dispatcher() {
            override fun dispatch(request: RecordedRequest): MockResponse = when {
                request.path.orEmpty().contains("/api/cache/endpoints") ->
                    MockResponse().setResponseCode(200)
                        .setBody("""{"endpoints":["${server.url("/").toString().trimEnd('/')}"]}""")
                request.path.orEmpty().contains("/tests/test-cases") ->
                    MockResponse().setResponseCode(200).setBody("""{"test_cases":[]}""")
                else -> MockResponse().setResponseCode(200).setBody("{}")
            }
        }
        server.start()
    }

    @AfterEach
    fun tearDown() {
        server.shutdown()
    }

    @Test
    fun `a test that passes on retry passes the task`() {
        writeProject(failOnPassedAfterRetry = false)

        val first = runner().build()
        assertTrue(first.output.contains("BUILD SUCCESSFUL"), first.output)
        assertTrue(flakyRuns() == 2, "the flaky test should have been retried once:\n${first.output}")

        // Reusing the configuration cache must keep the retry plugin's setting.
        counterFile().delete()
        val reused = runner("--rerun-tasks").build()
        assertTrue(reused.output.contains("Reusing configuration cache"), reused.output)
        assertTrue(flakyRuns() == 2, reused.output)
    }

    @Test
    fun `failOnPassedAfterRetry still fails the task`() {
        writeProject(failOnPassedAfterRetry = true)

        val result = runner().buildAndFail()

        assertTrue(result.output.contains("There were failing tests in module"), result.output)
    }

    @Test
    fun `a test that fails every retry fails the task`() {
        writeProject(failOnPassedAfterRetry = false, failuresBeforePass = 99)

        val result = runner().buildAndFail()

        assertTrue(result.output.contains("There were failing tests in module"), result.output)
    }

    private fun runner(vararg extra: String): GradleRunner =
        GradleRunner.create()
            .withProjectDir(projectDir)
            .withPluginClasspath()
            .withEnvironment(
                System.getenv().filterKeys { !it.startsWith("TUIST_") && it !in WORKLOAD_IDENTITY_VARIABLES } + mapOf(
                    "TUIST_URL" to server.url("/").toString().trimEnd('/'),
                    "TUIST_TOKEN" to "test-token",
                    "FLAKY_COUNTER" to counterFile().absolutePath
                )
            )
            .withArguments(listOf("test", "--configuration-cache", "--no-watch-fs", "--stacktrace") + extra)

    private fun counterFile() = File(projectDir, "flaky-counter")

    private fun flakyRuns() = counterFile().readLines().count { it.isNotBlank() }

    private fun writeProject(failOnPassedAfterRetry: Boolean, failuresBeforePass: Int = 1) {
        File(projectDir, "settings.gradle.kts").writeText(
            """
            plugins {
                id("dev.tuist")
            }

            tuist {
                project = "test-account/test-project"
                uploadInBackground = false
                testQuarantine { enabled = true }
            }

            rootProject.name = "quarantine-fixture"
            """.trimIndent()
        )
        File(projectDir, "build.gradle.kts").writeText(
            """
            buildscript {
                dependencies {
                    classpath(files(${classpathMatching("test-retry")}))
                }
            }

            plugins {
                java
            }

            apply(plugin = "org.gradle.test-retry")

            dependencies {
                testImplementation(files(${classpathMatching("junit", "opentest4j", "apiguardian")}))
            }

            tasks.withType<Test>().configureEach {
                useJUnitPlatform()
                environment("FLAKY_COUNTER", System.getenv("FLAKY_COUNTER"))
                extensions.configure<org.gradle.testretry.TestRetryTaskExtension>("retry") {
                    maxRetries.set(2)
                    failOnPassedAfterRetry.set($failOnPassedAfterRetry)
                }
            }
            """.trimIndent()
        )
        val source = File(projectDir, "src/test/java/dev/tuist/fixture/FlakyTest.java")
        source.parentFile.mkdirs()
        source.writeText(
            """
            package dev.tuist.fixture;

            import static org.junit.jupiter.api.Assertions.fail;

            import java.io.IOException;
            import java.nio.file.Files;
            import java.nio.file.Path;
            import java.nio.file.Paths;
            import java.nio.file.StandardOpenOption;
            import java.util.List;
            import org.junit.jupiter.api.Test;

            public class FlakyTest {
                @Test
                public void flaky() throws IOException {
                    Path counter = Paths.get(System.getenv("FLAKY_COUNTER"));
                    long runs = Files.exists(counter) ? Files.readAllLines(counter).size() : 0;
                    Files.write(counter, List.of("run"), StandardOpenOption.CREATE, StandardOpenOption.APPEND);
                    if (runs < $failuresBeforePass) {
                        fail("flaky on run " + runs);
                    }
                }

                @Test
                public void stable() {
                }
            }
            """.trimIndent()
        )
    }

    private fun classpathMatching(vararg fragments: String): String =
        System.getProperty("java.class.path")
            .split(File.pathSeparator)
            .filter { entry -> fragments.any { entry.contains(it) } }
            .joinToString(", ") { "\"${it.replace("\\", "\\\\")}\"" }
}
