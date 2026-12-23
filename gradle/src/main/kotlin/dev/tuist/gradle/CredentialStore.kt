package dev.tuist.gradle

import com.google.gson.Gson
import com.google.gson.annotations.SerializedName
import org.slf4j.LoggerFactory
import java.io.File
import java.net.URI
import java.nio.file.Files
import java.nio.file.LinkOption.NOFOLLOW_LINKS
import java.nio.file.NoSuchFileException
import java.nio.file.StandardCopyOption
import java.nio.file.attribute.BasicFileAttributes
import java.util.Locale

data class Credentials(
    @SerializedName(value = "accessToken", alternate = ["access_token"])
    val accessToken: String,
    @SerializedName(value = "refreshToken", alternate = ["refresh_token"])
    val refreshToken: String? = null,
    val rejected: Boolean? = null,
    // The origin the session was stored for; other origins of the host are refused it.
    val origin: String? = null
)

class CredentialStore(
    private val credentialsDir: File = defaultCredentialsDir()
) {
    private val logger = LoggerFactory.getLogger(CredentialStore::class.java)

    fun read(serverURL: URI): Credentials? = read(serverURL, rejectInvalid = false)

    internal fun readValidated(serverURL: URI): Credentials? = read(serverURL, rejectInvalid = true)

    private fun read(serverURL: URI, rejectInvalid: Boolean): Credentials? {
        val hostname = serverURL.host ?: return null
        val credFile = credentialFile(hostname)
        if (!exists(credFile)) return null
        return try {
            val credentials = Gson().fromJson(Files.readString(credFile.toPath()), Credentials::class.java)
            if (credentials != null && !belongs(credentials, serverURL)) return null
            if (rejectInvalid && (credentials?.accessToken.isNullOrBlank() || credentials?.rejected == true)) {
                throw IllegalArgumentException("Missing access token")
            }
            credentials
        } catch (e: Exception) {
            if (rejectInvalid) {
                throw IllegalStateException("Existing Tuist credentials in $credFile are invalid; re-authenticate with `tuist auth login` or explicitly remove them before publishing.", e)
            }
            logger.warn("Tuist: Credential file {} is corrupt and will be removed. Re-authenticate with `tuist auth login`. Error: {}", credFile, e.message)
            credFile.delete()
            null
        }
    }

    fun write(serverURL: URI, credentials: Credentials) {
        val hostname = serverURL.host ?: return
        val credFile = credentialFile(hostname)
        credentialsDir.mkdirs()
        val temporaryFile = Files.createTempFile(credentialsDir.toPath(), ".credentials-", ".json")
        try {
            Files.writeString(temporaryFile, Gson().toJson(credentials))
            Files.move(temporaryFile, credFile.toPath(), StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING)
        } finally {
            Files.deleteIfExists(temporaryFile)
        }
    }

    private fun credentialFile(hostname: String): File {
        val host = hostname.lowercase(Locale.ROOT).trimEnd('.')
        val normalized = File(credentialsDir, "$host.json")
        try {
            val directory = credentialsDir.toPath().toAbsolutePath()
            var ancestor = directory.root
            for (component in directory) {
                ancestor = ancestor.resolve(component)
                val attributes = try {
                    Files.readAttributes(ancestor, BasicFileAttributes::class.java, NOFOLLOW_LINKS)
                } catch (_: NoSuchFileException) {
                    return normalized
                }
                val target = if (attributes.isSymbolicLink) {
                    Files.readAttributes(ancestor, BasicFileAttributes::class.java)
                } else attributes
                check(target.isDirectory) { "Tuist credentials ancestor $ancestor is not a directory" }
            }
            if (exists(normalized)) return normalized
            return Files.newDirectoryStream(directory).use { files ->
                files.map { it.toFile() }.sortedBy { it.name }.firstOrNull {
                    it.name.endsWith(".json") && it.name.removeSuffix(".json").lowercase(Locale.ROOT).trimEnd('.') == host
                } ?: normalized
            }
        } catch (e: Exception) {
            throw IllegalStateException("Could not inspect existing Tuist credentials in $credentialsDir; fix directory access before publishing.", e)
        }
    }

    private fun exists(file: File): Boolean = try {
        Files.readAttributes(file.toPath(), BasicFileAttributes::class.java, NOFOLLOW_LINKS)
        true
    } catch (_: NoSuchFileException) {
        false
    } catch (e: Exception) {
        throw IllegalStateException("Could not inspect Tuist credentials in $file; fix directory access before publishing.", e)
    }

    internal fun refreshLockFile(serverURL: URI): File {
        val storageKey = serverURL.host?.let {
            File(credentialsDir, "${it.lowercase(Locale.ROOT).trimEnd('.')}.json")
                .toPath().toAbsolutePath().normalize().toString()
        }
            ?: serverURL.toString()
        // Match the Swift client's credential-refresh key and flock, including URL aliases sharing the same file.
        var hash = 14695981039346656037uL
        for (byte in storageKey.toByteArray(Charsets.UTF_8)) {
            hash = (hash xor byte.toUByte().toULong()) * 1099511628211uL
        }
        return File(XdgPaths.stateHome(), "tuist/cached_value_store/credential-refresh-${hash.toString(16)}.lock")
    }

    /**
     * Files are named by host, so a build's `http://` URL or another port of the host finds the same
     * file and must not receive its tokens. Files without an origin are still served: Tuist CLI 4.220
     * and earlier record none, so signing in again with them would not help.
     */
    private fun belongs(credentials: Credentials, serverURL: URI): Boolean =
        credentials.origin == null || credentials.origin == origin(serverURL)

    companion object {
        /** Scheme, host and port, in the form the CLI records in the file. */
        internal fun origin(serverURL: URI): String {
            val scheme = serverURL.scheme?.lowercase(Locale.ROOT)
            val port = serverURL.port.takeIf { it != -1 } ?: mapOf("http" to 80, "https" to 443)[scheme]
            val host = serverURL.host?.lowercase(Locale.ROOT)?.trimEnd('.')
            return "$scheme://$host" + (port?.let { ":$it" } ?: "")
        }

        fun defaultCredentialsDir(): File {
            val baseConfigDir = XdgPaths.configHome()
            return File(File(baseConfigDir, "tuist"), "credentials")
        }
    }
}
