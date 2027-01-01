package com.vocahq.vocaphone.audio

import org.junit.Assert.assertEquals
import org.junit.Test

class OpenWithRetriesTest {
    private var opens = 0

    private fun run(opensOn: Int = 0, releasedAfterPause: Int = 0, releasedAfterOpen: Int = 0): OpenOutcome {
        var wanted = true
        var pauses = 0
        return openWithRetries(
            attempts = 3,
            wanted = { wanted },
            pause = { if (++pauses == releasedAfterPause) wanted = false },
            open = {
                opens++
                if (opens == releasedAfterOpen) wanted = false
                opens == opensOn
            },
        )
    }

    @Test
    fun `a microphone handed back late still opens`() {
        assertEquals(OpenOutcome.OPENED, run(opensOn = 3))
        assertEquals(3, opens)
    }

    @Test
    fun `a release during a pause stops the next attempt`() {
        assertEquals(OpenOutcome.UNWANTED, run(opensOn = 2, releasedAfterPause = 1))
        assertEquals(1, opens)
    }

    @Test
    fun `a release during the last attempt is not a microphone failure`() {
        assertEquals(OpenOutcome.UNWANTED, run(releasedAfterOpen = 3))
    }

    @Test
    fun `a microphone that never opens is unavailable`() {
        assertEquals(OpenOutcome.UNAVAILABLE, run())
    }
}
