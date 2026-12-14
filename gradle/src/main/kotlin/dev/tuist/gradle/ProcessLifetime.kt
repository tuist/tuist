package dev.tuist.gradle

import org.gradle.api.model.ObjectFactory
import org.gradle.launcher.daemon.server.Daemon
import org.gradle.launcher.daemon.server.api.DaemonState
import javax.inject.Inject

/**
 * Whether the JVM running the build keeps running after the build, so a report can upload in the
 * background. Gradle calls `System.exit` and closes the plugin's classloader as soon as the build of
 * a `--no-daemon` invocation finishes, killing a background upload; a non-daemon thread or a
 * shutdown hook cannot hold it back. That happens in a single-use daemon, which asks to stop before
 * the build starts (`StopRequested`), in a daemon asked to stop during the build (expiry, memory
 * pressure), and when the build runs in the launcher's own process, which has no daemon at all.
 * Gradle exposes this only through internal launcher types, present since well before 8.12.1.
 */
internal object ProcessLifetime {
    fun outlivesBuild(objects: ObjectFactory): Boolean =
        try {
            objects.newInstance(BuildDaemon::class.java).daemon.stateCoordinator.state == DaemonState.Busy
        } catch (_: LinkageError) {
            // A Gradle without these internal types: keep uploading in the background, as before.
            true
        } catch (_: Exception) {
            // No daemon service: the build runs in the launcher's process, which exits with it.
            false
        }
}

internal abstract class BuildDaemon @Inject constructor(val daemon: Daemon)
