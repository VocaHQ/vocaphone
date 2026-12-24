package com.vocahq.vocaphone.audio

import android.content.ContextWrapper
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Test

class AudioCaptureStartTest {

    private val errors = mutableListOf<Throwable>()
    private val capture = AudioCapture(ContextWrapper(null), onFrame = { _, _ -> }, onError = { errors += it })

    @Test
    fun aStartLetGoBeforeTheMicrophoneOpensNeverReachesIt() = runTest {
        assertFalse(capture.start(stillWanted = { false }))
        assertEquals(emptyList<Throwable>(), errors)
    }

    @Test
    fun aStartStillWantedDoesReachIt() = runTest {
        // There is no recorder in a unit test, so getting as far as asking for one is an error.
        assertFalse(capture.start(stillWanted = { true }))
        assertEquals(1, errors.size)
    }
}
