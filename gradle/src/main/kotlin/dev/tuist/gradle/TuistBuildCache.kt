package dev.tuist.gradle

import com.google.gson.JsonParser
import dev.tuist.gradle.services.CacheFreeTierExhaustedException
import dev.tuist.gradle.services.GetCacheEndpointsService
import dev.tuist.gradle.services.GetCacheTokenService
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.Request
import okhttp3.RequestBody
import okhttp3.Response
import okio.BufferedSink
import org.gradle.caching.BuildCacheEntryReader
import org.gradle.caching.BuildCacheEntryWriter
import org.gradle.caching.BuildCacheException
import org.gradle.caching.BuildCacheKey
import org.gradle.caching.BuildCacheService
import org.gradle.caching.BuildCacheServiceFactory
import org.gradle.caching.configuration.AbstractBuildCache
import org.slf4j.LoggerFactory
import java.io.EOFException
import java.io.FilterInputStream
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.net.HttpURLConnection
import java.net.URI
import java.security.DigestOutputStream
import java.security.MessageDigest
import java.util.HexFormat
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong
import java.util.zip.ZipException

/**
 * Build cache configuration type for Tuist.
 */
open class TuistBuildCache : AbstractBuildCache() {
    var project: String? = null

    @Deprecated("No longer used. The plugin resolves auth natively.")
    var executablePath: String? = null
    var url: String? = null
    lateinit var projectDir: String
    var useEnvironmentProxy: Boolean = true
    var allowInsecureProtocol: Boolean = false
}

/**
 * Factory that creates TuistBuildCacheService instances.
 */
class TuistBuildCacheServiceFactory : BuildCacheServiceFactory<TuistBuildCache> {

    override fun createBuildCacheService(
        configuration: TuistBuildCache,
        describer: BuildCacheServiceFactory.Describer
    ): BuildCacheService {
        describer
            .type("Tuist")
            .config("project", configuration.project ?: "(from tuist.toml)")

        val projectDir = java.io.File(configuration.projectDir)
        val httpClients = TuistHttpClients(useEnvironmentProxy = configuration.useEnvironmentProxy)
        val configurationProvider = DefaultConfigurationProvider(
            project = configuration.project,
            serverUrl = configuration.url ?: "https://tuist.dev",
            projectDir = projectDir,
            httpClients = httpClients
        )

        val httpClient = TuistHttpClient(configurationProvider, httpClients = httpClients)

        return TuistBuildCacheService(
            httpClient = httpClient,
            isPushEnabled = configuration.isPush
        )
    }
}

/**
 * Provides cache configuration including auth token and endpoint.
 */
interface ConfigurationProvider {
    fun getConfiguration(forceRefresh: Boolean = false): CacheConfiguration
}

data class ProjectHandle(val accountHandle: String, val projectHandle: String) {
    companion object {
        fun parse(fullName: String): ProjectHandle {
            val parts = fullName.split("/", limit = 2)
            return ProjectHandle(
                accountHandle = parts[0],
                projectHandle = parts.getOrElse(1) { "" }
            )
        }
    }
}

/**
 * Authenticated access to the Tuist server without cache endpoint discovery, for requests that
 * only need the server, a token and the project. [CacheConfiguration.url] is the resolved server URL.
 */
class ServerConfigurationProvider(
    private val project: String?,
    private val serverUrl: String,
    private val projectDir: java.io.File,
    private val httpClients: TuistHttpClients = TuistHttpClients(),
    private val tokenProviderFactory: ((URI) -> TokenProvider)? = null
) : ConfigurationProvider {

    internal val resolvedServerUrl: java.net.URI by lazy {
        java.net.URI.create(ServerUrlResolver.resolve(extensionUrl = serverUrl, projectDir = projectDir))
    }

    internal val resolvedProject: ProjectHandle by lazy {
        val fullName = if (!project.isNullOrBlank()) project
        else {
            val tomlFile = ServerUrlResolver.findTomlFile(projectDir)
            val toml = tomlFile?.let { TomlParser.parse(it) }
            toml?.project ?: throw RuntimeException(
                "No project configured. Set tuist { project = \"account/project\" } or create a tuist.toml with project = \"account/project\"."
            )
        }
        ProjectHandle.parse(fullName)
    }

    internal val tokenProvider: TokenProvider by lazy {
        tokenProviderFactory?.invoke(resolvedServerUrl) ?: TokenProvider(resolvedServerUrl, httpClients = httpClients)
    }

    override fun getConfiguration(forceRefresh: Boolean): CacheConfiguration {
        val token = tokenProvider.getToken(forceRefresh)
        val handle = resolvedProject
        return CacheConfiguration(
            url = resolvedServerUrl.toString(),
            token = token,
            accountHandle = handle.accountHandle,
            projectHandle = handle.projectHandle
        )
    }
}

/**
 * Default configuration provider that resolves auth and cache endpoints natively.
 */
class DefaultConfigurationProvider(
    project: String?,
    serverUrl: String,
    projectDir: java.io.File,
    private val httpClients: TuistHttpClients = TuistHttpClients(),
    tokenProviderFactory: ((URI) -> TokenProvider)? = null,
    private val getCacheTokenService: GetCacheTokenService = GetCacheTokenService(httpClients),
    private val getCacheEndpointsService: GetCacheEndpointsService = GetCacheEndpointsService(httpClients)
) : ConfigurationProvider {

    private val server = ServerConfigurationProvider(project, serverUrl, projectDir, httpClients, tokenProviderFactory)

    private val cacheEndpointCache: CachedValueStore<String> = CachedValueStore()

    private val cacheTokenCache: CachedValueStore<String?> = CachedValueStore()

    @Volatile
    private var sentCacheToken = false

    @Volatile
    private var cacheTokenRejected = false

    override fun getConfiguration(forceRefresh: Boolean): CacheConfiguration {
        val token = server.tokenProvider.getOptionalToken(forceRefresh)
        if (token == null) {
            if (!NetworkTrustDiscovery.available(server.resolvedServerUrl, "network_trusted_cache_access", httpClients)) {
                throw TokenProvider.NotAuthenticatedException(server.resolvedServerUrl)
            }
            val handle = server.resolvedProject
            val endpoint = server.tokenProvider.envProvider("TUIST_CACHE_ENDPOINT")?.takeUnless { it.isBlank() }
                ?: NetworkTrustDiscovery.get(server.resolvedServerUrl.resolve("/api/cache/endpoint"), httpClients) { body ->
                    JsonParser.parseString(body).asJsonObject["endpoint"]?.takeUnless { it.isJsonNull }?.asString
                }
            check(!endpoint.isNullOrBlank() && NetworkTrustDiscovery.isSelfHosted(URI(endpoint))) {
                "Network-trusted caching requires a self-hosted cache endpoint."
            }
            return CacheConfiguration(endpoint, "", handle.accountHandle, handle.projectHandle)
        }
        val serverConfiguration = server.getConfiguration(forceRefresh)

        val cacheEndpoint = cacheEndpointCache.getValue(forceRefresh) {
            resolveCacheEndpoint(serverConfiguration.accountHandle)
        }

        // The credential outlives the build and reaches every account its owner belongs to, so it
        // only goes to a cache Tuist operates, to a cache the build names itself in
        // TUIST_CACHE_ENDPOINT, or to any cache of a self-hosted server, whose operator issued the
        // credential. A node the server merely lists, such as an account's self-hosted one, gets
        // only cache tokens: it could otherwise make the fallbacks below happen by answering 401.
        val mayReceiveCredential = NetworkTrustDiscovery.isTuistHosted(cacheEndpoint) ||
            !server.tokenProvider.envProvider("TUIST_CACHE_ENDPOINT").isNullOrBlank() ||
            NetworkTrustDiscovery.isSelfHosted(server.resolvedServerUrl)

        val cacheToken = when {
            cacheTokenRejected -> null
            // A forced refresh follows a 401. A node that cannot verify cache tokens and asks the
            // server instead (the legacy cache service, for example) refuses every one, because the
            // server does not accept a cache token as a credential, so the build goes on with the
            // credential that node does accept.
            forceRefresh && sentCacheToken -> {
                if (!mayReceiveCredential) {
                    throw BuildCacheException(
                        "Tuist: The cache at $cacheEndpoint refused the cache token. Tuist does not send your " +
                            "credential to a cache it does not operate; update the cache node so it verifies cache " +
                            "tokens, or name it in TUIST_CACHE_ENDPOINT if you trust it with your credential."
                    )
                }
                cacheTokenRejected = true
                logger.info("Tuist: The cache refused the exchanged cache token; using the original credential.")
                null
            }
            else -> cacheTokenCache.getValue(forceRefresh) { exchangeCacheToken(serverConfiguration) }
        }
        if (cacheToken == null && !mayReceiveCredential) {
            throw BuildCacheException(
                "Tuist: Could not get a cache token for the cache at $cacheEndpoint, and Tuist does not send " +
                    "your credential to a cache it does not operate. Name it in TUIST_CACHE_ENDPOINT if you " +
                    "trust it with your credential."
            )
        }
        sentCacheToken = cacheToken != null

        return serverConfiguration.copy(url = cacheEndpoint, token = cacheToken ?: serverConfiguration.token)
    }

    /**
     * Exchanges the credential for a cache token, like the CLI's cache clients do. A cache node
     * verifies it without asking the server, and reads from it where it was issued, which
     * placement uses to choose the account's regions. Falls back to the credential for a minute
     * when the server cannot mint one, such as an older self-hosted server.
     */
    private fun exchangeCacheToken(configuration: CacheConfiguration): Pair<String?, Long?> {
        val now = System.currentTimeMillis()
        return try {
            val cacheToken = getCacheTokenService.getCacheToken(
                serverURL = server.resolvedServerUrl,
                fullHandle = "${configuration.accountHandle}/${configuration.projectHandle}",
                tokenProvider = server.tokenProvider
            )
            Pair(cacheToken.token, now + maxOf(cacheToken.expiresIn - CACHE_TOKEN_EXPIRY_MARGIN_S, 0) * 1_000)
        } catch (e: CacheFreeTierExhaustedException) {
            // Not a fallback case: the credential may still carry cache grants a node would honor.
            throw BuildCacheException(e.message ?: "The account's plan does not include the remote cache.", e)
        } catch (e: Exception) {
            logger.debug("Tuist: Using the original credential for cache requests: ${e.message}")
            Pair(null, now + CACHE_TOKEN_UNAVAILABLE_MS)
        }
    }

    private fun resolveCacheEndpoint(accountHandle: String): Pair<String, Long?> {
        val endpoint = CacheEndpointResolver.resolve(
            serverURL = server.resolvedServerUrl,
            accountHandle = accountHandle,
            tokenProvider = server.tokenProvider,
            envProvider = server.tokenProvider.envProvider,
            httpClients = httpClients,
            getCacheEndpointsService = getCacheEndpointsService
        )
        val expiresAtMs = System.currentTimeMillis() + CACHE_ENDPOINT_TTL_MS
        return Pair(endpoint, expiresAtMs)
    }

    companion object {
        private const val CACHE_ENDPOINT_TTL_MS = 60 * 60 * 1000L // 1 hour
        private const val CACHE_TOKEN_EXPIRY_MARGIN_S = 60L
        private const val CACHE_TOKEN_UNAVAILABLE_MS = 60 * 1000L
        private val logger = LoggerFactory.getLogger(DefaultConfigurationProvider::class.java)
    }
}

/**
 * Custom BuildCacheService that handles authentication and automatic token refresh.
 *
 * When a 401 Unauthorized response is received, this service automatically
 * refreshes the configuration and retries the request. Transient failures are retried with
 * [TuistRetry]; once its attempts run out the failure is a [BuildCacheException], so Gradle
 * disables the remote cache for the rest of the build.
 */
class TuistBuildCacheService(
    private val httpClient: TuistHttpClient,
    private val isPushEnabled: Boolean
) : BuildCacheService {

    /**
     * Set once the server refuses a store with 403: the credential may read this project's
     * cache but not write to it (a read-only token, a viewer, or an account that keeps writes
     * to tokens). Later stores are skipped rather than thrown, because a [BuildCacheException]
     * makes Gradle disable the remote cache for the rest of the build, loads included.
     */
    private val pushRefused = AtomicBoolean(false)

    /**
     * Entries of this size or larger are not sent: the smallest entry the server refused with
     * 413 in this build. The limit is the server's alone, so the plugin learns it rather than
     * knowing it.
     */
    private val tooLargeBytes = AtomicLong(Long.MAX_VALUE)

    override fun load(key: BuildCacheKey, reader: BuildCacheEntryReader): Boolean {
        return httpClient.execute { config ->
            val url = buildCacheUrl(config, key.hashCode)
            val cacheKey = key.hashCode

            // The body is read once, outside the retries: the reader may already hold part of it.
            val (connection, responseCode) = httpClient.retrying("Remote cache load of $cacheKey", replaySafe = true) {
                val connection = try {
                    httpClient.openConnection(url, config).also { it.requestMethod = "GET" }
                } catch (e: Throwable) {
                    throw cacheFailure("load", cacheKey, url, "Failed to open connection", cause = e)
                }

                val responseCode = try {
                    connection.responseCode
                } catch (e: Throwable) {
                    throw cacheFailure("load", cacheKey, url, "Failed to read HTTP response status", cause = e)
                }

                if (responseCode in TuistRetry.RETRYABLE_STATUSES) {
                    throw TuistRetry.statusFailure(connection, responseCode) {
                        unexpectedStatus("load", cacheKey, url, connection, responseCode)
                    }
                }
                connection to responseCode
            }

            when (responseCode) {
                HttpURLConnection.HTTP_OK -> {
                    val expectedChecksum = parseChecksum(connection.getHeaderField(CHECKSUM_HEADER))
                    try {
                        connection.inputStream.use { input ->
                            reader.readFrom(expectedChecksum?.let { ChecksumVerifyingInputStream(input, it) } ?: input)
                        }
                        true
                    } catch (e: Throwable) {
                        val checksumMismatch = causalChain(e).filterIsInstance<ChecksumMismatchException>().firstOrNull()
                        if (checksumMismatch != null || looksLikeInvalidCompressedCacheEntry(e)) {
                            logCorruptCacheEntry(url, cacheKey, connection, checksumMismatch ?: e)
                            false
                        } else {
                            throw cacheFailure(
                                "load", cacheKey, url,
                                "Failed to read cache entry body (Content-Length=${connection.contentLengthLong})",
                                cause = e,
                                status = responseCode
                            )
                        }
                    }
                }
                HttpURLConnection.HTTP_NOT_FOUND -> false
                HttpURLConnection.HTTP_UNAUTHORIZED -> throw TokenExpiredException()
                else -> throw unexpectedStatus("load", cacheKey, url, connection, responseCode)
            }
        }
    }

    override fun store(key: BuildCacheKey, writer: BuildCacheEntryWriter) {
        if (!isPushEnabled || pushRefused.get()) return

        val size = runCatching { writer.size }.getOrNull()
        if (size != null && size >= tooLargeBytes.get()) {
            logger.warn(
                "Tuist: Not storing {} in the remote cache: the entry is {} bytes, and the cache refused one that large in this build.",
                key.hashCode,
                size
            )
            return
        }

        val checksumRefusal = storeOnce(key.hashCode, writer, size) ?: return
        logger.warn("Tuist: Retrying store because the server refused the cache entry body: {}", checksumRefusal.message)
        storeOnce(key.hashCode, writer, size)?.let { throw it }
    }

    /**
     * Returns the failure instead of throwing it when the server refuses the body's checksum (422).
     */
    private fun storeOnce(cacheKey: String, writer: BuildCacheEntryWriter, size: Long?): BuildCacheException? {
        val checksum = lazy { sha256Hex(writer) }

        return httpClient.execute { config ->
            val url = buildCacheUrl(config, cacheKey)

            val expectedChecksum = try {
                checksum.value
            } catch (e: Throwable) {
                throw cacheFailure("store", cacheKey, url, "Failed to compute cache entry checksum", cause = e)
            }

            // Entries are content-addressed, so the same PUT can be sent again.
            val response = httpClient.retrying("Remote cache store of $cacheKey", replaySafe = true) {
                val request = Request.Builder()
                    .url(url.toString())
                    .header(CHECKSUM_HEADER, expectedChecksum)
                    .apply { if (config.token.isNotEmpty()) header("Authorization", "Bearer ${config.token}") }
                    .put(EntryRequestBody(writer, size))
                    .build()
                val response = try {
                    httpClient.cacheClient(config).newCall(request).execute()
                } catch (e: Throwable) {
                    throw cacheFailure("store", cacheKey, url, "Failed to send cache entry (size=$size)", cause = e)
                }

                if (response.code in TuistRetry.RETRYABLE_STATUSES) {
                    val failure = TuistRetry.statusFailure(response.code, response.header("Retry-After")) {
                        unexpectedStatus("store", cacheKey, url, response.code, errorBodySnippet(response))
                    }
                    response.close()
                    throw failure
                }
                response
            }

            response.use {
                when (response.code) {
                    HttpURLConnection.HTTP_OK, HttpURLConnection.HTTP_CREATED, HttpURLConnection.HTTP_NO_CONTENT -> null
                    HttpURLConnection.HTTP_UNAUTHORIZED -> throw TokenExpiredException()
                    HttpURLConnection.HTTP_FORBIDDEN -> {
                        if (pushRefused.compareAndSet(false, true)) {
                            logger.warn(
                                "Tuist: The remote cache refused to store {} (HTTP 403{}). The credentials in use " +
                                    "can read this project's cache but not write to it, so build outputs will not be " +
                                    "pushed for the rest of this build. Set push = false to stop trying.",
                                cacheKey,
                                errorBodySnippet(response)?.let { ": $it" } ?: ""
                            )
                        }
                        null
                    }
                    HTTP_PAYLOAD_TOO_LARGE -> {
                        if (size != null) tooLargeBytes.accumulateAndGet(size, ::minOf)
                        logger.warn(
                            "Tuist: The remote cache refused to store {} because the entry is too large ({} bytes{}). " +
                                "The task will run instead of loading from the remote cache.",
                            cacheKey,
                            size ?: "unknown",
                            errorBodySnippet(response)?.let { ": $it" } ?: ""
                        )
                        null
                    }
                    else -> {
                        val failure = unexpectedStatus("store", cacheKey, url, response.code, errorBodySnippet(response))
                        if (response.code == HTTP_UNPROCESSABLE_ENTITY) failure else throw failure
                    }
                }
            }
        }
    }

    private fun unexpectedStatus(
        operation: String,
        cacheKey: String,
        url: URI,
        connection: HttpURLConnection,
        responseCode: Int
    ): BuildCacheException = unexpectedStatus(operation, cacheKey, url, responseCode, readErrorBodySnippet(connection))

    private fun unexpectedStatus(
        operation: String,
        cacheKey: String,
        url: URI,
        responseCode: Int,
        body: String?
    ): BuildCacheException = cacheFailure(
        operation, cacheKey, url,
        "Server returned unexpected HTTP status",
        status = responseCode,
        body = body
    )

    override fun close() {
        // No resources to clean up
    }

    internal fun buildCacheUrl(config: CacheConfiguration, cacheKey: String): URI {
        val baseUri = URI.create(config.url.trimEnd('/'))
        return URI(
            baseUri.scheme,
            baseUri.userInfo,
            baseUri.host,
            baseUri.port,
            "${baseUri.path}/api/cache/gradle/$cacheKey",
            "account_handle=${config.accountHandle}&project_handle=${config.projectHandle}",
            null
        )
    }

    companion object {
        internal const val CHECKSUM_HEADER = "tuist-checksum-sha256"
        private const val HTTP_UNPROCESSABLE_ENTITY = 422
        private const val HTTP_PAYLOAD_TOO_LARGE = 413
        private const val ERROR_BODY_MAX_BYTES = 1024
        private val checksumPattern = Regex("[0-9a-fA-F]{64}")
        private val logger = LoggerFactory.getLogger(TuistBuildCacheService::class.java)
        private val invalidCompressionMessageHints = listOf(
            "unexpected end of zlib input stream",
            "not in gzip format",
            "invalid stored block lengths",
            "invalid distance too far back",
            "invalid entry compressed size",
            "end of central directory",
            "invalid code lengths set",
            "invalid literal/lengths set",
            "corrupt gzip trailer"
        )

        internal fun cacheFailure(
            operation: String,
            cacheKey: String,
            url: URI,
            description: String,
            cause: Throwable? = null,
            status: Int? = null,
            body: String? = null
        ): BuildCacheException {
            val message = buildString {
                append("Tuist ").append(operation).append(" failed for cache key ").append(cacheKey)
                if (status != null) append(" (HTTP ").append(status).append(')')
                append(": ").append(description)
                if (cause != null) {
                    val causeMessage = cause.message?.takeIf(String::isNotBlank) ?: "(no message)"
                    append(" — ").append(cause.javaClass.name).append(": ").append(causeMessage)
                }
                if (!body.isNullOrBlank()) {
                    append(" — response body: ").append(body)
                }
                append(" [host=").append(url.host ?: "<unknown>")
                append(", path=").append(url.rawPath).append(']')
            }
            return if (cause != null) BuildCacheException(message, cause) else BuildCacheException(message)
        }

        private fun errorBodySnippet(response: Response): String? = try {
            val bytes = response.body?.source()?.let { source ->
                source.request(ERROR_BODY_MAX_BYTES.toLong())
                source.buffer.readByteArray(minOf(source.buffer.size, ERROR_BODY_MAX_BYTES.toLong()))
            }
            bytes?.let { String(it).trim().ifEmpty { null } }
        } catch (_: Throwable) {
            null
        }

        internal fun readErrorBodySnippet(connection: HttpURLConnection): String? {
            val stream: InputStream = try {
                connection.errorStream ?: return null
            } catch (_: Throwable) {
                return null
            }
            return try {
                stream.use { input ->
                    val bytes = input.readNBytes(ERROR_BODY_MAX_BYTES)
                    if (bytes.isEmpty()) null else String(bytes).trim().ifEmpty { null }
                }
            } catch (_: Throwable) {
                null
            }
        }

        internal fun looksLikeInvalidCompressedCacheEntry(error: Throwable): Boolean {
            return causalChain(error).any { candidate ->
                candidate is ZipException ||
                    candidate is EOFException ||
                    candidate.message
                        ?.lowercase()
                        ?.let { message -> invalidCompressionMessageHints.any(message::contains) }
                        ?: false
            }
        }

        private fun logCorruptCacheEntry(
            url: URI,
            cacheKey: String,
            connection: HttpURLConnection,
            error: Throwable
        ) {
            val rootCause = causalChain(error).last()
            logger.warn(
                "Tuist: Treating remote cache entry {} as a miss because it appears invalid while reading from {} " +
                    "(Content-Length={}, ETag={}, Last-Modified={}): {}: {}",
                cacheKey,
                "${url.host ?: "<unknown>"}${url.rawPath ?: ""}",
                connection.contentLengthLong,
                connection.getHeaderField("ETag") ?: "<none>",
                connection.getHeaderField("Last-Modified") ?: "<none>",
                rootCause.javaClass.name,
                rootCause.message ?: "(no message)"
            )
        }

        private fun causalChain(error: Throwable): Sequence<Throwable> =
            generateSequence(error) { current -> current.cause }

        // The checksum header goes before the body, so the entry is hashed in its own pass rather
        // than held in memory. Gradle's writer copies from a packed file, so it can be written
        // more than once.
        private fun sha256Hex(writer: BuildCacheEntryWriter): String {
            val digest = MessageDigest.getInstance("SHA-256")
            DigestOutputStream(OutputStream.nullOutputStream(), digest).use { writer.writeTo(it) }
            return HexFormat.of().formatHex(digest.digest())
        }

        private fun parseChecksum(value: String?): String? =
            value?.trim()?.takeIf(checksumPattern::matches)?.lowercase()
    }
}

/** Streams a cache entry as a request body, so it is never held in memory. */
private class EntryRequestBody(private val writer: BuildCacheEntryWriter, private val size: Long?) : RequestBody() {
    override fun contentType() = OCTET_STREAM

    override fun contentLength(): Long = size ?: -1

    override fun writeTo(sink: BufferedSink) = writer.writeTo(sink.outputStream())

    companion object {
        private val OCTET_STREAM = "application/octet-stream".toMediaType()
    }
}

internal class ChecksumMismatchException(expected: String, actual: String) :
    IOException("Body does not match ${TuistBuildCacheService.CHECKSUM_HEADER}: declared $expected, received $actual")

/**
 * Hashes every byte read from [input]. The declared checksum covers the whole object, so it is
 * compared when [input] reports end of stream, which also catches a body that ends early.
 */
internal class ChecksumVerifyingInputStream(
    input: InputStream,
    private val expectedChecksum: String
) : FilterInputStream(input) {
    private val digest = MessageDigest.getInstance("SHA-256")
    private var actualChecksum: String? = null

    override fun read(): Int {
        val byte = super.read()
        if (byte == -1) verify() else digest.update(byte.toByte())
        return byte
    }

    override fun read(b: ByteArray, off: Int, len: Int): Int {
        val count = super.read(b, off, len)
        if (count == -1) verify() else digest.update(b, off, count)
        return count
    }

    override fun skip(n: Long): Long {
        if (n <= 0) return 0
        val count = read(ByteArray(minOf(n, 8192L).toInt()))
        return if (count == -1) 0 else count.toLong()
    }

    override fun markSupported(): Boolean = false

    private fun verify() {
        val actual = actualChecksum ?: HexFormat.of().formatHex(digest.digest()).also { actualChecksum = it }
        if (actual != expectedChecksum) throw ChecksumMismatchException(expectedChecksum, actual)
    }
}

/**
 * Data class representing the cache configuration.
 */
data class CacheConfiguration(
    val url: String,
    val token: String,
    @com.google.gson.annotations.SerializedName("account_handle")
    val accountHandle: String,
    @com.google.gson.annotations.SerializedName("project_handle")
    val projectHandle: String
)
