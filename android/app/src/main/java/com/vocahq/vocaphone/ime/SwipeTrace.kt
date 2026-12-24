package com.vocahq.vocaphone.ime

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.setValue

/**
 * A finger's path in a fixed buffer, however long it gets.
 *
 * Points closer than [minSpacing] to the last one kept are skipped. When the
 * buffer is full every other point is dropped and the spacing doubles, so a
 * long path is stored more coarsely from end to end instead of being cut off
 * where the buffer ran out: a swiped "international" kept its first eleven
 * keys' worth and lost the rest. Nothing is allocated per point; one instance
 * is reused for every touch.
 */
internal class SwipeTrace(private val capacity: Int, private val minSpacing: Float) {
    private val points = FloatArray(capacity * 2)
    private var spacing = minSpacing

    var size: Int = 0
        private set

    /** Where the finger is now, kept or not. */
    var tipX: Float = 0f
        private set
    var tipY: Float = 0f
        private set

    fun x(index: Int): Float = points[index * 2]

    fun y(index: Int): Float = points[index * 2 + 1]

    fun clear() {
        size = 0
        spacing = minSpacing
    }

    fun add(x: Float, y: Float) {
        tipX = x
        tipY = y
        if (size > 0 && distanceSquaredFromLast(x, y) < spacing * spacing) return
        if (size == capacity) thin()
        points[size * 2] = x
        points[size * 2 + 1] = y
        size += 1
    }

    /** The path as `x, y` pairs. It always ends where the finger did, to within [minSpacing]. */
    fun toFloatArray(): FloatArray {
        val addTip = size > 0 && distanceSquaredFromLast(tipX, tipY) >= minSpacing * minSpacing
        val out = points.copyOf((size + if (addTip) 1 else 0) * 2)
        if (addTip) {
            out[size * 2] = tipX
            out[size * 2 + 1] = tipY
        }
        return out
    }

    private fun distanceSquaredFromLast(x: Float, y: Float): Float {
        val dx = x - points[size * 2 - 2]
        val dy = y - points[size * 2 - 1]
        return dx * dx + dy * dy
    }

    private fun thin() {
        var kept = 0
        var from = 0
        while (from < size) {
            points[kept * 2] = points[from * 2]
            points[kept * 2 + 1] = points[from * 2 + 1]
            kept += 1
            from += 2
        }
        size = kept
        spacing *= 2f
    }
}

/**
 * The line drawn behind a swiping finger. [version] is the only snapshot
 * state, read while drawing, so a point redraws the trail and recomposes
 * nothing; a tap that never becomes a swipe does not touch it.
 */
internal class SwipeTrail(minSpacingPx: Float) {
    val trace = SwipeTrace(CAPACITY, minSpacingPx)

    var version by mutableIntStateOf(0)
        private set

    fun add(x: Float, y: Float) {
        trace.add(x, y)
        version += 1
    }

    fun clear() {
        if (trace.size == 0) return
        trace.clear()
        version += 1
    }

    private companion object {
        const val CAPACITY = 160
    }
}
