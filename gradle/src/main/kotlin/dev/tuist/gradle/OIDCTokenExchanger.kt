package dev.tuist.gradle

import com.google.gson.Gson
import com.google.gson.JsonParser
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.FormBody
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import okhttp3.Response
import java.io.File
import java.io.IOException
import java.io.InterruptedIOException
import java.net.URI
import java.util.Locale
import java.util.concurrent.TimeUnit

/** The CI provider or the server refused the workload identity; retrying the same request will not help. */
/** @property transient whether trying again later can succeed, as after a CI provider outage. */
class OIDCAuthenticationException(message: String, val transient: Boolean = false) : RuntimeException(message)

/**
 * Exchanges a CI workload identity (GitHub Actions, CircleCI, Bitrise, a Devin session Tuist runs, or one
 * supplied through `TUIST_OIDC_TOKEN`) for a short-lived Tuist access token, as the CLI's `CIOIDCAuthenticator` and
 * `tuist_ex` do. [hasWorkloadIdentity] reads the environment only, without requests or processes.
 */
class OIDCTokenExchanger(
    private val httpClients: TuistHttpClients = TuistHttpClients(),
    private val envProvider: (String) -> String? = { System.getenv(it) }
) {
    /** Whether [exchange] has an identity token to exchange, read from the environment alone. */
    fun hasWorkloadIdentity(): Boolean {
        if (envProvider(TUIST_OIDC_TOKEN) != null) return true
        if (truthy("GITHUB_ACTIONS")) {
            return envProvider(GITHUB_REQUEST_URL) != null && envProvider(GITHUB_REQUEST_TOKEN) != null
        }
        if (truthy("CIRCLECI")) return circleCIToken() != null
        if (truthy("BITRISE_IO")) return bitriseToken() != null
        return devinStateDirectory() != null
    }

    // A missing identity or a refusal by the Tuist server does not change within a build, so later
    // requests fail with it instead of asking the CI provider and the server again.
    @Volatile
    private var refusal: OIDCAuthenticationException? = null

    /** The exchanged access token and when to stop using it, in epoch milliseconds. */
    fun exchange(serverURL: URI, deadlineNanos: Long? = null): Pair<String, Long?> {
        refusal?.let { throw it }
        val identityToken = try {
            identityToken(deadlineNanos)
        } catch (e: OIDCAuthenticationException) {
            throw e.also { if (!e.transient) refusal = it }
        }
        val body = buildMap {
            put("token", identityToken)
            envProvider(TUIST_OIDC_ACCOUNT)?.trim()?.takeIf { it.isNotEmpty() }?.let { put("account_handle", it) }
        }
        val request = Request.Builder()
            .url(serverURL.resolve("/api/auth/oidc/token").toString())
            .header("Accept", "application/json")
            .post(Gson().toJson(body).toRequestBody(JSON))
            .build()
        // Exchanging twice only mints a second short-lived token, so the request is replay-safe.
        return execute(tuistClient, request, "Exchanging the OIDC token", deadlineNanos) { response ->
            val responseBody = response.body?.string().orEmpty()
            if (response.code != 200) {
                val message = runCatching {
                    JsonParser.parseString(responseBody).asJsonObject["message"]?.asString
                }.getOrNull() ?: "Unexpected response"
                if (response.code in 400..499 && response.code != 429) {
                    throw OIDCAuthenticationException("OpenID Connect authentication failed (HTTP ${response.code}): $message")
                        .also { refusal = it }
                }
                throw TuistRetry.statusFailure(response.code, response.header("Retry-After")) {
                    IOException("The Tuist server could not exchange the OIDC token (HTTP ${response.code}). It might be temporarily unavailable; try again.")
                }
            }
            val json = JsonParser.parseString(responseBody).asJsonObject
            val accessToken = json["access_token"]?.takeIf { it.isJsonPrimitive }?.asString
                ?.takeIf { it.isNotBlank() }
                ?: throw OIDCAuthenticationException("OpenID Connect authentication returned no access token.")
            val expiresInSeconds = json["expires_in"]?.takeIf { it.isJsonPrimitive }?.asLong
            val nowMs = System.currentTimeMillis()
            val expiresAtMs = JwtParser.getExpirationMs(accessToken)
                ?: expiresInSeconds?.let { nowMs + TimeUnit.SECONDS.toMillis(it) }
            // At most half the token's lifetime, so a token living a minute or less is still reused.
            Pair(accessToken, expiresAtMs?.let { it - minOf(EXPIRY_MARGIN_MS, (it - nowMs).coerceAtLeast(0) / 2) })
        }
    }

    private fun identityToken(deadlineNanos: Long?): String {
        envProvider(TUIST_OIDC_TOKEN)?.let { supplied ->
            return supplied.trim().ifEmpty {
                throw OIDCAuthenticationException(
                    "TUIST_OIDC_TOKEN is empty. Fetch an OIDC token with audience 'tuist' from your workload identity provider."
                )
            }
        }
        if (truthy("GITHUB_ACTIONS")) return gitHubActionsToken(deadlineNanos)
        if (truthy("CIRCLECI")) {
            return circleCIToken()?.ifEmpty { null } ?: throw OIDCAuthenticationException(
                "CircleCI OIDC token not found. Ensure OIDC is enabled for your CircleCI project in the project settings."
            )
        }
        if (truthy("BITRISE_IO")) {
            return bitriseToken()?.ifEmpty { null } ?: throw OIDCAuthenticationException(
                "Bitrise OIDC token not found. Ensure you have added the 'Get OIDC Identity Token' step before this step in your workflow."
            )
        }
        devinStateDirectory()?.let { return devinToken(it, deadlineNanos) }
        throw OIDCAuthenticationException(
            "OIDC authentication is not supported in this environment. Use GitHub Actions, CircleCI, Bitrise, or supply a workload identity token through TUIST_OIDC_TOKEN."
        )
    }

    // A Devin session Tuist runs on an outpost: Devin keeps the session's identity token in its state
    // directory, and exchanges it for one with the audience `tuist` (what `devin-oidc token` does).
    private fun devinStateDirectory(): String? {
        if (envProvider(DEVIN_OUTPOST_SESSION_ID).isNullOrEmpty()) return null
        return envProvider(DEVIN_REMOTE_STATE_DIR)?.ifEmpty { null } ?: envProvider(DEVIN_DIR)?.ifEmpty { null }
    }

    private fun devinToken(stateDirectory: String, deadlineNanos: Long?): String {
        val sessionToken = runCatching { File(stateDirectory, "oidc_token").readText().trim() }.getOrNull()
            ?.takeIf { it.isNotEmpty() }
            ?: throw OIDCAuthenticationException("The Devin session's OIDC token is missing from $stateDirectory.")
        val exchangeURL = envProvider(DEVIN_OIDC_EXCHANGE_URL)?.ifEmpty { null } ?: DEVIN_EXCHANGE_URL
        val request = Request.Builder()
            .url(exchangeURL.toHttpUrlOrNull() ?: throw OIDCAuthenticationException("$DEVIN_OIDC_EXCHANGE_URL is not a valid URL."))
            .header("Accept", "application/json")
            .post(
                FormBody.Builder()
                    .add("grant_type", "urn:ietf:params:oauth:grant-type:token-exchange")
                    .add("subject_token", sessionToken)
                    .add("subject_token_type", "urn:ietf:params:oauth:token-type:jwt")
                    .add("audience", "tuist")
                    .add("subject_keys", "org_id")
                    .build()
            )
            .build()
        return execute(providerClient, request, "Exchanging the Devin session's OIDC token", deadlineNanos) { response ->
            val body = response.body?.string().orEmpty()
            if (response.code != 200) {
                val failure = OIDCAuthenticationException(
                    "Devin returned status code ${response.code} while exchanging the session's OIDC token.",
                    transient = response.code == 429 || response.code >= 500
                )
                if (failure.transient) {
                    throw RetryableStatusException(response.code, TuistRetry.parseRetryAfterMs(response.header("Retry-After")), failure)
                }
                throw failure
            }
            runCatching { JsonParser.parseString(body).asJsonObject["access_token"]?.asString }.getOrNull()
                ?.takeIf { it.isNotEmpty() }
                ?: throw OIDCAuthenticationException("Devin returned no OIDC token.")
        }
    }

    private fun gitHubActionsToken(deadlineNanos: Long?): String {
        val requestURL = envProvider(GITHUB_REQUEST_URL)
        val requestToken = envProvider(GITHUB_REQUEST_TOKEN)
        if (requestURL.isNullOrEmpty() || requestToken.isNullOrEmpty()) {
            throw OIDCAuthenticationException(
                "GitHub Actions OIDC token request variables not set. Ensure your workflow has 'permissions: id-token: write' set."
            )
        }
        val url = requestURL.toHttpUrlOrNull()?.newBuilder()?.setQueryParameter("audience", "tuist")?.build()
            ?: throw OIDCAuthenticationException("ACTIONS_ID_TOKEN_REQUEST_URL is not a valid URL.")
        val request = Request.Builder()
            .url(url)
            .header("Authorization", "Bearer $requestToken")
            .header("Accept", "application/json")
            .build()
        return execute(providerClient, request, "Requesting the GitHub Actions OIDC token", deadlineNanos) { response ->
            val body = response.body?.string().orEmpty()
            if (response.code != 200) {
                val failure = OIDCAuthenticationException(
                    "GitHub Actions returned status code ${response.code} while issuing an OIDC token. " +
                        "This usually indicates an upstream GitHub Actions OIDC outage or a transient runner networking issue.",
                    transient = true
                )
                // GitHub's token service is not Tuist's: it also answers a throttled or failing request with 429 or 500.
                if (response.code == 429 || response.code >= 500) {
                    throw RetryableStatusException(response.code, TuistRetry.parseRetryAfterMs(response.header("Retry-After")), failure)
                }
                throw failure
            }
            runCatching { JsonParser.parseString(body).asJsonObject["value"]?.asString }.getOrNull()
                ?.takeIf { it.isNotEmpty() }
                ?: throw OIDCAuthenticationException("GitHub Actions returned no OIDC token.")
        }
    }

    private fun <T> execute(
        client: OkHttpClient,
        request: Request,
        description: String,
        deadlineNanos: Long?,
        handle: (Response) -> T
    ): T = TuistRetry.run(description, replaySafe = true, httpClients.retryPolicy, deadlineNanos) {
        val call = client.newCall(request)
        if (deadlineNanos != null) {
            val remainingNanos = deadlineNanos - System.nanoTime()
            if (remainingNanos <= 0) throw InterruptedIOException("Timed out exchanging the OIDC token")
            call.timeout().timeout(remainingNanos, TimeUnit.NANOSECONDS)
        }
        call.execute().use(handle)
    }

    private val tuistClient: OkHttpClient by lazy {
        httpClients.okHttp.newBuilder().followRedirects(false).followSslRedirects(false).build()
    }

    // The CI provider gets none of the headers the Tuist interceptors add.
    private val providerClient: OkHttpClient by lazy {
        httpClients.okHttp.newBuilder().apply { interceptors().clear() }
            .followRedirects(false).followSslRedirects(false).build()
    }

    private fun circleCIToken(): String? = providerToken("CIRCLE_OIDC_TOKEN_V2", "CIRCLE_OIDC_TOKEN")

    private fun bitriseToken(): String? = providerToken("BITRISE_OIDC_ID_TOKEN", "BITRISE_IDENTITY_TOKEN")

    // The first variable holding a token, trimmed. A variable that is set but empty still counts as a
    // supplied identity, which fails locally instead of sending an empty token to the server.
    private fun providerToken(vararg names: String): String? {
        val values = names.mapNotNull { envProvider(it)?.trim() }
        return values.firstOrNull { it.isNotEmpty() } ?: values.firstOrNull()
    }

    private fun truthy(name: String): Boolean {
        val value = envProvider(name) ?: return false
        return value.isNotEmpty() && value.lowercase(Locale.ROOT) !in setOf("0", "false")
    }

    private companion object {
        const val TUIST_OIDC_TOKEN = "TUIST_OIDC_TOKEN"
        const val TUIST_OIDC_ACCOUNT = "TUIST_OIDC_ACCOUNT"
        const val GITHUB_REQUEST_URL = "ACTIONS_ID_TOKEN_REQUEST_URL"
        const val GITHUB_REQUEST_TOKEN = "ACTIONS_ID_TOKEN_REQUEST_TOKEN"
        const val DEVIN_OUTPOST_SESSION_ID = "DEVIN_OUTPOST_SESSION_ID"
        const val DEVIN_REMOTE_STATE_DIR = "DEVIN_REMOTE_STATE_DIR"
        const val DEVIN_DIR = "DEVIN_DIR"
        const val DEVIN_OIDC_EXCHANGE_URL = "DEVIN_OIDC_EXCHANGE_URL"
        const val DEVIN_EXCHANGE_URL = "https://app.devin.ai/api/oidc/token"
        const val EXPIRY_MARGIN_MS = 60_000L
        val JSON = "application/json".toMediaType()
    }
}
