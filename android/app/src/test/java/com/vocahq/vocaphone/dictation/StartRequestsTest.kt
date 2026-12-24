package com.vocahq.vocaphone.dictation

import com.vocahq.vocaphone.core.DictationPhase
import com.vocahq.vocaphone.core.DictationState
import com.vocahq.vocaphone.ime.MicDictationAction
import com.vocahq.vocaphone.ime.MicDictationControl
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.Job
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.currentTime
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import kotlinx.coroutines.withContext
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

@OptIn(ExperimentalCoroutinesApi::class)
class StartRequestsTest {

    @Test
    fun aCancelledDictationHoldsTheSlotUntilItHasStopped() = runTest {
        val decode = CompletableDeferred<Unit>()
        val job = launch { withContext(NonCancellable) { decode.await() } }
        runCurrent()
        job.cancel()
        runCurrent()

        // What start() used to ask, and why the next one did not wait.
        assertFalse(job.isActive)
        assertTrue(job.isUnfinished())

        decode.complete(Unit)
        runCurrent()
        assertFalse(job.isUnfinished())
        assertFalse((null as Job?).isUnfinished())
    }

    @Test
    fun aStartLetGoWhileItWaitsNeverRuns() {
        val queue = StartQueue(Any())
        val ticket = queue.join()!!
        assertTrue(queue.withdraw())
        assertFalse(queue.claim(ticket))

        // The next press is a request of its own, and the old one stays dead.
        val next = queue.join()!!
        assertFalse(queue.claim(ticket))
        assertTrue(queue.claim(next))
        assertFalse(queue.withdraw())
    }

    @Test
    fun aSecondTapWhileOneWaitsIsTheSameRequest() {
        val queue = StartQueue(Any())
        val ticket = queue.join()!!
        assertNull(queue.join())
        assertTrue(queue.claim(ticket))
        assertNotNull(queue.join())
    }

    @Test
    fun oneTapDeliveredTwiceStartsOnce() {
        val requests = StartRequests()
        val tap = requests.issue()
        // Refused promotions deliver it again before anything started: still good.
        assertTrue(requests.isOpen(tap))
        assertTrue(requests.use(tap))

        // The launcher's copy, after a quick Finish or Cancel.
        assertFalse(requests.isOpen(tap))
        assertFalse(requests.use(tap))
    }

    @Test
    fun aNewTapIsNotTakenForTheLast() {
        val requests = StartRequests()
        val first = requests.issue()
        requests.use(first)
        val second = requests.issue()
        assertFalse(requests.isOpen(first))
        assertTrue(requests.use(second))
    }

    @Test
    fun aTapLetGoBeforeItArrivesIsWithdrawn() {
        val requests = StartRequests()
        val tap = requests.issue()
        requests.withdraw()
        assertFalse(requests.use(tap))
        assertTrue(requests.use(requests.issue()))
    }

    @Test
    fun aDeliveryWithoutAnIdStartsNothing() {
        val requests = StartRequests()
        assertFalse(requests.isOpen(0L))
        requests.issue()
        assertFalse(requests.isOpen(0L))
        assertEquals(false, requests.use(0L))
    }

    private fun phases(starting: Boolean, dictation: DictationPhase) =
        shownState(DictationState(phase = dictation), starting).phase

    @Test
    fun aWaitingStartShowsOverAnythingButADictationAtWork() {
        for (phase in DictationPhase.entries.filter { it != DictationPhase.STARTING }) {
            assertEquals(phase, phases(starting = false, phase))
            assertEquals(if (phase.isBusy) phase else DictationPhase.STARTING, phases(starting = true, phase))
        }
    }

    @Test
    fun startingOffersCancelAndNeverClaimsTheMicrophone() {
        val state = shownState(DictationState(), starting = true)
        assertTrue(state.phase.isBusy)
        assertFalse(state.isRecording)
        assertEquals("Starting", state.statusText)
        assertFalse(RecordingNotice.of(state).offersFinish)
        assertNull(RecordingNotice.of(state).recordingSinceElapsedMillis)
        assertTrue(MicDictationControl.showsSeparateCancel(state.phase))
        assertEquals(MicDictationAction.NONE, MicDictationControl.tap(state.phase))
    }

    @Test
    fun startingShowsFromTheTapUntilTheMicrophoneIsOpen() = runTest {
        val dictation = MutableStateFlow(DictationState())
        val queue = StartQueue(Any())
        val shown = ShownDictationState(dictation, queue.starting)
        val seen = mutableListOf<DictationPhase>()
        backgroundScope.launch { shown.collect { seen += it.phase } }
        runCurrent()

        val ticket = queue.join()
        // At once, for a caller that reads it straight after the tap.
        assertEquals(DictationPhase.STARTING, shown.value.phase)
        runCurrent()
        queue.claim(ticket)
        runCurrent()
        dictation.value = DictationState(phase = DictationPhase.LISTENING)
        queue.opened()
        runCurrent()
        dictation.value = DictationState()
        runCurrent()

        assertEquals(
            listOf(DictationPhase.IDLE, DictationPhase.STARTING, DictationPhase.LISTENING, DictationPhase.IDLE),
            seen,
        )
    }

    @Test
    fun startingGoesWithTheRequest() {
        val queue = StartQueue(Any())

        // Cancelled or let go while it waits.
        queue.join()
        queue.withdraw()
        assertFalse(queue.starting.value)

        // The same once it has the slot and the microphone is not open yet.
        queue.claim(queue.join())
        assertTrue(queue.starting.value)
        assertFalse(queue.withdraw())
        assertFalse(queue.starting.value)

        // It got the slot and failed, or something was missing.
        queue.claim(queue.join())
        queue.opened()
        assertFalse(queue.starting.value)
    }

    @Test
    fun theDictationThatEndsDoesNotHideTheStartWaitingForIt() {
        val queue = StartQueue(Any())
        queue.join()
        queue.opened()
        assertTrue(queue.starting.value)
    }

    @Test
    fun aStartThatNeverWaitedShowsNothingNew() {
        val queue = StartQueue(Any())
        assertTrue(queue.claim(null))
        assertFalse(queue.starting.value)
    }

    @Test
    fun aWaitingStartDoesNotHideTheTranscriptFromThePad() {
        val done = DictationState(phase = DictationPhase.READY_TO_INSERT, transcript = "words")
        assertEquals(DictationPhase.STARTING, shownState(done, starting = true).phase)
        assertEquals("words", finishedTranscript(done))
        assertNull(finishedTranscript(done.copy(phase = DictationPhase.INSERTED)))
        assertNull(finishedTranscript(DictationState()))
    }

    @Test
    fun theNextStartLetsThePadTakeTheTranscriptFirst() = runTest {
        val dictation = MutableStateFlow(DictationState(phase = DictationPhase.READY_TO_INSERT, transcript = "words"))
        val waiting = launch { awaitTranscriptTaken(dictation) }
        runCurrent()
        assertTrue(waiting.isActive)
        dictation.value = DictationState()
        runCurrent()
        assertTrue(waiting.isCompleted)

        // Nothing to take, nothing to wait for.
        awaitTranscriptTaken(dictation)
        assertEquals(0L, currentTime)
    }

    @Test
    fun aTranscriptNobodyTakesDoesNotHoldTheStartForLong() = runTest {
        awaitTranscriptTaken(
            MutableStateFlow(DictationState(phase = DictationPhase.READY_TO_INSERT, transcript = "words")),
        )
        assertEquals(TRANSCRIPT_TAKEN_MILLIS, currentTime)
    }
}
