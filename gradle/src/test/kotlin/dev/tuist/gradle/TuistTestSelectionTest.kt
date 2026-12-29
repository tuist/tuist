package dev.tuist.gradle

import dev.tuist.gradle.api.model.SkippedTest
import org.junit.jupiter.api.Test
import org.junit.jupiter.api.io.TempDir
import java.io.File
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertIs
import kotlin.test.assertTrue

class TuistTestSelectionTest {

    @TempDir
    lateinit var tempDir: File

    private val fixture = GitRepositoryFixture()

    @Test
    fun `a build selects on CI, and locally only when local or TUIST_TEST_SELECTIVE_TESTING_LOCAL allows it`() {
        assertTrue(SelectiveTestingSettings.selectsHere(isCi = true, local = false, localEnvironmentValue = null))
        assertTrue(SelectiveTestingSettings.selectsHere(isCi = true, local = false, localEnvironmentValue = "0"))
        assertFalse(SelectiveTestingSettings.selectsHere(isCi = false, local = false, localEnvironmentValue = null))
        assertTrue(SelectiveTestingSettings.selectsHere(isCi = false, local = true, localEnvironmentValue = null))
        assertTrue(SelectiveTestingSettings.selectsHere(isCi = false, local = false, localEnvironmentValue = "1"))
        assertFalse(SelectiveTestingSettings.selectsHere(isCi = false, local = true, localEnvironmentValue = "false"))
    }

    @Test
    fun `a scope the build set wins over the server's run policy, which wins over the default, and unknown scopes are ignored`() {
        assertEquals(null, CoverageSettings.explicitTestScope(environmentValue = null, extensionValue = null))
        assertEquals(false, CoverageSettings.explicitTestScope(environmentValue = "run", extensionValue = "test"))
        assertEquals(true, CoverageSettings.explicitTestScope(environmentValue = "", extensionValue = "test"))

        // Explicit `run` keeps the run's evidence out even when the rules want it.
        assertFalse(CoverageSettings.recordsEvidence(configured = false, explicit = true, serverScope = "test"))
        // Not explicit: the default `test` under the coverage strategy gives way to the rules' `run`, and back.
        assertFalse(CoverageSettings.recordsEvidence(configured = true, explicit = false, serverScope = "run"))
        assertTrue(CoverageSettings.recordsEvidence(configured = false, explicit = false, serverScope = "test"))
        assertTrue(CoverageSettings.recordsEvidence(configured = true, explicit = false, serverScope = "line"))
        assertFalse(CoverageSettings.recordsEvidence(configured = false, explicit = false, serverScope = null))
    }

    @Test
    fun `skipped tests become module skips and exact test skips, leaving names no filter can match`() {
        val skips = TestSelectionSkips.of(
            listOf(
                SkippedTest(module = ":app"),
                // Inside a skipped module: covered by the module.
                SkippedTest(module = ":app", suite = "dev.app.GreeterTest", name = "greets()"),
                SkippedTest(module = ":core", suite = "dev.core.CalcTest", name = "adds()"),
                SkippedTest(module = ":core", suite = "dev.core.CalcTest", name = "subtracts"),
                // Parameterized invocations and display names are made while the test runs.
                SkippedTest(module = ":core", suite = "dev.core.CalcTest", name = "multiplies(int)[1]"),
                SkippedTest(module = ":core", suite = "dev.core.CalcTest", name = "[1] 2, 3"),
                // A suite without a test only appears with the catch-all shard's other suites.
                SkippedTest(module = ":core", suite = "dev.core.OtherTest")
            )
        )

        assertEquals(listOf(":app"), skips.modules)
        assertEquals(mapOf(":core" to listOf("dev.core.CalcTest\tadds()", "dev.core.CalcTest\tsubtracts")), skips.tests)
        assertEquals(
            listOf(":app", ":core/dev.core.CalcTest/adds()", ":core/dev.core.CalcTest/subtracts"),
            skips.identifiers
        )
        assertEquals(true, TestSelectionSkips.of(emptyList()).isEmpty)
    }

    @Test
    fun `a changed file affects only the in-scope modules whose test sources hold it`() {
        val affected = AffectedModules(
            rootDirectory = "android",
            testDirectories = mapOf(
                ":core" to listOf("core/src/test/kotlin"),
                ":core:impl" to listOf("core/impl/src/test/java", "core/impl/src/test/kotlin"),
                ":app" to listOf("app/src/test/kotlin", "app/src/testDebug/kotlin")
            ),
            scope = setOf(":app", ":core:impl")
        )

        assertEquals(listOf(":core:impl"), affected.of("android/core/impl/src/test/kotlin/ATest.kt"))
        assertEquals(listOf(":app"), affected.of("android/app/src/testDebug/kotlin/BTest.kt"))
        // Production code: coverage evidence selects its tests, so it names no module.
        assertEquals(emptyList(), affected.of("android/core/impl/src/main/kotlin/A.kt"))
        // A test source of a module out of scope.
        assertEquals(emptyList(), affected.of("android/core/src/test/kotlin/CTest.kt"))
        // `src/test/kotlin-utils` only shares a prefix with `src/test/kotlin`.
        assertEquals(emptyList(), affected.of("android/app/src/test/kotlin-utils/D.kt"))
        assertEquals(emptyList(), affected.of("ios/App.swift"))
    }

    @Test
    fun `tracked-file patterns become repository-relative, keeping exclusions and dropping ones outside`() {
        val patterns = listOf("src/test/resources/**", "!**/*.md", "/fixtures/*.json", "../other/**", "../android/keep/**")

        assertEquals(
            listOf("android/src/test/resources/**", "!android/**/*.md", "android/fixtures/*.json", "other/**", "android/keep/**"),
            TrackedFiles.repositoryRelative(patterns, "android")
        )
        assertEquals(
            // At the repository's root, `..` leaves it.
            listOf("src/test/resources/**", "!**/*.md", "fixtures/*.json"),
            TrackedFiles.repositoryRelative(patterns, "")
        )
    }

    @Test
    fun `the diff against a baseline holds committed and working-tree changes, without what the working tree reverts`() {
        val repository = fixture.init(File(tempDir, "repository"))
        File(repository, "kept.txt").writeText("kept\n")
        File(repository, "reverted.txt").writeText("original\n")
        File(repository, "deleted.txt").writeText("deleted\n")
        fixture.git(repository, "add", ".")
        fixture.git(repository, "commit", "-q", "-m", "Baseline")
        val baseline = fixture.git(repository, "rev-parse", "HEAD")

        File(repository, "reverted.txt").writeText("changed\n")
        File(repository, "committed.txt").writeText("committed\n")
        fixture.git(repository, "add", ".")
        fixture.git(repository, "commit", "-q", "-m", "Change")
        File(repository, "reverted.txt").writeText("original\n")
        File(repository, "deleted.txt").delete()
        File(repository, "untracked.txt").writeText("untracked\n")

        val result = TestImpactGit(repository).changedFiles(baseline, refs = emptyList(), budgetSeconds = 1, remoteAllowed = false)

        val changed = assertIs<ChangedFilesResult.Changed>(result)
        assertEquals(true, changed.dirty)
        // Untracked files are left out, as the coverage run's dirty check leaves them out.
        assertEquals(
            listOf("committed.txt" to "A" to false, "deleted.txt" to "D" to true),
            changed.files.map { it.path to it.status to it.dirty }
        )
        assertEquals(null, changed.files[1].blob)
    }

    @Test
    fun `untracked files alone leave the checkout clean`() {
        val repository = fixture.init(File(tempDir, "repository"))
        File(repository, "kept.txt").writeText("kept\n")
        fixture.git(repository, "add", ".")
        fixture.git(repository, "commit", "-q", "-m", "Baseline")
        val baseline = fixture.git(repository, "rev-parse", "HEAD")
        File(repository, "build-output.txt").writeText("written by the job\n")

        val git = TestImpactGit(repository)
        val changed = assertIs<ChangedFilesResult.Changed>(git.changedFiles(baseline, emptyList(), 1, remoteAllowed = false))

        assertEquals(false, git.isDirty())
        assertEquals(false, changed.dirty)
        assertEquals(emptyList(), changed.files)

        File(repository, "kept.txt").writeText("changed\n")
        assertEquals(true, git.isDirty())
    }

    @Test
    fun `a baseline the checkout lacks is history it can't diff`() {
        val repository = fixture.init(File(tempDir, "repository"))
        fixture.commit(repository, "Only")

        val result = TestImpactGit(repository).changedFiles("0123456789abcdef0123456789abcdef01234567", emptyList(), 1, remoteAllowed = false)

        assertEquals(
            ChangedFilesResult.HistoryUnavailable("the baseline 0123456789ab is not in the checkout's history"),
            result
        )
    }
}
