package dev.tuist.gradle

import com.google.gson.Gson
import com.google.gson.annotations.SerializedName
import dev.tuist.gradle.api.model.Shard
import dev.tuist.gradle.api.model.SkippedTest
import org.gradle.api.GradleException
import org.gradle.api.Project
import org.gradle.api.file.DirectoryProperty
import org.gradle.api.flow.FlowAction
import org.gradle.api.flow.FlowParameters
import org.gradle.api.logging.Logger
import org.gradle.api.logging.Logging
import org.gradle.api.provider.ListProperty
import org.gradle.api.provider.MapProperty
import org.gradle.api.provider.Property
import org.gradle.api.provider.ValueSource
import org.gradle.api.provider.ValueSourceParameters
import org.gradle.api.tasks.Input
import org.gradle.api.tasks.Internal
import org.gradle.api.tasks.testing.Test
import org.gradle.process.CommandLineArgumentProvider
import java.io.BufferedReader
import java.io.File
import java.io.IOException
import java.io.InputStreamReader
import java.io.OutputStreamWriter
import java.io.Serializable
import java.net.HttpURLConnection
import java.net.URI

/**
 * Configuration for selective testing. With the `coverage` strategy, a CI build that runs test tasks
 * asks Tuist which tests the change since the nearest full run can affect, from the coverage
 * evidence earlier runs recorded, and skips the rest. Coverage doesn't need to be on: only builds
 * that record evidence (coverage on, `coverage { scope = "test" }`) refresh it.
 */
open class SelectiveTestingExtension {
    /**
     * `coverage`, or null (default) to run every test. `TUIST_TEST_SELECTIVE_TESTING=false` turns
     * selection off for one invocation, as on the default branch, whose runs are the baselines.
     */
    var strategy: String? = null

    /**
     * Whether a build outside CI selects. Off by default: a developer's `./gradlew test`, or a
     * test run from the IDE, runs every test. `TUIST_TEST_SELECTIVE_TESTING_LOCAL` (`1`/`0`)
     * overrides it for one build. Builds on CI select either way.
     */
    var local: Boolean = false

    /**
     * Files whose change can affect any test without showing in coverage, such as fixtures a
     * test reads: globs (`*`, `**`, `?`, `[...]`) relative to the root project, `!` in front of
     * an exclusion, which can also leave out one of the defaults. A change to a file one matches
     * runs every test.
     */
    var trackedFiles: MutableList<String> = mutableListOf()
}

internal object TrackedFiles {
    /**
     * The patterns relative to the repository, as the server matches them, from patterns relative
     * to the root project, whose directory is [rootDirectory] in the repository (`""` at its root).
     * A pattern that leaves the repository can't match a changed file, so it's dropped.
     */
    fun repositoryRelative(patterns: List<String>, rootDirectory: String): List<String> =
        patterns.mapNotNull { pattern ->
            val excluded = pattern.startsWith("!")
            val relative = pattern.removePrefix("!").trim().removePrefix("/")
            val path = (if (rootDirectory.isEmpty()) File(relative) else File(rootDirectory, relative)).normalize().invariantSeparatorsPath
            if (path.isEmpty() || path == ".." || path.startsWith("../")) null else (if (excluded) "!" else "") + path
        }
}

internal object SelectiveTestingSettings {
    const val ENVIRONMENT_VARIABLE = "TUIST_TEST_SELECTIVE_TESTING"
    private const val COVERAGE = "coverage"

    /** Whether the build declares the coverage strategy; an unknown strategy fails configuration. */
    fun declaresCoverage(strategy: String?): Boolean =
        when (strategy?.trim()?.lowercase()) {
            null, "" -> false
            COVERAGE -> true
            else -> throw GradleException(
                "Tuist: Unknown selective testing strategy '$strategy'. Set strategy = \"coverage\", or leave it unset to run every test."
            )
        }

    /** The environment variable turns selection off for one invocation; it never turns it on. */
    fun disabledByEnvironment(environmentValue: String?): Boolean =
        environmentValue?.trim()?.lowercase() in setOf("0", "false", "no")

    const val LOCAL_ENVIRONMENT_VARIABLE = "TUIST_TEST_SELECTIVE_TESTING_LOCAL"

    /**
     * Whether a build selects where it runs: always on CI, and outside it when [local] is set or
     * [localEnvironmentValue] (`TUIST_TEST_SELECTIVE_TESTING_LOCAL`) is true, the variable winning.
     */
    fun selectsHere(isCi: Boolean, local: Boolean, localEnvironmentValue: String?): Boolean =
        isCi || when (localEnvironmentValue?.trim()?.lowercase()) {
            "1", "true", "yes" -> true
            "0", "false", "no" -> false
            else -> local
        }
}

internal object TestSelectionSupport {
    const val UNSUPPORTED_MESSAGE =
        "Tuist: Coverage-based test selection reads every project's test source sets, so it's off with Isolated Projects or configuration on demand; every test runs."

    fun supported(buildFeatures: org.gradle.api.configuration.BuildFeatures, configureOnDemand: Boolean): Boolean =
        !buildFeatures.isolatedProjects.active.get() && !configureOnDemand
}

// --- The skip list as the test tasks apply it ---

/**
 * The tests a selection skipped, as the test tasks apply them: whole modules, whose test tasks
 * are skipped, and single tests, which each module's test tasks leave out by their class and name
 * (`TuistSelectionFilter`, in the coverage listener's jar, which coverage loads into the test JVM,
 * and selection loads itself when coverage is off). It holds no impact run, so an unchanged selection lets the configuration cache be
 * reused.
 *
 * A single test is left out exactly, so a skipped `adds()` never takes a parameterized `adds(int)`
 * with it, as a Gradle method filter would. Only tests the JUnit Platform discovers can be left
 * out: a parameterized or dynamic test's invocations (`adds(int)[1]`, `[1] 2, 3`) are made while
 * it runs, so they aren't filtered: they run. A test missing from the list runs too.
 */
internal data class TestSelectionSkips(
    val modules: List<String>,
    /** Each module's skipped tests, as `Class<TAB>name`. */
    val tests: Map<String, List<String>>,
    /** What the run's coverage reports as skipped: `Module` and `Module/Suite/test` identifiers. */
    val identifiers: List<String>,
    /**
     * The server's run policy decided a full run (`run_policy_all_tests`), so every test task
     * executes, even one that is up to date or in the build cache, which would run no test and
     * leave the run partial, unusable as a baseline.
     */
    val runsEveryTest: Boolean = false
) : Serializable {
    val isEmpty: Boolean get() = modules.isEmpty() && tests.isEmpty()

    /**
     * Configured before execution, so the skipped tests are part of the test task's build cache key.
     * [loadsFilter] is true when coverage doesn't load the listener's jar into the test JVM, so the
     * filter has to load it.
     */
    fun apply(task: Test, module: String, loadsFilter: Boolean) {
        // Not part of the cache key: the task still stores its outputs under the key a normal
        // run has, and later runs can load them.
        if (runsEveryTest) task.outputs.upToDateWhen { false }
        if (module in modules) {
            task.onlyIf("Tuist coverage-based test selection selected no test in $module") { false }
            return
        }
        val skipped = tests[module].orEmpty()
        if (skipped.isEmpty()) return
        val agent = if (loadsFilter) CoverageListenerJar.file(task.project.gradle.gradleUserHomeDir) else null
        task.jvmArgumentProviders.add(SelectionFilterArguments(skipped, File(task.temporaryDir, "tuist-selection-skipped.txt"), agent))
        // A run its caller narrowed (`--tests`) to tests the selection skipped has none left to
        // run, which isn't a failure. Nor is a selection that left out every test of the task, which
        // Gradle 9 otherwise fails as discovering none; Gradle 8 has no such check or property.
        task.filter.isFailOnNoMatchingTests = false
        runCatching { task.failOnNoDiscoveredTests.set(false) }
    }

    companion object {
        val NONE = TestSelectionSkips(emptyList(), emptyMap(), emptyList())

        /** A shard's skips, forcing its test tasks to run when its plan's impact run is a run policy's full run. */
        fun of(shard: Shard): TestSelectionSkips =
            of(shard.skippedTests.orEmpty()).copy(runsEveryTest = shard.testImpactFallbackReason == TestImpactOutcome.RUN_POLICY_ALL_TESTS)

        // A plain method's name (`adds()`, or `adds` for JUnit 4) is a test the platform discovers;
        // anything else may be an invocation made while the test runs, which no filter reaches.
        private val unfilterable = Regex("[.*()\\[\\]]")

        /**
         * `{module}` entries skip the module, `{module, suite, name}` entries one test. A
         * `{module, suite}` entry, which only the catch-all shard's list has for the other shards'
         * suites, is already among the shard's `skip`.
         */
        fun of(entries: List<SkippedTest>): TestSelectionSkips {
            val modules = sortedSetOf<String>()
            val tests = sortedMapOf<String, MutableList<String>>()
            val identifiers = mutableListOf<String>()
            for (entry in entries) {
                val suite = entry.suite
                val name = entry.name
                when {
                    suite == null && name == null -> modules += entry.module
                    suite.isNullOrEmpty() || name == null -> Unit
                    else -> {
                        val method = name.removeSuffix("()")
                        if (method.isEmpty() || unfilterable.containsMatchIn(method)) continue
                        tests.getOrPut(entry.module) { mutableListOf() } += "$suite\t$name"
                        identifiers += GradleCoverage.identifier(entry.module, suite, name)
                    }
                }
            }
            return TestSelectionSkips(
                modules = modules.toList(),
                tests = tests.filterKeys { it !in modules }.mapValues { it.value.distinct() },
                identifiers = (modules.map { GradleCoverage.identifier(it) } +
                    identifiers.filter { identifier -> modules.none { identifier.startsWith("${GradleCoverage.identifier(it)}/") } })
                    .distinct()
            )
        }
    }
}

/**
 * Tells `TuistSelectionFilter` in the test JVM which tests to leave out. The tests are an input,
 * so they're part of the task's build cache key; the file only carries them to the JVM, since a
 * long list doesn't fit in one command-line argument. With coverage off, [agent] is the listener's
 * jar, loaded as coverage loads it so the JUnit Platform finds the filter; its listener records
 * nothing without coverage's evidence directory.
 */
internal class SelectionFilterArguments(
    @get:Input val skipped: List<String>,
    @get:Internal val file: File,
    @get:Internal val agent: File? = null
) : CommandLineArgumentProvider {
    override fun asArguments(): Iterable<String> {
        file.parentFile.mkdirs()
        file.writeText(skipped.joinToString("\n"))
        val agentArguments = agent?.let {
            CoverageListenerJar.ensure(it)
            listOf("-javaagent:${it.absolutePath}")
        }.orEmpty()
        return agentArguments + "-D$FILE_PROPERTY=${file.absolutePath}"
    }

    companion object {
        const val FILE_PROPERTY = "tuist.selection.skipped"
    }
}

/**
 * The impact run and the skipped identifiers of the selection a build applied, written when the
 * selection is decided, before execution, and read when the run is reported. It's a file because
 * the configuration cache keeps the selection's filters but not the impact run, which is new for
 * every invocation.
 */
internal class TestSelectionRecord(rootDirectory: File) {
    private val file = File(rootDirectory, ".gradle/tuist/test-selection.json")

    data class Content(
        @SerializedName("test_impact_run_id") val testImpactRunId: String?,
        @SerializedName("skip_test_identifiers") val skipTestIdentifiers: List<String>?,
        /** The [GitHistoryHandoff] id of the history selection published, which the report reuses. */
        @SerializedName("git_history_id") val gitHistoryId: String? = null,
        /** The coverage scope the server's run policy answered, which the report follows unless the build set one. */
        @SerializedName("coverage_scope") val coverageScope: String? = null
    )

    fun clear() {
        file.delete()
    }

    fun write(content: Content) {
        try {
            file.parentFile.mkdirs()
            file.writeText(Gson().toJson(content))
        } catch (e: IOException) {
            Logging.getLogger(TestSelectionRecord::class.java).info("Tuist: The test selection could not be recorded: ${e.message}")
        }
    }

    fun read(): Content? = try {
        if (file.isFile) Gson().fromJson(file.readText(), Content::class.java) else null
    } catch (_: Exception) {
        null
    }
}

// --- Which test modules a changed file can affect ---

internal object ModuleTestDirectories {
    /**
     * Each module's unit test source directories (`src/test/...`, AGP's and Kotlin's unit test
     * sets), relative to the root project's directory, for the modules that have any.
     */
    fun of(rootProject: Project): Map<String, List<String>> =
        rootProject.allprojects.associate { project ->
            testModuleName(project) to testSourceDirectories(project)
                .map { it.relativeTo(rootProject.projectDir).invariantSeparatorsPath }
                .distinct()
                .sorted()
        }.filterValues { it.isNotEmpty() }
}

/**
 * Each changed file's `affected_modules`: the test modules in scope whose test sources hold it, as
 * the CLI names the test targets that own a file. Empty for any other file, such as production
 * code, whose tests coverage evidence selects. The server reads it for added files, so a module that
 * gains a test file is never skipped whole.
 */
internal class AffectedModules(
    /** The root project's directory relative to the repository's root, `""` at the root. */
    private val rootDirectory: String,
    /** Each module's test source directories relative to the root project's. */
    private val testDirectories: Map<String, List<String>>,
    private val scope: Set<String>
) {
    fun of(path: String): List<String> {
        val relative = when {
            rootDirectory.isEmpty() -> path
            path.startsWith("$rootDirectory/") -> path.removePrefix("$rootDirectory/")
            else -> return emptyList()
        }
        return testDirectories.filter { (module, directories) ->
            module in scope && directories.any { relative.startsWith("$it/") }
        }.keys.sorted()
    }
}

// --- Git ---

internal data class CheckedOutCommit(val sha: String, val parentShas: List<String>)

/** [dirty] when the working tree has the file differing from HEAD, not only the commits since the baseline. */
internal data class ChangedFile(val path: String, val status: String, val blob: String?, val dirty: Boolean = false)

/** A tracked file the working tree changed against HEAD: its blob there, none when deleted, and HEAD's, none when added. */
internal data class UncommittedFile(val path: String, val status: String, val blob: String?, val headBlob: String?)

internal sealed class ChangedFilesResult {
    data class Changed(val files: List<ChangedFile>, val dirty: Boolean) : ChangedFilesResult()

    /** The baseline isn't in the checkout and deepening didn't reach it, for the reason given. */
    data class HistoryUnavailable(val reason: String) : ChangedFilesResult()
}

/**
 * What coverage-based selection reads from the checkout, a port of the CLI's
 * `GitController+TestImpact`: the checked-out commit and its parents, its ancestors, and the files
 * that changed since a baseline. A shallow clone is deepened at most once per invocation, by
 * [DEEPEN_COMMITS] commits through named refs, within the server's budget. Only trees are read,
 * never blobs.
 */
internal class TestImpactGit(private val repository: File) {
    private val git = ProcessGitRunner(repository)
    // A partial clone would otherwise fetch a missing commit on its own, and then its trees one by one.
    private val withoutLazyFetch = ProcessGitRunner(repository, environment = mapOf("GIT_NO_LAZY_FETCH" to "1"))

    var deepened = false
        private set

    fun checkedOutCommit(): CheckedOutCommit {
        val head = git.capture(listOf("rev-parse", "HEAD")).trim()
        // A depth-1 checkout grafts the parents away; the commit object still has them.
        val parents = runCatching { git.capture(listOf("cat-file", "commit", head)) }.getOrDefault("")
            .lineSequence()
            .takeWhile { it.isNotEmpty() }
            .filter { it.startsWith("parent ") }
            .map { it.removePrefix("parent ").trim() }
            .toList()
        return CheckedOutCommit(head, parents)
    }

    fun ancestorShas(limit: Int): List<String> {
        if (limit <= 0) return emptyList()
        return runCatching { git.capture(listOf("rev-list", "--topo-order", "--max-count=${limit + 1}", "HEAD")) }
            .getOrDefault("")
            .lines()
            .filter { it.isNotBlank() }
            .drop(1)
    }

    /**
     * Whether the working tree changed files Git tracks, the check that keeps a coverage run off its
     * commit. Untracked files, mostly what a CI job wrote, don't count.
     */
    fun isDirty(): Boolean =
        runCatching { git.capture(listOf("status", "--porcelain", "-z", "--untracked-files=no")).isNotBlank() }.getOrDefault(true)

    enum class DeepenOutcome { DEEPENED, NOT_SHALLOW, NOT_ALLOWED, FAILED, TIMED_OUT }

    /** Fetches [DEEPEN_COMMITS] more commits into a shallow clone through [refs], once. */
    fun deepen(refs: List<String>, budgetSeconds: Int, remoteAllowed: Boolean): DeepenOutcome {
        val shallow = runCatching { git.capture(listOf("rev-parse", "--is-shallow-repository")).trim() == "true" }.getOrDefault(false)
        if (!shallow) return DeepenOutcome.NOT_SHALLOW
        if (deepened || !remoteAllowed || refs.isEmpty()) return DeepenOutcome.NOT_ALLOWED
        deepened = true
        val deadline = System.currentTimeMillis() + budgetSeconds * 1000L
        // Blobs are most of what a fetch carries, and the diff reads only trees. Named refs keep the
        // fetch from bringing every branch the checkout's config lists.
        val fetch = listOf("fetch", "--no-tags", "--filter=blob:none", "--deepen=$DEEPEN_COMMITS", "origin")
        fun attempt(refs: List<String>): DeepenOutcome? {
            val remaining = deadline - System.currentTimeMillis()
            if (remaining <= 0) return DeepenOutcome.TIMED_OUT
            return if (git.captureWithin(fetch + refs, remaining) != null) DeepenOutcome.DEEPENED else null
        }
        attempt(refs)?.let { return it }
        // One missing ref, such as a pull request ref a provider other than GitHub doesn't serve,
        // fails the whole fetch, so the other refs are fetched without it.
        val otherRefs = refs.filter { !it.startsWith("refs/pull/") }
        if (otherRefs.isNotEmpty() && otherRefs.size < refs.size) attempt(otherRefs)?.let { return it }
        return if (System.currentTimeMillis() >= deadline) DeepenOutcome.TIMED_OUT else DeepenOutcome.FAILED
    }

    fun changedFiles(baselineSha: String, refs: List<String>, budgetSeconds: Int, remoteAllowed: Boolean): ChangedFilesResult {
        if (!hasCommit(baselineSha)) {
            val baseline = baselineSha.take(12)
            val reason = when (deepen(refs, budgetSeconds, remoteAllowed)) {
                DeepenOutcome.NOT_SHALLOW -> "the baseline $baseline is not in the checkout's history"
                DeepenOutcome.NOT_ALLOWED -> "shallow clone: the baseline $baseline is not in the checkout"
                DeepenOutcome.FAILED -> "shallow clone: the baseline $baseline is not in the checkout and deepening failed"
                DeepenOutcome.TIMED_OUT -> "shallow clone: the baseline $baseline was not reached within ${budgetSeconds}s"
                DeepenOutcome.DEEPENED -> if (hasCommit(baselineSha)) null else
                    "shallow clone: the baseline $baseline is more than $DEEPEN_COMMITS commits beyond the checkout"
            }
            if (reason != null) return ChangedFilesResult.HistoryUnavailable(reason)
        }

        // `--no-renames` keeps git from reading blobs to pair renames; dirty submodule checkouts
        // aren't changes of this repository.
        val rawDiff = listOf("diff", "--raw", "-z", "--no-renames", "--no-abbrev", "--ignore-submodules=dirty")
        val committed = parseRawDiff(git.capture(rawDiff + listOf(baselineSha, "HEAD")))
        // Untracked files are left out, as the dirty check leaves them out, so a new file that
        // isn't committed selects no tests.
        val workingTree = parseRawDiff(git.capture(rawDiff + "HEAD"))

        // A working-tree change is compared with the baseline's blob, so a file the working tree
        // reverts drops out. The baseline's blob is the committed change's source, or HEAD's when
        // the commits didn't change the file.
        val committedChanges = committed.associateBy { it.path }
        fun baselineBlob(path: String, head: String?) = if (path in committedChanges) committedChanges.getValue(path).srcBlob else head
        data class WorkingTreeChange(val path: String, val baselineBlob: String?, val blob: String?, val needsHash: Boolean, val typeChanged: Boolean)
        val changes = workingTree.map { change ->
            WorkingTreeChange(
                path = change.path,
                baselineBlob = baselineBlob(change.path, change.srcBlob),
                blob = if (change.status == "D") null else change.dstBlob,
                needsHash = change.status != "D" && change.dstBlob == null,
                typeChanged = change.status == "T" || committedChanges[change.path]?.status == "T"
            )
        }
        val hashed = hashObjects(changes.filter { it.needsHash }.map { it.path })

        val files = linkedMapOf<String, ChangedFile>()
        committed.forEach { files[it.path] = ChangedFile(it.path, it.status, it.dstBlob) }
        for (change in changes) {
            val blob = if (change.needsHash) hashed[change.path] else change.blob
            if (blob == change.baselineBlob) {
                files.remove(change.path)
                continue
            }
            val status = when {
                change.baselineBlob == null -> "A"
                blob == null -> "D"
                change.typeChanged -> "T"
                else -> "M"
            }
            files[change.path] = ChangedFile(change.path, status, blob, dirty = true)
        }
        return ChangedFilesResult.Changed(files.values.sortedBy { it.path }, dirty = workingTree.isNotEmpty())
    }

    /**
     * A dirty checkout's every uncommitted change to a tracked file against HEAD, with its
     * working-tree blob (none for a deletion) and HEAD's (none for an addition), in path order:
     * empty for a clean checkout. Untracked files don't count, as they don't make it dirty.
     */
    fun uncommittedFiles(): List<UncommittedFile> {
        if (!isDirty()) return emptyList()
        val changes = parseRawDiff(
            git.capture(listOf("diff", "--raw", "-z", "--no-renames", "--no-abbrev", "--ignore-submodules=dirty", "HEAD"))
        )
        // `git diff HEAD` names no blob for a working-tree change that isn't staged.
        val hashed = hashObjects(changes.filter { it.status != "D" && it.dstBlob == null }.map { it.path })
        return changes.map { change ->
            UncommittedFile(
                path = change.path,
                status = change.status,
                blob = if (change.status == "D") null else change.dstBlob ?: hashed[change.path],
                headBlob = change.srcBlob
            )
        }.sortedBy { it.path }
    }

    private fun hasCommit(sha: String): Boolean =
        runCatching { withoutLazyFetch.capture(listOf("cat-file", "-e", "$sha^{commit}")) }.isSuccess

    // Batched so a large change set never exceeds the argument list limit.
    private fun hashObjects(paths: List<String>): Map<String, String> =
        paths.chunked(500).flatMap { batch ->
            batch.zip(git.capture(listOf("hash-object", "--") + batch).lines().filter { it.isNotBlank() })
        }.toMap()

    internal data class RawChange(val path: String, val status: String, val srcBlob: String?, val dstBlob: String?)

    companion object {
        /** How far selection looks beyond the checkout: it deepens a shallow clone once, by this many commits. */
        const val DEEPEN_COMMITS = 100

        /** `git diff --raw -z` records: `:<mode> <mode> <blob> <blob> <status>` and the path. */
        internal fun parseRawDiff(output: String): List<RawChange> {
            val fields = output.split('\u0000')
            val changes = mutableListOf<RawChange>()
            var index = 0
            while (index + 1 < fields.size) {
                val header = fields[index].split(' ')
                if (!fields[index].startsWith(":") || header.size != 5) {
                    index += 1
                    continue
                }
                fun blob(value: String) = value.takeUnless { it.all { char -> char == '0' } }
                changes += RawChange(fields[index + 1], header[4].take(1), blob(header[2]), blob(header[3]))
                index += 2
            }
            return changes
        }
    }
}

// --- Requests ---

/** What the server decided for an invocation, or why it decided nothing. */
internal sealed class TestImpactOutcome {
    /** The project or account doesn't select: nothing was recorded. */
    object NotEnabled : TestImpactOutcome()

    /** A request failed or the checkout couldn't be read: nothing was recorded, every test runs. */
    data class Unavailable(val message: String) : TestImpactOutcome()

    data class Selected(
        val runId: String,
        val requested: Int,
        val selected: Int,
        val skipped: Int,
        val skippedTests: List<SkippedTest>,
        val coverageScope: String? = null
    ) : TestImpactOutcome()

    /**
     * Coverage isn't applied, for [reason]: every test runs, under the recorded impact run.
     * [dirtyPaths] are the tracked files the checkout changed, which the server doesn't echo back,
     * so a `dirty_checkout` fallback can name what made the checkout dirty.
     */
    data class Fallback(
        val runId: String,
        val reason: String?,
        val matchedPath: String?,
        val dirtyPaths: List<String> = emptyList(),
        val coverageScope: String? = null
    ) : TestImpactOutcome()

    /** The impact run the server recorded, which the run's report names. */
    val recordedRunId: String?
        get() = when (this) {
            is Selected -> runId
            is Fallback -> runId
            else -> null
        }

    /** The coverage scope the server's run policy chose, as answered; absent from a server without one. */
    val answeredCoverageScope: String?
        get() = when (this) {
            is Selected -> coverageScope
            is Fallback -> coverageScope
            else -> null
        }

    /** What the build's test tasks apply: the selection's skips, or a run policy's full run. */
    val skips: TestSelectionSkips
        get() = when {
            this is Selected -> TestSelectionSkips.of(skippedTests)
            this is Fallback && reason == RUN_POLICY_ALL_TESTS -> TestSelectionSkips.NONE.copy(runsEveryTest = true)
            else -> TestSelectionSkips.NONE
        }

    companion object {
        /** The fallback of a project whose branch rules run every test on this branch: a full run, a baseline. */
        const val RUN_POLICY_ALL_TESTS = "run_policy_all_tests"
    }
}

/**
 * The baseline and runs requests of `/tests/selective-testing/coverage`. The baseline request only
 * reads and is retried; the runs request records an impact run, so only failures that never
 * reached the server are retried.
 */
internal class TestImpactClient(
    private val baseline: TuistHttpClient,
    private val runs: TuistHttpClient,
    private val baseUrl: String
) {
    /** `scheme` is the root project's name, which Gradle coverage runs record as their scheme. */
    data class GradleBlock(val scheme: String)

    data class BaselineRequest(
        @SerializedName("build_system") val buildSystem: String = "gradle",
        @SerializedName("commit_sha") val commitSha: String,
        @SerializedName("parent_shas") val parentShas: List<String>,
        @SerializedName("ancestor_shas") val ancestorShas: List<String>?,
        val gradle: GradleBlock
    )

    data class BaselineResponse(
        @SerializedName("baseline_sha") val baselineSha: String?,
        val reason: String?,
        @SerializedName("diff_cached") val diffCached: Boolean?
    )

    data class ChangedFilePayload(
        val path: String,
        val status: String,
        val blob: String?,
        @SerializedName("affected_modules") val affectedModules: List<String>?,
        /** True when the working tree changed the file; absent otherwise, as the CLI sends it. */
        val dirty: Boolean? = null
    )

    data class ModulePayload(val name: String, val skipped: Boolean = false)

    data class UncommittedFilePayload(
        val path: String,
        val status: String,
        val blob: String?,
        @SerializedName("head_blob") val headBlob: String?
    )

    /** The project or account doesn't select (404). */
    class NotEnabledException : IOException("coverage-based test selection isn't enabled for this project")

    data class RunRequest(
        @SerializedName("build_system") val buildSystem: String = "gradle",
        @SerializedName("head_sha") val headSha: String,
        @SerializedName("commit_sha") val commitSha: String?,
        @SerializedName("parent_shas") val parentShas: List<String>,
        @SerializedName("ancestor_shas") val ancestorShas: List<String>?,
        @SerializedName("baseline_sha") val baselineSha: String?,
        @SerializedName("fallback_reason") val fallbackReason: String?,
        @SerializedName("changed_files") val changedFiles: List<ChangedFilePayload>?,
        @SerializedName("changed_files_count") val changedFilesCount: Int?,
        val dirty: Boolean,
        val modules: List<ModulePayload>,
        @SerializedName("git_branch") val gitBranch: String?,
        @SerializedName("tracked_files") val trackedFiles: List<String> = emptyList(),
        /** The project's coverage paths, repository-relative; absent for the whole repository. */
        val paths: List<String>? = null,
        val gradle: GradleBlock,
        /**
         * The server resolves the baseline and diffs the commits' files it stores; no `baseline_sha`
         * or `changed_files`, and `fallback_reason` says why the checkout's files aren't stored.
         */
        @SerializedName("resolve_baseline") val resolveBaseline: Boolean? = null,
        /** A dirty checkout's every uncommitted change to a tracked file, whatever the basis. */
        @SerializedName("uncommitted_files") val uncommittedFiles: List<UncommittedFilePayload>? = null
    )

    data class Counts(val requested: Int, val selected: Int, val skipped: Int)

    data class RunResponse(
        val id: String,
        val outcome: String,
        val reason: String?,
        @SerializedName("matched_path") val matchedPath: String?,
        val counts: Counts?,
        @SerializedName("skipped_tests") val skippedTests: List<SkippedTest>?,
        /** The coverage scope the project's branch rules chose, `test` or `run`; absent without them. */
        @SerializedName("coverage_scope") val coverageScope: String? = null
    )

    fun baseline(request: BaselineRequest): BaselineResponse =
        post(baseline, "baseline", request, replaySafe = true, BaselineResponse::class.java)

    fun run(request: RunRequest): RunResponse =
        post(runs, "runs", request, replaySafe = false, RunResponse::class.java)

    private fun <T> post(client: TuistHttpClient, path: String, body: Any, replaySafe: Boolean, type: Class<T>): T =
        client.execute { config ->
            val url = URI(baseUrl.trimEnd('/')).resolve(
                "/api/projects/${config.accountHandle}/${config.projectHandle}/tests/selective-testing/coverage/$path"
            )
            client.retrying("Test selection $path request", replaySafe) {
                val connection = client.openConnection(url, config)
                try {
                    connection.requestMethod = "POST"
                    connection.doOutput = true
                    connection.setRequestProperty("Content-Type", "application/json")
                    connection.setRequestProperty("Accept", "application/json")
                    OutputStreamWriter(connection.outputStream, Charsets.UTF_8).use { Gson().toJson(body, it) }
                    when (val status = connection.responseCode) {
                        HttpURLConnection.HTTP_OK ->
                            BufferedReader(InputStreamReader(connection.inputStream, Charsets.UTF_8)).use { Gson().fromJson(it, type) }
                        HttpURLConnection.HTTP_UNAUTHORIZED -> throw TokenExpiredException()
                        // With `resolve_baseline` there's no baseline request to say `not_enabled` first.
                        HttpURLConnection.HTTP_NOT_FOUND -> throw if (path == "runs") NotEnabledException() else
                            IOException("the $path request failed with HTTP $status")
                        else -> throw TuistRetry.statusFailure(connection, status) {
                            IOException("the $path request failed with HTTP $status")
                        }
                    }
                } finally {
                    connection.disconnect()
                }
            }
        }
}

/**
 * Coverage-based test selection for one invocation, as the CLI's `TestImpactSelector` decides it.
 * It publishes the run's history first, with the checked-out commit's files on a server that stores
 * them, so the server's graph has the checkout's commit. A server that stores the commit's files then
 * resolves the baseline and diffs them itself (`resolve_baseline`); when this run's files couldn't be
 * stored, the request says why (`commit_files_pending`, `commit_files_unavailable`). Only a server
 * without commit files (404) gets the baseline request (deepening a shallow clone and sending the
 * checkout's ancestors when the server's history doesn't reach the checkout) and the plugin's own
 * diff. A dirty checkout's uncommitted changes go with every request. It never fails the build: a
 * failed request leaves every test running.
 */
internal class TestImpactSelector(
    private val client: TestImpactClient,
    private val git: TestImpactGit,
    private val gitInfo: GitInfoProvider,
    private val environment: GitHistoryEnvironment,
    private val publishHistory: () -> Unit,
    private val deepenBudgetSeconds: () -> Int,
    private val storeCommitFiles: (CheckedOutCommit) -> CommitFilesStatus = { CommitFilesStatus.Unsupported }
) {
    fun decide(
        rootProject: String,
        modules: List<String>,
        affectedModules: (String) -> List<String>,
        trackedFiles: List<String> = emptyList(),
        paths: List<String> = emptyList()
    ): TestImpactOutcome {
        if (modules.isEmpty()) return TestImpactOutcome.Unavailable("the build runs no test task")
        val checkout = try {
            git.checkedOutCommit()
        } catch (e: Exception) {
            return TestImpactOutcome.Unavailable("the checkout couldn't be read: ${e.message}")
        }
        publishHistory()
        val uncommitted = runCatching { git.uncommittedFiles() }.getOrDefault(emptyList())

        val gradle = TestImpactClient.GradleBlock(rootProject)
        var request = TestImpactClient.RunRequest(
            headSha = gitInfo.commitSha() ?: checkout.sha,
            commitSha = checkout.sha.takeIf { it != gitInfo.commitSha() },
            parentShas = checkout.parentShas,
            ancestorShas = null,
            baselineSha = null,
            fallbackReason = null,
            changedFiles = null,
            changedFilesCount = null,
            dirty = uncommitted.isNotEmpty(),
            modules = modules.map { TestImpactClient.ModulePayload(it) },
            gitBranch = gitInfo.branch(),
            trackedFiles = trackedFiles,
            paths = paths.ifEmpty { null },
            gradle = gradle,
            uncommittedFiles = uncommitted.map { TestImpactClient.UncommittedFilePayload(it.path, it.status, it.blob, it.headBlob) }.ifEmpty { null }
        )
        // The history upload stored the commit's files when it could; otherwise they go up now, once
        // per commit, so the server can diff them.
        request = when (val files = runCatching { storeCommitFiles(checkout) }.getOrElse { CommitFilesStatus.Failed(it.message ?: "") }) {
            CommitFilesStatus.Stored -> request.copy(resolveBaseline = true)
            CommitFilesStatus.Pending -> request.copy(resolveBaseline = true, fallbackReason = "commit_files_pending")
            is CommitFilesStatus.Failed -> {
                logger.debug("Tuist: Coverage-based test selection could not store the commit's files: ${files.message}")
                request.copy(resolveBaseline = true, fallbackReason = "commit_files_unavailable")
            }
            CommitFilesStatus.Unsupported -> when (val diffed = clientDiffed(request, checkout, gradle, affectedModules)) {
                is ClientDiff.Request -> diffed.request
                is ClientDiff.Outcome -> return diffed.outcome
            }
        }

        val response = try {
            client.run(request)
        } catch (_: TestImpactClient.NotEnabledException) {
            return TestImpactOutcome.NotEnabled
        } catch (e: Exception) {
            return TestImpactOutcome.Unavailable(e.message ?: e.javaClass.simpleName)
        }
        return if (response.outcome == "selected") {
            TestImpactOutcome.Selected(
                runId = response.id,
                requested = response.counts?.requested ?: 0,
                selected = response.counts?.selected ?: 0,
                skipped = response.counts?.skipped ?: 0,
                skippedTests = response.skippedTests.orEmpty(),
                coverageScope = response.coverageScope
            )
        } else {
            val dirtyPaths = (uncommitted.map { it.path } + request.changedFiles.orEmpty().filter { it.dirty == true }.map { it.path })
                .distinct()
                .sorted()
            // An outcome this plugin doesn't know is a fallback, so a newer server can add one.
            TestImpactOutcome.Fallback(response.id, response.reason, response.matchedPath, dirtyPaths, response.coverageScope)
        }
    }

    private sealed class ClientDiff {
        data class Request(val request: TestImpactClient.RunRequest) : ClientDiff()
        data class Outcome(val outcome: TestImpactOutcome) : ClientDiff()
    }

    /** Against a server without commit files: the baseline request, then the plugin's own diff from it. */
    private fun clientDiffed(
        base: TestImpactClient.RunRequest,
        checkout: CheckedOutCommit,
        gradle: TestImpactClient.GradleBlock,
        affectedModules: (String) -> List<String>
    ): ClientDiff {
        val remoteAllowed = environment.remoteAccess(coverage = true) != GitHistoryRemoteAccess.NONE
        val refs = listOfNotNull(gitInfo.ref()?.takeIf { it.startsWith("refs/pull/") }, environment.baseBranch() ?: gitInfo.branch())
            .distinct()
        val budget by lazy(deepenBudgetSeconds)

        var ancestors: List<String>? = null
        var baseline = try {
            client.baseline(TestImpactClient.BaselineRequest(commitSha = checkout.sha, parentShas = checkout.parentShas, ancestorShas = null, gradle = gradle))
        } catch (e: Exception) {
            return ClientDiff.Outcome(TestImpactOutcome.Unavailable(e.message ?: e.javaClass.simpleName))
        }
        // The server's history may reach the checkout only through commits it hasn't seen, when the
        // history couldn't be published or the publish is off: it then walks from the ancestors.
        if (baseline.baselineSha == null && baseline.reason == "history_unknown") {
            git.deepen(refs, budget, remoteAllowed)
            ancestors = git.ancestorShas(ANCESTOR_LIMIT)
            baseline = try {
                client.baseline(TestImpactClient.BaselineRequest(commitSha = checkout.sha, parentShas = checkout.parentShas, ancestorShas = ancestors, gradle = gradle))
            } catch (e: Exception) {
                return ClientDiff.Outcome(TestImpactOutcome.Unavailable(e.message ?: e.javaClass.simpleName))
            }
        }
        if (baseline.baselineSha == null && baseline.reason == "not_enabled") return ClientDiff.Outcome(TestImpactOutcome.NotEnabled)

        var request = base.copy(
            ancestorShas = ancestors,
            baselineSha = baseline.baselineSha,
            fallbackReason = if (baseline.baselineSha == null) baseline.reason ?: "no_baseline" else null
        )
        val baselineSha = baseline.baselineSha
        if (baselineSha != null) {
            // A dirty checkout's diff is its own, so the server never has it. Untracked files don't
            // make it dirty, as they don't make a coverage run dirty.
            val dirty = git.isDirty()
            if (baseline.diffCached != true || dirty) {
                request = when (val result = runCatching { git.changedFiles(baselineSha, refs, budget, remoteAllowed) }
                    .getOrElse { ChangedFilesResult.HistoryUnavailable(it.message ?: "the checkout couldn't be diffed") }) {
                    is ChangedFilesResult.HistoryUnavailable -> {
                        logger.debug("Tuist: Coverage-based test selection has no history to diff: ${result.reason}")
                        request.copy(baselineSha = null, fallbackReason = "history_unavailable")
                    }
                    is ChangedFilesResult.Changed -> request.copy(
                        changedFiles = result.files.take(CHANGED_FILES_LIMIT).map {
                            TestImpactClient.ChangedFilePayload(it.path, it.status, it.blob, affectedModules(it.path), dirty = it.dirty.takeIf { dirty -> dirty })
                        },
                        changedFilesCount = result.files.size,
                        dirty = result.dirty || request.dirty
                    )
                }
            }
        }
        return ClientDiff.Request(request)
    }

    companion object {
        private val logger = Logging.getLogger(TestImpactSelector::class.java)

        /** How many of the checkout's ancestors the server accepts. */
        const val ANCESTOR_LIMIT = 200

        /** How many changed files the server accepts; past that it records `diff_too_large`. */
        const val CHANGED_FILES_LIMIT = 5_000

        /** Up to five of the files that made the checkout dirty, so a CI log shows the cause. */
        fun dirtyDetail(paths: List<String>): String? {
            if (paths.isEmpty()) return null
            val shown = paths.sorted().take(5)
            val rest = paths.size - shown.size
            return shown.joinToString(", ") + (if (rest > 0) " and $rest more" else "")
        }
    }
}

/** What one build needs to select its tests, from the build's configuration. */
internal data class TestSelectionInvocation(
    val serverUrl: String,
    val project: String?,
    val useEnvironmentProxy: Boolean,
    val rootDirectory: File,
    val rootProjectName: String,
    /** Each module's test source directories relative to the root project's. */
    val moduleTestDirectories: Map<String, List<String>>,
    /** The project's tracked-file patterns, relative to the root project, `!` before an exclusion. */
    val trackedFiles: List<String> = emptyList(),
    /** The project's coverage paths, relative to the root project (`CoveragePaths.of`). */
    val coveragePaths: List<String> = emptyList()
) {
    /** The publisher of the history [decide] published before its baseline request, once it has. */
    var historyPublisher: GitHistoryPublisher? = null
        private set

    fun decide(modules: List<String>, isCi: Boolean = EnvironmentCIDetector().isCi()): TestImpactOutcome =
        try {
            val httpClients = TuistHttpClients(useEnvironmentProxy = useEnvironmentProxy)
            val configurationProvider = ServerConfigurationProvider(
                project = project,
                serverUrl = serverUrl,
                projectDir = rootDirectory,
                httpClients = httpClients
            )
            val baseUrl = configurationProvider.resolvedServerUrl.toString()
            val repository = File(ProcessGitRunner(rootDirectory).capture(listOf("rev-parse", "--show-toplevel")).trim())
            // At the top level, where the paths `git diff` names resolve.
            val git = TestImpactGit(repository)
            val rootRelative = rootDirectory.canonicalFile.relativeTo(repository.canonicalFile).invariantSeparatorsPath
            val affected = AffectedModules(rootRelative, moduleTestDirectories, modules.toSet())
            val historyClient = TuistHttpClient(configurationProvider, httpClients, connectTimeoutMs = 10_000, readTimeoutMs = 10_000)
            val history = GitHistoryService(httpClient = historyClient, baseUrl = baseUrl)
            val gitInfo = ProcessGitInfoProvider(gitCommandRunner = { args -> ProcessGitRunner(rootDirectory).capture(args).lineSequence().first().trim() })
            val publisher = GitHistoryPublisher(
                collect = { history.collect(gitInfo, rootDirectory, isCi, coverage = true) },
                // With the checked-out commit's files, which the server resolves the baseline and diffs from.
                upload = { history.sync(it, repository, coverage = true, isCi = isCi) }
            )
            historyPublisher = publisher
            TestImpactSelector(
                client = TestImpactClient(
                    // The CLI's budgets: the baseline is a quick lookup, the runs request applies the rules.
                    baseline = TuistHttpClient(configurationProvider, httpClients, connectTimeoutMs = 2_000, readTimeoutMs = 2_000),
                    runs = TuistHttpClient(configurationProvider, httpClients, connectTimeoutMs = 10_000, readTimeoutMs = 30_000),
                    baseUrl = baseUrl
                ),
                git = git,
                gitInfo = gitInfo,
                environment = GitHistoryEnvironment(System.getenv()),
                // The report reuses it through `GitHistoryHandoff` instead of publishing again.
                publishHistory = { runCatching { publisher.publish() } },
                deepenBudgetSeconds = { history.settings().deepenBudgetSeconds },
                // Once per commit: the publish may have stored them, and the report won't send them again.
                storeCommitFiles = { checkout ->
                    publisher.storeCommitFiles(checkout.sha) {
                        history.storeCommitFiles(checkout.sha, checkout.parentShas, gitInfo.remoteUrlOrigin(), repository, isCi)
                    }
                }
            ).decide(
                rootProjectName,
                modules,
                affected::of,
                TrackedFiles.repositoryRelative(trackedFiles, rootRelative),
                CoveragePaths.repositoryRelative(coveragePaths, rootRelative)
            )
        } catch (e: Exception) {
            TestImpactOutcome.Unavailable(e.message ?: e.javaClass.simpleName)
        }

    companion object {
        const val RUN_POLICY_MESSAGE =
            "Tuist: Every test runs, as the project's branch rules decide for this branch; test tasks run even when up to date or in the build cache."

        /** Logs what selection decided, as the CLI prints it. */
        fun log(outcome: TestImpactOutcome, logger: Logger) {
            when (outcome) {
                TestImpactOutcome.NotEnabled -> logger.info("Tuist: Coverage-based test selection isn't enabled for this project; every test runs.")
                is TestImpactOutcome.Unavailable -> logger.warn(
                    "Tuist: Coverage-based test selection is unavailable, every test runs: ${outcome.message}"
                )
                is TestImpactOutcome.Fallback -> if (outcome.reason == TestImpactOutcome.RUN_POLICY_ALL_TESTS) {
                    logger.lifecycle(RUN_POLICY_MESSAGE)
                } else {
                    // A dirty checkout that turns selection off is easy to miss above the test output,
                    // so it warns with what made it dirty, unless that's the path the server named.
                    val dirty = if (outcome.dirtyPaths == listOfNotNull(outcome.matchedPath)) null
                    else TestImpactSelector.dirtyDetail(outcome.dirtyPaths)
                    val message = "Tuist: Coverage-based test selection not applied: ${outcome.reason ?: "unknown reason"}" +
                        (outcome.matchedPath?.let { " ($it)" } ?: "") + "; every test runs." +
                        (dirty?.let { " Uncommitted changes in the checkout: $it." } ?: "")
                    if (dirty != null) logger.warn(message) else logger.lifecycle(message)
                }
                is TestImpactOutcome.Selected -> {
                    logger.lifecycle(
                        "Tuist: Coverage-based test selection: ${outcome.selected} of ${outcome.requested} tests selected, ${outcome.skipped} skipped." +
                            if (outcome.skipped > 0) " TUIST_TEST_SELECTIVE_TESTING=0 runs every test." else ""
                    )
                    val skips = TestSelectionSkips.of(outcome.skippedTests)
                    if (skips.modules.isNotEmpty()) {
                        logger.lifecycle("Tuist: No test selected in ${skips.modules.joinToString(", ")}, so their test tasks are skipped.")
                    }
                }
            }
        }
    }
}

/**
 * Decides the selection of an unsharded build that runs test tasks, during configuration, so the
 * test tasks' filters are configured before execution and are part of their build cache keys.
 * Gradle obtains it again on every build that could reuse the configuration cache: an unchanged
 * selection reuses it, a changed one configures the build again.
 */
internal abstract class TuistTestSelectionValueSource : ValueSource<TestSelectionSkips, TuistTestSelectionValueSource.Params> {
    interface Params : ValueSourceParameters {
        val serverUrl: Property<String>
        val tuistProject: Property<String>
        val useEnvironmentProxy: Property<Boolean>
        val rootDirectory: DirectoryProperty
        val rootProjectName: Property<String>
        val modules: ListProperty<String>
        /** Each module and, joined by newlines, its test source directories. */
        val moduleTestDirectories: MapProperty<String, String>
        val trackedFiles: ListProperty<String>
        val coveragePaths: ListProperty<String>
    }

    override fun obtain(): TestSelectionSkips {
        val rootDirectory = parameters.rootDirectory.asFile.get()
        val key = listOf(
            parameters.serverUrl.get(), parameters.tuistProject.orNull, rootDirectory.path, parameters.rootProjectName.get(),
            parameters.modules.get(), parameters.moduleTestDirectories.get(), parameters.trackedFiles.get(),
            parameters.coveragePaths.get()
        )
        // Within one invocation Gradle obtains it again when another input invalidated the
        // configuration cache; the impact run is already recorded, so the decision stands.
        TestSelectionDecision.reuse(key)?.let { return it }
        val record = TestSelectionRecord(rootDirectory)
        record.clear()
        val invocation = TestSelectionInvocation(
            serverUrl = parameters.serverUrl.get(),
            project = parameters.tuistProject.orNull,
            useEnvironmentProxy = parameters.useEnvironmentProxy.get(),
            rootDirectory = rootDirectory,
            rootProjectName = parameters.rootProjectName.get(),
            moduleTestDirectories = parameters.moduleTestDirectories.get().mapValues { it.value.split('\n').filter(String::isNotEmpty) },
            trackedFiles = parameters.trackedFiles.get(),
            coveragePaths = parameters.coveragePaths.get()
        )
        val outcome = invocation.decide(parameters.modules.get())
        TestSelectionInvocation.log(outcome, Logging.getLogger(TuistTestSelectionValueSource::class.java))
        val skips = outcome.skips
        record.write(
            TestSelectionRecord.Content(
                outcome.recordedRunId,
                skips.identifiers,
                invocation.historyPublisher?.let(GitHistoryHandoff::offer),
                outcome.answeredCoverageScope
            )
        )
        TestSelectionDecision.remember(key, skips)
        return skips
    }
}

/**
 * The selection decided in the current invocation, so it records one impact run however often
 * Gradle obtains the value source. [Forget] clears it when the build finishes, whatever its outcome.
 */
internal object TestSelectionDecision {
    @Volatile
    private var decided: Pair<Any, TestSelectionSkips>? = null

    fun reuse(key: Any): TestSelectionSkips? = decided?.takeIf { it.first == key }?.second

    fun remember(key: Any, skips: TestSelectionSkips) {
        decided = key to skips
    }

    fun forget() {
        decided = null
    }

    abstract class Forget : FlowAction<FlowParameters.None> {
        override fun execute(parameters: FlowParameters.None) = forget()
    }
}
