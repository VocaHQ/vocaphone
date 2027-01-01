package com.vocahq.vocaphone.ui

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class FirstFrameTest {

    @Test
    fun `the splash stays until the first page is ready`() {
        assertTrue(holdsFirstFrame(ready = false, nowMillis = 999, deadlineMillis = 1_000))
        assertFalse(holdsFirstFrame(ready = true, nowMillis = 0, deadlineMillis = 1_000))
    }

    @Test
    fun `a read that never answers cannot keep the app hidden`() {
        assertFalse(holdsFirstFrame(ready = false, nowMillis = 1_000, deadlineMillis = 1_000))
    }

    @Test
    fun `settings are not loaded until the store has answered`() {
        assertFalse(ScreenSettings().isLoaded)
    }
}
