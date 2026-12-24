package com.vocahq.vocaphone.ime

import kotlin.math.hypot
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class SwipeTraceTest {
    private fun trace() = SwipeTrace(SwipeLayout.MAX_TRACE_POINTS, SwipeLayout.TRACE_SPACING)

    /** A finger along [word]'s keys, [stepsPerSegment] events from one letter to the next. */
    private fun SwipeTrace.follow(word: String, stepsPerSegment: Int): FloatArray {
        val path = SwipeLayout.interpolate(word, stepsPerSegment)
        for (index in path.indices step 2) add(path[index], path[index + 1])
        return path
    }

    @Test
    fun `a swipe keeps taking letters after the accent hold time`() {
        assertTrue(SwipeLayout.mayEnterLetter(started = false, heldMs = 299))
        assertFalse(SwipeLayout.mayEnterLetter(started = false, heldMs = 300))
        assertTrue(SwipeLayout.mayEnterLetter(started = true, heldMs = 300))
        assertTrue(SwipeLayout.mayEnterLetter(started = true, heldMs = 4_000))
    }

    @Test
    fun `a long swipe keeps its whole shape in the fixed buffer`() {
        val trace = trace()
        val path = trace.follow("internationalization", stepsPerSegment = 60)
        assertTrue(trace.size <= SwipeLayout.MAX_TRACE_POINTS)
        val kept = trace.toFloatArray()
        assertEquals(path[0], kept[0], 0.001f)
        assertEquals(path[path.size - 2], kept[kept.size - 2], SwipeLayout.TRACE_SPACING)
        assertEquals(path[path.size - 1], kept[kept.size - 1], SwipeLayout.TRACE_SPACING)
        // Nowhere along the way is the finger far from a point that was kept,
        // well inside the key and a bit a corner is allowed.
        for (index in path.indices step 2) {
            val nearest = (kept.indices step 2).minOf { hypot(kept[it] - path[index], kept[it + 1] - path[index + 1]) }
            assertTrue("point ${index / 2} is $nearest keys from the kept path", nearest < 0.6f)
        }
        assertTrue(SwipeLayout.lettersLieOnPath("internationalization", SwipeLayout.samplePoints(path)) ==
            SwipeLayout.lettersLieOnPath("internationalization", SwipeLayout.samplePoints(kept)))
        assertEquals(SwipeLayout.simplify(path).size, SwipeLayout.simplify(kept).size)
    }

    @Test
    fun `a path longer than the buffer is thinned end to end`() {
        val trace = SwipeTrace(capacity = 64, minSpacing = 0.12f)
        repeat(10_000) { trace.add(it * 0.05f, 0f) }
        assertTrue(trace.size in 32..64)
        val kept = trace.toFloatArray()
        assertEquals(0f, kept[0], 0f)
        assertEquals(499.95f, kept[kept.size - 2], 0.12f)
        val gaps = (2 until trace.size * 2 step 2).map { kept[it] - kept[it - 2] }
        assertTrue("even spacing, not a hole: $gaps", gaps.max() < gaps.min() * 1.5f)
    }

    @Test
    fun `resting jitter is not stored and a short path is kept as it was`() {
        val trace = trace()
        trace.add(1f, 1f)
        repeat(500) { trace.add(1.01f, 1f) }
        assertEquals(1, trace.size)
        trace.add(2f, 1f)
        assertEquals(listOf(1f, 1f, 2f, 1f), trace.toFloatArray().toList())
    }

    @Test
    fun `clearing starts over at the fine spacing`() {
        val trace = trace()
        trace.follow("internationalization", stepsPerSegment = 60)
        trace.clear()
        assertEquals(0, trace.size)
        assertEquals(0, trace.toFloatArray().size)
        trace.add(0f, 0f)
        trace.add(0.13f, 0f)
        assertEquals(2, trace.size)
    }

    @Test
    fun `the trail's end is always the finger`() {
        val trail = SwipeTrail(minSpacingPx = 6f)
        repeat(5_000) { trail.add(it * 2f, 0f) }
        assertEquals(9_998f, trail.trace.tipX, 0f)
        assertEquals(0f, trail.trace.x(0), 0f)
        val before = trail.version
        trail.clear()
        assertTrue(trail.version > before)
        // A tap clears an empty trail: nothing to redraw.
        val cleared = trail.version
        trail.clear()
        assertEquals(cleared, trail.version)
    }
}
