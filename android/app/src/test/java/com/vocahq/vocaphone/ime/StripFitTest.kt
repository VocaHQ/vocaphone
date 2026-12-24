package com.vocahq.vocaphone.ime

import org.junit.Assert.assertEquals
import org.junit.Test

class StripFitTest {
    private fun fit(vararg wanted: Int, available: Int = 302, keep: Set<Int> = emptySet()) =
        StripFit.of(wanted, BooleanArray(wanted.size) { it !in keep }, available, divider = 1)

    @Test
    fun `short words share the strip evenly and fill it`() {
        val fit = fit(50, 60, 70)
        assertEquals(3, fit.visible)
        assertEquals(listOf(100, 100, 100), fit.widths.toList())
    }

    @Test
    fun `a long word takes room from a short one before it is cut`() {
        val fit = fit(140, 60, 70)
        assertEquals(3, fit.visible)
        assertEquals(listOf(150, 70, 80), fit.widths.toList())
    }

    @Test
    fun `a word that does not fit whole is left past the edge`() {
        val fit = fit(120, 100, 105, keep = setOf(0))
        assertEquals(listOf(0, 1, 2), fit.order)
        assertEquals(2, fit.visible)
        assertEquals(302, fit.widths[0] + fit.widths[1] + 1)
        assertEquals(105, fit.widths[2])
    }

    @Test
    fun `a word gives way to the emoji after it`() {
        val fit = fit(100, 90, 90, 44, keep = setOf(3))
        assertEquals(listOf(0, 1, 3, 2), fit.order)
        assertEquals(3, fit.visible)
        assertEquals(302, fit.widths[0] + fit.widths[1] + fit.widths[3] + 2)
    }

    @Test
    fun `one word too long for the strip keeps its width and scrolls`() {
        val fit = fit(500)
        assertEquals(1, fit.visible)
        assertEquals(500, fit.widths[0])
        assertEquals(0, fit().visible)
        // A snippet of any length still has a width Compose can hold.
        assertEquals(4 * 302, fit(5_000_000).widths[0])
    }
}
