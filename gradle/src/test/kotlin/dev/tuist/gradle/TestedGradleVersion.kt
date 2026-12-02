package dev.tuist.gradle

import org.gradle.testkit.runner.GradleRunner
import org.gradle.testkit.runner.internal.DefaultGradleRunner
import org.gradle.util.GradleVersion

/** Gradle's own daemon arguments, which a runner's `withJvmArguments` replaces. */
internal val GRADLE_DEFAULT_JVM_ARGUMENTS = listOf("-Xmx512m", "-Xms256m", "-XX:MaxMetaspaceSize=384m", "-XX:+HeapDumpOnOutOfMemoryError")

/**
 * Runs the build with Gradle [version]. When this repository measures its tests' coverage, the
 * test JVM's `org.gradle.jvmargs` gives TestKit daemons the JaCoCo agent, and Gradle before 9.7
 * fails a TestKit build with an agent under the configuration cache, so a build of such a version
 * runs with [jvmArguments] of its own, which replace that property, and its code is not measured.
 * TestKit keeps JVM arguments only on its internal runner, where later `withArguments` keep them.
 */
internal fun GradleRunner.withTestedGradleVersion(version: String, jvmArguments: List<String> = GRADLE_DEFAULT_JVM_ARGUMENTS): GradleRunner {
    withGradleVersion(version)
    if (GradleVersion.version(version) < CoverageListenerArguments.TEST_KIT_MINIMUM_GRADLE) (this as DefaultGradleRunner).withJvmArguments(jvmArguments)
    return this
}
