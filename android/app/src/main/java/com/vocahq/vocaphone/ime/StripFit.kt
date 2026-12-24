package com.vocahq.vocaphone.ime

/**
 * Which cells the strip shows and how wide each is. Every word in view is
 * whole: "daughter" and "daughters" cut to the same "daught…" are no choice at
 * all. What does not fit waits past the edge, one scroll away.
 */
internal object StripFit {
    /** [order] is every cell from left to right, the first [visible] of them in view; [widths] is by cell. */
    class Fit(val order: List<Int>, val visible: Int, val widths: IntArray)

    /** No cell is wider than this many strips: a saved word can be any length, a width in Compose cannot. */
    private const val MAX_STRIPS = 4

    /**
     * [needed] is what each cell needs to show its text whole. Cells that may
     * [yield] leave first, the last one first; the others only when they must.
     * One that [shortens], a snippet's preview, never asks for more than half.
     */
    fun of(needed: IntArray, yields: BooleanArray, shortens: BooleanArray, available: Int, divider: Int): Fit {
        val wanted = IntArray(needed.size) {
            minOf(needed[it], if (shortens[it]) available / 2 else available * MAX_STRIPS)
        }
        val cells = wanted.indices.toMutableList()
        val hidden = ArrayList<Int>()
        fun room() = available - divider * (cells.size - 1)
        while (cells.size > 1 && cells.sumOf { wanted[it] } > room()) {
            val out = cells.lastOrNull { yields[it] } ?: cells.last()
            cells.remove(out)
            hidden.add(0, out)
        }
        val widths = wanted.copyOf()
        if (cells.isNotEmpty()) {
            val even = room() / cells.size
            // Nothing to spare when one word alone is wider than the strip: it scrolls.
            val spare = maxOf(0, room() - cells.sumOf { widths[it] })
            // Even cells hold still between letters, so they are the first choice.
            val isEven = cells.all { wanted[it] <= even }
            for (cell in cells) widths[cell] = if (isEven) even else widths[cell] + spare / cells.size
            // The rounding goes to the last one, so nothing hidden peeks in.
            widths[cells.last()] += maxOf(0, room() - cells.sumOf { widths[it] })
        }
        return Fit(cells + hidden, cells.size, widths)
    }
}
