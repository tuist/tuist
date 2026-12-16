package dev.tuist.gradle

import com.google.gson.Gson
import com.google.gson.stream.JsonReader
import com.google.gson.stream.JsonToken
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import org.gradle.api.artifacts.component.ComponentIdentifier
import org.gradle.api.artifacts.component.ModuleComponentIdentifier
import org.gradle.api.artifacts.result.ResolvedComponentResult
import org.gradle.api.artifacts.result.ResolvedDependencyResult
import org.gradle.api.internal.artifacts.configurations.ResolveConfigurationDependenciesBuildOperationType
import org.gradle.api.logging.Logging
import java.net.URI
import java.util.concurrent.TimeUnit

/** A partial snapshot of graphs Gradle actually resolved, never the declarations or artifact files. */
internal class ResolvedDependencies {
    private val gson = Gson()
    private val rows = linkedSetOf<String>()
    private var bytes = PREFIX.length + SUFFIX.length

    fun record(details: Any?, result: Any?) {
        if (details !is ResolveConfigurationDependenciesBuildOperationType.Details || details.isScriptConfiguration ||
            result !is ResolveConfigurationDependenciesBuildOperationType.Result || rows.size >= MAX_ROWS) return

        val publicIds = repositoryMetadata {
            details.repositories.orEmpty().groupBy { it.id }.filterValues { matches ->
                val repo = matches.singleOrNull() ?: return@filterValues false
                repo.type == "MAVEN" && isPublicMavenRepository(repo.properties)
            }.keys
        }.orEmpty()
        val queue = ArrayDeque<ResolvedComponentResult>()
        val visited = mutableSetOf<ComponentIdentifier>()
        queue.add(result.rootComponent)
        while (queue.isNotEmpty()) {
            for (edge in queue.removeFirst().dependencies) {
                if (edge !is ResolvedDependencyResult) continue
                val component = edge.selected
                val id = component.id
                if (!visited.add(id)) continue
                if (id is ModuleComponentIdentifier) {
                    val isPublic = publicIds.isNotEmpty() && repositoryMetadata { result.getRepositoryId(component) } in publicIds
                    add(id.group, id.module, id.version, isPublic)
                }
                if (rows.size >= MAX_ROWS || visited.size >= MAX_ROWS) return
                queue.add(component)
            }
        }
    }

    // Keep the module in the snapshot when Gradle cannot provide internal repository details.
    private inline fun <T> repositoryMetadata(read: () -> T): T? = try {
        read()
    } catch (_: LinkageError) {
        null
    } catch (_: Exception) {
        null
    }

    internal fun isPublicMavenRepository(properties: Map<String, *>): Boolean {
        // A separate artifact repository can supply different bytes for the same coordinates.
        val artifacts = properties["ARTIFACT_URLS"] as? Collection<*> ?: return false
        val url = properties["URL"] as? URI ?: return false
        return artifacts.isEmpty() && properties["AUTHENTICATED"] == false &&
            url.toString().removeSuffix("/") in PUBLIC_MAVEN_URLS
    }

    internal fun add(group: String, module: String, version: String, isPublic: Boolean = false) {
        if (rows.size >= MAX_ROWS || !valid(group) || !valid(module) || !valid(version)) return
        val name = "$group:$module"
        if (name.toByteArray().size > 512) return
        val namespace = if (isPublic) "maven.public" else "maven"
        val row = gson.toJson(mapOf("namespace" to namespace, "name" to name, "version" to version))
        val size = row.toByteArray().size + if (rows.isEmpty()) 0 else 1
        if (bytes + size <= 1024 * 1024 && rows.add(row)) bytes += size
    }

    private fun valid(value: String) = value.length in 1..512 && value.toByteArray().size <= 512 &&
        value.all { it.isLetterOrDigit() || it in "._+-" }

    fun publish(clients: TuistHttpClients, config: CacheConfiguration, buildId: String?) {
        if (config.token.isBlank() || rows.isEmpty() || buildId.isNullOrBlank()) return
        try {
            val client = clients.okHttp.newBuilder()
                .callTimeout(5, TimeUnit.SECONDS)
                .followRedirects(false)
                .retryOnConnectionFailure(false)
                // OkHttp otherwise replays a 503 with Retry-After: 0 even with connection retries off.
                .addNetworkInterceptor { chain ->
                    val response = chain.proceed(chain.request())
                    if (response.code == 503) response.newBuilder().removeHeader("Retry-After").build() else response
                }
                .build()
            val base = config.url.toHttpUrl().newBuilder("/api/projects/")!!
                .addPathSegment(config.accountHandle).addPathSegment(config.projectHandle)
                .addPathSegment("dependencies").build()
            val request = Request.Builder().header("Authorization", "Bearer ${config.token}")
                .header("Accept", "application/json")
            val probe = request.url(base.newBuilder().addPathSegment("capabilities").build()).build()
            client.newCall(probe).execute().use { response ->
                if (response.code != 200) return
                val body = response.peekBody(4097).bytes()
                if (body.size > 4096 || !supportsInventory(body)) return
            }
            val url = base.newBuilder().addPathSegment("gradle").addPathSegment(buildId).build()
            val json = rows.joinToString(",", PREFIX, SUFFIX)
            val put = request.url(url).put(json.toRequestBody("application/json".toMediaType())).build()
            client.newCall(put).execute().close()
        } catch (_: Exception) {
            Logging.getLogger(javaClass).debug("Tuist: Could not publish resolved dependencies")
        }
    }

    private fun supportsInventory(body: ByteArray): Boolean {
        val reader = JsonReader(body.inputStream().reader())
        reader.beginObject()
        var supported = false
        while (reader.hasNext()) {
            if (reader.nextName() == "version") {
                if (supported || reader.peek() != JsonToken.NUMBER || reader.nextString() != "1") return false
                supported = true
            } else reader.skipValue()
        }
        reader.endObject()
        return supported && reader.peek() == JsonToken.END_DOCUMENT
    }

    private companion object {
        val PUBLIC_MAVEN_URLS = setOf(
            "https://repo.maven.apache.org/maven2",
            "https://repo1.maven.org/maven2",
            "https://maven.google.com",
            "https://dl.google.com/dl/android/maven2"
        )
        const val MAX_ROWS = 5000
        const val PREFIX = """{"version":1,"scope":"resolved-configurations","dependencies":["""
        const val SUFFIX = "]}"
    }
}
