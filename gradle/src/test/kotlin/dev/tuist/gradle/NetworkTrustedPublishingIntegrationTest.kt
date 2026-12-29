package dev.tuist.gradle

import okhttp3.mockwebserver.Dispatcher
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.RecordedRequest
import org.gradle.testkit.runner.GradleRunner
import org.junit.jupiter.api.Test
import org.junit.jupiter.api.io.TempDir
import java.io.File
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import java.util.zip.Inflater
import java.util.zip.InflaterInputStream
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

class NetworkTrustedPublishingIntegrationTest {
    @TempDir lateinit var directory: File

    // Credential-free reports are sent as raw DEFLATE.
    private fun RecordedRequest.deflatedBody(): String {
        assertEquals("deflate", getHeader("Content-Encoding"))
        return InflaterInputStream(body.inputStream(), Inflater(true)).readBytes().toString(Charsets.UTF_8)
    }

    @Test fun `tests publish without credentials and do not read quarantine or attach an existing build`() {
        val requests = LinkedBlockingQueue<RecordedRequest>()
        MockWebServer().use { server ->
            server.dispatcher = object : Dispatcher() {
                override fun dispatch(request: RecordedRequest): MockResponse {
                    if (request.path == "/.well-known/tuist.json") {
                        assertNull(request.getHeader("Authorization"))
                        assertNull(request.getHeader("x-tuist-actor-id"))
                        return MockResponse().setBody("{\"network_trusted_report_publishing\":true}")
                    }
                    requests.add(request)
                    return MockResponse().setResponseCode(200).setBody("{\"id\":\"server-id\"}")
                }
            }
            server.start()
            File(directory, "settings.gradle").writeText("""
                plugins { id 'dev.tuist' }
                tuist {
                    project = 'test/network-tests'
                    url = '${server.url("/")}'
                    uploadInBackground = false
                    network { proxy = false }
                    buildCache { enabled = false }
                }
                rootProject.name = 'network-tests'
            """.trimIndent())
            File(directory, "build.gradle").writeText("""
                plugins { id 'java' }
                repositories { mavenCentral() }
                dependencies { testImplementation 'junit:junit:4.13.2' }
            """.trimIndent())
            File(directory, "src/test/java/ExampleTest.java").apply {
                parentFile.mkdirs()
                writeText("public class ExampleTest { @org.junit.Test public void reports() { org.junit.Assert.assertTrue(true); } }")
            }
            val git = GitRepositoryFixture()
            git.init(directory)
            git.commit(directory, "unsigned CI fixture")
            git.git(directory, "remote", "add", "origin", "https://example.invalid/unsigned.git")
            val environment = System.getenv().filterKeys {
                it !in setOf("TUIST_TOKEN", "TUIST_URL", "TUIST_CACHE_ENDPOINT", "TUIST_NETWORK_TRUSTED_PUBLISHING") && it !in WORKLOAD_IDENTITY_VARIABLES
            } + git.environment + mapOf(
                "TUIST_XDG_CONFIG_HOME" to File(directory, "config").path,
                "XDG_STATE_HOME" to File(directory, "state").path, "TUIST_ACTOR_ID" to "employee-123", "CI" to "true",
                "TUIST_GIT_UPLOAD_ENABLED" to "true"
            )
            val result = GradleRunner.create().withProjectDir(directory).withPluginClasspath().withTestedGradleVersion("9.2.1")
                .withEnvironment(environment).withArguments("test", "--no-watch-fs", "--stacktrace").build()
            var report: RecordedRequest? = null
            val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(20)
            while (System.nanoTime() < deadline && report == null) {
                val request = requests.poll(1, TimeUnit.SECONDS) ?: continue
                assertTrue(request.path?.endsWith("/gradle/builds") == true || request.path?.endsWith("/tests") == true,
                    "Reporting must not read cache or quarantine endpoints: ${request.path}")
                assertNull(request.getHeader("Authorization"))
                if (request.path?.endsWith("/tests") == true) report = request
            }
            val testReport = assertNotNull(report, result.output)
            assertEquals("employee-123", testReport.getHeader("x-tuist-actor-id"))
            val body = testReport.deflatedBody()
            assertTrue(body.contains("ExampleTest"), body)
            assertTrue(!body.contains("gradle_build_id"), body)
            assertTrue(!body.contains("shard_plan_id"), body)
            for (field in listOf("base_branch", "merge_base_sha", "is_pull_request", "pull_request_number",
                "git_object_format", "history_source", "history_fallback_reason")) {
                assertTrue(!body.contains("\"$field\""), body)
            }
            assertNull(requests.poll(1, TimeUnit.SECONDS), "Unsigned CI must not upload Git history")
        }
    }

    @Test fun `publishes without credentials or cache discovery and preserves configuration cache reuse`() {
        val requests = LinkedBlockingQueue<RecordedRequest>()
        val requestCount = AtomicInteger()
        MockWebServer().use { server ->
            server.dispatcher = object : Dispatcher() {
                override fun dispatch(request: RecordedRequest): MockResponse {
                    if (request.path == "/.well-known/tuist.json") {
                        assertNull(request.getHeader("Authorization"))
                        assertNull(request.getHeader("x-tuist-actor-id"))
                        return MockResponse().setBody("{\"network_trusted_report_publishing\":true}")
                    }
                    requests.add(request)
                    val response = if (requestCount.getAndIncrement() == 0) {
                        "{\"id\":\"server-assigned-id\"}"
                    } else {
                        "{\"id\":\"server-assigned-id\",\"actor\":{\"source\":\"future\",\"submission_auth\":\"future\"},\"future\":{}}"
                    }
                    return MockResponse().setResponseCode(201).setBody(response)
                }
            }
            server.start()
            File(directory, "settings.gradle").writeText("""
                plugins { id 'dev.tuist' }
                tuist {
                    project = 'test/network-trusted'
                    url = '${server.url("/")}'
                    uploadInBackground = false
                    network { proxy = false }
                    buildCache { enabled = false }
                }
                rootProject.name = 'network-trusted'
            """.trimIndent())
            File(directory, "build.gradle").writeText("tasks.register('example') { doLast { println 'example' } }")
            val git = GitRepositoryFixture()
            git.init(directory)
            git.commit(directory, "unsigned build fixture")
            git.git(directory, "remote", "add", "origin", "https://private-user:private-password@example.invalid/project.git")
            val environment = System.getenv().filterKeys {
                it !in setOf("TUIST_TOKEN", "TUIST_URL", "TUIST_CACHE_ENDPOINT", "TUIST_ACTOR_ID", "TUIST_NETWORK_TRUSTED_PUBLISHING") &&
                    it !in WORKLOAD_IDENTITY_VARIABLES
            } + git.environment + mapOf(
                "TUIST_XDG_CONFIG_HOME" to File(directory, "config").path,
                "XDG_STATE_HOME" to File(directory, "state").path,
                "TUIST_ACTOR_ID" to "employee-123"
            )
            repeat(2) { iteration ->
                val result = GradleRunner.create().withProjectDir(directory).withPluginClasspath()
                    .withTestedGradleVersion("9.2.1").withEnvironment(environment)
                    .withArguments("example", "--configuration-cache", "--no-watch-fs", "--stacktrace").build()
                if (iteration == 1) assertTrue(result.output.contains("Reusing configuration cache"), result.output)
                val report = assertNotNull(requests.poll(20, TimeUnit.SECONDS), result.output)
                assertEquals("/api/projects/test/network-trusted/gradle/builds", report.path)
                assertNull(report.getHeader("Authorization"))
                assertEquals("employee-123", report.getHeader("x-tuist-actor-id"))
                val body = report.deflatedBody()
                assertTrue(!body.contains("git_remote_url_origin"), body)
                assertTrue(!body.contains("private-user") && !body.contains("private-password"), body)
                assertTrue(result.output.contains("server-assigned-id"), result.output)
                assertNull(requests.poll(1, TimeUnit.SECONDS), "Reporting must not discover authenticated cache endpoints")
            }
        }
    }
}
