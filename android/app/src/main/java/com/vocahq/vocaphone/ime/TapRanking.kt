package com.vocahq.vocaphone.ime

/**
 * Where the finger landed on each key of the word being typed, as offsets from
 * the key's centre in key widths (x) and key heights (y). NaN where unknown.
 *
 * Kept beside [KeyboardState.composing] rather than inside it: the reducer
 * copies the state on every key, and two fixed arrays here cost nothing per
 * keystroke. [record] follows the composing word as it grows; anything else
 * (a delete, an accent swapped in, a swipe) is realigned against the word the
 * next time it is read, keeping the taps of the prefix that still matches.
 */
internal class TapTrace(private val capacity: Int = 48) {
    private val xs = FloatArray(capacity)
    private val ys = FloatArray(capacity)
    private var length = 0
    private var word = ""

    /** A letter went out: [composing] is the word with it, tapped at ([dx], [dy]). */
    fun record(composing: String, dx: Float, dy: Float) {
        if (composing.isEmpty()) {
            clear()
            return
        }
        val prefixLength = composing.length - 1
        if (length != prefixLength || !composing.startsWith(word) || word.length != prefixLength) {
            realign(composing, prefixLength)
        }
        if (length < capacity) {
            xs[length] = dx
            ys[length] = dy
            length++
        }
        word = composing
    }

    fun clear() {
        length = 0
        word = ""
    }

    /**
     * The taps for [composing], interleaved x0, y0, x1, y1, ..., or null when
     * none of its letters has one. A copy, so it can go to another thread.
     */
    fun snapshot(composing: String): FloatArray? {
        if (composing.isEmpty() || composing.length > capacity) return null
        if (word != composing) {
            realign(composing, composing.length)
            word = composing
        }
        var known = false
        val out = FloatArray(composing.length * 2)
        for (index in 0 until composing.length) {
            out[index * 2] = xs[index]
            out[index * 2 + 1] = ys[index]
            if (!xs[index].isNaN()) known = true
        }
        return out.takeIf { known }
    }

    /** Keep the taps of the prefix [target] shares with [word]; NaN for the rest up to [count]. */
    private fun realign(target: String, count: Int) {
        var shared = 0
        val limit = minOf(word.length, length, target.length, count)
        while (shared < limit && word[shared] == target[shared]) shared++
        val end = minOf(count, capacity)
        for (index in shared until end) {
            xs[index] = Float.NaN
            ys[index] = Float.NaN
        }
        length = end
        word = target.take(end)
    }
}

/**
 * What a tap says about the letter it was meant for.
 *
 * A typo is usually the finger landing on the edge of the key next to the one
 * it meant. How much better the tap fits the wanted key than the typed one is
 * a Gaussian log-likelihood ratio: with `tap` the offset from the typed key's
 * centre and `d` the vector from the typed key to the wanted one,
 * `-(|tap - d|² - |tap|²) / 2σ²`. A tap on the far right of `r` makes `t`
 * plausible; a tap in the middle of `r` makes it unlikely. [SlipCost] charges
 * a wrong letter that much.
 */
internal object TapRanking {
    const val SIGMA = 0.35f

    private val centers: Map<Char, Pair<Float, Float>> = buildMap {
        fun row(y: Float, startX: Float, letters: String) {
            letters.forEachIndexed { index, letter -> put(letter, (startX + index) to y) }
        }
        row(0f, 0f, "qwertyuiop")
        row(1f, 0.5f, "asdfghjkl")
        row(2f, 1.5f, "zxcvbnm")
    }

    /**
     * How much better a tap at ([x], [y]) from [typed]'s centre fits [wanted],
     * as a log-likelihood ratio; negative when it fits worse, null off the
     * letter keys.
     */
    fun letterFit(typed: Char, wanted: Char, x: Float, y: Float): Float? {
        val from = centers[typed] ?: return null
        val to = centers[wanted] ?: return null
        val ex = x - (to.first - from.first)
        val ey = y - (to.second - from.second)
        return -((ex * ex + ey * ey) - (x * x + y * y)) / (2f * SIGMA * SIGMA)
    }
}
