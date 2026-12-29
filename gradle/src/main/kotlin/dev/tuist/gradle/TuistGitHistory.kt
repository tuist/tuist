package dev.tuist.gradle

import com.google.gson.Gson
import com.google.gson.annotations.SerializedName
import org.gradle.api.logging.Logging
import java.io.File
import java.io.IOException
import java.io.InputStreamReader
import java.io.OutputStreamWriter
import java.net.HttpURLConnection
import java.net.URI
import java.time.Instant
import java.time.temporal.ChronoUnit

/** The fields a test run reports about its Git history. */
data class TestRunGitHistory(
    val baseBranch: String?,
    val mergeBaseSha: String?,
    val isPullRequest: Boolean,
    val pullRequestNumber: Int?,
    val objectFormat: String?,
    /** `client` when the history was read from the checkout, `none` when it could not be. */
    val source: String,
    val fallbackReason: String?
)

data class GitHistorySettings(
    val windowDays: Int = 365,
    val windowCommits: Int = 5000,
    val deepenBudgetSeconds: Int = 60,
    val uploadBatchSize: Int = 500,
    /** How many files of a commit's listing the server keeps. */
    val commitFileLimit: Int = 50_000,
    /** Whether the server gave them: the combined history requests take at most its `window_commits`. */
    val fetched: Boolean = false
)

/** What [GitHistoryService.sync] stored: whether the commits went up, and whether the checked-out commit's files are known. */
data class GitHistorySync(val published: Boolean, val filesStored: Boolean = false)

/** Whether the server can diff a commit's files, as [GitHistoryService.storeCommitFiles] left them. */
sealed class CommitFilesStatus {
    object Stored : CommitFilesStatus()

    /** Uploaded, but a job is still writing them: not missing, but not diffable yet. */
    object Pending : CommitFilesStatus()

    /** The server predates commit files (404): the client diffs from the baseline itself. */
    object Unsupported : CommitFilesStatus()

    data class Failed(val message: String) : CommitFilesStatus()
}

/** A history endpoint the server doesn't have (404): a server older than it. */
class GitHistoryEndpointMissing(path: String) : IOException("the server has no Git history endpoint $path")

/** A run's Git history as collected from the checkout, with what is needed to upload it once the run exists. */
data class CollectedGitHistory(
    val payload: TestRunGitHistory,
    /** Null when nothing could be read from the checkout. */
    val history: GitHistory?,
    val branch: String?,
    /** The remote the repository is known by on the server. */
    val repositoryUrl: String?,
    val settings: GitHistorySettings,
    /** When the checkout was read: the server moves a branch only on an observation no older than the one that last moved it. */
    val observedAt: Instant
)

/** Reads what the CI environment says about a run's Git history, and whether to collect it. */
class GitHistoryEnvironment(private val environment: Map<String, String>) {
    fun enabled(isCi: Boolean): Boolean = isCi && !isFalsy("TUIST_GIT_UPLOAD_ENABLED")

    /**
     * Only coverage needs the merge base, so only coverage fetches history; any other run reads the
     * checkout and asks the remote for the base branch's latest commit at most.
     * `TUIST_GIT_UNSHALLOW_ENABLED=false` keeps every run to what the checkout has.
     */
    fun remoteAccess(coverage: Boolean): GitHistoryRemoteAccess = when {
        isFalsy("TUIST_GIT_UNSHALLOW_ENABLED") -> GitHistoryRemoteAccess.NONE
        coverage -> GitHistoryRemoteAccess.HISTORY
        else -> GitHistoryRemoteAccess.BASE_HEAD
    }

    /** The branch a pull request merges into, from the CI provider only: a checkout does not know it. */
    fun baseBranch(): String? = firstValue(baseBranchVariables)?.removePrefix("refs/heads/")

    fun pullRequestNumber(ref: String?): Int? {
        val fromRef = ref?.let { pullRequestRef.find(it)?.groupValues?.get(1) }
        return (fromRef ?: firstValue(pullRequestVariables))?.toIntOrNull()?.takeIf { it > 0 }
    }

    private fun firstValue(names: List<String>): String? =
        names.firstNotNullOfOrNull { name -> environment[name]?.takeIf { it.isNotEmpty() } }

    private fun isFalsy(name: String): Boolean = environment[name] in falsyValues

    companion object {
        private val falsyValues = setOf("0", "false", "FALSE", "no", "NO")

        private val pullRequestRef = Regex("^refs/(?:pull|merge-requests)/(\\d+)/")

        private val baseBranchVariables = listOf(
            // GitHub Actions
            "GITHUB_BASE_REF",
            // GitLab CI
            "CI_MERGE_REQUEST_TARGET_BRANCH_NAME",
            "CI_EXTERNAL_PULL_REQUEST_TARGET_BRANCH_NAME",
            // Bitrise
            "BITRISEIO_GIT_BRANCH_DEST",
            // Buildkite
            "BUILDKITE_PULL_REQUEST_BASE_BRANCH",
            // Codemagic
            "CM_PULL_REQUEST_DEST",
            // Xcode Cloud
            "CI_PULL_REQUEST_TARGET_BRANCH",
            // Azure DevOps (a full ref, refs/heads/main)
            "SYSTEM_PULLREQUEST_TARGETBRANCH",
        )

        private val pullRequestVariables = listOf(
            // Codemagic
            "CM_PULL_REQUEST_NUMBER",
            // GitLab CI
            "CI_EXTERNAL_PULL_REQUEST_IID",
            // Bitrise
            "BITRISE_PULL_REQUEST",
            // AppCircle
            "AC_PULL_NUMBER",
            // Xcode Cloud
            "CI_PULL_REQUEST_NUMBER",
            // Buildkite
            "BUILDKITE_PULL_REQUEST",
            // CircleCI
            "CIRCLE_PR_NUMBER",
            // GitLab CI
            "CI_MERGE_REQUEST_IID",
        )
    }
}

/**
 * Collects a CI run's Git history from the checkout within the limits the server sets, and
 * uploads the commits the server's graph lacks with the branch heads the checkout saw. Both are
 * best effort: a history problem never fails or loses a run, and what could not be collected is
 * reported with the run.
 */
class GitHistoryService(
    private val httpClient: TuistHttpClient,
    private val baseUrl: String,
    private val environment: Map<String, String> = System.getenv(),
    private val reader: (File) -> GitHistoryReading = { GitHistoryReader(ProcessGitRunner(it), it) },
    private val clock: () -> Instant = Instant::now
) {
    private val logger = Logging.getLogger(GitHistoryService::class.java)
    private val gson = Gson()

    /**
     * Collects the history on CI only: a coverage run ([coverage]) fetches and deepens the clone,
     * which makes it a partial clone, and a developer's own clone must not become one.
     */
    fun collect(gitInfo: GitInfoProvider, workingDirectory: File, isCi: Boolean, coverage: Boolean = false): CollectedGitHistory? {
        val gitEnvironment = GitHistoryEnvironment(environment)
        if (!gitEnvironment.enabled(isCi)) return null
        val observedAt = clock()
        val ref = gitInfo.ref()
        val baseBranch = gitEnvironment.baseBranch()
        val pullRequestNumber = gitEnvironment.pullRequestNumber(ref)
        val isPullRequest = pullRequestNumber != null || ref?.startsWith("refs/pull/") == true

        // Without a history the run still says why, and keeps the pull request identity CI provided.
        fun historyless(reason: String, settings: GitHistorySettings) = CollectedGitHistory(
            payload = TestRunGitHistory(
                baseBranch = baseBranch,
                mergeBaseSha = null,
                isPullRequest = isPullRequest,
                pullRequestNumber = pullRequestNumber,
                objectFormat = null,
                source = "none",
                fallbackReason = reason
            ),
            history = null,
            branch = gitInfo.branch(),
            repositoryUrl = gitInfo.remoteUrlOrigin(),
            settings = settings,
            observedAt = observedAt
        )

        val headSha = gitInfo.commitSha() ?: return historyless("the run's commit is unknown", GitHistorySettings())
        val reader = reader(workingDirectory)
        if (!reader.isRepository()) {
            return historyless("the working directory is not a Git repository", GitHistorySettings())
        }

        val settings = settings()
        val limits = GitHistoryLimits(
            windowDays = settings.windowDays,
            windowCommits = settings.windowCommits,
            deepenBudgetSeconds = settings.deepenBudgetSeconds,
            remoteAccess = gitEnvironment.remoteAccess(coverage)
        )
        val repositoryUrl = gitInfo.remoteUrlOrigin()?.takeIf { it.isNotBlank() }
        // Deepened through the base branch, or the run's own on a push.
        val connectBranch = baseBranch ?: gitInfo.branch()
        val history = try {
            val read = reader.read(headSha = headSha, baseBranch = baseBranch, limits = limits)
            if (repositoryUrl == null || connectBranch == null) {
                read
            } else {
                // A server that cannot be asked counts as having the commits, and nothing is fetched.
                reader.connect(read, connectBranch, limits) { shas ->
                    runCatching { missingCommits(repositoryUrl, shas) }.getOrDefault(emptyList())
                }
            }
        } catch (e: Exception) {
            val reason = e.message ?: e.javaClass.simpleName
            logger.info("Tuist: The run's Git history could not be read: $reason")
            return historyless(reason, settings)
        }

        return CollectedGitHistory(
            payload = TestRunGitHistory(
                baseBranch = history.baseBranch,
                mergeBaseSha = history.mergeBaseSha,
                isPullRequest = isPullRequest,
                pullRequestNumber = pullRequestNumber,
                objectFormat = history.objectFormat,
                source = "client",
                fallbackReason = history.fallbackReason
            ),
            history = history,
            branch = gitInfo.branch(),
            repositoryUrl = gitInfo.remoteUrlOrigin(),
            settings = settings,
            observedAt = observedAt
        )
    }

    /**
     * Sends the commits the server lacks, oldest first so their generation numbers are exact, in
     * batches of the server's size, with the run's branch head and the base branch's as the
     * checkout saw it on the last batch. The repository is named by its remote, so a checkout
     * without one has no graph to upload to. Returns false when the upload failed.
     */
    fun upload(collected: CollectedGitHistory?): Boolean {
        val history = collected?.history ?: return true
        val repositoryUrl = collected.repositoryUrl?.takeIf { it.isNotBlank() } ?: return true
        return try {
            uploadCommits(collected, history, repositoryUrl)
            true
        } catch (e: Exception) {
            logger.info("Tuist: The run's Git history could not be uploaded: ${e.message}")
            false
        }
    }

    private fun uploadCommits(collected: CollectedGitHistory, history: GitHistory, repositoryUrl: String) {
        val commits = history.commits
        if (commits.isEmpty()) return

        val missing = commits.map { it.sha }.chunked(MISSING_COMMITS_BATCH_SIZE).flatMapTo(mutableSetOf()) { shas ->
            missingCommits(repositoryUrl, shas)
        }
        val toUpload = commitPayloads(history, missing)
        val branchHeads = branchHeads(collected, history)

        val batches = toUpload.chunked(collected.settings.uploadBatchSize.coerceIn(1, MAX_UPLOAD_BATCH_SIZE))
        if (batches.isEmpty()) {
            if (branchHeads.isNotEmpty()) {
                request("commits", UploadCommitsRequest(repositoryUrl, history.objectFormat, emptyList(), branchHeads)) {}
            }
            return
        }
        batches.forEachIndexed { index, batch ->
            val heads = if (index == batches.lastIndex) branchHeads else emptyList()
            request("commits", UploadCommitsRequest(repositoryUrl, history.objectFormat, batch, heads)) {}
        }
    }

    /** The commits the server lacks, oldest first so their generation numbers are exact. */
    private fun commitPayloads(history: GitHistory, missing: Set<String>): List<CommitPayload> =
        // Reversed first so that, between commits with the same time, the older listed one goes first.
        history.commits.reversed().filter { it.sha in missing }.sortedBy { it.committedAt }.map {
            CommitPayload(sha = it.sha, parents = it.parents, committedAt = Instant.ofEpochSecond(it.committedAt).toString())
        }

    private fun branchHeads(collected: CollectedGitHistory, history: GitHistory): List<BranchHeadPayload> {
        val observedAt = collected.observedAt.truncatedTo(ChronoUnit.MILLIS).toString()
        val branchHeads = mutableListOf<BranchHeadPayload>()
        collected.branch?.let { branchHeads += BranchHeadPayload(it, history.headSha, observedAt) }
        // A pull request's run is how the base branch's head is seen between the base branch's own
        // runs. The checkout may not have that commit: the run that tested it, a merge queue's
        // typically, sent it already.
        val baseBranch = history.baseBranch
        val baseHeadSha = history.baseHeadSha
        if (baseBranch != null && baseBranch != collected.branch && baseHeadSha != null) {
            branchHeads += BranchHeadPayload(baseBranch, baseHeadSha, observedAt)
        }
        return branchHeads
    }

    // --- Commit files ---

    /**
     * Uploads the history and, with [coverage], the checked-out commit's files, which the server
     * stores so it can resolve a selection's baseline and diff itself, a port of the CLI's
     * `GitHistoryService.sync`: `missing` names the commits and files the server lacks, the files
     * go to the upload URL it gives, and one request stores the commits, the branch heads and the
     * files. A server without these endpoints (404), or whose settings couldn't be read (the
     * combined requests take at most its `window_commits`), gets the commits as [upload] sends them.
     * Best effort, like [upload].
     */
    fun sync(collected: CollectedGitHistory?, workingDirectory: File, coverage: Boolean, isCi: Boolean): GitHistorySync {
        val history = collected?.history
        val repositoryUrl = collected?.repositoryUrl?.takeIf { it.isNotBlank() }
        if (!coverage || history == null || repositoryUrl == null || collected.payload.source != "client" || !collected.settings.fetched) {
            return GitHistorySync(published = upload(collected))
        }
        return try {
            syncWithFiles(collected, history, repositoryUrl, workingDirectory, isCi)
        } catch (_: GitHistoryEndpointMissing) {
            GitHistorySync(published = upload(collected))
        } catch (e: Exception) {
            logger.info("Tuist: The run's Git history could not be uploaded: ${e.message}")
            GitHistorySync(published = false)
        }
    }

    private fun syncWithFiles(
        collected: CollectedGitHistory,
        history: GitHistory,
        repositoryUrl: String,
        workingDirectory: File,
        isCi: Boolean
    ): GitHistorySync {
        val head = history.headSha
        val limits = filesLimits(collected.settings, isCi)
        val missing = request(
            "missing",
            MissingGitHistoryRequest(
                repositoryUrl = repositoryUrl,
                shas = history.commits.map { it.sha },
                filesSha = head,
                parentShas = history.commits.firstOrNull { it.sha == head }?.parents.orEmpty().take(MAX_PARENT_SHAS)
            )
        ) { connection ->
            InputStreamReader(connection.inputStream, Charsets.UTF_8).use { gson.fromJson(it, MissingGitHistoryResponse::class.java) }
        } ?: throw IOException("the server's answer to missing couldn't be read")

        var files: FilesReference? = null
        var problem: String? = null
        val pending = head in missing.pendingFiles.orEmpty()
        val target = missing.missingFiles.orEmpty().firstOrNull { it.sha == head }
        if (!pending && target != null) {
            try {
                val upload = CommitFilesGit(workingDirectory).upload(head, target.bases.orEmpty(), limits)
                put(target.uploadUrl, CoverageUploader.deflate(upload.output))
                files = FilesReference(head, target.storageKey, upload.base)
            } catch (e: Exception) {
                problem = e.message ?: e.javaClass.simpleName
            }
        }

        val status = request(
            "",
            UploadGitHistoryRequest(
                repositoryUrl = repositoryUrl,
                objectFormat = history.objectFormat,
                commits = commitPayloads(history, missing.missingCommits.orEmpty().toSet()),
                branchHeads = branchHeads(collected, history),
                files = files
            )
        ) { connection ->
            InputStreamReader(connection.inputStream, Charsets.UTF_8).use { gson.fromJson(it, UploadGitHistoryResponse::class.java) }
        }?.filesStatus

        val stored = when {
            // An earlier upload's write is still queued: not missing, but not diffable yet.
            pending -> false
            problem != null -> false.also { logger.info("Tuist: The commit's files could not be uploaded: $problem") }
            files == null -> true
            status == "written" -> true
            // A job finishes the write: the server won't ask for them again, but can't diff them yet.
            status == "queued" -> false
            // The base's files expired meanwhile: the tree.
            status == "rejected" && files.baseSha != null ->
                storeFiles(head, emptyList(), repositoryUrl, workingDirectory, limits, diff = false).also {
                    if (it is CommitFilesStatus.Failed) logger.info("Tuist: The commit's files could not be uploaded: ${it.message}")
                } == CommitFilesStatus.Stored
            else -> false.also { logger.info("Tuist: The commit's files could not be uploaded: the server answered ${status ?: "nothing"}") }
        }
        return GitHistorySync(published = true, filesStored = stored)
    }

    /**
     * Stores [sha]'s files unless the server has them (`files/missing` and `files`), a port of the
     * CLI's `GitHistoryService.storeCommitFiles`. [CommitFilesStatus.Unsupported] when the server
     * predates commit files.
     */
    fun storeCommitFiles(sha: String, parentShas: List<String>, repositoryUrl: String?, workingDirectory: File, isCi: Boolean): CommitFilesStatus {
        val repository = repositoryUrl?.takeIf { it.isNotBlank() } ?: return CommitFilesStatus.Failed("the remote URL is unknown")
        return storeFiles(sha, parentShas.take(MAX_PARENT_SHAS), repository, workingDirectory, filesLimits(settings(), isCi), diff = true)
    }

    private fun storeFiles(
        sha: String,
        parentShas: List<String>,
        repositoryUrl: String,
        workingDirectory: File,
        limits: GitHistoryLimits,
        diff: Boolean
    ): CommitFilesStatus = try {
        val missing = request("files/missing", MissingFilesRequest(repositoryUrl, listOf(sha), parentShas)) { connection ->
            InputStreamReader(connection.inputStream, Charsets.UTF_8).use { gson.fromJson(it, MissingFilesResponse::class.java) }
        }
            ?: throw IOException("the server's answer to files/missing couldn't be read")
        val target = missing.missing.orEmpty().firstOrNull { it.sha == sha }
        if (target == null) {
            // Uploaded already, but still being written: nothing to send, nothing to rely on yet.
            if (sha in missing.pending.orEmpty()) CommitFilesStatus.Pending else CommitFilesStatus.Stored
        } else {
            val upload = CommitFilesGit(workingDirectory).upload(sha, if (diff) target.bases.orEmpty() else emptyList(), limits)
            put(target.uploadUrl, CoverageUploader.deflate(upload.output))
            val status = request("files", UploadFilesRequest(repositoryUrl, sha, target.storageKey, upload.base)) { connection ->
                InputStreamReader(connection.inputStream, Charsets.UTF_8).use { gson.fromJson(it, UploadFilesResponse::class.java) }
            }?.status
            when {
                status == "written" -> CommitFilesStatus.Stored
                status == "queued" -> CommitFilesStatus.Pending
                // The diff no longer applies to the base's files: the tree.
                status == "rejected" && upload.base != null -> storeFiles(sha, parentShas, repositoryUrl, workingDirectory, limits, diff = false)
                else -> CommitFilesStatus.Failed("the server answered ${status ?: "nothing"}")
            }
        }
    } catch (_: GitHistoryEndpointMissing) {
        CommitFilesStatus.Unsupported
    } catch (e: Exception) {
        CommitFilesStatus.Failed(e.message ?: e.javaClass.simpleName)
    }

    /**
     * After a coverage run's report: stores the commit's files unless [publisher] already did, dirty
     * checkout or not, since they're the commit's tree, not the working tree. A server without
     * commit files gets the file listing instead, from a clean checkout only.
     */
    fun uploadCommitFiles(collected: CollectedGitHistory?, publisher: GitHistoryPublisher, workingDirectory: File, dirty: Boolean, isCi: Boolean) {
        val history = collected?.history ?: return
        val repositoryUrl = collected.repositoryUrl?.takeIf { it.isNotBlank() } ?: return
        if (collected.payload.source != "client") return
        val parents = history.commits.firstOrNull { it.sha == history.headSha }?.parents.orEmpty()
        when (val status = publisher.storeCommitFiles(history.headSha) {
            storeCommitFiles(history.headSha, parents, repositoryUrl, workingDirectory, isCi)
        }) {
            CommitFilesStatus.Stored, CommitFilesStatus.Pending -> Unit
            CommitFilesStatus.Unsupported -> if (!dirty) uploadListing(collected, workingDirectory)
            is CommitFilesStatus.Failed -> logger.info("Tuist: The commit's files could not be uploaded: ${status.message}")
        }
    }

    /**
     * What fetching a base for a commit's files may read from the remote: only on CI, since the
     * fetch turns the clone into a partial one, which a developer's own clone must not become.
     */
    private fun filesLimits(settings: GitHistorySettings, isCi: Boolean) = GitHistoryLimits(
        deepenBudgetSeconds = settings.deepenBudgetSeconds,
        remoteAccess = if (isCi) GitHistoryEnvironment(environment).remoteAccess(coverage = true) else GitHistoryRemoteAccess.NONE
    )

    /** PUTs an upload to the short-lived URL the server gave: the URL carries its authorization. */
    private fun put(uploadUrl: String, body: ByteArray) {
        httpClient.retrying("Commit files upload", replaySafe = true) {
            val connection = httpClient.openUploadConnection(URI(uploadUrl))
            try {
                connection.requestMethod = "PUT"
                connection.doOutput = true
                connection.setFixedLengthStreamingMode(body.size)
                connection.outputStream.use { it.write(body) }
                val status = connection.responseCode
                if (status !in 200..299) {
                    throw TuistRetry.statusFailure(connection, status) { IOException("the upload failed with HTTP $status") }
                }
            } finally {
                connection.disconnect()
            }
        }
    }

    private fun missingCommits(repositoryUrl: String, shas: List<String>): List<String> =
        request("commits/missing", MissingCommitsRequest(repositoryUrl, shas)) { connection ->
            InputStreamReader(connection.inputStream, Charsets.UTF_8).use {
                gson.fromJson(it, MissingCommitsResponse::class.java)?.missing.orEmpty()
            }
        }

    /**
     * Uploads the head commit's file listing (`git ls-tree -r`) once per commit, when the server
     * lacks it: coverage measures the files no run compiled against it, and reads the tracked files
     * from it. Only coverage runs on a clean checkout send it, after the run. Best effort.
     */
    fun uploadListing(collected: CollectedGitHistory?, workingDirectory: File): Boolean {
        val history = collected?.history ?: return true
        val repositoryUrl = collected.repositoryUrl?.takeIf { it.isNotBlank() } ?: return true
        return try {
            val missing = request("listings/missing", MissingCommitsRequest(repositoryUrl, listOf(history.headSha))) { connection ->
                InputStreamReader(connection.inputStream, Charsets.UTF_8).use {
                    gson.fromJson(it, MissingCommitsResponse::class.java)?.missing.orEmpty()
                }
            }
            if (history.headSha !in missing) return true
            val limit = collected.settings.commitFileLimit
            val files = ProcessGitRunner(workingDirectory)
                .capture(listOf("ls-tree", "-r", "-z", "--full-tree", history.headSha))
                .split('\u0000')
                .mapNotNull { entry ->
                    val meta = entry.substringBefore('\t', "").split(' ').filter { it.isNotEmpty() }
                    val path = entry.substringAfter('\t', "")
                    if (meta.size == 3 && meta[1] == "blob" && path.isNotEmpty()) {
                        ListingFilePayload(path, meta[2], meta[0].toIntOrNull(8))
                    } else null
                }
            val kept = files.take(limit.coerceAtLeast(0))
            val batches = kept.chunked(LISTING_BATCH_SIZE).ifEmpty { listOf(emptyList()) }
            batches.forEachIndexed { index, batch ->
                val last = index == batches.lastIndex
                request(
                    "listings",
                    UploadListingRequest(
                        repositoryUrl = repositoryUrl,
                        sha = history.headSha,
                        files = batch,
                        complete = last,
                        truncated = files.size > kept.size,
                        filesCount = if (last) kept.size else null
                    )
                ) {}
            }
            true
        } catch (e: Exception) {
            logger.info("Tuist: The commit's file listing could not be uploaded: ${e.message}")
            false
        }
    }

    /** The server's settings once read: collecting, deepening and storing a commit's files all ask for them. */
    @Volatile
    private var fetchedSettings: GitHistorySettings? = null

    internal fun settings(): GitHistorySettings {
        fetchedSettings?.let { return it }
        val defaults = GitHistorySettings()
        return try {
            val response = request("settings", null) { connection ->
                InputStreamReader(connection.inputStream, Charsets.UTF_8).use {
                    gson.fromJson(it, GitHistorySettingsResponse::class.java)
                }
            }
            GitHistorySettings(
                windowDays = response?.windowDays ?: defaults.windowDays,
                windowCommits = response?.windowCommits ?: defaults.windowCommits,
                deepenBudgetSeconds = response?.deepenBudgetSeconds ?: defaults.deepenBudgetSeconds,
                uploadBatchSize = response?.uploadBatchSize ?: defaults.uploadBatchSize,
                commitFileLimit = response?.commitFileLimit ?: defaults.commitFileLimit,
                fetched = response != null
            ).also { if (it.fetched) fetchedSettings = it }
        } catch (e: Exception) {
            logger.debug("Tuist: Using the default Git history settings: ${e.message}")
            defaults
        }
    }

    /** Every history request can be sent again: lookups only read, and uploads skip commits and heads already stored. */
    private fun <T> request(path: String, body: Any?, onSuccess: (HttpURLConnection) -> T): T =
        httpClient.execute { config ->
            val url = URI(baseUrl.trimEnd('/'))
                .resolve("/api/projects/${config.accountHandle}/${config.projectHandle}/tests/git-history" + (if (path.isEmpty()) "" else "/$path"))
            httpClient.retrying("Git history request to $path", replaySafe = true) {
                val connection = httpClient.openConnection(url, config)
                try {
                    connection.setRequestProperty("Accept", "application/json")
                    if (body == null) {
                        connection.requestMethod = "GET"
                    } else {
                        connection.requestMethod = "POST"
                        connection.doOutput = true
                        connection.setRequestProperty("Content-Type", "application/json")
                        OutputStreamWriter(connection.outputStream, Charsets.UTF_8).use { gson.toJson(body, it) }
                    }
                    when (val status = connection.responseCode) {
                        in 200..299 -> onSuccess(connection)
                        HttpURLConnection.HTTP_UNAUTHORIZED -> throw TokenExpiredException()
                        HttpURLConnection.HTTP_NOT_FOUND -> throw GitHistoryEndpointMissing(path)
                        else -> throw TuistRetry.statusFailure(connection, status) {
                            IOException("the server responded to $path with HTTP $status")
                        }
                    }
                } finally {
                    connection.disconnect()
                }
            }
        }

    private data class GitHistorySettingsResponse(
        @SerializedName("window_days") val windowDays: Int?,
        @SerializedName("window_commits") val windowCommits: Int?,
        @SerializedName("deepen_budget_seconds") val deepenBudgetSeconds: Int?,
        @SerializedName("upload_batch_size") val uploadBatchSize: Int?,
        @SerializedName("commit_file_limit") val commitFileLimit: Int?
    )

    private data class MissingCommitsRequest(
        @SerializedName("repository_url") val repositoryUrl: String,
        val shas: List<String>
    )

    private data class MissingCommitsResponse(val missing: List<String>?)

    private data class UploadCommitsRequest(
        @SerializedName("repository_url") val repositoryUrl: String,
        @SerializedName("object_format") val objectFormat: String,
        val commits: List<CommitPayload>,
        @SerializedName("branch_heads") val branchHeads: List<BranchHeadPayload>
    )

    private data class ListingFilePayload(
        val path: String,
        @SerializedName("git_blob_id") val gitBlobId: String,
        val mode: Int?
    )

    private data class UploadListingRequest(
        @SerializedName("repository_url") val repositoryUrl: String,
        val sha: String,
        val files: List<ListingFilePayload>,
        val complete: Boolean,
        val truncated: Boolean,
        @SerializedName("files_count") val filesCount: Int?
    )

    private data class MissingGitHistoryRequest(
        @SerializedName("repository_url") val repositoryUrl: String,
        val shas: List<String>,
        @SerializedName("files_sha") val filesSha: String,
        @SerializedName("parent_shas") val parentShas: List<String>
    )

    private data class MissingFilesTarget(
        val sha: String,
        val bases: List<String>?,
        @SerializedName("storage_key") val storageKey: String,
        @SerializedName("upload_url") val uploadUrl: String
    )

    private data class MissingGitHistoryResponse(
        @SerializedName("missing_commits") val missingCommits: List<String>?,
        @SerializedName("missing_files") val missingFiles: List<MissingFilesTarget>?,
        @SerializedName("pending_files") val pendingFiles: List<String>?
    )

    private data class FilesReference(
        val sha: String,
        @SerializedName("storage_key") val storageKey: String,
        @SerializedName("base_sha") val baseSha: String?
    )

    private data class UploadGitHistoryRequest(
        @SerializedName("repository_url") val repositoryUrl: String,
        @SerializedName("object_format") val objectFormat: String,
        val commits: List<CommitPayload>,
        @SerializedName("branch_heads") val branchHeads: List<BranchHeadPayload>,
        val files: FilesReference?
    )

    private data class UploadGitHistoryResponse(@SerializedName("files_status") val filesStatus: String?)

    private data class MissingFilesRequest(
        @SerializedName("repository_url") val repositoryUrl: String,
        val shas: List<String>,
        @SerializedName("parent_shas") val parentShas: List<String>
    )

    private data class MissingFilesResponse(val missing: List<MissingFilesTarget>?, val pending: List<String>?)

    private data class UploadFilesRequest(
        @SerializedName("repository_url") val repositoryUrl: String,
        val sha: String,
        @SerializedName("storage_key") val storageKey: String,
        @SerializedName("base_sha") val baseSha: String?
    )

    private data class UploadFilesResponse(val status: String?)

    private data class CommitPayload(
        val sha: String,
        val parents: List<String>,
        @SerializedName("committed_at") val committedAt: String
    )

    private data class BranchHeadPayload(
        val branch: String,
        val sha: String,
        @SerializedName("observed_at") val observedAt: String
    )

    companion object {
        /** SHAs per missing-commits request; the server accepts up to 10,000. */
        private const val MISSING_COMMITS_BATCH_SIZE = 5_000

        /** Commits per upload request the server accepts. */
        private const val MAX_UPLOAD_BATCH_SIZE = 10_000

        /** Files per listing request; the server accepts up to 20,000. */
        private const val LISTING_BATCH_SIZE = 10_000

        /** Parents of the commit whose files go up the server accepts. */
        private const val MAX_PARENT_SHAS = 128
    }
}

/**
 * A build's history, collected once and published once, before the server is asked anything that
 * reads the commit graph: coverage-based test selection, the stress gate's plan and the run's
 * report. Publishing is recorded only once the upload succeeded, so a failed early attempt is
 * retried before the report. It also remembers which commit's files are stored, by the publish or
 * by [storeCommitFiles], so selection and the report send them once.
 */
class GitHistoryPublisher(
    private val collect: () -> CollectedGitHistory?,
    private val upload: (CollectedGitHistory?) -> GitHistorySync
) {
    private var collected: CollectedGitHistory? = null
    private var hasCollected = false
    private var published = false
    private var filesStoredFor: String? = null

    @Synchronized
    fun publish(): CollectedGitHistory? {
        if (!hasCollected) {
            collected = collect()
            hasCollected = true
        }
        if (!published) {
            val sync = upload(collected)
            published = sync.published
            if (sync.filesStored) filesStoredFor = collected?.history?.headSha
        }
        return collected
    }

    /** [store]'s status for [sha]'s files, or [CommitFilesStatus.Stored] without asking once they are. */
    @Synchronized
    fun storeCommitFiles(sha: String, store: () -> CommitFilesStatus): CommitFilesStatus {
        if (filesStoredFor == sha) return CommitFilesStatus.Stored
        return store().also { if (it == CommitFilesStatus.Stored) filesStoredFor = sha }
    }

    /** Whether it collected the history of [commitSha], or collected none (history is off). */
    @Synchronized
    fun collectedFor(commitSha: String?): Boolean =
        hasCollected && collected?.history?.headSha.let { it == null || it == commitSha }
}

/**
 * Hands the publisher coverage-based test selection used, before its baseline request, to the
 * run's report in the same daemon, so the report sends nothing again, as the CLI's per-process
 * history cache does. The record of the selection names the publisher by [offer]'s id, which is
 * new on every invocation, so a later build never reads an earlier build's history; one slot is
 * kept, replaced by the next selection.
 */
internal object GitHistoryHandoff {
    private var entry: Pair<String, GitHistoryPublisher>? = null

    @Synchronized
    fun offer(publisher: GitHistoryPublisher): String =
        java.util.UUID.randomUUID().toString().also { entry = it to publisher }

    @Synchronized
    fun take(id: String): GitHistoryPublisher? =
        entry?.takeIf { it.first == id }?.second?.also { entry = null }
}
