package dev.tuist.gradle

import org.junit.jupiter.api.Test
import kotlin.test.assertEquals

class GitInfoProviderTest {

    @Test
    fun `branch prefers CI environment variable over HEAD`() {
        val provider = ProcessGitInfoProvider(
            environmentProvider = { key ->
                when (key) {
                    "GITHUB_HEAD_REF" -> "feature/my-pr-branch"
                    else -> null
                }
            },
            gitCommandRunner = { "HEAD" }
        )

        assertEquals("feature/my-pr-branch", provider.branch())
    }

    @Test
    fun `branch prefers TUIST_GIT_BRANCH over git and CI environment variables`() {
        val provider = ProcessGitInfoProvider(
            environmentProvider = { key ->
                when (key) {
                    "TUIST_GIT_BRANCH" -> "main"
                    "CI_COMMIT_REF_NAME" -> "gitlab-branch"
                    else -> null
                }
            },
            gitCommandRunner = { "feature/checked-out" }
        )

        assertEquals("main", provider.branch())
    }

    @Test
    fun `branch returns git command result when not HEAD`() {
        val provider = ProcessGitInfoProvider(
            environmentProvider = { null },
            gitCommandRunner = { "main" }
        )

        assertEquals("main", provider.branch())
    }

    @Test
    fun `branch returns git command result when no CI env vars set and on a real branch`() {
        val provider = ProcessGitInfoProvider(
            environmentProvider = { null },
            gitCommandRunner = { "feature/local-work" }
        )

        assertEquals("feature/local-work", provider.branch())
    }

    @Test
    fun `branch falls back to CI_COMMIT_REF_NAME for GitLab`() {
        val provider = ProcessGitInfoProvider(
            environmentProvider = { key ->
                when (key) {
                    "CI_COMMIT_REF_NAME" -> "gitlab-branch"
                    else -> null
                }
            },
            gitCommandRunner = { "HEAD" }
        )

        assertEquals("gitlab-branch", provider.branch())
    }

    @Test
    fun `branch falls back to CIRCLE_BRANCH for CircleCI`() {
        val provider = ProcessGitInfoProvider(
            environmentProvider = { key ->
                when (key) {
                    "CIRCLE_BRANCH" -> "circle-branch"
                    else -> null
                }
            },
            gitCommandRunner = { "HEAD" }
        )

        assertEquals("circle-branch", provider.branch())
    }

    @Test
    fun `branch skips empty CI env vars`() {
        val provider = ProcessGitInfoProvider(
            environmentProvider = { key ->
                when (key) {
                    "GITHUB_HEAD_REF" -> ""
                    "CI_COMMIT_REF_NAME" -> "actual-branch"
                    else -> null
                }
            },
            gitCommandRunner = { "HEAD" }
        )

        assertEquals("actual-branch", provider.branch())
    }

    @Test
    fun `branch returns null when git fails and no CI env vars`() {
        val provider = ProcessGitInfoProvider(
            environmentProvider = { null },
            gitCommandRunner = { throw RuntimeException("git not found") }
        )

        assertEquals(null, provider.branch())
    }

    @Test
    fun `branch returns null when git reports HEAD and no CI env vars`() {
        val provider = ProcessGitInfoProvider(
            environmentProvider = { null },
            gitCommandRunner = { "HEAD" }
        )

        assertEquals(null, provider.branch())
    }

    @Test
    fun `branch falls back to BUILDKITE_BRANCH for Buildkite`() {
        val provider = ProcessGitInfoProvider(
            environmentProvider = { key ->
                when (key) {
                    "BUILDKITE_BRANCH" -> "buildkite-branch"
                    else -> null
                }
            },
            gitCommandRunner = { "HEAD" }
        )

        assertEquals("buildkite-branch", provider.branch())
    }

    @Test
    fun `branch falls back to BUILD_SOURCEBRANCHNAME for Azure DevOps`() {
        val provider = ProcessGitInfoProvider(
            environmentProvider = { key ->
                when (key) {
                    "BUILD_SOURCEBRANCHNAME" -> "azure-branch"
                    else -> null
                }
            },
            gitCommandRunner = { "HEAD" }
        )

        assertEquals("azure-branch", provider.branch())
    }

    @Test
    fun `ref prefers GITHUB_REF over git describe`() {
        val provider = ProcessGitInfoProvider(
            environmentProvider = { key ->
                when (key) {
                    "GITHUB_REF" -> "refs/pull/123/merge"
                    else -> null
                }
            },
            gitCommandRunner = { "v1.0.0" }
        )

        assertEquals("refs/pull/123/merge", provider.ref())
    }

    @Test
    fun `ref falls back to git describe when no CI env vars`() {
        val provider = ProcessGitInfoProvider(
            environmentProvider = { null },
            gitCommandRunner = { args ->
                when (args.first()) {
                    "describe" -> "v1.0.0"
                    else -> "fallback"
                }
            }
        )

        assertEquals("v1.0.0", provider.ref())
    }

    @Test
    fun `ref returns null when git fails and no CI env vars`() {
        val provider = ProcessGitInfoProvider(
            environmentProvider = { null },
            gitCommandRunner = { throw RuntimeException("git not found") }
        )

        assertEquals(null, provider.ref())
    }

    @Test
    fun `remoteUrlOrigin returns git remote origin URL`() {
        val provider = ProcessGitInfoProvider(
            environmentProvider = { null },
            gitCommandRunner = { args ->
                if (args.contains("remote.origin.url")) "https://github.com/tuist/tuist.git"
                else "fallback"
            }
        )

        assertEquals("https://github.com/tuist/tuist.git", provider.remoteUrlOrigin())
    }

    @Test
    fun `remoteUrlOrigin drops credentials from an HTTP remote and keeps other remotes as they are`() {
        val remotes = mapOf(
            "https://ci-user:s3cr3t-deploy-token@example.invalid/acme/widgets.git" to
                "https://example.invalid/acme/widgets.git",
            "HTTP://x-access-token:ghs_abc@github.com:8443/org/repo" to "HTTP://github.com:8443/org/repo",
            "https://oauth2:p@ss@gitlab.example.com/group/repo.git" to "https://gitlab.example.com/group/repo.git",
            "https://token@dev.azure.com/org/project/_git/repo" to "https://dev.azure.com/org/project/_git/repo",
            "https::https://u:tok@github.com/org/repo.git" to "https::https://github.com/org/repo.git",
            "ftps://u:tok@example.com/repo.git" to "ftps://example.com/repo.git",
            "https://u:tok@[::1]:8443/org/repo.git" to "https://[::1]:8443/org/repo.git",
            "https://github.com/tuist/tuist.git" to "https://github.com/tuist/tuist.git",
            "https://github.com/user@example.com/repo.git" to "https://github.com/user@example.com/repo.git",
            "git@github.com:tuist/tuist.git" to "git@github.com:tuist/tuist.git",
            "ssh://git@github.com/tuist/tuist.git" to "ssh://git@github.com/tuist/tuist.git",
        )

        remotes.forEach { (remote, expected) ->
            val provider = ProcessGitInfoProvider(environmentProvider = { null }, gitCommandRunner = { remote })
            assertEquals(expected, provider.remoteUrlOrigin(), remote)
        }
    }

    @Test
    fun `remoteUrlOrigin returns null when git fails`() {
        val provider = ProcessGitInfoProvider(
            environmentProvider = { null },
            gitCommandRunner = { throw RuntimeException("git not found") }
        )

        assertEquals(null, provider.remoteUrlOrigin())
    }

    private fun mergeCheckout(ref: String?, githubSha: String? = null) = ProcessGitInfoProvider(
        environmentProvider = { key ->
            when (key) {
                "GITHUB_REF" -> ref
                "GITHUB_SHA" -> githubSha
                else -> null
            }
        },
        gitCommandRunner = { args ->
            when (args) {
                listOf("rev-parse", "HEAD") -> "merge-commit"
                else -> throw RuntimeException("unexpected git ${args.joinToString(" ")}")
            }
        }
    )

    @Test
    fun `commitSha is the merge commit the run measured on a pull request merge checkout`() {
        assertEquals("merge-commit", mergeCheckout("refs/pull/123/merge").commitSha())
        assertEquals("merge-commit", mergeCheckout("refs/pull/123/merge", githubSha = "merge-commit").commitSha())
    }

    @Test
    fun `commitSha is HEAD outside a pull request ref`() {
        for (ref in listOf("refs/heads/main", null)) {
            assertEquals("merge-commit", mergeCheckout(ref).commitSha())
        }
    }
}
