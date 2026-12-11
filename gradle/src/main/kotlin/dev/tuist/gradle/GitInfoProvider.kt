package dev.tuist.gradle

import org.gradle.api.provider.ValueSource
import org.gradle.api.provider.ValueSourceParameters
import org.gradle.process.ExecOperations
import java.io.ByteArrayOutputStream
import java.io.Serializable
import javax.inject.Inject

interface GitInfoProvider {
    fun branch(): String?
    fun commitSha(): String?
    fun ref(): String?
    fun remoteUrlOrigin(): String?
}

object EmptyGitInfoProvider : GitInfoProvider {
    override fun branch(): String? = null
    override fun commitSha(): String? = null
    override fun ref(): String? = null
    override fun remoteUrlOrigin(): String? = null
}

data class GitInfo(
    private val branch: String?,
    private val commitSha: String?,
    private val ref: String?,
    private val remoteUrlOrigin: String?
) : GitInfoProvider, Serializable {
    override fun branch(): String? = branch
    override fun commitSha(): String? = commitSha
    override fun ref(): String? = ref
    override fun remoteUrlOrigin(): String? = remoteUrlOrigin
}

abstract class GitInfoValueSource : ValueSource<GitInfo, ValueSourceParameters.None> {
    @get:Inject
    abstract val execOperations: ExecOperations

    override fun obtain(): GitInfo {
        val provider = ProcessGitInfoProvider(gitCommandRunner = ::runGitCommand)

        return GitInfo(
            branch = provider.branch(),
            commitSha = provider.commitSha(),
            ref = provider.ref(),
            remoteUrlOrigin = provider.remoteUrlOrigin()
        )
    }

    private fun runGitCommand(args: List<String>): String {
        val output = ByteArrayOutputStream()
        val result = execOperations.exec {
            commandLine(listOf("git") + args)
            standardOutput = output
            errorOutput = output
            isIgnoreExitValue = true
        }
        val value = output.toString(Charsets.UTF_8).lineSequence().firstOrNull()?.trim()

        if (result.exitValue != 0 || value.isNullOrBlank()) {
            throw RuntimeException("git ${args.first()} failed (exit code ${result.exitValue})")
        }

        return value
    }
}

class ProcessGitInfoProvider(
    private val environmentProvider: (String) -> String? = { System.getenv(it) },
    private val gitCommandRunner: (List<String>) -> String = ::runGitProcess
) : GitInfoProvider {

    override fun branch(): String? {
        // Set by the user on CI systems the plugin doesn't detect, where a checkout of a bare commit
        // leaves git without a branch to name. It wins, as it does in the CLI and tuist_ex.
        environmentProvider("TUIST_GIT_BRANCH")?.takeIf(String::isNotEmpty)?.let { return it }
        // A detached checkout, which git names `HEAD`, has no branch of its own.
        val gitBranch =
            runCatching { gitCommandRunner(listOf("rev-parse", "--abbrev-ref", "HEAD")) }
                .getOrNull()
                ?.takeIf(String::isNotBlank)
        if (gitBranch != null && gitBranch != "HEAD") {
            return gitBranch
        }
        return ciBranch()
    }

    /**
     * The checkout's HEAD, which is what a run measures. On a pull request's merge ref
     * (`refs/pull/N/merge`) that is the merge commit CI checked out, which the server keeps on the
     * pull request's ref, off the branch.
     */
    override fun commitSha(): String? =
        runCatching { gitCommandRunner(listOf("rev-parse", "HEAD")) }.getOrNull()?.takeIf(String::isNotBlank)

    override fun ref(): String? {
        val ciRef = ciRef()
        if (ciRef != null) return ciRef
        return runCatching { gitCommandRunner(listOf("describe", "--tags", "--always")) }.getOrNull()?.takeIf(String::isNotBlank)
    }

    /**
     * CI checkouts often authenticate through the remote itself (`https://user:token@host/repo.git`),
     * a credential that names nothing about the repository and must not leave the machine, so it is
     * dropped here, as `tuist_ex` does. scp-style and `ssh://` remotes are kept as they are.
     */
    override fun remoteUrlOrigin(): String? =
        runCatching { gitCommandRunner(listOf("config", "--get", "remote.origin.url")) }.getOrNull()
            ?.takeIf(String::isNotBlank)
            ?.replace(httpRemoteCredentials, "$1")

    private fun ciRef(): String? =
        refEnvironmentVariables
            .mapNotNull { environmentProvider(it) }
            .firstOrNull { it.isNotEmpty() }

    private fun ciBranch(): String? =
        branchEnvironmentVariables
            .mapNotNull { environmentProvider(it) }
            .firstOrNull { it.isNotEmpty() }

    companion object {
        // The userinfo of an http(s) or ftp(s) URL, also behind a remote helper (`https::https://…`):
        // everything up to the authority's last `@`.
        private val httpRemoteCredentials =
            Regex("^((?:[a-z][a-z0-9+.-]*::)?(?:https?|ftps?)://)[^/?#]*@", RegexOption.IGNORE_CASE)

        private val refEnvironmentVariables = listOf(
            // GitHub Actions
            "GITHUB_REF",
            // GitLab CI
            "CI_MERGE_REQUEST_REF_PATH",
        )

        private val branchEnvironmentVariables = listOf(
            // GitHub Actions
            "GITHUB_HEAD_REF",
            // GitLab CI
            "CI_COMMIT_REF_NAME",
            // Bitrise
            "BITRISE_GIT_BRANCH",
            // CircleCI
            "CIRCLE_BRANCH",
            // Buildkite
            "BUILDKITE_BRANCH",
            // Codemagic
            "CM_BRANCH",
            // AppCircle
            "AC_GIT_BRANCH",
            // Xcode Cloud
            "CI_BRANCH",
            // TeamCity
            "teamcity.build.branch",
            // Azure DevOps
            "BUILD_SOURCEBRANCHNAME",
        )
    }
}

private fun runGitProcess(args: List<String>): String {
    val process =
        ProcessBuilder(listOf("git") + args)
            .redirectError(ProcessBuilder.Redirect.DISCARD)
            .start()
    try {
        val output = process.inputStream.bufferedReader().use { it.readLine()?.trim().orEmpty() }
        val exitCode = process.waitFor()
        if (exitCode != 0) {
            throw RuntimeException("git ${args.first()} failed (exit code $exitCode)")
        }
        return output
    } catch (e: Exception) {
        process.destroyForcibly()
        throw e
    }
}
