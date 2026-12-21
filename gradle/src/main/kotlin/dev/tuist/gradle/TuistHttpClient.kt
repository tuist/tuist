package dev.tuist.gradle

import com.google.gson.Gson
import okhttp3.OkHttpClient
import java.io.OutputStreamWriter
import java.net.HttpURLConnection
import java.net.URI
import java.util.concurrent.TimeUnit
import java.util.zip.Deflater
import java.util.zip.DeflaterOutputStream

class TokenExpiredException : Exception("Tuist auth token expired; retrying with a refreshed token")
class ReportAuthenticationRequiredException : Exception("The Tuist server requires authentication for this report; check the self-hosted publishing policy.")

/**
 * Sends [body] as a report's JSON. A credential-free report goes as raw DEFLATE
 * (`Content-Encoding: deflate`): every server that accepts credential-free reports inflates it
 * (servers did from 1.336.0, before credential-free publishing existed), and repetitive report JSON
 * shrinks about tenfold, which keeps large reports within the server's read timeout over slow
 * networks. Authenticated reports stay uncompressed for servers older than that.
 */
internal fun HttpURLConnection.writeReport(body: Any, config: CacheConfiguration) {
    setRequestProperty("Content-Type", "application/json")
    if (config.token.isNotEmpty()) {
        OutputStreamWriter(outputStream, Charsets.UTF_8).use { Gson().toJson(body, it) }
        return
    }
    setRequestProperty("Content-Encoding", "deflate")
    val deflater = Deflater(Deflater.DEFAULT_COMPRESSION, true)
    try {
        OutputStreamWriter(DeflaterOutputStream(outputStream, deflater, 64 * 1024), Charsets.UTF_8).use { Gson().toJson(body, it) }
    } finally {
        deflater.end()
    }
}

/**
 * High-level HTTP wrapper used by the cache and insights code paths: it owns
 * the configuration / token lifecycle and transparently retries once on 401.
 *
 * All actual transport is delegated to [TuistHttpClients], so the proxy and
 * any other cross-cutting HTTP concern only need to be configured in one place.
 */
class TuistHttpClient(
    private val configurationProvider: ConfigurationProvider,
    private val httpClients: TuistHttpClients = TuistHttpClients(),
    private val connectTimeoutMs: Int = 30_000,
    private val readTimeoutMs: Int = 60_000,
    private val retryPolicy: RetryPolicy = httpClients.retryPolicy
) {
    @Volatile
    private var cachedConfig: CacheConfiguration? = null

    private val configLock = Any()

    fun openConnection(url: URI, config: CacheConfiguration): HttpURLConnection {
        val connection = httpClients.openConnection(url, connectTimeoutMs, readTimeoutMs)
        if (config.token.isEmpty()) connection.instanceFollowRedirects = false
        if (config.token.isNotEmpty()) connection.setRequestProperty("Authorization", "Bearer ${config.token}")
        return connection
    }

    /**
     * A connection to a short-lived upload URL the server gave, which carries its own authorization:
     * no credential, and the read timeout of a large upload.
     */
    internal fun openUploadConnection(url: URI): HttpURLConnection =
        httpClients.openConnection(url, connectTimeoutMs, readTimeoutMs = 120_000)

    private val authenticatedCacheClient by lazy { cacheClient(followRedirects = true) }
    private val anonymousCacheClient by lazy { cacheClient(followRedirects = false) }

    /**
     * The client for cache uploads. Unlike [HttpURLConnection], OkHttp streams the body instead of
     * buffering it in the heap, and reads a response the server sends before the body is complete:
     * a cache answers an entry over its size limit from the Content-Length and closes the connection
     * without reading the body. [TuistRetry] owns retries, so OkHttp's own are off.
     */
    internal fun cacheClient(config: CacheConfiguration): OkHttpClient =
        if (config.token.isEmpty()) anonymousCacheClient else authenticatedCacheClient

    private fun cacheClient(followRedirects: Boolean): OkHttpClient =
        httpClients.okHttp.newBuilder()
            .connectTimeout(connectTimeoutMs.toLong(), TimeUnit.MILLISECONDS)
            .readTimeout(readTimeoutMs.toLong(), TimeUnit.MILLISECONDS)
            .writeTimeout(readTimeoutMs.toLong(), TimeUnit.MILLISECONDS)
            .followRedirects(followRedirects)
            .retryOnConnectionFailure(false)
            .build()

    /** Runs one request with [TuistRetry]; see there for what [replaySafe] allows. */
    internal fun <T> retrying(description: String, replaySafe: Boolean, attempt: () -> T): T =
        TuistRetry.run(description, replaySafe, retryPolicy, attempt = attempt)

    fun <T> execute(operation: (CacheConfiguration) -> T): T {
        val config = getOrFetchConfig()

        return try {
            operation(config)
        } catch (e: TokenExpiredException) {
            if (config.token.isEmpty()) throw ReportAuthenticationRequiredException()
            val refreshedConfig = synchronized(configLock) {
                val currentConfig = cachedConfig
                if (currentConfig != null && currentConfig !== config) {
                    currentConfig
                } else {
                    val newConfig = configurationProvider.getConfiguration(forceRefresh = true)
                    if (newConfig.token.isBlank()) throw e
                    cachedConfig = newConfig
                    newConfig
                }
            }
            if (refreshedConfig.token.isBlank()) throw e
            operation(refreshedConfig)
        }
    }

    private fun getOrFetchConfig(): CacheConfiguration {
        cachedConfig?.let { return it }

        synchronized(configLock) {
            cachedConfig?.let { return it }
            val newConfig = configurationProvider.getConfiguration()
            cachedConfig = newConfig
            return newConfig
        }
    }
}
