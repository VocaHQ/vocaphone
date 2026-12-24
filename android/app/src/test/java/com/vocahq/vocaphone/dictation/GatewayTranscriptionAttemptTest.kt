package com.vocahq.vocaphone.dictation

import com.vocahq.vocaphone.gateway.GatewayException
import java.io.IOException
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

@OptIn(kotlinx.coroutines.ExperimentalCoroutinesApi::class)
class GatewayTranscriptionAttemptTest {

    @Test
    fun `an unforeseen error keeps the recording for retry`() = runTest {
        val failures = mutableListOf<GatewayException>()
        val problem = IllegalStateException("unforeseen")

        val transcript = attemptGatewayTranscription(attempt = { throw problem }, onFailure = { failures += it })

        assertNull(transcript)
        assertTrue(failures.single().retainsAudio)
        assertSame(problem, failures.single().cause)
    }

    @Test
    fun `a gateway failure is passed on as it is`() = runTest {
        val failures = mutableListOf<GatewayException>()
        val refused = GatewayException.fromStatus(413, null)

        attemptGatewayTranscription(attempt = { throw refused }, onFailure = { failures += it })

        assertSame(refused, failures.single())
    }

    @Test
    fun `a transcript is returned and nothing fails`() = runTest {
        assertEquals("hello", attemptGatewayTranscription(attempt = { "hello" }, onFailure = { error("no failure") }))
    }

    @Test
    fun `a cancel is not a failure, even as the error of the call it closed`() = runTest {
        for (surfacesAs in listOf(null, IOException("Canceled"))) {
            val failures = mutableListOf<GatewayException>()
            var thrown: Throwable? = null
            val job = launch {
                try {
                    attemptGatewayTranscription(
                        attempt = {
                            try {
                                awaitCancellation()
                            } catch (error: CancellationException) {
                                throw surfacesAs ?: error
                            }
                        },
                        onFailure = { failures += it },
                    )
                } catch (error: Throwable) {
                    thrown = error
                    throw error
                }
            }
            runCurrent()

            job.cancelAndJoin()

            assertTrue(failures.isEmpty())
            assertTrue(thrown is CancellationException)
        }
    }

    @Test
    fun `an incomplete recording offers retry only for a part that was saved`() {
        assertTrue(incompleteRecording(partSaved = true).retainsAudio)
        assertFalse(incompleteRecording(partSaved = false).retainsAudio)
    }

    @Test
    fun `a failure over an incomplete recording says so and stays what it was`() {
        val refused = GatewayException.fromStatus(401, "unauthorized")
        val noted = refused.notingIncompleteRecording(partSaved = true)
        assertEquals("unauthorized", noted.code)
        assertTrue(noted.retainsAudio)
        assertTrue(noted.userMessage.contains("token"))
        assertTrue(noted.userMessage.contains("Only part of this recording"))
        // With no samples on disk there is nothing to offer Retry for.
        assertFalse(refused.notingIncompleteRecording(partSaved = false).retainsAudio)
    }
}
