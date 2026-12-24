package com.vocahq.vocaphone.audio

import kotlinx.coroutines.cancel
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Test

class CueBankTest {
    private var clock = 1_000L
    private val loaded = mutableListOf<Int>()
    private val played = mutableListOf<Int>()

    /** When the pool will play a sample; null is never. */
    private var playableFrom: Long? = 0L

    private val bank = CueBank(
        load = { resId -> loaded += resId; resId * 10 },
        lengthMillis = { 80L },
        play = { sampleId ->
            val ready = playableFrom?.let { clock >= it } == true
            if (ready) played += sampleId
            ready
        },
        now = { clock },
        sleep = { delay(it); clock += it },
    )

    @Test
    fun `only what is prepared is loaded and only once`() = runTest {
        bank.prepare(1)
        bank.prepare(2)
        bank.prepare(1)
        bank.sound(1, waitMillis = 0)

        assertEquals(listOf(1, 2), loaded)
        assertEquals(listOf(10), played)
    }

    @Test
    fun `a cue nobody prepared is loaded when it is asked for`() = runTest {
        assertEquals(1_080L, bank.sound(7, waitMillis = 250))
        assertEquals(listOf(7), loaded)
    }

    @Test
    fun `the first cue after a cold start waits for its sample and sounds`() = runTest {
        playableFrom = 1_030L

        assertEquals(1_110L, bank.sound(1, waitMillis = 250))
        assertEquals(listOf(10), played)
    }

    @Test
    fun `the wait is bounded and leaves nothing to wait on`() = runTest {
        playableFrom = null

        assertEquals(CueBank.SILENT, bank.sound(1, waitMillis = 250))
        assertEquals(1_250L, clock)
    }

    @Test
    fun `a cue that failed to decode or was refused is not waited for`() = runTest {
        playableFrom = null
        bank.onLoaded(10, ok = false)
        bank.onLoaded(20, ok = true)

        assertEquals(CueBank.SILENT, bank.sound(1, waitMillis = 250))
        assertEquals(CueBank.SILENT, bank.sound(2, waitMillis = 250))
        assertEquals(1_000L, clock)
    }

    @Test
    fun `a dictation cancelled during the wait hears no cue and goes no further`() = runTest {
        playableFrom = 1_100L
        var microphoneOpened = false
        val dictation = launch {
            bank.sound(1, waitMillis = 250)
            microphoneOpened = true
        }
        advanceTimeBy(50)
        dictation.cancelAndJoin()
        clock = 2_000L

        assertEquals(emptyList<Int>(), played)
        assertEquals(false, microphoneOpened)
    }

    @Test
    fun `the closing cue never waits`() {
        playableFrom = null
        assertEquals(CueBank.SILENT, bank.soundNow(1))
        assertEquals(1_000L, clock)
    }

    @Test
    fun `a dictation already cancelled does not sound a cue that is ready`() = runTest {
        launch {
            coroutineContext.cancel()
            bank.sound(1, waitMillis = 250)
        }.join()

        assertEquals(emptyList<Int>(), played)
    }
}
