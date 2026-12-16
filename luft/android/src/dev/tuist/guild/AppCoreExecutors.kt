package dev.tuist.guild

import java.util.concurrent.Executors

/** Owns bridge workers, not the Rust core's cache or scheduling policy. */
internal class AppCoreExecutors : AutoCloseable {
    // Mutations, platform socket state, and legacy cached operations keep their ordering.
    private val serial = Executors.newSingleThreadExecutor()
    private val reads = Executors.newFixedThreadPool(4)
    // Generic cached requests are local-only and must reach Rust even while HTTP is blocked.
    private val local = Executors.newSingleThreadExecutor()

    fun submit(operation: String, work: () -> Unit) {
        val lane = when (operation) {
            "cached" -> local
            "read", "prefetch", "threads", "thread", "home", "prefetch_threads" -> reads
            else -> serial
        }
        lane.execute(work)
    }

    override fun close() {
        serial.shutdownNow()
        reads.shutdownNow()
        local.shutdownNow()
    }
}
