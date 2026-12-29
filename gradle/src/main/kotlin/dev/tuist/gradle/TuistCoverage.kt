package dev.tuist.gradle

import com.google.gson.annotations.SerializedName
import org.gradle.api.Project
import org.gradle.api.file.ConfigurableFileCollection
import org.gradle.api.file.DirectoryProperty
import org.gradle.api.logging.Logging
import org.gradle.api.provider.Property
import org.gradle.api.provider.Provider
import org.gradle.api.tasks.Classpath
import org.gradle.api.tasks.Internal
import org.gradle.api.tasks.compile.AbstractCompile
import org.gradle.api.tasks.testing.Test
import org.gradle.process.CommandLineArgumentProvider
import org.gradle.testing.jacoco.plugins.JacocoTaskExtension
import org.gradle.tooling.events.task.TaskFailureResult
import org.gradle.tooling.events.task.TaskFinishEvent
import org.gradle.tooling.events.task.TaskSkippedResult
import org.gradle.tooling.events.task.TaskSuccessResult
import org.jacoco.core.analysis.Analyzer
import org.jacoco.core.analysis.IClassCoverage
import org.jacoco.core.analysis.ICounter
import org.jacoco.core.analysis.ICoverageVisitor
import org.jacoco.core.data.ExecutionData
import org.jacoco.core.data.ExecutionDataReader
import org.jacoco.core.data.ExecutionDataStore
import org.jacoco.core.data.SessionInfoStore
import java.io.ByteArrayInputStream
import java.io.DataInputStream
import java.io.EOFException
import java.io.File
import java.io.InputStream
import java.io.Serializable
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.security.MessageDigest
import java.util.TreeMap
import java.util.concurrent.Callable
import java.util.jar.Manifest
import java.util.zip.ZipEntry
import java.util.zip.ZipFile
import javax.inject.Inject

/**
 * Configuration for code coverage. When enabled, the plugin applies JaCoCo to every JVM project,
 * measures the code each test task ran, and reports it with the test run, together with which
 * files each test executed (test-scoped evidence) for the tests JUnit Platform runs.
 */
open class CoverageExtension {
    /**
     * Whether test runs measure and report code coverage. When null (default), coverage is off
     * unless the `TUIST_TEST_COVERAGE` environment variable turns it on.
     */
    var enabled: Boolean? = null

    /**
     * Whether the code the Gradle TestKit builds of a test run counts as that test's coverage.
     * When null (default), it does on Gradle 9.7 and later, which run a TestKit build with a Java
     * agent under the configuration cache; earlier versions fail such a build, so their TestKit
     * builds are never given the agent. Set `false` to leave TestKit builds out.
     */
    var testKit: Boolean? = null

    /**
     * The files coverage and coverage-based test selection act on, for a build in a repository
     * that holds other projects: globs (`*`, `**`, `?`, `[...]`) relative to the root project,
     * `!` in front of an exclusion, which wins. Files outside them are left out of the coverage
     * and the per-test evidence, and a change to one neither selects a test nor runs every test.
     * When one pattern includes, the directories of included builds and of projects outside the
     * root project's directory are added. Empty (default) means the whole repository.
     */
    var paths: MutableList<String> = mutableListOf()

    /**
     * What a run with coverage reports: `"run"`, the run's coverage alone, or `"test"`, also which
     * code each test executed, the evidence coverage-based test selection reads. When null
     * (default), `"test"` for a build with the `coverage` selection strategy (even when
     * `TUIST_TEST_SELECTIVE_TESTING` turns selection off) and `"run"` otherwise.
     * `TUIST_TEST_COVERAGE_SCOPE` (`run`/`test`) wins, so CI can record evidence on the default
     * branch only. Other values fail configuration.
     */
    var scope: String? = null
}

internal object CoveragePaths {
    /**
     * The coverage paths relative to the root project: the [configured] patterns and, when one of
     * them includes, the directory of every included build and every project outside the root
     * project's directory ([moduleDirectories], relative to it), whose code the tests run.
     */
    fun of(configured: List<String>, rootDirectory: File, includedBuilds: Collection<File>, moduleDirectories: Collection<String>): List<String> {
        val patterns = configured.map(String::trim).filter { it.isNotEmpty() && it != "!" }
        if (patterns.all { it.startsWith("!") }) return patterns
        val root = rootDirectory.absoluteFile.normalize()
        val dependencies = includedBuilds.mapNotNull { it.absoluteFile.normalize().relativeToOrNull(root)?.invariantSeparatorsPath } +
            moduleDirectories.filter { it == ".." || it.startsWith("../") }
        return (patterns + dependencies.map { if (it.isEmpty()) "**" else "$it/**" }).distinct()
    }

    /** [of] for a build whose included builds are known: after its projects are loaded. */
    fun of(gradle: org.gradle.api.invocation.Gradle, config: TuistGradleConfig): List<String> =
        if (config.coveragePaths.isEmpty()) emptyList()
        else of(config.coveragePaths, gradle.rootProject.rootDir, gradle.includedBuilds.map { it.projectDir }, config.moduleDirectories.values)

    /** [of]'s patterns relative to the repository, where root project's directory is [rootDirectory] (`""` at its root). */
    fun repositoryRelative(patterns: List<String>, rootDirectory: String): List<String> =
        TrackedFiles.repositoryRelative(patterns, rootDirectory).distinct()

    /**
     * The coverage with only the files inside [paths] (repository-relative), and the paths, which
     * the server stores the run under and filters the evidence by; unchanged without paths. The
     * server drops files outside them too; dropping them here saves sending them.
     */
    fun within(coverage: CoveragePayload, paths: List<String>): CoveragePayload {
        if (paths.isEmpty()) return coverage
        val (excludes, includes) = paths.partition { it.startsWith("!") }
        val include = regex(includes)
        val exclude = regex(excludes.map { it.removePrefix("!") })
        return coverage.copy(
            files = coverage.files?.filter { file ->
                (include == null || include.matches(file.path)) && (exclude == null || !exclude.matches(file.path))
            },
            paths = paths
        )
    }

    private fun regex(globs: List<String>): Regex? =
        if (globs.isEmpty()) null else Regex(globs.joinToString("|", "(?:", ")") { globRegex(it) })

    /**
     * A glob as the server translates it (`Tuist.Tests.Coverage.ExcludedPaths`): `*` and `?` stay
     * within a directory, `**` at the start of a directory matches any number of them, `[...]` is
     * a class (`!` or `^` negating it), `\` escapes. A glob that is no valid pattern is literal.
     */
    private fun globRegex(glob: String): String {
        val out = StringBuilder()
        var i = 0
        var atSegmentStart = true
        while (i < glob.length) {
            val c = glob[i]
            when {
                atSegmentStart && glob.startsWith("**/", i) -> { out.append("(?:.*/)?"); i += 3; continue }
                atSegmentStart && glob.startsWith("**", i) && i + 2 == glob.length -> { out.append(".*"); i += 2; continue }
                glob.startsWith("**", i) -> { out.append("[^/]*"); i += 2 }
                c == '*' -> { out.append("[^/]*"); i++ }
                c == '?' -> { out.append("[^/]"); i++ }
                c == '/' -> { out.append('/'); i++; atSegmentStart = true; continue }
                c == '\\' && i + 1 < glob.length -> { out.append(Regex.escape(glob[i + 1].toString())); i += 2 }
                c == '[' && glob.indexOf(']', i + 1) > i + 1 -> {
                    val end = glob.indexOf(']', i + 1)
                    var cls = glob.substring(i + 1, end)
                    val negated = cls.startsWith("!") || cls.startsWith("^")
                    if (negated) cls = cls.substring(1)
                    out.append('[').append(if (negated) "^" else "").append(cls.replace(Regex("[\\\\\\[^]")) { "\\" + it.value }).append(']')
                    i = end + 1
                }
                else -> { out.append(Regex.escape(c.toString())); i++ }
            }
            atSegmentStart = false
        }
        return runCatching { Regex(out.toString()); out.toString() }.getOrElse { Regex.escape(glob) }
    }
}

internal object CoverageSettings {
    const val ENVIRONMENT_VARIABLE = "TUIST_TEST_COVERAGE"
    const val SCOPE_ENVIRONMENT_VARIABLE = "TUIST_TEST_COVERAGE_SCOPE"

    /** The environment variable wins over the build's setting, so a CI job can turn coverage on or off. */
    fun enabled(environmentValue: String?, extensionValue: Boolean?): Boolean =
        when (environmentValue?.trim()?.lowercase()) {
            "1", "true", "yes" -> true
            "0", "false", "no" -> false
            else -> extensionValue ?: false
        }

    /**
     * Whether coverage is scoped to tests; the environment variable wins over the build's
     * `coverage { scope }`, which wins over the default, `test` when [selectsByCoverage].
     */
    fun testScope(environmentValue: String?, extensionValue: String?, selectsByCoverage: Boolean): Boolean =
        explicitTestScope(environmentValue, extensionValue) ?: selectsByCoverage

    /**
     * Whether the build set its scope to tests itself, through the environment variable or
     * `coverage { scope }`; null when it set none, so the server's run policy can choose it.
     */
    fun explicitTestScope(environmentValue: String?, extensionValue: String?): Boolean? {
        val value = environmentValue?.trim()?.lowercase()?.ifEmpty { null } ?: extensionValue?.trim()?.lowercase()?.ifEmpty { null }
        return when (value) {
            null -> null
            "test" -> true
            "run" -> false
            else -> throw org.gradle.api.GradleException("Tuist: Unknown coverage scope '$value'; use \"run\" or \"test\".")
        }
    }

    /**
     * Whether the run reports per-test evidence: a scope the build set itself wins, then the
     * `coverage_scope` the server's run policy answered (`test` or `run`; any other value is
     * ignored, as the set may grow), then the build's default.
     */
    fun recordsEvidence(configured: Boolean, explicit: Boolean, serverScope: String?): Boolean =
        if (explicit) configured else when (serverScope) {
            "test" -> true
            "run" -> false
            else -> configured
        }
}

/** What a test task needs measured, recorded when Gradle decides to run it or restore its outputs. */
data class CoverageTaskRecord(
    val taskPath: String,
    val module: String,
    /** Null when JaCoCo is off for the task, so its tests run unmeasured. */
    val execFile: File?,
    val evidenceDirectory: File,
    val classpath: List<File>,
    val testClassesDirs: List<File>,
    /** The task's `--tests` filters: the caller narrowed it. Build-script filters define the suite. */
    val commandLineFilters: List<String>,
    val failFast: Boolean
) : Serializable

/** How a test task ended, read from its completion event. */
enum class CoverageTaskOutcome {
    /** Its actions ran, whether its tests passed or failed. */
    EXECUTED,

    /** Up to date, or loaded from the build cache: its tests did not run in this build. */
    RESTORED,

    /** It had no test classes. */
    NO_SOURCE,

    /** Skipped some other way, such as by `onlyIf` or a shard. */
    SKIPPED;

    companion object {
        fun of(event: TaskFinishEvent): CoverageTaskOutcome =
            when (val result = event.result) {
                is TaskSuccessResult -> if (result.isUpToDate || result.isFromCache) RESTORED else EXECUTED
                is TaskFailureResult -> EXECUTED
                is TaskSkippedResult -> if (result.skipMessage == "NO-SOURCE") NO_SOURCE else SKIPPED
                else -> SKIPPED
            }
    }
}

/**
 * Loads the listener jar into a test JVM, where the JUnit Platform finds it as a service, and
 * tells it where to write evidence. The jar is an input by content; the directory is local state,
 * so neither its path nor its contents reach the task's cache key.
 */
abstract class CoverageListenerArguments : CommandLineArgumentProvider {
    @get:Classpath
    abstract val listener: ConfigurableFileCollection

    @get:Internal
    abstract val directory: DirectoryProperty

    /** Whether TestKit builds may get the agent: turned on, and a Gradle that runs them with one. It changes only evidence, local state. */
    @get:Internal
    abstract val testKit: Property<Boolean>

    /** The test task's runtime classpath, which tells whether its tests use TestKit. */
    @get:Internal
    abstract val testRuntime: ConfigurableFileCollection

    /** The test task's classes, read for the `org.gradle.jvmargs` its tests give their TestKit builds. */
    @get:Internal
    abstract val testClasses: ConfigurableFileCollection

    /** Whether the test task sets the test JVM's `org.gradle.jvmargs`, to which the agent is appended. */
    @get:Internal
    abstract val ownJvmArguments: Property<Boolean>

    /** Whether the test task leaves TestKit builds out with its `tuist.coverage.testkit=false` system property. */
    @get:Internal
    abstract val optedOut: Property<Boolean>

    @get:Internal
    abstract val taskPath: Property<String>

    @Transient
    private var capturing: Boolean? = null

    override fun asArguments(): Iterable<String> = listOfNotNull(
        "-javaagent:${listener.singleFile.absolutePath}",
        "-D$EVIDENCE_DIRECTORY_PROPERTY=${directory.get().asFile.absolutePath}",
        "-D$TEST_KIT_SUPPORTED_PROPERTY=true".takeIf { capturesTestKit() }
    )

    /**
     * Whether the TestKit builds of the task's tests get the agent. The agent reaches them through
     * the test JVM's `org.gradle.jvmargs`, which takes the place of a TestKit build's own: Gradle
     * reads one value, and a system property of the JVM that starts the build wins over the
     * build's `gradle.properties`. So tests that set it for their builds keep it, and run their
     * builds without the agent, unless the test task sets it, which the agent is appended to.
     */
    fun capturesTestKit(): Boolean = capturing ?: decideTestKit().also { capturing = it }

    private fun decideTestKit(): Boolean {
        if (!testKit.getOrElse(false) || optedOut.getOrElse(false)) return false
        val classpath = testRuntime.files
        if (classpath.none { it.name.startsWith("gradle-test-kit") }) return false
        if (ownJvmArguments.getOrElse(false)) return true
        val pluginClasses = TestTaskCoverage.pluginUnderTestClasspath(classpath).toSet()
        val declared = TestKitJvmArguments.declared((testClasses.files + classpath.filter { it.isDirectory }) - pluginClasses)
            ?: return true
        Logging.getLogger(CoverageListenerArguments::class.java).warn(testKitWarning(taskPath.get(), declared))
        return false
    }

    companion object {
        const val EVIDENCE_DIRECTORY_PROPERTY = "tuist.coverage.evidence.dir"

        /** Set by the plugin; a test task leaves TestKit builds out with `systemProperty("tuist.coverage.testkit", "false")`. */
        const val TEST_KIT_SUPPORTED_PROPERTY = "tuist.coverage.testkit.supported"

        const val TEST_KIT_PROPERTY = "tuist.coverage.testkit"

        /**
         * Why the TestKit builds of [taskPath] run without the agent, and the test task setting
         * that records them: the [values] its tests give `org.gradle.jvmargs`, set on the task.
         */
        fun testKitWarning(taskPath: String, values: List<String>): String {
            val name = taskPath.substringAfterLast(':')
            val project = taskPath.substringBeforeLast(':').ifEmpty { ":" }
            val script = if (project == ":") "the root project's build script" else "the build script of $project"
            val value = values.joinToString(" ").ifEmpty { "<the arguments your tests set>" }
            return """
                |Tuist: Coverage leaves out the code that the Gradle TestKit builds of $taskPath run.
                |Its tests set org.gradle.jvmargs for those builds ($value), and coverage passes its agent to TestKit builds through the same property, which would replace yours.
                |To record that code, set the same arguments on the test task in $script, and the agent is added to them:
                |    tasks.named<Test>("$name") {
                |        systemProperty("org.gradle.jvmargs", "$value")
                |    }
                |To leave TestKit builds out without this warning, set coverage { testKit = false } in settings.gradle.kts.
            """.trimMargin()
        }

        /** The first Gradle that runs a TestKit build with a third-party Java agent under the configuration cache. */
        val TEST_KIT_MINIMUM_GRADLE: org.gradle.util.GradleVersion = org.gradle.util.GradleVersion.version("9.7")

        /**
         * TestKit runs the Gradle of the build that runs the tests, unless a test names another
         * with `withGradleVersion`, so that build's version decides.
         */
        fun testKitSupported(enabled: Boolean, gradle: org.gradle.util.GradleVersion = org.gradle.util.GradleVersion.current()): Boolean =
            enabled && gradle.baseVersion >= TEST_KIT_MINIMUM_GRADLE
    }
}

/**
 * The `org.gradle.jvmargs` a test task's tests give their TestKit builds, found in its classes and
 * resources: a `gradle.properties` line, or a string constant a test writes one from.
 */
internal object TestKitJvmArguments {
    private val key = "org.gradle.jvmargs".toByteArray()

    /** The values set after the property's name, or null when no file names it. */
    fun declared(roots: Collection<File>): List<String>? {
        var mentioned = false
        val values = linkedSetOf<String>()
        for (root in roots.filter { it.isDirectory }) {
            for (file in root.walkTopDown().filter { it.isFile }) {
                val bytes = try {
                    file.readBytes()
                } catch (_: Exception) {
                    continue
                }
                var index = indexOf(bytes, 0)
                while (index >= 0) {
                    mentioned = true
                    value(bytes, index + key.size)?.let(values::add)
                    index = indexOf(bytes, index + key.size)
                }
            }
        }
        return if (mentioned) values.toList() else null
    }

    // The text after `=` (or `:`) up to the line's end or the end of the string constant.
    private fun value(bytes: ByteArray, start: Int): String? {
        var index = start
        while (index < bytes.size && (bytes[index] == ' '.code.toByte() || bytes[index] == '\t'.code.toByte())) index++
        if (index >= bytes.size || (bytes[index] != '='.code.toByte() && bytes[index] != ':'.code.toByte())) return null
        val begin = ++index
        while (index < bytes.size && bytes[index] in 0x20..0x7E && bytes[index] != '"'.code.toByte() && bytes[index] != '\\'.code.toByte()) index++
        return String(bytes, begin, index - begin, Charsets.US_ASCII).trim().ifEmpty { null }
    }

    private fun indexOf(bytes: ByteArray, from: Int): Int {
        outer@ for (index in from..bytes.size - key.size) {
            for (offset in key.indices) if (bytes[index + offset] != key[offset]) continue@outer
            return index
        }
        return -1
    }
}

internal object CoverageListenerJar {
    private const val RESOURCE = "/dev/tuist/gradle/tuist-coverage-listener.jar"

    private val bytes: ByteArray? by lazy {
        CoverageListenerJar::class.java.getResourceAsStream(RESOURCE)?.use(InputStream::readBytes)
    }

    /** Where the jar lives under the Gradle user home, named by its content. */
    fun file(gradleUserHome: File): File? {
        val content = bytes ?: return null
        val digest = MessageDigest.getInstance("SHA-256").digest(content).joinToString("") { "%02x".format(it) }
        return File(gradleUserHome, "caches/tuist/coverage-listener/${digest.take(16)}.jar")
    }

    /** Writes the jar when it is missing, such as on a configuration-cache hit after the Gradle user home was cleaned. */
    fun ensure(file: File) {
        if (file.isFile) return
        val content = bytes ?: return
        file.parentFile.mkdirs()
        val temporary = File.createTempFile("tuist-coverage-listener", ".jar", file.parentFile)
        temporary.writeBytes(content)
        Files.move(temporary.toPath(), file.toPath(), StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE)
    }
}

internal object TestTaskCoverage {
    /**
     * The task's `--tests` patterns, which Gradle keeps apart from the build script's filters only
     * in its internal filter type. Unavailable, a narrowed run reads as a full one, as before.
     */
    private fun commandLineFilters(test: Test): List<String> =
        try {
            (test.filter as? org.gradle.api.internal.tasks.testing.filter.DefaultTestFilter)
                ?.commandLineIncludePatterns?.toList().orEmpty()
        } catch (_: LinkageError) {
            emptyList()
        }

    /** Applies JaCoCo to the JVM projects. A project that applies it itself keeps its own settings. */
    fun applyJacoco(project: Project) {
        project.pluginManager.withPlugin("java-base") { project.pluginManager.apply("jacoco") }
    }

    /**
     * Records the source files each compile task (Java, Groovy, Scala, Kotlin, Android's) compiles
     * into its output directories, so a class maps to the file it was compiled from even when
     * another file shares its package and name, such as a test copy of a main class. Recorded in
     * `onlyIf`, so compilations that are up to date or come from the build cache count too.
     */
    fun recordCompilations(project: Project, insights: Provider<TuistTestInsightsService>) {
        project.tasks.configureEach {
            if (this !is AbstractCompile && !javaClass.name.startsWith("org.jetbrains.kotlin.gradle.tasks.KotlinCompile")) return@configureEach
            val sources = inputs.sourceFiles
            val outputs = outputs.files
            usesService(insights)
            onlyIf {
                insights.get().registerCompilation(outputs.files, sources.files)
                true
            }
        }
    }

    fun configure(
        task: Test,
        project: Project,
        module: String,
        insights: Provider<TuistTestInsightsService>,
        testKit: Boolean = true
    ) {
        val listenerJar = CoverageListenerJar.file(project.gradle.gradleUserHomeDir)
        val evidenceDirectory = project.layout.buildDirectory.dir("tuist/coverage/${task.name}")
        // Read once the build script configured JaCoCo, which may happen after this runs.
        val execFile: Provider<File> = project.provider {
            task.extensions.findByType(JacocoTaskExtension::class.java)?.takeIf { it.isEnabled }?.destinationFile
        }
        val taskPath = task.path

        task.localState.register(evidenceDirectory)
        val arguments = listenerJar?.let {
            CoverageListenerJar.ensure(it)
            project.objects.newInstance(CoverageListenerArguments::class.java).apply {
                listener.from(it)
                directory.set(evidenceDirectory)
                this.testKit.set(CoverageListenerArguments.testKitSupported(testKit))
                // Read when used: the `java` plugin sets the task's classpath after this runs.
                testRuntime.from(Callable { task.classpath })
                testClasses.from(Callable { task.testClassesDirs })
                ownJvmArguments.set(project.provider { task.systemProperties.containsKey("org.gradle.jvmargs") })
                optedOut.set(project.provider { task.systemProperties[CoverageListenerArguments.TEST_KIT_PROPERTY]?.toString().equals("false", ignoreCase = true) })
                this.taskPath.set(task.path)
                task.jvmArgumentProviders.add(this)
            }
        }

        // Evaluated before Gradle decides whether to execute the task or restore its outputs, so
        // the test tasks that are up to date or come from the build cache are recorded too.
        task.onlyIf {
            val test = it as Test
            listenerJar?.let(CoverageListenerJar::ensure)
            insights.get().registerCoverageTask(
                CoverageTaskRecord(
                    taskPath = taskPath,
                    module = module,
                    execFile = execFile.orNull,
                    evidenceDirectory = evidenceDirectory.get().asFile,
                    classpath = test.classpath.files.toList(),
                    testClassesDirs = test.testClassesDirs.files.toList(),
                    commandLineFilters = commandLineFilters(test),
                    failFast = test.failFast
                )
            )
            true
        }
        val projectDirectory = project.projectDir
        val jacocoExtension: Provider<JacocoTaskExtension> = project.provider {
            task.extensions.findByType(JacocoTaskExtension::class.java)
        }
        task.doFirst {
            evidenceDirectory.get().asFile.deleteRecursively()
            val classpath = (this as Test).classpath.files
            // The plugin under test's classes run only in the TestKit builds, so they are measured
            // only when those builds get the agent; otherwise they would read as never run.
            val pluginClasses = if (arguments?.capturesTestKit() == true) pluginUnderTestClasspath(classpath) else emptyList()
            if (pluginClasses.isNotEmpty()) insights.get().addCoverageClasspath(taskPath, pluginClasses)
            // Once the classes exist, before the test JVM starts. The patterns follow from the
            // classpath, which is already an input, so leaving them out of the cache key is safe.
            val jacoco = jacocoExtension.orNull
            // Java 9 and later read arguments from a file, so the agent's options can be any length
            // when the agent's argument can be found to move it there.
            val agent = jvmArgumentProviders.indexOfFirst { (it as? org.gradle.api.Named)?.name == "jacocoAgent" }
            val argumentFile = javaVersion.isJava9Compatible && agent >= 0
            if (jacoco != null && jacoco.isEnabled && jacoco.includes.isNullOrEmpty()) {
                repositoryIncludes(projectDirectory, classpath + pluginClasses, if (argumentFile) Int.MAX_VALUE else MAX_AGENT_ARGUMENT_LENGTH)
                    .takeIf { it.isNotEmpty() }?.let { jacoco.includes = it }
            }
            if (argumentFile) moveLongJacocoArgumentToFile(this, agent)
        }
    }

    /**
     * Passes the JaCoCo agent's argument to the test JVM as an argument file (`@file`) when it is
     * too long for the command line: Linux refuses an argument past 128 KiB and Windows a command
     * line past 32 KiB, and many `includes` easily get there. The JaCoCo plugin adds the argument
     * through the provider named `jacocoAgent`, at [index].
     */
    private fun moveLongJacocoArgumentToFile(task: Test, index: Int) {
        val providers = task.jvmArgumentProviders
        val argument = providers[index].asArguments().singleOrNull() ?: return
        if (argument.length <= MAX_AGENT_ARGUMENT_LENGTH) return
        // Inside quotes, an argument file reads `\` as an escape.
        val file = File(task.temporaryDir, "jacoco-agent.args")
        file.writeText("\"" + argument.replace("\\", "\\\\").replace("\"", "\\\"") + "\"\n")
        val path = file.absolutePath
        providers[index] = CommandLineArgumentProvider { listOf("@$path") }
    }

    /**
     * JaCoCo `includes` patterns for the packages of the repository's own classes on [classpath],
     * so the agent instruments neither dependencies nor the JDK, Gradle and test frameworks, whose
     * coverage is never reported. Empty outside a Git checkout, which instruments everything.
     * `a.b.*` also matches `a.b.c`, so a package a dependency on [classpath] has classes in, or
     * under, is named class by class instead: a stand-in such as `android.content.Intent` then
     * instruments that one class, not the whole framework package Robolectric loads. Past
     * [maxLength], for an agent argument that cannot go into an argument file, such a package is
     * named whole when the repository has at least as many classes in and under it as its
     * dependencies (Hilt's `hilt_aggregated_deps`, not `android.content`), and failing that,
     * nothing is.
     */
    fun repositoryIncludes(directory: File, classpath: Collection<File>, maxLength: Int = Int.MAX_VALUE): List<String> {
        val root = generateSequence(directory.absoluteFile) { it.parentFile }.firstOrNull { File(it, ".git").exists() }
            ?: return emptyList()
        val repository = CoverageRepository(root, emptyList()) { emptyMap() }
        val (own, dependencies) = classpath.partition(repository::isOwnOutput)
        val classNames = own.flatMap(::classNames).filter { !it.startsWith("META-INF/") && !it.endsWith("module-info") }.distinct()
        val byPackage = classNames.groupBy { it.substringBeforeLast('/', "") }
        // Classes in and under each package: `name.*` reaches a dependency class exactly when
        // `name` has dependency classes.
        fun MutableMap<String, Int>.add(name: String, count: Int) {
            for (it in generateSequence(name) { it.substringBeforeLast('/', "").takeIf(String::isNotEmpty) }) merge(it, count, Int::plus)
        }
        val reached = HashMap<String, Int>()
        for (dependency in dependencies) {
            for ((name, count) in packagesOf(dependency)) reached.add(name, count)
        }
        val ownClasses = HashMap<String, Int>()
        for ((name, members) in byPackage) ownClasses.add(name, members.size)
        fun patterns(wildcardSafe: (String) -> Boolean): List<String> {
            val patterns = mutableListOf<String>()
            for ((name, members) in byPackage) {
                val covered = generateSequence(name.substringBeforeLast('/', "")) { it.substringBeforeLast('/', "") }
                    .takeWhile { it.isNotEmpty() }
                    .any { it in byPackage && wildcardSafe(it) }
                when {
                    covered -> {}
                    name.isNotEmpty() && wildcardSafe(name) -> patterns += "${name.replace('/', '.')}.*"
                    else -> members.mapTo(patterns) { it.replace('/', '.') }
                }
            }
            return patterns.sorted()
        }
        fun List<String>.fits() = sumOf { it.length + 1 } <= maxLength
        // Instrumenting a dependency's classes in a shared package costs execution data, not
        // correctness, and without patterns everything is instrumented.
        return patterns { it !in reached }.takeIf { it.fits() }
            ?: patterns { (ownClasses[it] ?: 0) >= (reached[it] ?: 0) }.takeIf { it.fits() }
            ?: emptyList()
    }

    /** Below Linux's 128 KiB limit on one argument and Windows' 32 KiB command line. */
    private const val MAX_AGENT_ARGUMENT_LENGTH = 16 * 1024

    /**
     * The classpath Gradle TestKit's `withPluginClasspath()` injects into the builds a test task's
     * tests run, which the `java-gradle-plugin` lists in `plugin-under-test-metadata.properties`
     * on the test classpath: the listener's TestKit daemons run that code, which a separate test
     * source set may not have on its own classpath.
     */
    fun pluginUnderTestClasspath(classpath: Collection<File>): List<File> =
        classpath.asSequence()
            .map { File(it, "plugin-under-test-metadata.properties") }
            .filter { it.isFile }
            .flatMap { metadata ->
                val properties = java.util.Properties()
                try {
                    metadata.inputStream().use(properties::load)
                } catch (_: Exception) {
                    return@flatMap emptySequence()
                }
                properties.getProperty("implementation-classpath").orEmpty().split(File.pathSeparator).asSequence()
            }
            .filter { it.isNotEmpty() }
            .map(::File)
            .filter { it !in classpath }
            .distinct()
            .toList()

    private fun classNames(entry: File): List<String> = when {
        entry.isDirectory -> entry.walkTopDown().filter { it.isFile && it.name.endsWith(".class") }
            .map { it.relativeTo(entry).invariantSeparatorsPath.removeSuffix(".class") }.toList()
        entry.isFile && entry.name.endsWith(".jar") -> try {
            ZipFile(entry).use { zip -> ClassIndex.jarClasses(zip).map { it.first }.toList() }
        } catch (_: Exception) {
            emptyList()
        }
        else -> emptyList()
    }

    /** A dependency jar's packages and their class counts, read once per daemon while the jar is unchanged: test tasks share most of them. */
    private val jarPackages = java.util.concurrent.ConcurrentHashMap<Triple<String, Long, Long>, Map<String, Int>>()

    private fun packagesOf(entry: File): Map<String, Int> {
        fun read() = classNames(entry).filter { !it.startsWith("META-INF/") }.groupingBy { it.substringBeforeLast('/', "") }.eachCount()
        if (!entry.isFile) return read()
        return jarPackages.getOrPut(Triple(entry.absolutePath, entry.length(), entry.lastModified())) { read() }
    }
}

// --- Payloads ---

data class CoveragePayload(
    val tool: String,
    @SerializedName("tool_version") val toolVersion: String,
    val partial: Boolean,
    val files: List<CoverageFilePayload>?,
    @SerializedName("storage_key") val storageKey: String? = null,
    /** The project's coverage paths, repository-relative; absent for the whole repository. */
    val paths: List<String>? = null
)

data class CoverageFilePayload(
    val path: String,
    @SerializedName("git_blob_id") val gitBlobId: String?,
    val targets: List<String>,
    @SerializedName("is_test") val isTest: Boolean,
    @SerializedName("covered_lines") val coveredLines: Int,
    @SerializedName("executable_lines") val executableLines: Int,
    @SerializedName("line_numbers") val lineNumbers: List<Int>,
    @SerializedName("execution_counts") val executionCounts: List<Int>,
    val functions: List<CoverageFunctionPayload>
)

data class CoverageFunctionPayload(
    val name: String,
    @SerializedName("line_number") val lineNumber: Int,
    @SerializedName("execution_count") val executionCount: Int,
    @SerializedName("covered_lines") val coveredLines: Int,
    @SerializedName("executable_lines") val executableLines: Int
)

/** Uploaded evidence names its `storage_key` instead of carrying `paths` and `scopes`. */
data class CoverageEvidencePayload(
    val paths: List<String>?,
    val scopes: List<CoverageEvidenceScope>?,
    @SerializedName("overlapped_tests") val overlappedTests: List<CoverageOverlappedTest>,
    val status: String,
    @SerializedName("storage_key") val storageKey: String? = null
)

/** `lines` is null when the evidence is too large for the report's body with them. */
data class CoverageEvidenceScope(
    val kind: String,
    val module: String,
    val suite: String,
    val name: String,
    val files: List<Int>,
    val lines: List<List<Int>>?
)

/** An uploaded evidence line: an inline scope that names its files by path. */
private data class CoverageEvidenceUploadScope(
    val kind: String,
    val module: String,
    val suite: String,
    val name: String,
    val files: List<String>,
    val lines: List<List<Int>>?
)

data class CoverageOverlappedTest(val module: String, val suite: String, val name: String)

/** What a run reports about its coverage, beside its test results. */
data class CoverageResult(
    val coverage: CoveragePayload,
    val evidence: CoverageEvidencePayload?,
    val onlyTestIdentifiers: List<String>?,
    val skipTestIdentifiers: List<String>?,
    /** Why the coverage is partial, empty when it isn't. */
    val partialReasons: List<String> = emptyList()
)

/** A test the run executed, by module, class and name, as test insights reports it. */
data class CoverageExecutedTest(val module: String, val suite: String?, val name: String)

// --- What a run measured and left out ---

/**
 * Turns the test tasks of one build into the run's coverage: the `run` scope from the JaCoCo
 * execution data of every test task that executed, `suite` and `test` evidence from those tasks,
 * and what the run left out. What a test JVM ran outside every test class, or while tests
 * overlapped, is in no scope.
 *
 * A restored task (up to date or from the build cache) ran no test in this run, so its project
 * is left out, as `-x` leaves it out, and the run is partial: its tests are carried from the
 * evidence of the run that executed them.
 */
internal class GradleCoverage(
    private val repository: CoverageRepository,
    /** Each module's directory relative to the repository's root, `""` for the root. */
    private val moduleDirectories: Map<String, String>,
    private val records: Collection<CoverageTaskRecord>,
    private val outcomes: Map<String, CoverageTaskOutcome>,
    /** The source files each compile task compiled into each of its output directories. */
    private val compiledSources: Map<File, Set<File>>,
    /** Every test task of the build and its module; null when the build cannot know them (Isolated Projects, configuration on demand). */
    private val testTasks: Map<String, String>?,
    private val excludedTaskNames: Collection<String>,
    private val executedTests: List<CoverageExecutedTest>,
    private val modulesWithFailures: Set<String>,
    private val sharded: Boolean,
    /** What coverage-based test selection skipped: `Module` and `Module/Suite/test` identifiers. */
    private val selectionSkips: List<String> = emptyList()
) {
    private val logger = Logging.getLogger(GradleCoverage::class.java)

    fun build(): CoverageResult {
        // A test task restored from the build cache, or up to date, ran no test in this run, so it
        // is left out like one `-x` excluded: its project is named as skipped and its tests are
        // carried from their evidence. Its restored execution data is not measured.
        val measured = records.filter { outcomes[it.taskPath] == CoverageTaskOutcome.EXECUTED }
        val testsByModule = executedTests.groupBy { it.module }
        val unexplained = mutableListOf<String>()
        val restored = records.filter { outcomes[it.taskPath] == CoverageTaskOutcome.RESTORED }
        val executedModules = measured.map { it.module }.toSet()
        val (restoredAlongside, restoredModules) = restored.partition { it.module in executedModules }
        for (record in restoredAlongside) {
            unexplained += "${record.taskPath} was restored while other tests of ${record.module} ran"
        }

        val testRoots = measured.flatMap { it.testClassesDirs }.map { it.absoluteFile }.toSet()
        val classes = ClassIndex(measured.flatMap { it.classpath }.filter(repository::isOwnOutput).distinct())
        val compiled = compiledSources.mapValues { (_, sources) -> sources.mapNotNull(repository::relative).toSet() }
        val analysis = ClassAnalysis(classes, repository, moduleDirectories, testRoots, compiled, measured.flatMap { it.classpath }.distinct())

        val runStore = ExecutionDataStore()
        for (record in measured) {
            val exec = record.execFile
            when {
                exec == null -> {
                    if (testsByModule[record.module].orEmpty().isNotEmpty()) {
                        unexplained += "${record.taskPath} ran its tests without JaCoCo"
                    }
                }
                exec.isFile -> readExecutionData(exec.readBytes(), runStore)
            }
        }
        val files = analysis.measure(runStore)
        if (analysis.mismatchedClasses.isNotEmpty()) {
            val names = analysis.mismatchedClasses.take(MISMATCHES_NAMED).joinToString(", ") { it.replace('/', '.') }
            val more = analysis.mismatchedClasses.size - MISMATCHES_NAMED
            unexplained += "the execution data of ${analysis.mismatchedClasses.size} class(es) does not match the classes on the test classpath: " +
                names + if (more > 0) " and $more more" else ""
        }
        if (analysis.unreadableClasses.isNotEmpty()) {
            unexplained += "${analysis.unreadableClasses.size} class(es) could not be analyzed"
        }

        val narrowed = measured.filter { it.commandLineFilters.isNotEmpty() }.map { it.module }.toSet()
        for (record in measured) {
            if (record.failFast && record.module in modulesWithFailures) {
                unexplained += "${record.taskPath} stopped at its first failure"
            }
        }

        // A test task the build reached is part of the run, whatever its outcome: one its own
        // configuration skipped (disabled, `onlyIf`) is how the build defines its suite, as an
        // Xcode test plan's disabled tests are. Only the tasks the build never reached were left out.
        val ranModules = (records.filter { it.taskPath in outcomes }.map { it.module } +
            testTasks.orEmpty().filterKeys { it in outcomes }.values).toSet()
        // A shard runs what its plan assigned, which the server knows from the plan.
        val leftOut = if (sharded || testTasks == null) {
            emptyMap()
        } else {
            testTasks.entries.groupBy({ it.value }, { it.key }).filterKeys { it !in ranModules }
        }
        val (excluded, unselected) = leftOut.entries.partition { (_, paths) -> paths.all(::isExcluded) }
        val restoredSkips = restoredModules.map { it.module }.distinct().sorted()
        val skipIdentifiers = (excluded.map { it.key } + restoredSkips + selectionSkips).distinct().sorted()

        val onlyIdentifiers = if (narrowed.isNotEmpty() || unselected.isNotEmpty()) {
            measured.map { it.module }.distinct().sorted().flatMap { module ->
                if (module in narrowed) {
                    testsByModule[module].orEmpty().map { identifier(module, it.suite, it.name) }.distinct().sorted()
                } else {
                    listOf(identifier(module))
                }
            }
        } else {
            emptyList()
        }

        val reasons = unexplained +
            narrowed.sorted().map { "--tests narrowed the tests of $it" } +
            unselected.sortedBy { it.key }.map { (module, paths) -> "the build did not run the tests of $module (${paths.sorted().joinToString(", ")})" } +
            excluded.sortedBy { it.key }.map { "-x excluded the tests of ${it.key}" } +
            restoredSkips.map { "the tests of $it were restored from the build cache or up to date, so they did not run" }
        if (reasons.isNotEmpty()) logger.warn("Tuist: The run's coverage is partial: ${reasons.joinToString("; ")}.")
        // Coverage-based test selection skips tests on purpose, so it makes the run partial without a warning.
        val partial = reasons.isNotEmpty() || selectionSkips.isNotEmpty()

        return CoverageResult(
            coverage = CoveragePayload(
                tool = "jacoco",
                toolVersion = jacocoVersion(),
                partial = partial,
                files = repository.payload(files)
            ),
            evidence = evidence(measured, analysis),
            onlyTestIdentifiers = onlyIdentifiers.takeIf { it.isNotEmpty() },
            skipTestIdentifiers = skipIdentifiers.takeIf { it.isNotEmpty() },
            partialReasons = reasons
        )
    }

    // `-x :app:test` names a task by its path; `-x test` names the tasks of that name everywhere.
    private fun isExcluded(taskPath: String): Boolean =
        taskPath in excludedTaskNames || taskPath.substringAfterLast(':') in excludedTaskNames

    private fun evidence(executed: List<CoverageTaskRecord>, analysis: ClassAnalysis): CoverageEvidencePayload? {
        val withAgent = executed.filter { it.execFile?.isFile == true }
        if (withAgent.isEmpty()) return null

        val scopes = mutableListOf<Pair<CoverageScopeKey, Map<String, Set<Int>>>>()
        val overlapped = linkedSetOf<CoverageOverlappedTest>()
        var failed = false

        for ((module, moduleRecords) in withAgent.groupBy { it.module }) {
            val segments = LinkedHashMap<CoverageScopeKey, ExecutionDataStore>()
            for (record in moduleRecords) {
                val files = record.evidenceDirectory.listFiles { file -> file.name.endsWith(".evidence") }.orEmpty().sortedBy { it.name }
                for (file in files) {
                    try {
                        EvidenceFile.read(file) { segment ->
                            when (segment) {
                                is EvidenceFile.Segment -> readExecutionData(
                                    segment.data,
                                    segments.getOrPut(CoverageScopeKey(segment.kind, module, segment.suite, segment.name)) { ExecutionDataStore() }
                                )
                                is EvidenceFile.Overlapped -> overlapped += CoverageOverlappedTest(module, segment.suite, segment.name)
                            }
                        }
                    } catch (e: Exception) {
                        logger.info("Tuist: The coverage evidence in ${file.name} could not be read: ${e.message}")
                        failed = true
                    }
                }
            }
            segments.forEach { (key, store) -> scopes += key to analysis.executed(store) }
        }

        val paths = scopes.flatMap { it.second.keys }.distinct().sorted()
        val index = paths.withIndex().associate { it.value to it.index }
        return CoverageEvidencePayload(
            paths = paths,
            scopes = scopes.map { (key, files) ->
                val sorted = files.keys.sorted()
                CoverageEvidenceScope(
                    kind = key.kind,
                    module = key.module,
                    suite = key.suite,
                    name = key.name,
                    files = sorted.map { index.getValue(it) },
                    lines = sorted.map { ranges(files.getValue(it)) }
                )
            },
            // A test with a scope of its own in another process did not overlap there.
            overlappedTests = overlapped.filter { test ->
                scopes.none { it.first == CoverageScopeKey("test", test.module, test.suite, test.name) }
            },
            status = when {
                failed -> "failed"
                scopes.isNotEmpty() -> "collected"
                else -> "not_linked"
            }
        )
    }

    companion object {
        /** How many mismatched classes the partial reason names. */
        private const val MISMATCHES_NAMED = 10

        /**
         * A test identifier as the server parses it (`Module`, `Module/Suite/test`), each part
         * percent-encoded where it holds a `/` or a `%`, as parameterized test names can.
         */
        fun identifier(vararg parts: String?): String =
            parts.filterNotNull().joinToString("/") { it.replace("%", "%25").replace("/", "%2F") }

        /** Lines as inclusive ranges, flattened: `[3, 5, 9, 9]` is lines 3 to 5 and line 9. */
        fun ranges(lines: Set<Int>): List<Int> {
            val result = mutableListOf<Int>()
            for (line in lines.sorted()) {
                if (result.isNotEmpty() && result.last() == line - 1) result[result.lastIndex] = line else {
                    result += line
                    result += line
                }
            }
            return result
        }

        fun jacocoVersion(): String =
            try {
                org.jacoco.core.JaCoCo.VERSION
            } catch (_: Throwable) {
                "unknown"
            }

        fun readExecutionData(bytes: ByteArray, store: ExecutionDataStore) {
            val reader = ExecutionDataReader(ByteArrayInputStream(bytes))
            reader.setExecutionDataVisitor(store)
            reader.setSessionInfoVisitor(SessionInfoStore())
            reader.read()
        }
    }
}

internal data class CoverageScopeKey(val kind: String, val module: String, val suite: String, val name: String)

/** The records the listener writes in a test JVM (see `TuistCoverageListener`). */
internal object EvidenceFile {
    sealed class Record
    class Segment(val kind: String, val suite: String, val name: String, val data: ByteArray) : Record()
    class Overlapped(val suite: String, val name: String) : Record()

    fun read(file: File, visit: (Record) -> Unit) {
        DataInputStream(file.inputStream().buffered()).use { input ->
            while (true) {
                val type = try {
                    input.readUnsignedByte()
                } catch (_: EOFException) {
                    return
                }
                when (type) {
                    1 -> {
                        val kind = string(input)
                        val suite = string(input)
                        val name = string(input)
                        val data = ByteArray(input.readInt()).also(input::readFully)
                        if (kind == "test" || kind == "suite") visit(Segment(kind, suite, name, data))
                    }
                    2 -> visit(Overlapped(string(input), string(input)))
                    else -> throw IllegalStateException("unknown record type $type")
                }
            }
        }
    }

    private fun string(input: DataInputStream): String =
        String(ByteArray(input.readInt()).also(input::readFully), Charsets.UTF_8)
}

/** The class files of the repository's own classpath entries, directories and jars, by class name. */
internal class ClassIndex(roots: List<File>) {
    class Entry(val root: File, val bytes: ByteArray)

    val byName: Map<String, List<Entry>>

    init {
        val entries = mutableMapOf<String, MutableList<Entry>>()
        fun add(root: File, name: String, bytes: ByteArray) {
            if (name == "module-info" || name.endsWith("/module-info") || name.endsWith("package-info")) return
            entries.getOrPut(name) { mutableListOf() } += Entry(root, bytes)
        }
        for (root in roots) {
            when {
                root.isDirectory -> root.walkTopDown().filter { it.isFile && it.name.endsWith(".class") }.forEach {
                    add(root, it.relativeTo(root).invariantSeparatorsPath.removeSuffix(".class"), it.readBytes())
                }
                root.isFile && root.name.endsWith(".jar") -> try {
                    ZipFile(root).use { zip ->
                        jarClasses(zip).forEach { (name, entry) -> add(root, name, zip.getInputStream(entry).use(InputStream::readBytes)) }
                    }
                } catch (_: Exception) {
                    // Not a readable jar: nothing of it is measured.
                }
            }
        }
        byName = entries
    }

    companion object {
        private val versioned = Regex("META-INF/versions/\\d+/(.+)")

        /**
         * A jar's class files by class name. Other `META-INF/` entries are not loaded as classes,
         * except a multi-release jar's `META-INF/versions/N/` ones: a JVM of release N or later
         * loads one instead of the root's class of that name, so each is another class of its name.
         */
        fun jarClasses(zip: ZipFile): Sequence<Pair<String, ZipEntry>> {
            val multiRelease = zip.getEntry("META-INF/MANIFEST.MF")
                ?.let { manifest -> zip.getInputStream(manifest).use { Manifest(it) }.mainAttributes.getValue("Multi-Release") }
                .equals("true", ignoreCase = true)
            return zip.entries().asSequence().filter { !it.isDirectory && it.name.endsWith(".class") }.mapNotNull { entry ->
                val name = entry.name.removeSuffix(".class")
                when {
                    !name.startsWith("META-INF/") -> name
                    multiRelease -> versioned.matchEntire(name)?.groupValues?.get(1)
                    else -> null
                }?.let { it to entry }
            }
        }
    }
}

/** One source file's measured lines, merged over the classes compiled from it. */
internal class FileCoverage(val path: String, val target: String?, val isTest: Boolean) {
    /** Executable line → whether it ran. */
    val lines = TreeMap<Int, Boolean>()
    val functions = LinkedHashMap<Pair<String, Int>, CoverageFunctionPayload>()
}

/**
 * Runs JaCoCo's analysis over the repository's classes and maps each class to the source file it
 * was compiled from. JaCoCo records whether code ran, not how often, so every count is 0 or 1.
 */
internal class ClassAnalysis(
    private val classes: ClassIndex,
    private val repository: CoverageRepository,
    private val moduleDirectories: Map<String, String>,
    private val testRoots: Set<File>,
    /** Repository-relative source files by the absolute, normalized directory they were compiled into. */
    private val compiledSources: Map<File, Set<String>>,
    /** The test runtime classpath, whose other classes explain execution data under a repository class's name. */
    private val dependencies: List<File> = emptyList()
) {
    val mismatchedClasses = sortedSetOf<String>()
    val unreadableClasses = sortedSetOf<String>()
    private val executedLinesCache = HashMap<String, Set<Int>>()

    /** Every class of the repository's classpath entries, with the lines the execution data covered. */
    fun measure(store: ExecutionDataStore): Map<String, FileCoverage> {
        val files = TreeMap<String, FileCoverage>()
        val ids = HashMap<String, MutableSet<Long>>()
        val productClasses = HashSet<String>()
        for ((name, entries) in classes.byName) {
            for (entry in entries) {
                analyze(entry, store) { coverage ->
                    ids.getOrPut(name) { HashSet() } += coverage.id
                    // Classes without a repository file, such as those Spring AOT precompiles and
                    // Spring Data defines again at runtime, count for nothing, so a mismatch there is moot.
                    val file = locate(entry, coverage) ?: return@analyze
                    if (!file.isTest) productClasses += name
                    val measured = files.getOrPut(file.path) { file }
                    for (line in coverage.firstLine..coverage.lastLine) {
                        if (coverage.firstLine <= 0) break
                        val counter = coverage.getLine(line).instructionCounter
                        if (counter.totalCount == 0) continue
                        measured.lines.merge(line, counter.coveredCount > 0, Boolean::or)
                    }
                    for (method in coverage.methods) {
                        if (method.firstLine <= 0) continue
                        val row = CoverageFunctionPayload(
                            name = functionName(coverage.name, method.name, method.desc),
                            lineNumber = method.firstLine,
                            executionCount = if (method.methodCounter.coveredCount > 0) 1 else 0,
                            coveredLines = method.lineCounter.coveredCount,
                            executableLines = method.lineCounter.totalCount
                        )
                        measured.functions.merge(row.name to row.lineNumber, row) { a, b ->
                            if (b.coveredLines > a.coveredLines) b else a
                        }
                    }
                }
            }
        }
        // Execution data is lost only when it matches none of the classes of its name: another
        // class of that name, such as a stub module's, a test copy or a test stand-in, is simply
        // not the one a test JVM loaded. Test code counts for nothing, so a mismatch there is moot.
        // A dependency's class under the name of a repository stand-in (Robolectric loads the
        // framework's own `android.*` classes, which AGP's `android.jar` lists) is that class's data.
        val unmatched = store.contents
            .filter { data -> data.hasHits() && data.name in productClasses && data.id !in ids[data.name].orEmpty() }
            .map { it.name }.toSet()
        mismatchedClasses += unmatched - inDependencies(unmatched)
        return files
    }

    private fun inDependencies(names: Set<String>): Set<String> {
        if (names.isEmpty()) return emptySet()
        val found = HashSet<String>()
        for (entry in dependencies) {
            // The repository's own classes are what the data failed to match.
            if (repository.isOwnOutput(entry)) continue
            when {
                entry.isDirectory -> names.filterTo(found) { File(entry, "$it.class").isFile }
                entry.isFile && entry.name.endsWith(".jar") -> try {
                    ZipFile(entry).use { zip -> names.filterTo(found) { zip.getEntry("$it.class") != null } }
                } catch (_: Exception) {
                    // Not a readable jar: it explains nothing.
                }
            }
            if (found.size == names.size) break
        }
        return found
    }

    /** The lines of each repository file that a scope's execution data covered, by path. */
    fun executed(store: ExecutionDataStore): Map<String, Set<Int>> {
        val result = TreeMap<String, MutableSet<Int>>()
        for (data in store.contents) {
            if (!data.hasHits()) continue
            for (entry in classes.byName[data.name].orEmpty()) {
                val key = "${System.identityHashCode(entry)}:${probeKey(data)}"
                val cached = executedLinesCache[key]
                val path = pathOf(entry, data.name) ?: continue
                val lines = cached ?: run {
                    val single = ExecutionDataStore().apply { put(ExecutionData(data.id, data.name, data.probes.copyOf())) }
                    val covered = mutableSetOf<Int>()
                    analyze(entry, single) { coverage ->
                        if (coverage.isNoMatch || coverage.firstLine <= 0) return@analyze
                        for (line in coverage.firstLine..coverage.lastLine) {
                            if (coverage.getLine(line).instructionCounter.coveredCount > 0) covered += line
                        }
                    }
                    covered.also { executedLinesCache[key] = it }
                }
                if (lines.isNotEmpty()) result.getOrPut(path) { sortedSetOf() } += lines
            }
        }
        return result
    }

    private val paths = HashMap<Pair<Int, String>, String?>()

    private fun pathOf(entry: ClassIndex.Entry, name: String): String? =
        paths.getOrPut(System.identityHashCode(entry) to name) {
            var path: String? = null
            analyze(entry, ExecutionDataStore()) { coverage -> path = locate(entry, coverage)?.path }
            path
        }

    private fun analyze(entry: ClassIndex.Entry, store: ExecutionDataStore, visit: (IClassCoverage) -> Unit) {
        try {
            Analyzer(store, ICoverageVisitor { visit(it) }).analyzeClass(entry.bytes, entry.root.path)
        } catch (_: Exception) {
            unreadableClasses += entry.root.path
        }
    }

    private fun locate(entry: ClassIndex.Entry, coverage: IClassCoverage): FileCoverage? {
        val sourceFile = coverage.sourceFileName ?: return null
        val module = owner(entry.root)
        val path = repository.locate(coverage.packageName, sourceFile, module?.let { moduleDirectories[it] }) {
            compiledFrom(entry, coverage.name)
        } ?: return null
        return FileCoverage(path, module, entry.root.absoluteFile in testRoots)
    }

    /**
     * The sources of the compilation a class came from: its directory's, or for a jar, such as a
     * project dependency's, the compile output that holds the same class file.
     */
    private fun compiledFrom(entry: ClassIndex.Entry, name: String): Set<String>? =
        compiledSources[entry.root.absoluteFile.normalize()]
            ?: compiledSources.entries.firstOrNull { (directory, _) ->
                File(directory, "$name.class").let { it.isFile && it.readBytes().contentEquals(entry.bytes) }
            }?.value

    private fun owner(root: File): String? {
        val relative = repository.relative(root) ?: return null
        return moduleDirectories.entries
            .filter { (_, directory) -> directory.isEmpty() || relative == directory || relative.startsWith("$directory/") }
            .maxByOrNull { it.value.length }
            ?.key
    }

    private fun probeKey(data: ExecutionData): String =
        "${data.id}:" + data.probes.joinToString("") { if (it) "1" else "0" }

    companion object {
        /** `Foo.bar(int, String)`, `Foo(int)` for a constructor, `Foo.static {...}` for a static initializer. */
        fun functionName(className: String, method: String, descriptor: String): String {
            val simple = className.substringAfterLast('/').replace('$', '.')
            val parameters = parameterTypes(descriptor).joinToString(", ")
            return when (method) {
                "<init>" -> "$simple($parameters)"
                "<clinit>" -> "$simple.static {...}"
                else -> "$simple.$method($parameters)"
            }
        }

        private fun parameterTypes(descriptor: String): List<String> {
            val types = mutableListOf<String>()
            var index = descriptor.indexOf('(') + 1
            while (index > 0 && index < descriptor.length && descriptor[index] != ')') {
                var dimensions = 0
                while (descriptor[index] == '[') {
                    dimensions++
                    index++
                }
                val type = when (val c = descriptor[index]) {
                    'L' -> {
                        val end = descriptor.indexOf(';', index)
                        descriptor.substring(index + 1, end).substringAfterLast('/').replace('$', '.').also { index = end }
                    }
                    else -> primitives[c] ?: c.toString()
                }
                types += type + "[]".repeat(dimensions)
                index++
            }
            return types
        }

        private val primitives = mapOf(
            'Z' to "boolean", 'B' to "byte", 'C' to "char", 'S' to "short",
            'I' to "int", 'J' to "long", 'F' to "float", 'D' to "double"
        )
    }
}

/**
 * The checkout the coverage is measured against: its root, its JVM source files and their blobs.
 * Only files Git knows (tracked, or untracked and not ignored) are reported, under their path
 * relative to the repository's root, so generated sources stay out.
 */
internal class CoverageRepository(val root: File, sourceFiles: Collection<String>, private val blobIds: (Collection<String>) -> Map<String, String>) {
    private val byName: Map<String, List<String>> = sourceFiles.groupBy { it.substringAfterLast('/') }

    /**
     * Whether a classpath entry is the repository's own: under its root, and not in a Gradle user
     * home or project cache a CI job keeps in the checkout, which holds the dependencies' jars.
     */
    fun isOwnOutput(file: File): Boolean = relative(file)?.split('/')?.contains(".gradle") == false

    fun relative(file: File): String? {
        val path = file.absoluteFile.normalize()
        val base = root.absoluteFile.normalize()
        return if (path.startsWith(base)) path.relativeTo(base).invariantSeparatorsPath else null
    }

    /**
     * The repository file a class was compiled from, by its package's directories and its source
     * file's name, preferring the class's own module. Kotlin does not require a file's directory
     * to match its package, so a file the module holds only once by that name also matches.
     */
    fun locate(packageName: String, sourceFile: String, moduleDirectory: String?, compiledFrom: () -> Set<String>? = { null }): String? {
        val candidates = byName[sourceFile] ?: return null
        val suffix = if (packageName.isEmpty()) sourceFile else "$packageName/$sourceFile"
        fun inModule(path: String) = moduleDirectory != null && (moduleDirectory.isEmpty() || path.startsWith("$moduleDirectory/"))
        val matching = candidates.filter { it == suffix || it.endsWith("/$suffix") }
        // Several files could be the class's, such as a main class and its test copy: the
        // compilation that produced it says which one it was.
        if (matching.size > 1 || (matching.isEmpty() && candidates.size > 1)) {
            compiledFrom()?.let { compiled ->
                (matching.filter { it in compiled }.minOrNull() ?: candidates.filter { it in compiled }.singleOrNull())?.let { return it }
            }
        }
        matching.filter(::inModule).minOrNull()?.let { return it }
        if (matching.isNotEmpty()) return matching.min()
        return candidates.filter(::inModule).singleOrNull()
    }

    fun payload(files: Map<String, FileCoverage>): List<CoverageFilePayload> {
        val blobs = blobIds(files.keys)
        return files.values.map { file ->
            val numbers = file.lines.keys.toList()
            CoverageFilePayload(
                path = file.path,
                gitBlobId = blobs[file.path],
                targets = listOfNotNull(file.target),
                isTest = file.isTest,
                coveredLines = file.lines.values.count { it },
                executableLines = numbers.size,
                // Test code keeps its counts but not its lines: the server leaves it out of every figure.
                lineNumbers = if (file.isTest) emptyList() else numbers,
                executionCounts = if (file.isTest) emptyList() else file.lines.values.map { if (it) 1 else 0 },
                functions = if (file.isTest) emptyList() else file.functions.values.sortedWith(compareBy({ it.lineNumber }, { it.name }))
            )
        }
    }

    companion object {
        private val sourceExtensions = setOf("java", "kt", "groovy", "scala")

        /** Reads the checkout at [directory] with Git, or null when it is not a Git repository. */
        fun load(directory: File, runner: (File) -> GitRunner = { ProcessGitRunner(it) }): CoverageRepository? {
            val root = try {
                File(runner(directory).capture(listOf("rev-parse", "--show-toplevel")).trim())
            } catch (_: Exception) {
                return null
            }
            val git = runner(root)
            val files = try {
                git.capture(listOf("ls-files", "-z", "--cached", "--others", "--exclude-standard"))
                    .split('\u0000').filter { it.isNotEmpty() && it.substringAfterLast('.') in sourceExtensions }
            } catch (_: Exception) {
                return null
            }
            return CoverageRepository(root, files.distinct()) { paths -> blobIds(git, paths.toSet()) }
        }

        /** Each path's blob in the checkout: the index's, or the working tree's when it changed or is untracked. */
        private fun blobIds(git: GitRunner, paths: Set<String>): Map<String, String> =
            try {
                val indexed = git.capture(listOf("ls-files", "--stage", "-z")).split('\u0000').mapNotNull { entry ->
                    val meta = entry.substringBefore('\t', "")
                    val path = entry.substringAfter('\t', "")
                    val parts = meta.split(' ')
                    if (parts.size >= 2 && parts[0] != "160000" && path in paths) path to parts[1] else null
                }.toMap()
                val changed = (
                    git.capture(listOf("diff", "--name-only", "--diff-filter=d", "-z")) + "\u0000" +
                        git.capture(listOf("ls-files", "--others", "--exclude-standard", "-z"))
                    ).split('\u0000').filter { it.isNotEmpty() && it in paths }.distinct().sorted()
                val hashed = changed.chunked(500).flatMap { batch ->
                    batch.zip(git.capture(listOf("hash-object", "--") + batch).lines().filter { it.isNotBlank() })
                }
                indexed + hashed
            } catch (_: Exception) {
                emptyMap()
            }
    }
}

/**
 * Sends a run's coverage inline when its uncompressed size is within the server's threshold, and
 * otherwise uploads it DEFLATE-compressed first and names the upload in the run, as the other
 * clients do.
 */
internal class CoverageUploader(
    private val httpClient: TuistHttpClient,
    private val httpClients: TuistHttpClients,
    private val serverUrl: String,
    private val projectDir: File
) {
    private val gson = com.google.gson.Gson()

    private var threshold: Int? = null

    /**
     * Inline when the coverage's uncompressed size is within the server's threshold and within
     * [budget], what the report's body limit leaves it.
     */
    fun attach(coverage: CoveragePayload, testRunId: String, config: CacheConfiguration, budget: Long): CoveragePayload {
        val files = coverage.files ?: return coverage
        val ndjson = files.joinToString("\n") { gson.toJson(it) }.toByteArray(Charsets.UTF_8)
        // The server holds an inline run to its body limit after inflating it, and coverage
        // compresses tenfold or more, so the inline decision reads the uncompressed size.
        if (ndjson.size <= minOf(inlineThreshold(config).toLong(), budget)) return coverage

        val upload = request(config, "POST", "uploads", mapOf("test_run_id" to testRunId))
        val storageKey = upload?.get("storage_key")?.asString ?: throw java.io.IOException("the server returned no storage key")
        val uploadUrl = upload.get("upload_url")?.asString ?: throw java.io.IOException("the server returned no upload URL")
        put("Coverage upload", uploadUrl, deflate(ndjson))
        return coverage.copy(files = null, storageKey = storageKey)
    }

    /**
     * Uploads the run's per-test evidence, one scope per line naming its files by path, when its
     * uncompressed size is past the server's threshold or [budget], what the report's body limit
     * leaves it once the coverage is in. Null when it stays inline: it is small enough, or the
     * server predates evidence uploads. Throws when the upload failed.
     */
    fun attachEvidence(evidence: CoverageEvidencePayload, testRunId: String, config: CacheConfiguration, budget: Long): CoverageEvidencePayload? {
        val paths = evidence.paths ?: return null
        val scopes = evidence.scopes ?: return null
        val ndjson = java.io.ByteArrayOutputStream()
        java.io.OutputStreamWriter(ndjson, Charsets.UTF_8).use { writer ->
            scopes.forEach { scope ->
                gson.toJson(
                    CoverageEvidenceUploadScope(scope.kind, scope.module, scope.suite, scope.name, scope.files.map { paths[it] }, scope.lines),
                    writer
                )
                writer.write("\n")
            }
        }
        if (ndjson.size() <= minOf(inlineThreshold(config).toLong(), budget)) return null

        val upload = request(config, "POST", "uploads", mapOf("test_run_id" to testRunId))
        val storageKey = upload?.get("evidence_storage_key")?.asString ?: return null
        val uploadUrl = upload.get("evidence_upload_url")?.asString ?: return null
        put("Coverage evidence upload", uploadUrl, deflate(ndjson.toByteArray()))
        return evidence.copy(paths = null, scopes = null, storageKey = storageKey)
    }

    private fun put(operation: String, uploadUrl: String, compressed: ByteArray) {
        httpClient.retrying(operation, replaySafe = true) {
            val connection = httpClients.openConnection(java.net.URI(uploadUrl), readTimeoutMs = 120_000)
            try {
                connection.requestMethod = "PUT"
                connection.doOutput = true
                connection.setFixedLengthStreamingMode(compressed.size)
                connection.outputStream.use { it.write(compressed) }
                val status = connection.responseCode
                if (status !in 200..299) {
                    throw TuistRetry.statusFailure(connection, status) { java.io.IOException("the upload failed with HTTP $status") }
                }
            } finally {
                connection.disconnect()
            }
        }
    }

    // Asked once: coverage and evidence share it.
    private fun inlineThreshold(config: CacheConfiguration): Int =
        threshold ?: try {
            request(config, "GET", "settings", null)?.get("inline_threshold_bytes")?.asInt ?: DEFAULT_INLINE_THRESHOLD
        } catch (_: Exception) {
            DEFAULT_INLINE_THRESHOLD
        }.also { threshold = it }

    private fun request(config: CacheConfiguration, method: String, path: String, body: Any?): com.google.gson.JsonObject? {
        val baseUrl = ServerUrlResolver.resolve(serverUrl, projectDir).trimEnd('/')
        val url = java.net.URI(baseUrl).resolve("/api/projects/${config.accountHandle}/${config.projectHandle}/tests/coverage/$path")
        // An upload URL is minted for the run's id, so asking again returns the same key.
        return httpClient.retrying("Coverage request to $path", replaySafe = true) {
            val connection = httpClient.openConnection(url, config)
            try {
                connection.requestMethod = method
                connection.setRequestProperty("Accept", "application/json")
                if (body != null) {
                    connection.doOutput = true
                    connection.setRequestProperty("Content-Type", "application/json")
                    java.io.OutputStreamWriter(connection.outputStream, Charsets.UTF_8).use { gson.toJson(body, it) }
                }
                when (val status = connection.responseCode) {
                    in 200..299 -> java.io.InputStreamReader(connection.inputStream, Charsets.UTF_8).use {
                        gson.fromJson(it, com.google.gson.JsonObject::class.java)
                    }
                    else -> throw TuistRetry.statusFailure(connection, status) {
                        java.io.IOException("the server responded to coverage/$path with HTTP $status")
                    }
                }
            } finally {
                connection.disconnect()
            }
        }
    }

    companion object {
        private const val DEFAULT_INLINE_THRESHOLD = 5_000_000

        /** The server's 50 MB report body limit, less room for what the estimate leaves out. */
        const val REPORT_LIMIT = 50_000_000L - 1_000_000L

        /** Raw DEFLATE, which the server inflates. */
        fun deflate(data: ByteArray): ByteArray {
            val deflater = java.util.zip.Deflater(java.util.zip.Deflater.DEFAULT_COMPRESSION, true)
            return try {
                deflater.setInput(data)
                deflater.finish()
                val output = java.io.ByteArrayOutputStream()
                val buffer = ByteArray(64 * 1024)
                while (!deflater.finished()) output.write(buffer, 0, deflater.deflate(buffer))
                output.toByteArray()
            } finally {
                deflater.end()
            }
        }
    }
}

/**
 * Tells Tuist that every run of a commit that measures coverage has reported, which the runs
 * alone cannot show. The commit's coverage is then complete and joins its branch's trend. Run it
 * in a final pipeline job that depends on every job that tests with coverage.
 *
 *     ./gradlew tuistCoverageComplete [-Ptuist.coverage.commit=SHA]
 *
 * The commit defaults to the one test runs report: the checkout's `HEAD`.
 */
abstract class TuistCoverageCompleteTask : org.gradle.api.DefaultTask() {
    @get:org.gradle.api.tasks.Input
    abstract val serverUrl: org.gradle.api.provider.Property<String>

    @get:org.gradle.api.tasks.Input
    @get:org.gradle.api.tasks.Optional
    abstract val tuistProject: org.gradle.api.provider.Property<String>

    @get:org.gradle.api.tasks.Input
    abstract val useEnvironmentProxy: org.gradle.api.provider.Property<Boolean>

    @get:org.gradle.api.tasks.Input
    @get:org.gradle.api.tasks.Optional
    abstract val commitSha: org.gradle.api.provider.Property<String>

    /** Whether [commitSha] is the checkout's `HEAD` rather than `-Ptuist.coverage.commit`. */
    @get:org.gradle.api.tasks.Input
    abstract val commitFromCheckout: org.gradle.api.provider.Property<Boolean>

    @get:Internal
    abstract val rootDirectory: DirectoryProperty

    init {
        outputs.upToDateWhen { false }
    }

    @org.gradle.api.tasks.TaskAction
    fun complete() {
        val sha = commitSha.orNull?.takeIf { it.isNotBlank() }
            ?: throw org.gradle.api.GradleException("Tuist: The commit is unknown: pass -Ptuist.coverage.commit=<sha> or run inside a Git checkout.")
        val httpClients = TuistHttpClients(useEnvironmentProxy = useEnvironmentProxy.get())
        val provider = ServerConfigurationProvider(
            project = tuistProject.orNull,
            serverUrl = serverUrl.get(),
            projectDir = rootDirectory.get().asFile,
            httpClients = httpClients
        )
        val client = TuistHttpClient(provider, httpClients)
        val short = sha.take(7)
        var commits = ""
        val coverage = try {
            client.execute { config ->
                commits = provider.resolvedServerUrl
                    .resolve("/${config.accountHandle}/${config.projectHandle}/tests/coverage/commits").toString()
                val url = provider.resolvedServerUrl
                    .resolve("/api/projects/${config.accountHandle}/${config.projectHandle}/tests/coverage/commits/$sha/complete")
                // Signalling again changes nothing.
                client.retrying("Coverage completion", replaySafe = true) {
                    val connection = client.openConnection(url, config)
                    try {
                        connection.requestMethod = "POST"
                        connection.doOutput = true
                        connection.setRequestProperty("Content-Type", "application/json")
                        connection.outputStream.use { it.write("{}".toByteArray()) }
                        when (val status = connection.responseCode) {
                            in 200..299 -> java.io.InputStreamReader(connection.inputStream, Charsets.UTF_8).use {
                                com.google.gson.Gson().fromJson(it, com.google.gson.JsonObject::class.java)
                                    ?.takeIf { commit -> commit.string("coverage") != null }
                            }
                            java.net.HttpURLConnection.HTTP_UNAUTHORIZED -> throw TokenExpiredException()
                            else -> throw TuistRetry.statusFailure(connection, status) {
                                java.io.IOException("the server responded with HTTP $status")
                            }
                        }
                    } finally {
                        connection.disconnect()
                    }
                }
            }
        } catch (e: Exception) {
            throw org.gradle.api.GradleException("Tuist: Could not mark the coverage of commit $short complete: ${e.message}", e)
        }
        if (coverage != null) {
            logger.lifecycle("Tuist: ${completionMessage(short, coverage)}\n  See the commit's coverage at $commits/$sha")
        } else {
            // Usually the runs are still being processed, but a signal kept for a commit the runs
            // didn't report never applies, so name the commit and how to signal another. The
            // commit's own page is a 404 until one of its runs is processed, so link the list.
            val resolved = if (commitFromCheckout.get()) ", the checkout's HEAD," else ""
            logger.lifecycle(
                """
                Tuist: No run of commit $short$resolved has reported coverage yet. That's expected while its runs are still being processed: the signal is kept, and the commit's coverage is marked complete once one is.
                  If your test runs reported another commit, signal that one with ./gradlew tuistCoverageComplete -Ptuist.coverage.commit=<sha>
                  See the commits your runs reported coverage for at $commits
                """.trimIndent()
            )
        }
    }

    private companion object {
        fun com.google.gson.JsonObject.string(name: String): String? = get(name)?.takeIf { it.isJsonPrimitive }?.asString

        /**
         * What `tuist coverage complete` says: the figure the dashboard shows (`reported`, which
         * counts the files of tests a run left out), the schemes that were partial, and why the
         * figure may be a lower bound. The bare `coverage` is only what the runs measured.
         */
        fun completionMessage(short: String, commit: com.google.gson.JsonObject): String {
            val reported = commit.get("reported")?.takeIf { it.isJsonObject }?.asJsonObject
            val coverage = reported?.string("coverage") ?: commit.string("coverage")
            val incomplete = reported?.string("kind") == "partial"
            val gapReasons = reported?.get("gap_reasons")?.takeIf { it.isJsonArray }?.asJsonArray?.map { it.asString }.orEmpty()
            val partialSchemes = commit.get("partial_schemes")?.takeIf { it.isJsonArray }?.asJsonArray
                ?.map { it.asString }?.filter { it.isNotEmpty() }.orEmpty()
            val partial = if (incomplete && partialSchemes.isNotEmpty()) " (partial: ${partialSchemes.joinToString(", ")})" else ""
            val dirty = "dirty_run_excluded" in gapReasons
            val note = when {
                dirty ->
                    " Some runs came from a checkout with uncommitted changes and don't count, because they measured code " +
                        "that isn't the commit's, so the actual coverage may be higher." +
                        "\n  Keep the checkout clean while the tests run, or keep the files the CI job writes out of it"
                incomplete -> " The figure is incomplete, so the actual coverage may be higher."
                else -> ""
            }
            return "Coverage of commit $short is complete: $coverage%$partial.$note"
        }
    }
}
