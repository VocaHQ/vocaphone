package com.vocahq.vocaphone.audio

import java.io.File
import java.io.IOException
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class DictationRecordingTest {

    @get:Rule
    val folder = TemporaryFolder()

    private val frame = ShortArray(1_600) { 500 }

    @Test
    fun `a full disk keeps what was saved and goes on counting what was heard`() {
        val file = File(folder.root, "full.wav")
        val writer = WavWriter(file)
        var writes = 0
        val recording = DictationRecording { samples ->
            writes++
            if (writes == 6) throw IOException("No space left on device")
            writer.write(samples)
        }

        repeat(10) { recording.append(frame) }
        writer.close()

        assertTrue(recording.incomplete)
        assertEquals(1_000L, recording.capturedMillis)
        // Space freed later must not leave a hole in the middle of the file.
        assertEquals(6, writes)
        assertEquals(WavWriter.HEADER_BYTES + 5L * 3_200, file.length())
        assertTrue(UsableRecording.isWorthKeeping(file))
    }

    @Test
    fun `frames that never arrived leave the queued ones to be written`() {
        var writes = 0
        val recording = DictationRecording { writes++ }
        recording.append(frame)
        assertFalse(recording.incomplete)

        recording.loseFrames()
        recording.append(frame)

        assertTrue(recording.incomplete)
        assertEquals(2, writes)
    }

    @Test
    fun `a file too short or silent is not worth keeping`() {
        fun wav(name: String, samples: ShortArray) =
            File(folder.root, name).also { file -> WavWriter(file).use { it.write(samples) } }

        assertFalse(UsableRecording.isWorthKeeping(wav("short.wav", ShortArray(3_200) { 500 })))
        assertFalse(UsableRecording.isWorthKeeping(wav("silent.wav", ShortArray(16_000))))
        assertFalse(UsableRecording.isWorthKeeping(File(folder.root, "missing.wav")))
        // Sound only near the end, past the first block read.
        assertTrue(UsableRecording.isWorthKeeping(wav("late.wav", ShortArray(80_000) { if (it > 79_000) 500 else 0 })))
    }
}
