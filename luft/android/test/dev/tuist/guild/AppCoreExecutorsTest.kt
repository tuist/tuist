package dev.tuist.guild

import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

class AppCoreExecutorsTest {
    fun testCachedCompletesWhileAllNetworkWorkersAreBlocked() {
        val executors = AppCoreExecutors()
        val started = CountDownLatch(4)
        val releaseHttp = CountDownLatch(1)
        val httpFinished = CountDownLatch(4)
        val cachedCompleted = CountDownLatch(1)
        try {
            for (operation in listOf("read", "prefetch", "home", "prefetch_threads")) {
                executors.submit(operation) {
                    started.countDown()
                    try {
                        check(releaseHttp.await(10, TimeUnit.SECONDS))
                    } finally {
                        httpFinished.countDown()
                    }
                }
            }
            check(started.await(5, TimeUnit.SECONDS)) { "All four network workers must be occupied" }
            executors.submit("cached") { cachedCompleted.countDown() }
            check(cachedCompleted.await(2, TimeUnit.SECONDS)) {
                "Local cached callback was blocked behind network work"
            }
            check(releaseHttp.count == 1L && httpFinished.count == 4L)
        } finally {
            releaseHttp.countDown()
            try {
                check(httpFinished.await(5, TimeUnit.SECONDS))
            } finally {
                executors.close()
            }
        }
    }

    fun testMutationsPlatformStateAndLegacyCachedCommandsRemainOrdered() {
        val executors = AppCoreExecutors()
        val started = CountDownLatch(1)
        val releaseFirst = CountDownLatch(1)
        val operations = listOf("cancel_sign_in", "live_close", "cached_thread", "cached_threads", "presence_disconnect")
        val completed = CountDownLatch(operations.size)
        val observed = java.util.Collections.synchronizedList(mutableListOf<String>())
        try {
            operations.forEachIndexed { index, operation ->
                executors.submit(operation) {
                    try {
                        if (index == 0) {
                            started.countDown()
                            check(releaseFirst.await(10, TimeUnit.SECONDS))
                        }
                        observed.add(operation)
                    } finally {
                        completed.countDown()
                    }
                }
            }
            check(started.await(5, TimeUnit.SECONDS))
            releaseFirst.countDown()
            check(completed.await(5, TimeUnit.SECONDS))
            check(observed.toList() == operations) { "Serial commands ran out of order: $observed" }
        } finally {
            releaseFirst.countDown()
            executors.close()
        }
    }
}
