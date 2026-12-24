package com.vocahq.vocaphone.local

import java.util.concurrent.atomic.AtomicInteger
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext

/**
 * Who may load, use and free the one speech engine, and when it goes.
 *
 * [LocalModelManager] owns the weights; this owns the order things happen in,
 * apart from it so the order can be tested without a model.
 */
internal class EngineOccupancy(
    private val scope: CoroutineScope,
    private val residency: EngineResidency,
    private val isLoaded: () -> Boolean,
    private val release: suspend () -> Unit,
    private val onIdleRelease: () -> Unit = {},
) {
    /** Held to load, decode and free. */
    val mutex = Mutex()
    private val users = AtomicInteger(0)
    private val unloadLock = Any()
    private var unloadJob: Job? = null

    /**
     * A dictation owns the engine until [endUse]. Cancels an idle unload so a
     * model loaded during recording is not freed under the decoder.
     */
    fun beginUse() {
        cancelUnload()
        users.incrementAndGet()
        residency.claimed()
    }

    fun endUse(idleMs: Long) {
        if (users.decrementAndGet() <= 0) {
            users.set(0)
            residency.dictationEnded(idleMs)
            scheduleUnload()
        }
    }

    /** A dictation's own load, which may outlast it: then its unload is still to be timed. */
    fun launchLoad(load: suspend () -> Unit) {
        cancelUnload()
        scope.launch {
            try {
                runCatching { load() }
            } finally {
                if (users.get() <= 0) scheduleUnload()
            }
        }
    }

    /**
     * Loads on a guess, or keeps what is loaded a little longer.
     *
     * Everything that decides it is asked here, holding [mutex], after every
     * wait and right before the engine is replaced: a dictation may have
     * started, or the user moved on, while this one waited its turn. Until
     * then the caller can be cancelled; from there on the load and its unload
     * timer happen together.
     */
    suspend fun loadAhead(
        trigger: WarmTrigger,
        holdMs: Long,
        /** Anything has to be built, the same model with other settings included. */
        needsLoad: () -> Boolean,
        stillWanted: suspend () -> Boolean,
        hasRoom: () -> Boolean,
        load: suspend () -> Unit,
    ) = mutex.withLock {
        if (!stillWanted()) return@withLock
        val loading = needsLoad()
        if (loading && !(residency.mayLoad(trigger) && hasRoom())) return@withLock
        // Last. A dictation counts itself before it asks for the engine, so
        // none has been promised the one this would replace.
        if (users.get() > 0) return@withLock
        withContext(NonCancellable) {
            if (loading) load()
            if (users.get() > 0) return@withContext
            residency.warmed(trigger, wasLoaded = !loading, holdMs = holdMs)
            scheduleUnload()
        }
    }

    /** Frees an engine nothing asked for after [afterMs], unless a dictation is using it. */
    fun unloadWhenIdle(afterMs: Long) {
        if (users.get() > 0) return
        residency.warmed(WarmTrigger.MODEL_CHOICE, wasLoaded = false, holdMs = afterMs)
        scheduleUnload()
    }

    /** Android wants the memory back. */
    fun releaseIfIdle() {
        if (users.get() > 0) return
        cancelUnload()
        scope.launch { releaseIfUnused(residency::evicted) }
    }

    fun cancelUnload() = synchronized(unloadLock) {
        unloadJob?.cancel()
        unloadJob = null
    }

    /** Times the unload [residency] says is due, replacing any already waiting. */
    private fun scheduleUnload() = synchronized(unloadLock) {
        unloadJob?.cancel()
        unloadJob = null
        val idleMs = residency.remainingMs()
        if (idleMs < 0L) return@synchronized
        unloadJob = scope.launch {
            if (idleMs > 0L) delay(idleMs)
            if (users.get() > 0) return@launch
            releaseIfUnused(residency::expired)
        }
    }

    /**
     * Checked again under the lock. An unload that passed the first check can
     * wait on [mutex] behind a load, and by the time it gets the lock a
     * dictation may own the engine: freeing it between that dictation's load
     * and its decode fails the decode with "engine changed before inference
     * started" — a first dictation that fails and a retry that works.
     */
    private suspend fun releaseIfUnused(released: () -> Unit) = mutex.withLock {
        if (users.get() > 0) return@withLock
        if (isLoaded()) released()
        release()
        // A dictation that began while the memory was being freed has already
        // asked for its grammar session; leave that one alone.
        if (users.get() <= 0) onIdleRelease()
    }
}
