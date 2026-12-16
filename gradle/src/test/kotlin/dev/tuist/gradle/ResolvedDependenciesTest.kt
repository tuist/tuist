package dev.tuist.gradle

import com.google.gson.JsonParser
import okhttp3.mockwebserver.Dispatcher
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.RecordedRequest
import org.gradle.testkit.runner.GradleRunner
import org.junit.jupiter.api.Test
import org.junit.jupiter.api.io.TempDir
import org.junit.jupiter.params.ParameterizedTest
import org.junit.jupiter.params.provider.ValueSource
import java.io.File
import java.net.URI
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class ResolvedDependenciesTest {
    private val clients = TuistHttpClients(useEnvironmentProxy = false)
    private val supported = """{"version":1}"""

    @Test
    fun `only authenticated reports and explicit version one support permit a PUT`() {
        MockWebServer().use { server ->
            val config = CacheConfiguration(server.url("/").toString(), "token", "org", "app")
            val inventory = ResolvedDependencies()
            inventory.add("org", "lib", "1")
            inventory.publish(clients, config.copy(token = ""), "build")
            assertEquals(0, server.requestCount)
            val responses = listOf(
                MockResponse().setResponseCode(503).addHeader("Retry-After", "0").setBody(supported),
                MockResponse().setResponseCode(302).addHeader("Location", "/redirect"),
                MockResponse().setBody("""{"version":"1"}"""),
                MockResponse().setBody("""{"version":2}"""),
                MockResponse().setBody("{version:1}"),
                MockResponse().setBody("$supported trailing")
            )
            for (response in responses) {
                server.enqueue(response)
                inventory.publish(clients, config, "build")
                assertEquals("GET", server.takeRequest().method)
            }
            assertEquals(responses.size, server.requestCount)
        }
    }

    @Test
    fun `deduplicates and bounds rows and encoded bytes without sending paths or URLs`() {
        MockWebServer().use { server ->
            val config = CacheConfiguration(server.url("/").toString(), "token", "org", "app")
            for (version in listOf("1", "é".repeat(256))) {
                val inventory = ResolvedDependencies()
                inventory.add("", "lib", "1")
                inventory.add("org", "https://private", "1")
                inventory.add("org", "lib", "C:\\private")
                inventory.add("/private", "lib", "1")
                inventory.add("org", "a".repeat(509), "1")
                inventory.add("org", "lib", "é".repeat(257))
                repeat(5100) { i -> repeat(2) { inventory.add("org", "lib$i", version) } }
                server.enqueue(MockResponse().setBody(supported))
                server.enqueue(MockResponse())
                inventory.publish(clients, config, "build")
                assertEquals("GET", server.takeRequest().method)
                val put = server.takeRequest()
                assertTrue(put.bodySize <= 1024 * 1024)
                val rows = JsonParser.parseString(put.body.readUtf8()).asJsonObject["dependencies"].asJsonArray
                if (version == "1") assertEquals(5000, rows.size()) else assertTrue(rows.size() in 1000..4999)
                rows.forEachIndexed { i, row -> assertEquals("org:lib$i", row.asJsonObject["name"].asString) }
            }
        }
    }

    @Test
    fun `only direct Maven Central and Google Maven sources qualify`() {
        val inventory = ResolvedDependencies()
        val props = mapOf("URL" to URI("https://maven.google.com/"), "ARTIFACT_URLS" to emptyList<URI>(), "AUTHENTICATED" to false)
        for (url in listOf(
            "https://repo.maven.apache.org/maven2/", "https://repo1.maven.org/maven2",
            "https://maven.google.com/", "https://dl.google.com/dl/android/maven2/"
        )) {
            assertTrue(inventory.isPublicMavenRepository(props + ("URL" to URI(url))), url)
        }
        for (url in listOf(
            "http://repo1.maven.org/maven2", "https://repo1.maven.org/maven2/private", "https://mirror.example/maven2",
            "http://maven.google.com", "https://maven.google.com.example", "https://dl.google.com/dl/android/maven2/private"
        )) {
            assertFalse(inventory.isPublicMavenRepository(props + ("URL" to URI(url))), url)
        }
        assertFalse(inventory.isPublicMavenRepository(props + ("AUTHENTICATED" to true)))
        assertFalse(inventory.isPublicMavenRepository(props + ("ARTIFACT_URLS" to listOf(URI("https://mirror.example")))))
        for (key in props.keys) assertFalse(inventory.isPublicMavenRepository(props - key))
    }

    @ParameterizedTest
    @ValueSource(strings = ["8.12.1", "9.9.3"])
    fun `reports only observed modules after the build POST and survives failed PUT and cache reuse`(version: String, @TempDir dir: File) {
        MockWebServer().use { server ->
            server.dispatcher = object : Dispatcher() {
                override fun dispatch(request: RecordedRequest) = when (request.method) {
                    "POST" -> MockResponse().setResponseCode(201).setBody("""{"id":"native-id"}""")
                    "GET" -> MockResponse().setBody(supported)
                    else -> MockResponse().setResponseCode(503).addHeader("Retry-After", "0")
                }
            }
            val url = server.url("/").toString()
            dir.resolve("settings.gradle").writeText("""
                plugins { id 'dev.tuist' }
                tuist {
                    project = 'org/app'
                    uploadInBackground = false
                    network { proxy = false }
                    buildCache { enabled = false }
                }
            """.trimIndent())
            dir.resolve("repo/org/lib/1.2").apply { mkdirs() }.resolve("lib-1.2.jar").writeText("fixture")
            dir.resolve("build.gradle").writeText("""
                repositories {
                    maven { name = 'MavenRepo'; url = uri('repo'); metadataSources { artifact() } }
                    google { name = 'androidLibraries'; content { includeGroup 'androidx.annotation' } }
                    mavenCentral { name = 'renamed'; content { excludeGroup 'org'; excludeGroup 'androidx.annotation' } }
                }
                configurations { used; unused }
                configurations.unused.incoming.beforeResolve { throw new GradleException('forced resolution') }
                dependencies {
                    used 'org:lib:1.2'
                    used 'org.apache.commons:commons-lang3:3.14.0'
                    used 'androidx.annotation:annotation:1.3.0'
                    unused 'private:unused:2'
                }
                tasks.register('collect', Copy) { from configurations.used; into 'out' }
            """.trimIndent())
            val runner = GradleRunner.create().withProjectDir(dir).withPluginClasspath().withTestedGradleVersion(version)
                .withEnvironment(System.getenv() - WORKLOAD_IDENTITY_VARIABLES + mapOf("TUIST_TOKEN" to "token", "TUIST_URL" to url))
                .withArguments("collect", "--configuration-cache")
            assertTrue(runner.build().output.contains("Build insights reported successfully"))
            assertEquals(3, server.requestCount)
            val base = "/api/projects/org/app"
            assertEquals("$base/gradle/builds", server.takeRequest().path)
            val get = server.takeRequest()
            assertEquals("$base/dependencies/capabilities", get.path)
            assertEquals("Bearer token", get.getHeader("Authorization"))
            val put = server.takeRequest()
            assertEquals("PUT", put.method)
            assertEquals("$base/dependencies/gradle/native-id", put.path)
            assertEquals("Bearer token", put.getHeader("Authorization"))
            assertEquals(
                JsonParser.parseString("""{"version":1,"scope":"resolved-configurations","dependencies":[
                    {"namespace":"maven","name":"org:lib","version":"1.2"},
                    {"namespace":"maven.public","name":"org.apache.commons:commons-lang3","version":"3.14.0"},
                    {"namespace":"maven.public","name":"androidx.annotation:annotation","version":"1.3.0"}
                ]}"""),
                JsonParser.parseString(put.body.readUtf8())
            )
            assertTrue(runner.build().output.contains("Configuration cache entry reused"))
        }
    }
}
