package com.vocahq.vocaphone.audio

import java.util.concurrent.ConcurrentHashMap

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
    private val sleep: (millis: Long) -> Unit,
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
     * rather than playing it late.
     *
     * Asks the pool itself instead of only waiting for [onLoaded], which is
     * delivered on the main thread and so is late in a cold start.
     */
    fun sound(resId: Int, waitMillis: Long): Long {
        val cue = cue(resId)
        val deadline = now() + waitMillis
        while (true) {
            val decoded = finished[cue.sampleId]
            if (decoded == false) return SILENT
            if (play(cue.sampleId)) return now() + cue.lengthMillis
            // Decoded and still refused: waiting longer changes nothing.
            if (decoded == true || now() >= deadline) return SILENT
            sleep(POLL_MILLIS)
        }
    }

    companion object {
        /** A mark already in the past, so nothing waits on a cue nobody heard. */
        const val SILENT = 0L
        private const val POLL_MILLIS = 5L
    }
}
