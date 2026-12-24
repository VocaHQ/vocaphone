package com.vocahq.vocaphone.dictation

import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.Job
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.launch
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
}
