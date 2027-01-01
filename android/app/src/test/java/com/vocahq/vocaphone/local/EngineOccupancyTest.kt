package com.vocahq.vocaphone.local

import com.vocahq.vocaphone.settings.ModelIdleTimeout
import com.vocahq.vocaphone.settings.VocaPhoneSettings
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.currentTime
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Test

@OptIn(ExperimentalCoroutinesApi::class)
class EngineOccupancyTest {

    /** The engine is a name here; loading takes until [gate] opens. */
    private class Phone(val test: TestScope) {
        var loaded: String? = null
        var loads = 0
        var wanted = true
        var room = true
        var gate = CompletableDeferred(Unit)
        val engine = EngineOccupancy(
            scope = test.backgroundScope,
            residency = EngineResidency { test.currentTime },
            isLoaded = { loaded != null },
            release = { loaded = null },
        )

        suspend fun load(name: String) {
            gate.await()
            loads++
            loaded = name
        }

        fun guess(name: String, trigger: WarmTrigger = WarmTrigger.DICTATE_SCREEN) = test.backgroundScope.launch {
            engine.loadAhead(
                trigger = trigger,
                holdMs = HOLD,
                needsLoad = { loaded != name },
                stillWanted = { wanted },
                hasRoom = { room },
                load = { load(name) },
            )
        }
    }

    @Test
    fun aGuessIsLoadedAndLetGoAgain() = runTest {
        val phone = Phone(this)
        phone.guess("a")
        runCurrent()
        assertEquals("a", phone.loaded)
        advanceTimeBy(HOLD + 1)
        assertNull(phone.loaded)
    }

    /** Runs [change] while a guess waits for the lock, then lets it have it. */
    private fun TestScope.guessOvertakenBy(phone: Phone, change: () -> Unit) {
        val busy = CompletableDeferred<Unit>()
        backgroundScope.launch {
            phone.engine.mutex.lock()
            busy.await()
            phone.engine.mutex.unlock()
        }
        runCurrent()
        phone.guess("b")
        runCurrent()
        change()
        busy.complete(Unit)
        runCurrent()
    }

    @Test
    fun aDictationThatBeganWhileTheGuessWaitedKeepsItsEngine() = runTest {
        val phone = Phone(this).apply { loaded = "a" }
        guessOvertakenBy(phone) { phone.engine.beginUse() }
        assertEquals("a", phone.loaded)
        assertEquals(0, phone.loads)
    }

    @Test
    fun aGuessNobodyWantsAnyMoreIsDropped() = runTest {
        val phone = Phone(this).apply { loaded = "a" }
        guessOvertakenBy(phone) { phone.wanted = false }
        assertEquals("a", phone.loaded)
    }

    @Test
    fun memoryIsAskedAboutWhenTheLoadBegins() = runTest {
        val phone = Phone(this).apply { loaded = "a" }
        guessOvertakenBy(phone) { phone.room = false }
        assertEquals("a", phone.loaded)
    }

    @Test
    fun aGuessWhoseCallerWentAwayWhileItWaitedIsDropped() = runTest {
        val phone = Phone(this)
        phone.engine.mutex.lock()
        val guess = phone.guess("a")
        runCurrent()
        guess.cancel()
        phone.engine.mutex.unlock()
        runCurrent()
        assertNull(phone.loaded)
    }

    @Test
    fun aLoadThatOutlivesItsCallerIsStillLetGo() = runTest {
        val phone = Phone(this).apply { gate = CompletableDeferred() }
        val guess = phone.guess("a")
        runCurrent()
        guess.cancel()
        phone.gate.complete(Unit)
        runCurrent()
        assertEquals("a", phone.loaded)
        advanceTimeBy(HOLD + 1)
        assertNull(phone.loaded)
    }

    @Test
    fun aRefusedGuessLeavesTheLastDictationsTimerRunning() = runTest {
        val phone = Phone(this).apply { loaded = "a"; room = false }
        phone.engine.beginUse()
        phone.engine.endUse(1_000)
        phone.guess("b")
        advanceTimeBy(1_001)
        assertNull(phone.loaded)
    }

    @Test
    fun rebuildingWhatWasKeptForGoodIsAGuessLikeAnyOther() = runTest {
        // While open, then a setting is changed and the same model rebuilt.
        val phone = Phone(this).apply { loaded = "a" }
        phone.engine.beginUse()
        phone.engine.endUse(ModelIdleTimeout.WHILE_OPEN.delayMs)
        phone.guess("a, rebuilt")
        advanceTimeBy(HOLD + 1)
        assertEquals(1, phone.loads)
        assertNull(phone.loaded)
    }

    @Test
    fun aDictationsLoadThatFinishesAfterItIsStillLetGo() = runTest {
        val phone = Phone(this).apply { gate = CompletableDeferred() }
        phone.engine.beginUse()
        phone.engine.launchLoad { phone.engine.mutex.lock(); phone.load("a"); phone.engine.mutex.unlock() }
        runCurrent()
        phone.engine.endUse(1_000)
        advanceTimeBy(5_000)
        phone.gate.complete(Unit)
        runCurrent()
        advanceTimeBy(1_001)
        assertEquals(1, phone.loads)
        assertNull(phone.loaded)
    }

    @Test
    fun whatAWarmUpLoadsFollowsTheRouteTheTimeoutAndTheModel() {
        val settings = VocaPhoneSettings(localTranscriptionEnabled = true, localModelId = "base-q8_0")
        val request = WarmRequest.of(settings)
        assertEquals("base-q8_0", request?.modelID)
        assertEquals(request, WarmRequest.of(settings.copy(numberRowEnabled = !settings.numberRowEnabled)))
        assertNull(WarmRequest.of(settings.copy(localTranscriptionEnabled = false)))
        assertNull(WarmRequest.of(settings.copy(chosenModelIdleTimeout = ModelIdleTimeout.IMMEDIATELY)))
        assertNull(WarmRequest.of(settings.copy(localModelId = "")))
        assertNotEquals(request, WarmRequest.of(settings.copy(localModelId = "small-q8_0")))
    }

    private companion object {
        const val HOLD = 60_000L
    }
}
