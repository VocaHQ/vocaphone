package com.vocahq.vocaphone.dictation

import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotSame
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class StartRequestsTest {
    private val requests = StartRequests()

    @Test
    fun `a recording that ends leaves the start queued behind it alone`() {
        val recording = requests.request()
        val queued = requests.request()
        assertNotSame(requests.signal(recording), requests.signal(queued))

        // The time limit and a recorder error complete the signal directly.
        requests.signal(recording)!!.complete(Unit)

        assertFalse(requests.isOpen(recording))
        assertTrue(requests.isOpen(queued))
    }

    @Test
    fun `a start let go of before its turn is gone when its turn comes`() {
        val id = requests.request()
        val signal = requests.signal(id)!!

        requests.finish(id)

        assertTrue(signal.isCompleted)
        assertNull(requests.signal(id))
    }

    @Test
    fun `cancel withdraws every start, whoever made it, but none made after it`() {
        val before = List(3) { requests.request() }

        requests.finishAll()

        assertTrue(before.none(requests::isOpen))
        assertTrue(requests.isOpen(requests.request()))
    }

    @Test
    fun `an old release does not end a newer start`() {
        val old = requests.request()
        requests.finish(old)
        val newer = requests.request()

        requests.finish(old)

        assertTrue(requests.isOpen(newer))
        assertFalse(requests.isOpen(-1L))
    }
}
