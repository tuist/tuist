package dev.tuist.gradle

import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.SocketPolicy

import com.google.gson.Gson
import dev.tuist.gradle.api.model.AuthenticationTokens
import dev.tuist.gradle.services.RefreshAuthTokenService
import org.junit.jupiter.api.Test
import org.junit.jupiter.api.io.TempDir
import org.junit.jupiter.params.ParameterizedTest
import org.junit.jupiter.params.provider.CsvSource
import org.junit.jupiter.params.provider.ValueSource
import java.io.File
import java.io.InterruptedIOException
import java.net.ConnectException
import java.net.SocketTimeoutException
import java.net.URI
import java.nio.file.AccessDeniedException
import java.nio.file.Files
import java.nio.file.attribute.BasicFileAttributes
import java.util.Base64
import org.junit.jupiter.api.Assumptions.assumeTrue
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.FutureTask
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertSame
import kotlin.test.assertTrue

class TokenProviderTest {

    @TempDir
    lateinit var tempDir: File

    private val serverURL = URI.create("https://tuist.dev")

    private fun createCredentialStore(): CredentialStore =
        CredentialStore(File(tempDir, "credentials"))

    private fun createJwt(expSeconds: Long): String {
        val header = Base64.getUrlEncoder().withoutPadding()
            .encodeToString("""{"alg":"HS256","typ":"JWT"}""".toByteArray())
        val payload = Base64.getUrlEncoder().withoutPadding()
            .encodeToString(Gson().toJson(mapOf("exp" to expSeconds)).toByteArray())
        val signature = Base64.getUrlEncoder().withoutPadding()
            .encodeToString("sig".toByteArray())
        return "$header.$payload.$signature"
    }

    private fun validJwt(): String = createJwt(System.currentTimeMillis() / 1000 + 3600)
    private fun expiredJwt(): String = createJwt(System.currentTimeMillis() / 1000 - 3600)

    private fun writeCredentials(
        store: CredentialStore,
        accessToken: String,
        refreshToken: String? = null
    ) {
        store.write(serverURL, Credentials(accessToken, refreshToken))
    }

    private fun createProvider(
        envVars: Map<String, String> = emptyMap(),
        refreshService: RefreshAuthTokenService = RefreshAuthTokenService(),
        credentialStore: CredentialStore = createCredentialStore()
    ): TokenProvider {
        return TokenProvider(
            serverURL = serverURL,
            refreshAuthTokenService = refreshService,
            credentialStore = credentialStore,
            envProvider = { envVars[it] },
            tokenCacheFactory = { CachedValueStore() }
        )
    }

    @Test
    fun `optional publishing only omits absent credentials and never drops existing tokens`() {
        assertNull(createProvider().getOptionalToken())
        assertEquals("revoked-token", createProvider(envVars = mapOf("TUIST_TOKEN" to "revoked-token")).getOptionalToken())
        assertFailsWith<TokenProvider.NotAuthenticatedException> {
            createProvider(envVars = mapOf("TUIST_TOKEN" to "")).getOptionalToken()
        }
        val store = createCredentialStore()
        writeCredentials(store, expiredJwt())
        assertFailsWith<TokenProvider.NotAuthenticatedException> { createProvider(credentialStore = store).getOptionalToken() }
    }

    @Test
    fun `an existing uninspectable credentials directory never becomes absence`() {
        File(tempDir, "credentials").writeText("not a directory")
        assertFailsWith<IllegalStateException> { createProvider().getOptionalToken() }
    }

    @Test
    fun `inaccessible credential ancestors fail closed including legacy host aliases`() {
        assumeTrue(tempDir.toPath().fileSystem.supportedFileAttributeViews().contains("posix"))
        val ancestor = File(tempDir, "protected").apply { mkdirs() }
        val directory = File(ancestor, "tuist/credentials").apply { mkdirs() }
        val credentials = File(directory, "Tuist.Example..json").apply {
            writeText("{\"accessToken\":\"existing-token\"}")
        }
        val originalPermissions = Files.getPosixFilePermissions(ancestor.toPath())
        try {
            Files.setPosixFilePermissions(ancestor.toPath(), emptySet())
            assumeTrue(!Files.isExecutable(ancestor.toPath()), "Permission denial must be exercised by a non-root test process")
            assertFailsWith<AccessDeniedException> {
                Files.readAttributes(directory.toPath(), BasicFileAttributes::class.java)
            }
            for (url in listOf("https://tuist.example", "https://TUIST.EXAMPLE.")) {
                val provider = TokenProvider(
                    URI(url), credentialStore = CredentialStore(directory), envProvider = { null },
                    tokenCacheFactory = { CachedValueStore() }
                )
                repeat(2) { assertFailsWith<IllegalStateException> { provider.getOptionalToken() } }
                val config = ReportConfigurationProvider(
                    "company/mobile", url, tempDir, TuistHttpClients(useEnvironmentProxy = false),
                    tokenProviderFactory = { provider },
                    serverUrlResolver = { resolved, _ -> resolved }
                )
                assertFailsWith<IllegalStateException> { config.getConfiguration() }
            }
        } finally {
            Files.setPosixFilePermissions(ancestor.toPath(), originalPermissions)
        }
        assertEquals("{\"accessToken\":\"existing-token\"}", credentials.readText())
    }

    @Test
    fun `valid directory links and future credential metadata remain readable`() {
        assumeTrue(tempDir.toPath().fileSystem.supportedFileAttributeViews().contains("posix"))
        val target = File(tempDir, "real-credentials").apply { mkdirs() }
        Files.createSymbolicLink(File(tempDir, "credentials").toPath(), target.toPath())
        File(target, "Tuist.Dev..json").writeText(
            "{\"accessToken\":\"${validJwt()}\",\"future_metadata\":{\"ignored\":true}}"
        )
        assertNotNull(createProvider().getOptionalToken())
        assertNull(CredentialStore(File(tempDir, "fresh/nested/credentials")).readValidated(serverURL))
    }

    @Test
    fun `broken credential directory links and credential file links are errors not absence`() {
        assumeTrue(tempDir.toPath().fileSystem.supportedFileAttributeViews().contains("posix"))
        val target = File(tempDir, "missing-target").toPath()
        val directory = File(tempDir, "credentials")
        Files.createSymbolicLink(directory.toPath(), target)
        assertFailsWith<IllegalStateException> { createProvider().getOptionalToken() }
        Files.delete(directory.toPath())
        directory.mkdirs()
        Files.createSymbolicLink(File(directory, "tuist.dev.json").toPath(), target)
        repeat(2) { assertFailsWith<IllegalStateException> { createProvider().getOptionalToken() } }
    }

    @Test
    fun `network publishing cannot send credential-free reports to the implicit hosted destination`() {
        for (host in listOf("tuist.dev", "www.tuist.dev", "canary.tuist.dev", "staging.tuist.dev", "cloud.tuist.io", "TUIST.DEV", "tuist.dev.", "other.tuist.dev")) {
            val provider = ReportConfigurationProvider(
                "company/mobile", "https://$host", tempDir,
                TuistHttpClients(useEnvironmentProxy = false),
                tokenProviderFactory = { createProvider() }, serverUrlResolver = { url, _ -> url }
            )
            val error = assertFailsWith<TokenProvider.NotAuthenticatedException> { provider.getConfiguration() }
            assertTrue(error.message.orEmpty().contains("tuist auth login"))
        }
        val authenticated = ReportConfigurationProvider(
            "company/mobile", ServerUrlResolver.DEFAULT_URL, tempDir,
            TuistHttpClients(useEnvironmentProxy = false),
            tokenProviderFactory = { createProvider(envVars = mapOf("TUIST_TOKEN" to "existing-token")) },
            serverUrlResolver = { url, _ -> url }
        )
        val config = authenticated.getConfiguration()
        assertEquals("existing-token", config.token)
        MockWebServer().use { server ->
            server.start()
            server.enqueue(MockResponse().setResponseCode(200))
            val connection = TuistHttpClient(authenticated).openConnection(URI(server.url("/report").toString()), config)
            assertEquals(200, connection.responseCode)
            assertEquals("Bearer existing-token", server.takeRequest().getHeader("Authorization"))
            connection.disconnect()
        }
    }

    @Test
    fun `host case cannot hide existing credentials including legacy filenames`() {
        val store = createCredentialStore()
        store.write(URI("https://tuist.dev"), Credentials("existing-token"))
        assertEquals("existing-token", store.readValidated(URI("https://tuist.dev"))?.accessToken)
        val canonical = File(tempDir, "credentials/tuist.dev.json")
        assertTrue(canonical.renameTo(File(tempDir, "credentials/Tuist.Dev.json")))
        assertEquals("existing-token", store.readValidated(URI("https://TUIST.DEV"))?.accessToken)
        assertEquals("existing-token", store.readValidated(URI("https://tuist.dev"))?.accessToken)
        store.write(URI("https://tuist.dev"), Credentials("refreshed-token"))
        val files = File(tempDir, "credentials").listFiles()!!.toList()
        assertEquals(1, files.size)
        assertEquals("Tuist.Dev.json", files.single().name)
        assertEquals("refreshed-token", Gson().fromJson(files.single().readText(), Credentials::class.java).accessToken)
    }

    @Test
    fun `hostname aliases cannot hide rejected or corrupt credentials`() {
        val directory = File(tempDir, "credentials").apply { mkdirs() }
        val store = createCredentialStore()
        for (filename in listOf("tuist.example.json", "Tuist.Example..json")) {
            val file = File(directory, filename)
            for (contents in listOf("not-json", "{\"accessToken\":\"rejected\",\"rejected\":true}")) {
                file.writeText(contents)
                for (url in listOf("https://tuist.example", "https://TUIST.EXAMPLE.")) {
                    repeat(2) { assertFailsWith<IllegalStateException> { store.readValidated(URI(url)) } }
                    assertEquals(contents, file.readText())
                }
            }
            file.delete()
        }
    }

    @Test
    fun `corrupt or empty stored credentials cannot become anonymous publishing`() {
        val file = File(tempDir, "credentials/tuist.dev.json")
        file.parentFile.mkdirs()
        for (contents in listOf("not-json", "null", "{}", "{\"accessToken\":\"\"}", "{\"accessToken\":\"expired\",\"rejected\":true}")) {
            file.writeText(contents)
            assertFailsWith<IllegalStateException> { createProvider().getOptionalToken() }
            assertEquals(contents, file.readText(), "Refusing invalid credentials must not delete them and downgrade on the next build")
        }
        assertFailsWith<IllegalStateException> { createProvider().getToken() }
        assertTrue(file.exists())
    }

    @Test
    fun `TUIST_TOKEN env var returns immediately`() {
        val provider = createProvider(envVars = mapOf("TUIST_TOKEN" to "env-token-123"))
        assertEquals("env-token-123", provider.getToken())
    }

    @Test
    fun `valid stored credential returns access token`() {
        val jwt = validJwt()
        val store = createCredentialStore()
        writeCredentials(store, jwt)
        val provider = createProvider(credentialStore = store)
        assertEquals(jwt, provider.getToken())
    }

    @ParameterizedTest
    @ValueSource(strings = ["https://tuist.dev:443", "http://tuist.dev:80"])
    fun `expired token with refresh token calls refresh and writes new credentials`(origin: String) {
        val serverURL = URI.create(origin)
        val expiredToken = expiredJwt()
        val newToken = validJwt()
        val store = createCredentialStore()
        store.write(serverURL, Credentials(expiredToken, "refresh-token", origin = origin))

        val mockRefreshService = object : RefreshAuthTokenService() {
            override fun refreshTokens(serverURL: URI, refreshToken: String, timeoutMs: Long?): AuthenticationTokens {
                return AuthenticationTokens(newToken, "new-refresh")
            }
        }

        assertEquals(newToken, originProvider(origin, mockRefreshService).getToken())

        val stored = store.read(serverURL)
        assertEquals(newToken, stored?.accessToken)
        assertEquals("new-refresh", stored?.refreshToken)
        assertEquals(origin, stored?.origin)
    }

    @ParameterizedTest
    @ValueSource(strings = ["http://tuist.example", "http://tuist.example:443", "https://tuist.example:8443"])
    fun `a session stored for another origin of the host is neither sent nor refreshed`(url: String) {
        for (accessToken in listOf(validJwt(), expiredJwt())) {
            val file = File(tempDir, "credentials/tuist.example.json").apply { parentFile.mkdirs() }
            file.writeText("""{"accessToken":"$accessToken","refreshToken":"refresh","origin":"https://tuist.example:443"}""")
            val before = file.readText()

            assertFailsWith<TokenProvider.NotAuthenticatedException> { originProvider(url).getToken() }
            assertNull(originProvider(url).getOptionalToken())
            assertEquals(before, file.readText(), "Another origin must leave the session to the one that owns it")
        }
    }

    @ParameterizedTest
    @CsvSource(
        "https://tuist.example:443, https://tuist.example",
        "https://tuist.example:443, HTTPS://TUIST.example.:443/",
        "https://tuist.example:8443, https://tuist.example:8443",
        "http://tuist.example:80, http://tuist.example",
        "http://localhost:8080, http://localhost:8080"
    )
    fun `a session is sent to the origin it was stored for`(origin: String, url: String) {
        val token = validJwt()
        createCredentialStore().write(URI.create(url), Credentials(token, "refresh", origin = origin))
        assertEquals(token, originProvider(url).getToken())
    }

    @ParameterizedTest
    @CsvSource(
        "https://tuist.example, https://tuist.example:443",
        "https://tuist.example:8443, https://tuist.example:8443",
        "http://tuist.example,",
        "http://localhost:8080,",
        "http://[::1]:8080,"
    )
    fun `a session without an origin keeps working and records it when refreshed over HTTPS`(url: String, origin: String?) {
        val store = createCredentialStore()
        val stored = validJwt()
        store.write(URI.create(url), Credentials(stored, "refresh"))
        assertEquals(stored, originProvider(url).getToken())

        store.write(URI.create(url), Credentials(expiredJwt(), "refresh"))
        val refreshed = validJwt()
        val service = object : RefreshAuthTokenService() {
            override fun refreshTokens(serverURL: URI, refreshToken: String, timeoutMs: Long?) =
                AuthenticationTokens(refreshed, "next-refresh")
        }
        assertEquals(refreshed, originProvider(url, service).getToken())
        assertEquals(Credentials(refreshed, "next-refresh", origin = origin), store.read(URI.create(url)))
    }

    private fun originProvider(
        url: String,
        refreshService: RefreshAuthTokenService = object : RefreshAuthTokenService() {
            override fun refreshTokens(serverURL: URI, refreshToken: String, timeoutMs: Long?): AuthenticationTokens =
                throw AssertionError("The refresh token was sent to $serverURL")
        }
    ) = TokenProvider(
        serverURL = URI.create(url),
        refreshAuthTokenService = refreshService,
        credentialStore = createCredentialStore(),
        envProvider = { null },
        tokenCacheFactory = { CachedValueStore() }
    )

    @ParameterizedTest
    @ValueSource(booleans = [false, true])
    fun `refresh preserves a session changed during the exchange`(sameRefreshToken: Boolean) {
        val store = createCredentialStore()
        writeCredentials(store, expiredJwt(), "refresh-token")
        val peerCredentials = Credentials(validJwt(), if (sameRefreshToken) "refresh-token" else "peer-refresh")
        val refreshService = object : RefreshAuthTokenService() {
            override fun refreshTokens(serverURL: URI, refreshToken: String, timeoutMs: Long?): AuthenticationTokens {
                store.write(serverURL, peerCredentials)
                return AuthenticationTokens(createJwt(System.currentTimeMillis() / 1000 + 7200), "stale-refresh")
            }
        }
        val provider = createProvider(refreshService = refreshService, credentialStore = store)

        assertEquals(peerCredentials.accessToken, provider.getToken())
        assertEquals(peerCredentials, store.readValidated(serverURL))
    }

    @Test
    fun `refresh does not resurrect credentials removed during the exchange`() {
        val store = createCredentialStore()
        writeCredentials(store, expiredJwt(), "refresh-token")
        val refreshService = object : RefreshAuthTokenService() {
            override fun refreshTokens(serverURL: URI, refreshToken: String, timeoutMs: Long?): AuthenticationTokens {
                Files.delete(File(tempDir, "credentials/tuist.dev.json").toPath())
                return AuthenticationTokens(validJwt(), "stale-refresh")
            }
        }
        val provider = createProvider(refreshService = refreshService, credentialStore = store)

        assertFailsWith<TokenProvider.NotAuthenticatedException> { provider.getToken() }
        assertNull(store.readValidated(serverURL))
        assertFailsWith<TokenProvider.NotAuthenticatedException> { provider.getToken() }
    }

    @ParameterizedTest
    @ValueSource(booleans = [false, true])
    fun `expired token without refresh token is not authenticated without taking the refresh lock`(forceRefresh: Boolean) {
        val store = createCredentialStore()
        writeCredentials(store, expiredJwt(), null)
        val lockFile = File(tempDir, "refresh.lock")
        val provider = TokenProvider(
            serverURL = serverURL,
            credentialStore = store,
            envProvider = { null },
            tokenCacheFactory = { CachedValueStore(lockFilePath = lockFile) }
        )

        assertFailsWith<TokenProvider.NotAuthenticatedException> {
            provider.getToken(forceRefresh = forceRefresh)
        }
        // With nothing to refresh, the lock's JNA load (`ldconfig -p` on Linux) would discard the
        // configuration cache of a build that looks up the build cache while it configures.
        assertTrue(!lockFile.exists(), "An expired session without a refresh token took the refresh lock")
    }

    @Test
    fun `no stored credentials throws NotAuthenticatedException`() {
        val store = CredentialStore(File(tempDir, "empty-credentials"))
        val provider = createProvider(credentialStore = store)

        val error = assertFailsWith<TokenProvider.NotAuthenticatedException> {
            provider.getToken()
        }

        assertEquals(
            "Not authenticated with Tuist. Run `tuist auth login --url https://tuist.dev` or set the TUIST_TOKEN environment variable. " +
                "See https://tuist.dev/en/docs/guides/install-gradle-plugin#authenticate",
            error.message
        )
    }

    @Test
    fun `refresh failure throws NotAuthenticatedException`() {
        val store = createCredentialStore()
        writeCredentials(store, expiredJwt(), "refresh-token")

        val failingRefreshService = object : RefreshAuthTokenService() {
            override fun refreshTokens(serverURL: URI, refreshToken: String, timeoutMs: Long?): AuthenticationTokens {
                throw RuntimeException("refresh failed")
            }
        }

        val provider = createProvider(refreshService = failingRefreshService, credentialStore = store)

        assertFailsWith<TokenProvider.NotAuthenticatedException> {
            provider.getToken()
        }
    }

    @Test
    fun `refresh is given the time left before the deadline`() {
        val store = createCredentialStore()
        writeCredentials(store, expiredJwt(), "refresh-token")
        var refreshTimeoutMs: Long? = null
        val refreshService = object : RefreshAuthTokenService() {
            override fun refreshTokens(serverURL: URI, refreshToken: String, timeoutMs: Long?): AuthenticationTokens {
                refreshTimeoutMs = timeoutMs
                return AuthenticationTokens(validJwt(), "new-refresh")
            }
        }
        val provider = createProvider(refreshService = refreshService, credentialStore = store)

        provider.getToken(deadlineNanos = System.nanoTime() + TimeUnit.SECONDS.toNanos(5))

        val timeoutMs = assertNotNull(refreshTimeoutMs)
        assertTrue(timeoutMs in 1..5_000, "The refresh was given ${timeoutMs}ms")
    }

    @Test
    fun `refresh without a deadline keeps the client's own timeouts`() {
        val store = createCredentialStore()
        writeCredentials(store, expiredJwt(), "refresh-token")
        var refreshTimeoutMs: Long? = -1
        val refreshService = object : RefreshAuthTokenService() {
            override fun refreshTokens(serverURL: URI, refreshToken: String, timeoutMs: Long?): AuthenticationTokens {
                refreshTimeoutMs = timeoutMs
                return AuthenticationTokens(validJwt(), "new-refresh")
            }
        }
        val provider = createProvider(refreshService = refreshService, credentialStore = store)

        provider.getToken()

        assertNull(refreshTimeoutMs)
    }

    @Test
    fun `refresh that times out is rethrown rather than reported as not authenticated`() {
        val store = createCredentialStore()
        writeCredentials(store, expiredJwt(), "refresh-token")
        val timingOutService = object : RefreshAuthTokenService() {
            override fun refreshTokens(serverURL: URI, refreshToken: String, timeoutMs: Long?): AuthenticationTokens {
                throw SocketTimeoutException("timeout")
            }
        }
        val provider = createProvider(refreshService = timingOutService, credentialStore = store)

        assertFailsWith<InterruptedIOException> {
            provider.getToken(deadlineNanos = System.nanoTime() + TimeUnit.SECONDS.toNanos(5))
        }
    }

    @Test
    fun `refresh is not attempted once the deadline has passed`() {
        val store = createCredentialStore()
        writeCredentials(store, expiredJwt(), "refresh-token")
        var refreshed = false
        val refreshService = object : RefreshAuthTokenService() {
            override fun refreshTokens(serverURL: URI, refreshToken: String, timeoutMs: Long?): AuthenticationTokens {
                refreshed = true
                return AuthenticationTokens(validJwt(), "new-refresh")
            }
        }
        val provider = createProvider(refreshService = refreshService, credentialStore = store)

        assertFailsWith<InterruptedIOException> {
            provider.getToken(deadlineNanos = System.nanoTime() - 1)
        }
        assertEquals(false, refreshed)
    }

    @Test
    fun `ConnectException is rethrown directly`() {
        val store = createCredentialStore()
        writeCredentials(store, expiredJwt(), "refresh-token")

        val connectExceptionService = object : RefreshAuthTokenService() {
            override fun refreshTokens(serverURL: URI, refreshToken: String, timeoutMs: Long?): AuthenticationTokens {
                throw ConnectException("Connection refused")
            }
        }

        val provider = createProvider(refreshService = connectExceptionService, credentialStore = store)

        assertFailsWith<ConnectException> {
            provider.getToken()
        }
    }

    @Test
    fun `a valid stored token is returned without the refresh lock, which only a refresh takes`() {
        val store = createCredentialStore()
        val token = validJwt()
        writeCredentials(store, token, "refresh-token")
        val lockFile = File(tempDir, "refresh.lock")
        val provider = TokenProvider(
            serverURL = serverURL,
            credentialStore = store,
            envProvider = { null },
            tokenCacheFactory = { CachedValueStore(lockFilePath = lockFile) }
        )

        assertEquals(token, provider.getToken())
        // The lock's flock loads JNA, which starts `ldconfig -p` on Linux; a build cache lookup
        // while Gradle configures the build then discards its configuration cache.
        assertTrue(!lockFile.exists(), "Reading a valid token took the refresh lock")

        val refreshed = validJwt()
        val service = object : RefreshAuthTokenService() {
            override fun refreshTokens(serverURL: URI, refreshToken: String, timeoutMs: Long?) =
                AuthenticationTokens(refreshed, "new-refresh")
        }
        writeCredentials(store, expiredJwt(), "refresh-token")
        val refreshing = TokenProvider(
            serverURL = serverURL,
            refreshAuthTokenService = service,
            credentialStore = store,
            envProvider = { null },
            tokenCacheFactory = { CachedValueStore(lockFilePath = lockFile) }
        )
        assertEquals(refreshed, refreshing.getToken())
        assertTrue(lockFile.exists(), "A refresh did not take the refresh lock")
    }

    @ParameterizedTest
    @ValueSource(booleans = [false, true])
    fun `independent providers sharing credentials refresh without losing the session`(trailingSlash: Boolean) {
        val url = URI.create("https://${tempDir.name}.example")
        val store = createCredentialStore()
        store.write(url, Credentials(expiredJwt(), "old-refresh"))
        val newToken = validJwt()
        val refreshing = CountDownLatch(1)
        val release = CountDownLatch(1)
        val revoked = AtomicBoolean(false)
        val service = object : RefreshAuthTokenService() {
            override fun refreshTokens(serverURL: URI, refreshToken: String, timeoutMs: Long?): AuthenticationTokens {
                check(refreshToken == "old-refresh" && !revoked.getAndSet(true)) { "Refresh token revoked" }
                refreshing.countDown()
                check(release.await(5, TimeUnit.SECONDS))
                return AuthenticationTokens(newToken, "new-refresh")
            }
        }
        val first = TokenProvider(url, service, store, envProvider = { null })
        val second = TokenProvider(
            URI.create(url.toString() + if (trailingSlash) "/" else ""),
            service,
            store,
            envProvider = { null }
        )
        val executor = Executors.newFixedThreadPool(2)
        val secondResult = FutureTask<String> { second.getToken() }
        val secondThread = Thread(secondResult)
        try {
            val firstResult = executor.submit<String> { first.getToken() }
            assertTrue(refreshing.await(5, TimeUnit.SECONDS))
            secondThread.start()
            val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(5)
            // Observe the blocking native lock, Windows overlap retry, or the original implementation's failure.
            fun contending() = secondThread.stackTrace.any { it.methodName == "flock" } ||
                secondThread.state == Thread.State.TIMED_WAITING
            while (!secondResult.isDone && !contending() && System.nanoTime() < deadline) Thread.yield()
            assertTrue(secondResult.isDone || contending(), "Second provider never reached the refresh lock")
            release.countDown()
            assertEquals(newToken, firstResult.get(5, TimeUnit.SECONDS))
            assertEquals(newToken, secondResult.get(5, TimeUnit.SECONDS))
            assertEquals(Credentials(newToken, "new-refresh", origin = "$url:443"), store.read(url))
        } finally {
            release.countDown()
            secondThread.interrupt()
            secondThread.join(5000)
            executor.shutdownNow()
        }
    }

    private fun refreshingProvider(server: MockWebServer): Pair<TokenProvider, CredentialStore> {
        val url = server.url("/").toUri()
        val store = CredentialStore(File(tempDir, "refresh-credentials"))
        store.write(url, Credentials(expiredJwt(), "refresh-token"))
        val httpClients = TuistHttpClients(
            useEnvironmentProxy = false,
            environmentVariables = emptyMap(),
            retryPolicy = RetryPolicy(sleeper = {})
        )
        val provider = TokenProvider(
            serverURL = url,
            refreshAuthTokenService = RefreshAuthTokenService(httpClients),
            credentialStore = store,
            envProvider = { null },
            tokenCacheFactory = { CachedValueStore() }
        )
        return provider to store
    }

    @Test
    fun `refresh retries a 503 and stores the refreshed token`() {
        MockWebServer().use { server ->
            val newToken = validJwt()
            server.enqueue(MockResponse().setResponseCode(503))
            server.enqueue(
                MockResponse().setResponseCode(200)
                    .setBody(Gson().toJson(mapOf("access_token" to newToken, "refresh_token" to "new-refresh")))
            )
            val (provider, store) = refreshingProvider(server)

            assertEquals(newToken, provider.getToken())
            assertEquals("new-refresh", store.read(server.url("/").toUri())?.refreshToken)
            assertEquals(2, server.requestCount)
        }
    }

    @Test
    fun `refresh against a server that stays unavailable is not reported as not authenticated`() {
        MockWebServer().use { server ->
            repeat(4) { server.enqueue(MockResponse().setResponseCode(503)) }
            val (provider, store) = refreshingProvider(server)

            val error = assertFailsWith<Exception> { provider.getToken() }

            assertTrue(error !is TokenProvider.NotAuthenticatedException, "Got $error")
            assertTrue(error is java.io.IOException, "Got $error")
            assertEquals(4, server.requestCount)
            assertEquals("refresh-token", store.read(server.url("/").toUri())?.refreshToken)
        }
    }

    @Test
    fun `refresh resends the same refresh token after a 502`() {
        MockWebServer().use { server ->
            val newToken = validJwt()
            server.enqueue(MockResponse().setResponseCode(502))
            server.enqueue(
                MockResponse().setResponseCode(200)
                    .setBody(Gson().toJson(mapOf("access_token" to newToken, "refresh_token" to "new-refresh")))
            )
            val (provider, store) = refreshingProvider(server)

            assertEquals(newToken, provider.getToken())
            assertEquals("new-refresh", store.read(server.url("/").toUri())?.refreshToken)
            assertEquals(2, server.requestCount)
            repeat(2) { assertTrue(server.takeRequest().body.readUtf8().contains("\"refresh-token\"")) }
        }
    }

    @Test
    fun `refresh resends the same refresh token after a dropped connection`() {
        MockWebServer().use { server ->
            val newToken = validJwt()
            repeat(2) { server.enqueue(MockResponse().setSocketPolicy(SocketPolicy.DISCONNECT_AFTER_REQUEST)) }
            server.enqueue(
                MockResponse().setResponseCode(200)
                    .setBody(Gson().toJson(mapOf("access_token" to newToken, "refresh_token" to "new-refresh")))
            )
            val (provider, store) = refreshingProvider(server)

            assertEquals(newToken, provider.getToken())
            assertEquals("new-refresh", store.read(server.url("/").toUri())?.refreshToken)
            assertEquals(3, server.requestCount)
            repeat(3) { assertTrue(server.takeRequest().body.readUtf8().contains("\"refresh-token\"")) }
        }
    }

    @Test
    fun `refresh rejected by the server means not authenticated`() {
        MockWebServer().use { server ->
            server.enqueue(MockResponse().setResponseCode(401).setBody("""{"message":"The refresh token is expired or invalid"}"""))
            val (provider, _) = refreshingProvider(server)

            assertFailsWith<TokenProvider.NotAuthenticatedException> { provider.getToken() }
            assertEquals(1, server.requestCount)
        }
    }

    private fun oidcProvider(
        server: MockWebServer,
        env: Map<String, String>,
        store: CredentialStore = createCredentialStore(),
        reads: MutableSet<String> = mutableSetOf()
    ): TokenProvider {
        val httpClients = TuistHttpClients(
            useEnvironmentProxy = false,
            environmentVariables = emptyMap(),
            retryPolicy = RetryPolicy(sleeper = {})
        )
        val envProvider: (String) -> String? = { reads.add(it); env[it] }
        return TokenProvider(
            serverURL = server.url("/").toUri(),
            refreshAuthTokenService = RefreshAuthTokenService(httpClients),
            credentialStore = store,
            envProvider = envProvider,
            tokenCacheFactory = { CachedValueStore() },
            oidcTokenExchanger = OIDCTokenExchanger(httpClients, envProvider)
        )
    }

    private fun exchangeResponse(accessToken: String): MockResponse = MockResponse().setResponseCode(200)
        .setBody(Gson().toJson(mapOf("access_token" to accessToken, "expires_in" to 3600)))

    private fun exchangeBody(server: MockWebServer): Map<*, *> {
        val request = server.takeRequest()
        assertEquals("/api/auth/oidc/token", request.path)
        return Gson().fromJson(request.body.readUtf8(), Map::class.java)
    }

    @Test
    fun `GitHub Actions identity is requested with the tuist audience and exchanged once per session`() {
        MockWebServer().use { server ->
            server.enqueue(MockResponse().setResponseCode(200).setBody("""{"value":"github-identity"}"""))
            server.enqueue(exchangeResponse("tuist-access"))
            val provider = oidcProvider(
                server,
                mapOf(
                    "GITHUB_ACTIONS" to "true",
                    "ACTIONS_ID_TOKEN_REQUEST_URL" to server.url("/github/token?api-version=2.0").toString(),
                    "ACTIONS_ID_TOKEN_REQUEST_TOKEN" to "request-token"
                )
            )

            assertEquals("tuist-access", provider.getToken())
            assertEquals("tuist-access", provider.getToken())

            val identityRequest = server.takeRequest()
            assertEquals("/github/token?api-version=2.0&audience=tuist", identityRequest.path)
            assertEquals("Bearer request-token", identityRequest.getHeader("Authorization"))
            assertEquals(mapOf("token" to "github-identity"), exchangeBody(server))
            assertEquals(2, server.requestCount)
        }
    }

    @Test
    fun `a throttled or failing GitHub Actions token service is retried`() {
        MockWebServer().use { server ->
            server.enqueue(MockResponse().setResponseCode(500))
            server.enqueue(MockResponse().setResponseCode(429))
            server.enqueue(MockResponse().setResponseCode(200).setBody("""{"value":"github-identity"}"""))
            server.enqueue(exchangeResponse("tuist-access"))
            val provider = oidcProvider(
                server,
                mapOf(
                    "GITHUB_ACTIONS" to "true",
                    "ACTIONS_ID_TOKEN_REQUEST_URL" to server.url("/github/token").toString(),
                    "ACTIONS_ID_TOKEN_REQUEST_TOKEN" to "request-token"
                )
            )

            assertEquals("tuist-access", provider.getToken())
            assertEquals(4, server.requestCount)
        }
    }

    @Test
    fun `a token that lives a minute or less is reused`() {
        MockWebServer().use { server ->
            server.enqueue(
                MockResponse().setResponseCode(200)
                    .setBody(Gson().toJson(mapOf("access_token" to "short-lived", "expires_in" to 30)))
            )
            val provider = oidcProvider(server, mapOf("TUIST_OIDC_TOKEN" to "identity"))

            assertEquals("short-lived", provider.getToken())
            assertEquals("short-lived", provider.getToken())
            assertEquals(1, server.requestCount)
        }
    }

    @Test
    fun `each CI provider's identity is exchanged, and TUIST_OIDC_TOKEN wins over provider detection`() {
        val cases = listOf(
            mapOf("CIRCLECI" to "true", "CIRCLE_OIDC_TOKEN_V2" to "circle-v2", "CIRCLE_OIDC_TOKEN" to "circle-v1") to "circle-v2",
            mapOf("CIRCLECI" to "true", "CIRCLE_OIDC_TOKEN" to "circle-v1") to "circle-v1",
            mapOf("CIRCLECI" to "true", "CIRCLE_OIDC_TOKEN_V2" to "", "CIRCLE_OIDC_TOKEN" to "circle-v1") to "circle-v1",
            mapOf("BITRISE_IO" to "true", "BITRISE_IDENTITY_TOKEN" to "bitrise-identity") to "bitrise-identity",
            mapOf("BITRISE_IO" to "true", "BITRISE_OIDC_ID_TOKEN" to "bitrise-oidc", "BITRISE_IDENTITY_TOKEN" to "bitrise-identity") to "bitrise-oidc",
            mapOf("GITHUB_ACTIONS" to "true", "TUIST_OIDC_TOKEN" to " supplied-identity\n") to "supplied-identity"
        )
        for ((env, identity) in cases) {
            MockWebServer().use { server ->
                server.enqueue(exchangeResponse("access-for-$identity"))
                assertEquals("access-for-$identity", oidcProvider(server, env).getToken(), "$env")
                assertEquals(mapOf("token" to identity), exchangeBody(server), "$env")
                assertEquals(1, server.requestCount, "$env")
            }
        }
    }

    @Test
    fun `a Devin session on an outpost exchanges its session token with Devin, then with Tuist`() {
        val stateDirectory = Files.createTempDirectory("devin-state").toFile()
        File(stateDirectory, "oidc_token").writeText("devin-session-token\n")
        MockWebServer().use { server ->
            server.enqueue(MockResponse().setResponseCode(200).setBody(Gson().toJson(mapOf("access_token" to "devin-for-tuist"))))
            server.enqueue(exchangeResponse("tuist-access"))
            val env = mapOf(
                "DEVIN_OUTPOST_SESSION_ID" to "devin-abc",
                "DEVIN_REMOTE_STATE_DIR" to stateDirectory.path,
                "DEVIN_OIDC_EXCHANGE_URL" to server.url("/devin/oidc/token").toString()
            )

            assertEquals("tuist-access", oidcProvider(server, env).getToken())

            val devinRequest = server.takeRequest()
            assertEquals("/devin/oidc/token", devinRequest.path)
            val form = devinRequest.body.readUtf8().split("&").associate {
                val (key, value) = it.split("=", limit = 2)
                key to java.net.URLDecoder.decode(value, Charsets.UTF_8)
            }
            assertEquals("devin-session-token", form["subject_token"])
            assertEquals("tuist", form["audience"])
            assertEquals("urn:ietf:params:oauth:grant-type:token-exchange", form["grant_type"])
            assertEquals(mapOf("token" to "devin-for-tuist"), exchangeBody(server))
        }
        // Devin's own machines name no outpost session: there, a Devin directory is no identity for Tuist.
        MockWebServer().use { server ->
            val env = mapOf("DEVIN_REMOTE_STATE_DIR" to stateDirectory.path)
            assertNull(oidcProvider(server, env).getOptionalToken())
            assertEquals(0, server.requestCount)
        }
    }

    @Test
    fun `TUIST_OIDC_ACCOUNT is sent as the account handle`() {
        MockWebServer().use { server ->
            server.enqueue(exchangeResponse("tuist-access"))
            val provider = oidcProvider(server, mapOf("TUIST_OIDC_TOKEN" to "fly-identity", "TUIST_OIDC_ACCOUNT" to " acme "))

            assertEquals("tuist-access", provider.getToken())
            assertEquals(mapOf("token" to "fly-identity", "account_handle" to "acme"), exchangeBody(server))
        }
    }

    @Test
    fun `TUIST_TOKEN and stored credentials take precedence over a CI identity`() {
        val ciEnv = mapOf("CIRCLECI" to "true", "CIRCLE_OIDC_TOKEN" to "circle-identity")
        MockWebServer().use { server ->
            assertEquals("env-token", oidcProvider(server, ciEnv + ("TUIST_TOKEN" to "env-token")).getToken())

            val store = CredentialStore(File(tempDir, "oidc-credentials"))
            val stored = validJwt()
            store.write(server.url("/").toUri(), Credentials(stored))
            // The identity's variables change on every CI job; reading them would make them
            // configuration inputs of a build that is signed in another way.
            val reads = mutableSetOf<String>()
            assertEquals(stored, oidcProvider(server, ciEnv, store, reads).getToken())
            assertEquals(stored, oidcProvider(server, ciEnv, store, reads).getOptionalToken())
            assertEquals(setOf("TUIST_TOKEN"), reads)

            assertEquals(0, server.requestCount)
        }
    }

    @Test
    fun `a stored session that expired without a refresh token falls back to the CI identity`() {
        MockWebServer().use { server ->
            server.enqueue(exchangeResponse("tuist-access"))
            val store = CredentialStore(File(tempDir, "stale-credentials"))
            val expired = Credentials(expiredJwt())
            store.write(server.url("/").toUri(), expired)
            val provider = oidcProvider(server, mapOf("CIRCLECI" to "true", "CIRCLE_OIDC_TOKEN" to "circle-identity"), store)

            assertEquals("tuist-access", provider.getOptionalToken())
            assertEquals(mapOf("token" to "circle-identity"), exchangeBody(server))
            // The exchanged session is never written to the shared credentials file.
            assertEquals(expired, store.read(server.url("/").toUri()))
        }
    }

    @Test
    fun `corrupt stored credentials fail closed even with a CI identity`() {
        MockWebServer().use { server ->
            val directory = File(tempDir, "corrupt-credentials").apply { mkdirs() }
            val file = File(directory, "${server.url("/").host}.json").apply { writeText("{not json") }
            val provider = oidcProvider(server, mapOf("CIRCLECI" to "true", "CIRCLE_OIDC_TOKEN" to "circle-identity"), CredentialStore(directory))

            assertFailsWith<IllegalStateException> { provider.getToken() }
            assertFailsWith<IllegalStateException> { provider.getOptionalToken() }
            assertEquals(0, server.requestCount)
            assertEquals("{not json", file.readText())
        }
    }

    @Test
    fun `a forced refresh after a 401 exchanges the identity again`() {
        MockWebServer().use { server ->
            server.enqueue(exchangeResponse("first-access"))
            server.enqueue(exchangeResponse("second-access"))
            val provider = oidcProvider(server, mapOf("CIRCLECI" to "true", "CIRCLE_OIDC_TOKEN" to "circle-identity"))

            assertEquals("first-access", provider.getToken())
            assertEquals("second-access", provider.getToken(forceRefresh = true))
            assertEquals("second-access", provider.getToken())
            assertEquals(2, server.requestCount)
        }
    }

    @Test
    fun `optional tokens exchange a supplied identity and stay absent without one`() {
        MockWebServer().use { server ->
            server.enqueue(exchangeResponse("tuist-access"))
            assertEquals(
                "tuist-access",
                oidcProvider(server, mapOf("BITRISE_IO" to "true", "BITRISE_OIDC_ID_TOKEN" to "bitrise-identity")).getOptionalToken()
            )
            // GitHub Actions without `id-token: write` exposes no request variables.
            assertNull(oidcProvider(server, mapOf("GITHUB_ACTIONS" to "true", "CI" to "true")).getOptionalToken())
            assertNull(oidcProvider(server, mapOf("CIRCLECI" to "true")).getOptionalToken())
            assertEquals(1, server.requestCount)
        }
    }

    @Test
    fun `a refused exchange fails without retrying while an unavailable server is retried`() {
        val env = mapOf("CIRCLECI" to "true", "CIRCLE_OIDC_TOKEN" to "circle-identity")
        MockWebServer().use { server ->
            server.enqueue(MockResponse().setResponseCode(403).setBody("""{"message":"No repository-linked projects"}"""))
            val provider = oidcProvider(server, env)
            val error = assertFailsWith<OIDCAuthenticationException> { provider.getToken() }
            assertTrue(error.message!!.contains("HTTP 403"))
            assertTrue(error.message!!.contains("No repository-linked projects"))
            // The refusal holds for the rest of the build, a 401's forced refresh included.
            assertSame(error, assertFailsWith<OIDCAuthenticationException> { provider.getToken(forceRefresh = true) })
            assertEquals(1, server.requestCount)
        }
        MockWebServer().use { server ->
            server.enqueue(MockResponse().setResponseCode(503))
            server.enqueue(exchangeResponse("tuist-access"))
            assertEquals("tuist-access", oidcProvider(server, env).getToken())
            assertEquals(2, server.requestCount)
        }
    }

    @Test
    fun `an empty supplied identity fails instead of falling back to absence`() {
        MockWebServer().use { server ->
            for (env in listOf(
                mapOf("TUIST_OIDC_TOKEN" to "  "),
                mapOf("CIRCLECI" to "true", "CIRCLE_OIDC_TOKEN" to " "),
                mapOf("BITRISE_IO" to "true", "BITRISE_OIDC_ID_TOKEN" to "")
            )) {
                assertFailsWith<OIDCAuthenticationException>("$env") { oidcProvider(server, env).getOptionalToken() }
            }
            assertEquals(0, server.requestCount)
        }
    }
}
