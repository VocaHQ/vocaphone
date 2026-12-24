package com.vocahq.vocaphone.local

import com.vocahq.vocaphone.settings.ModelIdleTimeout
import java.util.concurrent.Executors
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class EngineResidencyTest {
    private val minute = 60_000L
    private val hold = LOCAL_ENGINE_WARM_UNLOAD_MS
    private var now = 0L
    private val residency = EngineResidency { now }

    @Test
    fun `short choices are never loaded ahead`() {
        assertFalse(mayWarmAhead(ModelIdleTimeout.IMMEDIATELY))
        assertFalse(mayWarmAhead(ModelIdleTimeout.THIRTY_SECONDS))
        assertTrue(mayWarmAhead(ModelIdleTimeout.TWO_MINUTES))
        assertTrue(mayWarmAhead(ModelIdleTimeout.TEN_MINUTES))
        assertTrue(mayWarmAhead(ModelIdleTimeout.WHILE_OPEN))
    }

    @Test
    fun `the keyboard coming up again does not renew a guess`() {
        residency.warmed(WarmTrigger.KEYBOARD, wasLoaded = false, holdMs = hold)
        now = 4 * minute
        residency.warmed(WarmTrigger.KEYBOARD, wasLoaded = true, holdMs = hold)
        assertEquals(minute, residency.remainingMs())
        // Opening the Dictate page is somebody about to dictate.
        residency.warmed(WarmTrigger.DICTATE_SCREEN, wasLoaded = true, holdMs = hold)
        assertEquals(hold, residency.remainingMs())
    }

    @Test
    fun `the hold after a dictation is lengthened once and never shortened`() {
        residency.claimed()
        residency.dictationEnded(2 * minute)
        now = minute
        residency.warmed(WarmTrigger.KEYBOARD, wasLoaded = true, holdMs = hold)
        assertEquals(hold, residency.remainingMs())
        now = 3 * minute
        residency.warmed(WarmTrigger.KEYBOARD, wasLoaded = true, holdMs = hold)
        assertEquals(3 * minute, residency.remainingMs())

        residency.dictationEnded(10 * minute)
        residency.warmed(WarmTrigger.KEYBOARD, wasLoaded = true, holdMs = hold)
        assertEquals(10 * minute, residency.remainingMs())
    }

    @Test
    fun `a load that overtakes the unload gets a full hold`() {
        residency.warmed(WarmTrigger.KEYBOARD, wasLoaded = false, holdMs = hold)
        now = hold
        residency.warmed(WarmTrigger.KEYBOARD, wasLoaded = true, holdMs = hold)
        assertEquals(hold, residency.remainingMs())
    }

    @Test
    fun `until the app closes stays that way however often the keyboard opens`() {
        residency.dictationEnded(-1L)
        repeat(3) { residency.warmed(WarmTrigger.KEYBOARD, wasLoaded = true, holdMs = hold) }
        assertTrue(residency.remainingMs() < 0)
    }

    @Test
    fun `the keyboard does not reload a model Android just evicted`() {
        assertTrue(residency.mayLoad(WarmTrigger.KEYBOARD))
        residency.evicted()
        assertFalse(residency.mayLoad(WarmTrigger.KEYBOARD))
        // Not even after a dictation, which loads for itself regardless.
        residency.claimed()
        assertFalse(residency.mayLoad(WarmTrigger.KEYBOARD))
        assertTrue(residency.mayLoad(WarmTrigger.DICTATE_SCREEN))
        now = EVICTION_COOLDOWN_MS
        assertTrue(residency.mayLoad(WarmTrigger.KEYBOARD))
    }

    @Test
    fun `loads nobody used are spaced further apart, until a dictation`() {
        fun unusedLoad() {
            residency.warmed(WarmTrigger.KEYBOARD, wasLoaded = false, holdMs = hold)
            now += hold
            residency.expired()
        }
        fun waitMs(): Long {
            val start = now
            while (!residency.mayLoad(WarmTrigger.KEYBOARD)) now += minute
            return now - start
        }
        unusedLoad()
        assertEquals(10 * minute, waitMs())
        unusedLoad()
        assertEquals(20 * minute, waitMs())
        repeat(8) { unusedLoad() }
        assertEquals(MAX_UNUSED_LOAD_COOLDOWN_MS, waitMs())

        unusedLoad()
        residency.claimed()
        assertTrue(residency.mayLoad(WarmTrigger.KEYBOARD))
    }

    @Test
    fun `a model a dictation used does not count as unused`() {
        residency.warmed(WarmTrigger.KEYBOARD, wasLoaded = false, holdMs = hold)
        residency.claimed()
        residency.dictationEnded(2 * minute)
        now = 2 * minute
        residency.expired()
        assertTrue(residency.mayLoad(WarmTrigger.KEYBOARD))
    }

    /**
     * The idle unload is freeing the weights on whisper.cpp's own thread when a
     * dictation cancels it. The fields have to be cleared all the same, before
     * anyone else gets the lock.
     */
    @Test
    fun `an unload cancelled while the memory is being freed still forgets the engine`() = runBlocking {
        val native = Executors.newSingleThreadExecutor().asCoroutineDispatcher()
        try {
            val freeing = CompletableDeferred<Unit>()
            val mayFinish = CompletableDeferred<Unit>()
            val lock = Mutex()
            var engine: String? = "loaded"
            var freed = false
            val unload = launch(Dispatchers.Default) {
                lock.withLock {
                    releaseAndForget(
                        release = {
                            withContext(native) {
                                freeing.complete(Unit)
                                runBlocking { mayFinish.await() }
                                freed = true
                            }
                        },
                        forget = { engine = null },
                    )
                }
            }
            withTimeout(5_000) {
                freeing.await()
                unload.cancel(CancellationException("a dictation started"))
                mayFinish.complete(Unit)
                lock.withLock {
                    assertTrue(freed)
                    assertNull(engine)
                }
                unload.join()
            }
        } finally {
            native.close()
        }
    }

    @Test
    fun `an engine that fails to release is forgotten too`() = runBlocking {
        var engine: String? = "loaded"
        val outcome = runCatching { releaseAndForget({ error("native") }, { engine = null }) }
        assertTrue(outcome.isFailure)
        assertNull(engine)
    }
}
