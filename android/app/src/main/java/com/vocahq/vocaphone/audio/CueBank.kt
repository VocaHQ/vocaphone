package com.vocahq.vocaphone.audio

import java.util.concurrent.ConcurrentHashMap
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive

/**
 * Which cues are loaded and whether they can sound yet, apart from the
 * SoundPool that holds them so the rules can be tested.
 */
internal class CueBank(
    /** Starts loading a cue and returns its sample id. Decoding finishes later. */
    private val load: (resId: Int) -> Int,
    private val lengthMillis: (resId: Int) -> Long,
    /** False when the pool refused, which it also does while a sample is still decoding. */
    private val play: (sampleId: Int) -> Boolean,
    private val now: () -> Long,
    private val sleep: suspend (millis: Long) -> Unit,
) {
    private class Cue(val sampleId: Int, val lengthMillis: Long)

    private val cues = HashMap<Int, Cue>()

    /** Samples that finished decoding, and whether they decoded properly. */
    private val finished = ConcurrentHashMap<Int, Boolean>()

    /** Starts loading [resId] unless it already is. */
    fun prepare(resId: Int) {
        cue(resId)
    }

    private fun cue(resId: Int): Cue = synchronized(cues) {
        cues.getOrPut(resId) { Cue(load(resId), lengthMillis(resId)) }
    }

    fun onLoaded(sampleId: Int, ok: Boolean) {
        finished[sampleId] = ok
    }

    /**
     * Sounds [resId], loading it first if need be, and returns the mark it
     * falls quiet on, or [SILENT] when it did not sound. A cue still decoding
     * is waited for, at most [waitMillis]: the pool plays nothing for it
     * rather than playing it late. Suspends while it waits, so a dictation
     * cancelled meanwhile neither sounds nor goes on to the microphone.
     *
     * Asks the pool itself instead of only waiting for [onLoaded], which is
     * delivered on the main thread and so is late in a cold start.
     */
    suspend fun sound(resId: Int, waitMillis: Long): Long {
        val cue = cue(resId)
        val deadline = now() + waitMillis
        while (true) {
            currentCoroutineContext().ensureActive()
            // Read before asking: a cue that finishes in between is asked again.
            val decoded = finished[cue.sampleId]
            val mark = if (decoded == false) SILENT else attempt(cue)
            // Finished and still silent: waiting longer changes nothing.
            if (mark != SILENT || decoded != null || now() >= deadline) return mark
            sleep(POLL_MILLIS)
        }
    }

    /** Sounds [resId] if it can sound this moment. */
    fun soundNow(resId: Int): Long = attempt(cue(resId))

    private fun attempt(cue: Cue): Long = if (play(cue.sampleId)) now() + cue.lengthMillis else SILENT

    companion object {
        /** A mark already in the past, so nothing waits on a cue nobody heard. */
        const val SILENT = 0L
        private const val POLL_MILLIS = 5L
    }
}
