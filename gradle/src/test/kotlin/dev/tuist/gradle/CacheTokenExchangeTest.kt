package dev.tuist.gradle

import dev.tuist.gradle.api.model.CacheEndpoints
import dev.tuist.gradle.services.CacheToken
import dev.tuist.gradle.services.GetCacheEndpointsService
import dev.tuist.gradle.services.GetCacheTokenService
import okhttp3.mockwebserver.Dispatcher
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.RecordedRequest
import org.gradle.caching.BuildCacheException
import org.junit.jupiter.api.Test
import org.junit.jupiter.api.io.TempDir
import java.io.File
import java.net.URI
import java.util.concurrent.CopyOnWriteArrayList
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class CacheTokenExchangeTest {
    @TempDir lateinit var directory: File

    private fun provider(url: String) = DefaultConfigurationProvider(
        project = "acme/widgets", serverUrl = url, projectDir = directory,
        httpClients = TuistHttpClients(useEnvironmentProxy = false, retryPolicy = RetryPolicy(sleeper = {})),
        tokenProviderFactory = { uri ->
            TokenProvider(uri, credentialStore = CredentialStore(File(directory, "credentials")),
                envProvider = { key -> if (key == "TUIST_TOKEN") "ci-token" else null },
                tokenCacheFactory = { CachedValueStore() })
        }
    )

    /** Answers by path rather than in order, so the tests do not depend on the order of requests. */
    private fun MockWebServer.serve(exchange: MockResponse): MutableList<RecordedRequest> {
        val exchanges = CopyOnWriteArrayList<RecordedRequest>()
        dispatcher = object : Dispatcher() {
            override fun dispatch(request: RecordedRequest): MockResponse = when {
                request.path!!.startsWith("/api/cache/token") -> exchange.also { exchanges.add(request) }
                request.path!!.startsWith("/api/cache/endpoints") ->
                    MockResponse().setBody("""{"endpoints":["https://cache.example"]}""")
                else -> MockResponse().setResponseCode(404)
            }
        }
        return exchanges
    }

    @Test fun `cache requests send the exchanged cache token and reuse it`() {
        MockWebServer().use { server ->
            val exchanges = server.serve(MockResponse().setBody("""{"token":"cache-token","expires_in":1800}"""))
            server.start()
            val provider = provider(server.url("/").toString())

            assertEquals("cache-token", provider.getConfiguration().token)
            assertEquals("cache-token", provider.getConfiguration().token)

            assertEquals(1, exchanges.size)
            assertEquals("POST", exchanges[0].method)
            assertEquals("/api/cache/token?full_handle=acme%2Fwidgets", exchanges[0].path)
            assertEquals("Bearer ci-token", exchanges[0].getHeader("Authorization"))
        }
    }

    @Test fun `a cache that refuses the cache token gets the credential for the rest of the build`() {
        MockWebServer().use { server ->
            val exchanges = server.serve(MockResponse().setBody("""{"token":"cache-token","expires_in":1800}"""))
            server.start()
            val provider = provider(server.url("/").toString())

            assertEquals("cache-token", provider.getConfiguration().token)
            assertEquals("ci-token", provider.getConfiguration(forceRefresh = true).token)
            assertEquals("ci-token", provider.getConfiguration().token)
            assertEquals(1, exchanges.size)
        }
    }

    @Test fun `a server that cannot mint a cache token leaves the credential in use`() {
        MockWebServer().use { server ->
            val exchanges = server.serve(MockResponse().setResponseCode(404))
            server.start()
            val provider = provider(server.url("/").toString())

            assertEquals("ci-token", provider.getConfiguration().token)
            assertEquals("ci-token", provider.getConfiguration().token)
            assertEquals(1, exchanges.size)
        }
    }

    /**
     * A Tuist-hosted server that lists [cacheEndpoint] as the account's cache, or, with
     * [fromEnvironment], a build that names it in TUIST_CACHE_ENDPOINT. Nothing reaches tuist.dev.
     */
    private fun hostedProvider(cacheEndpoint: String, fromEnvironment: Boolean = false, exchange: () -> CacheToken) =
        DefaultConfigurationProvider(
            project = "acme/widgets", serverUrl = "https://tuist.dev", projectDir = directory,
            httpClients = TuistHttpClients(useEnvironmentProxy = false, retryPolicy = RetryPolicy(sleeper = {})),
            tokenProviderFactory = { uri ->
                TokenProvider(uri, credentialStore = CredentialStore(File(directory, "credentials")),
                    envProvider = { key ->
                        when (key) {
                            "TUIST_TOKEN" -> "ci-token"
                            "TUIST_CACHE_ENDPOINT" -> cacheEndpoint.takeIf { fromEnvironment }
                            else -> null
                        }
                    },
                    tokenCacheFactory = { CachedValueStore() })
            },
            getCacheTokenService = object : GetCacheTokenService() {
                override fun getCacheToken(serverURL: URI, fullHandle: String, tokenProvider: TokenProvider) = exchange()
            },
            getCacheEndpointsService = object : GetCacheEndpointsService() {
                override fun getCacheEndpoints(serverURL: URI, accountHandle: String, tokenProvider: TokenProvider, timeoutMs: Long?) =
                    CacheEndpoints(endpoints = listOf(cacheEndpoint))
            }
        )

    @Test fun `a cache Tuist does not operate that refuses the cache token never gets the credential`() {
        MockWebServer().use { node ->
            node.dispatcher = object : Dispatcher() {
                override fun dispatch(request: RecordedRequest) = MockResponse().setResponseCode(401)
            }
            node.start()
            val provider = hostedProvider(node.url("/").toString().trimEnd('/')) { CacheToken("cache-token", 1800) }
            val service = TuistBuildCacheService(
                TuistHttpClient(provider, TuistHttpClients(useEnvironmentProxy = false, retryPolicy = RetryPolicy(sleeper = {}))),
                isPushEnabled = false
            )
            val key = object : org.gradle.caching.BuildCacheKey {
                override fun getHashCode() = "abc123"
                override fun toByteArray() = "abc123".toByteArray()
            }

            assertFailsWith<BuildCacheException> { service.load(key) { it.readBytes() } }

            val authorizations = (1..node.requestCount).map { node.takeRequest().getHeader("Authorization") }
            assertEquals("Bearer cache-token", authorizations.first())
            assertFalse(authorizations.contains("Bearer ci-token"), "The node received the credential: $authorizations")
        }
    }

    @Test fun `a cache Tuist does not operate gets no credential when the exchange fails`() {
        val provider = hostedProvider("https://cache.example") { throw RuntimeException("exchange failed") }

        assertFailsWith<BuildCacheException> { provider.getConfiguration() }
    }

    @Test fun `a cache Tuist operates that refuses the cache token still gets the credential`() {
        val provider = hostedProvider("https://legacy.cache.tuist.dev") { CacheToken("cache-token", 1800) }

        assertEquals("cache-token", provider.getConfiguration().token)
        assertEquals("ci-token", provider.getConfiguration(forceRefresh = true).token)
    }

    @Test fun `a cache the build names itself still gets the credential`() {
        val provider = hostedProvider("http://kura.svc.cluster.local:4000", fromEnvironment = true) {
            throw RuntimeException("exchange failed")
        }

        assertEquals("ci-token", provider.getConfiguration().token)
    }

    @Test fun `only HTTPS hosts under tuist dev and tuist io are Tuist's`() {
        listOf("https://cache.tuist.dev", "https://acme-eu.kura.tuist.dev/", "https://CACHE.TUIST.DEV.", "https://tuist.io")
            .forEach { assertTrue(NetworkTrustDiscovery.isTuistHosted(it), it) }
        listOf(
            "http://cache.tuist.dev", "https://cache.tuist.dev.attacker.com", "https://user@cache.tuist.dev",
            "https://x.tuist.dev@evil.example", "https://eviltuist.dev", "https://cache.example", "not a url"
        ).forEach { assertFalse(NetworkTrustDiscovery.isTuistHosted(it), it) }
    }

    @Test fun `an exhausted plan refuses the cache instead of sending the credential`() {
        MockWebServer().use { server ->
            server.serve(MockResponse().setResponseCode(402).setBody("""{"message":"The plan is used up."}"""))
            server.start()

            val error = assertFailsWith<BuildCacheException> { provider(server.url("/").toString()).getConfiguration() }
            assertEquals("The plan is used up.", error.message)
        }
    }
}
