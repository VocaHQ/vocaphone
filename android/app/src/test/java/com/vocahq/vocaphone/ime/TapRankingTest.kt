package com.vocahq.vocaphone.ime

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class TapRankingTest {
    private val dictionary = SuggestionDictionary(
        words = listOf("the", "he", "rye"),
        bigrams = emptyMap(),
    )

    private fun taps(vararg offsets: Pair<Float, Float>) =
        FloatArray(offsets.size * 2) { if (it % 2 == 0) offsets[it / 2].first else offsets[it / 2].second }

    private fun suggest(typed: String, taps: FloatArray?) = dictionary.suggest(typed, taps = taps).map { it.text }

    @Test
    fun `an r tapped on its right edge reads as t`() {
        assertEquals("the", suggest("rhe", taps(0.45f to 0f, 0f to 0f, 0f to 0f)).first())
    }

    @Test
    fun `where the finger landed decides between two neighbours`() {
        val words = SuggestionDictionary(listOf("tap", "gap"), emptyMap())
        // "f" is next to both; its top edge leans to "t", its right edge to "g".
        val up = words.suggest("fap", taps = taps(0f to -0.45f, 0f to 0f, 0f to 0f))
        val right = words.suggest("fap", taps = taps(0.45f to 0f, 0f to 0f, 0f to 0f))
        assertEquals("tap", up.first().text)
        assertEquals("gap", right.first().text)
    }

    @Test
    fun `the letter fit is a likelihood ratio in key units`() {
        // Centred on r, aiming for t one key right: -(1 - 0) / (2 * 0.35^2).
        assertEquals(-4.08f, TapRanking.letterFit('r', 't', 0f, 0f)!!, 0.01f)
        assertEquals(-0.41f, TapRanking.letterFit('r', 't', 0.45f, 0f)!!, 0.01f)
        assertNull(TapRanking.letterFit('é', 't', 0f, 0f))
    }

    @Test
    fun `the trace follows the composing word`() {
        val trace = TapTrace()
        trace.record("r", 0.4f, 0.1f)
        trace.record("rh", 0f, 0f)
        trace.record("rhe", -0.2f, 0.3f)
        assertArrayEquals(floatArrayOf(0.4f, 0.1f, 0f, 0f, -0.2f, 0.3f), trace.snapshot("rhe"), 0f)
        // A delete keeps the prefix's taps.
        assertArrayEquals(floatArrayOf(0.4f, 0.1f, 0f, 0f), trace.snapshot("rh"), 0f)
        trace.record("rhy", 0.1f, 0.1f)
        assertArrayEquals(floatArrayOf(0.4f, 0.1f, 0f, 0f, 0.1f, 0.1f), trace.snapshot("rhy"), 0f)
        // An accent swapped in for the last letter has no tap of its own.
        val swapped = trace.snapshot("rhý")!!
        assertTrue(swapped[4].isNaN())
        // A word the taps know nothing about has none.
        assertNull(trace.snapshot("xyz"))
        trace.clear()
        assertNull(trace.snapshot("rh"))
    }
}
