package com.vocahq.vocaphone.dictation

import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicLong
import kotlinx.coroutines.CompletableDeferred

/**
 * Every start asked for whose recording is not over, by id. Each has a finish
 * signal of its own, so letting go of one can neither end nor miss another:
 * one still on its way to the service, queued behind an earlier dictation, or
 * opening the microphone.
 */
internal class StartRequests {
    private val lastId = AtomicLong()
    private val open = ConcurrentHashMap<Long, CompletableDeferred<Unit>>()

    fun request(): Long {
        val id = lastId.incrementAndGet()
        open[id] = CompletableDeferred()
        return id
    }

    /** Null once the start was let go of, withdrawn, or its recording ended. */
    fun signal(id: Long): CompletableDeferred<Unit>? = open[id]?.takeUnless { it.isCompleted }

    fun isOpen(id: Long): Boolean = signal(id) != null

    fun finish(id: Long) {
        open.remove(id)?.complete(Unit)
    }

    /** Cancel: no start asked for before it may still open the microphone. */
    fun finishAll() = open.keys.forEach(::finish)
}
