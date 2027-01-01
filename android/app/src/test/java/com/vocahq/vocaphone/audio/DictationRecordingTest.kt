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
        val recording = DictationRecording {
            object : PcmSink by writer {
                override fun write(samples: ShortArray, count: Int) {
                    writes++
                    if (writes == 6) throw IOException("No space left on device")
                    writer.write(samples, count)
                }
            }
        }

        repeat(10) { recording.append(frame) }
        recording.close()

        assertTrue(recording.incomplete)
        assertEquals(1_000L, recording.capturedMillis)
        // Space freed later must not leave a hole in the middle of the file.
        assertEquals(6, writes)
        assertEquals(WavWriter.HEADER_BYTES + 5L * 3_200, file.length())
        assertTrue(UsableRecording.isWorthKeeping(file))
    }

    @Test
    fun `frames that never arrived leave the queued ones to be written`() {
        val file = File(folder.root, "slow.wav")
        val recording = DictationRecording { WavWriter(file) }
        recording.append(frame)
        assertFalse(recording.incomplete)

        recording.lose(frame)
        recording.append(frame)
        recording.append(frame, afterLoss = true)
        recording.close()

        assertTrue(recording.incomplete)
        // Two frames written, the lost one and the one after it only counted.
        assertEquals(WavWriter.HEADER_BYTES + 2L * 3_200, file.length())
        assertEquals(400L, recording.capturedMillis)
    }

    @Test
    fun `a file that cannot be created is an incomplete recording, not an error`() {
        val recording = DictationRecording { WavWriter(File(folder.root, "missing/dictation.wav")) }

        recording.append(frame)
        recording.close()

        assertTrue(recording.incomplete)
        assertEquals(100L, recording.capturedMillis)
    }

    @Test
    fun `the moment the file stops being whole is told at once, and once per cause`() {
        var told = 0
        var full = false
        val recording = DictationRecording(onIncomplete = { told++ }) {
            object : PcmSink {
                override fun write(samples: ShortArray, count: Int) {
                    if (full) throw IOException("No space left on device")
                }

                override fun close() = Unit
            }
        }
        recording.append(frame)
        assertEquals(0, told)

        full = true
        recording.append(frame)
        assertEquals(1, told)
        recording.append(frame)
        assertEquals(1, told)

        DictationRecording(onIncomplete = { told++ }) { throw IOException("No space left on device") }
        assertEquals(2, told)
        DictationRecording(onIncomplete = { told++ }) { WavWriter(File(folder.root, "lost.wav")) }
            .use { it.lose(frame) }
        assertEquals(3, told)
    }

    @Test
    fun `listening goes on past a lost file only while another copy is whole`() {
        val whole = DictationRecording { WavWriter(File(folder.root, "whole.wav")) }
        assertFalse(whole.nothingKeepsIt { false })

        val full = DictationRecording { throw IOException("No space left on device") }
        assertTrue(full.nothingKeepsIt { false })
        assertFalse(full.nothingKeepsIt { true })

        // A queue that overflowed follows the same rule.
        whole.lose(frame)
        assertTrue(whole.nothingKeepsIt { false })
        assertFalse(whole.nothingKeepsIt { true })
        whole.close()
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
