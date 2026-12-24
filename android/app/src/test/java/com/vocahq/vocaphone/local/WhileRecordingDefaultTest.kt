package com.vocahq.vocaphone.local

import com.vocahq.vocaphone.core.TranscriptionQuality
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class WhileRecordingDefaultTest {
    private fun cores(vararg clusters: Pair<Int, Int>) = clusters.flatMap { (count, kHz) -> List(count) { kHz } }

    /** Snapdragon 8 Gen 2. */
    private val fast = DecodeCapacity(12, cores(3 to 2_016_000, 4 to 2_803_200, 1 to 3_187_200), 33)

    private fun default(
        model: String,
        phone: DecodeCapacity = fast,
        quality: TranscriptionQuality = TranscriptionQuality.BALANCED,
        translateTo: String = "",
    ) = transcribesWhileRecordingByDefault(
        requireNotNull(LocalModelCatalog.find(model)),
        quality,
        translateTo,
        phone,
    )

    @Test
    fun `a fast phone decodes the small Whisper models while recording`() {
        listOf("tiny-q8_0", "base-q8_0", "small-q8_0").forEach { assertTrue(it, default(it)) }
    }

    @Test
    fun `large Whisper and sherpa models stay off`() {
        listOf("large-v3-turbo-q8_0", "thewhisper-large-v3-turbo-q8_0", "parakeet-unified-0.6b-en")
            .forEach { assertFalse(it, default(it)) }
    }

    @Test
    fun `the wider search and translation stay off`() {
        assertFalse(default("base-q8_0", quality = TranscriptionQuality.ACCURATE))
        assertFalse(default("base-q8_0", translateTo = "en"))
    }

    @Test
    fun `small needs a declared performance class, base does not`() {
        // Snapdragon 845 with 8 GB: four big cores, no declared class.
        val older = DecodeCapacity(8, cores(4 to 1_766_400, 4 to 2_803_200), 0)
        assertTrue(default("base-q8_0", older))
        assertFalse(default("small-q8_0", older))
    }

    @Test
    fun `too little memory, too few fast cores or unknown clocks stay off`() {
        assertFalse(default("base-q8_0", fast.copy(totalRamGB = 6)))
        // Snapdragon 695 and Dimensity 7050: two big cores beside six small
        // ones that run at over 70% of their clock.
        assertFalse(default("base-q8_0", fast.copy(coreMaxKHz = cores(6 to 1_804_800, 2 to 2_208_000))))
        assertFalse(default("base-q8_0", fast.copy(coreMaxKHz = cores(6 to 2_000_000, 2 to 2_600_000))))
        assertFalse(default("base-q8_0", fast.copy(coreMaxKHz = List(8) { 0 })))
        assertFalse(default("base-q8_0", fast.copy(coreMaxKHz = emptyList())))
    }
}
