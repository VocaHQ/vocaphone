package com.vocahq.vocaphone.ime

import android.media.AudioManager
import android.os.SystemClock

/**
 * When the keys were last touched, for [StripDeadZone]. Written by one
 * observer on the key area (not per key) and read when the strip is tapped.
 */
internal class KeyTouchClock {
    @Volatile
    var lastDownMs: Long = Long.MIN_VALUE / 2
        private set

    @Volatile
    var pointersDown: Int = 0
        private set

    /** A pointer event on the keys: [newDown] when a finger just touched, [pressed] fingers down now. */
    fun observe(newDown: Boolean, pressed: Int, nowMs: Long = SystemClock.uptimeMillis()) {
        if (newDown) lastDownMs = nowMs
        pointersDown = pressed
    }
}

/**
 * What the last key touched still has to decide, settled when another finger
 * comes down: a space waiting for its lift goes out first, a letter waiting
 * to open its accents stops waiting. Every key calls [down] before it types,
 * so there is never more than one touch to settle.
 */
internal class KeyRollover {
    private var owner: Any? = null
    private var settle: (() -> Unit)? = null

    /** [touch] came down; [onNextDown] runs if another touch does before [up]. */
    fun down(touch: Any, onNextDown: (() -> Unit)? = null) {
        val earlier = settle
        owner = touch
        settle = onNextDown
        earlier?.invoke()
    }

    fun up(touch: Any) {
        if (owner !== touch) return
        owner = null
        settle = null
    }
}

/**
 * The keys' height and spacing in a window [KeyboardFit.of] was asked about.
 * [keyHeightDp] and [rowGapDp] are the Settings sizes wherever the keyboard
 * leaves the app enough room, and smaller in a short window (a phone on its
 * side), where the portrait sizes covered most of the screen.
 */
internal data class KeyboardFit(val keyHeightDp: Float, val rowGapDp: Float, val shrunk: Boolean) {
    companion object {
        /**
         * Most of the window's height the keyboard should take, bar
         * included. A target: keys stop shrinking at [MIN_KEY_DP], so with the
         * number row, or in emoji search, a very short window goes over it.
         */
        const val MAX_SHARE = 0.65f

        /** The same in a window under [SHORT_WINDOW_DP] tall. */
        const val MAX_SHARE_SHORT = 0.55f
        const val SHORT_WINDOW_DP = 480
        const val MIN_KEY_DP = 24f
        const val MIN_GAP_DP = 4f

        /** The first key height that still has room for a 27 sp letter. */
        private const val FULL_LABEL_DP = 36f

        /**
         * [rows] of keys [keyHeightDp] tall, with [chromeDp] of bar and margins
         * around them, in a window [windowHeightDp] tall. Gaps and keys shrink
         * together. An unknown window height changes nothing.
         */
        fun of(keyHeightDp: Float, rows: Int, chromeDp: Float, windowHeightDp: Int): KeyboardFit {
            val gap = KeyCell.ROW_GAP_DP
            val natural = keyHeightDp * rows + gap * (rows - 1)
            val share = if (windowHeightDp < SHORT_WINDOW_DP) MAX_SHARE_SHORT else MAX_SHARE
            val room = windowHeightDp * share - chromeDp
            if (windowHeightDp <= 0 || natural <= room) return KeyboardFit(keyHeightDp, gap, shrunk = false)
            val area = room.coerceAtLeast(MIN_KEY_DP * rows + MIN_GAP_DP * (rows - 1))
            // The gaps give way first where the keys would drop under their floor.
            val fittedGap = (gap * area / natural)
                .coerceAtMost((area - MIN_KEY_DP * rows) / (rows - 1))
                .coerceAtLeast(MIN_GAP_DP)
            return KeyboardFit((area - fittedGap * (rows - 1)) / rows, fittedGap, shrunk = true)
        }

        /** How much smaller a label is drawn on a key too short for it. */
        fun labelScale(keyHeightDp: Float): Float = (keyHeightDp / FULL_LABEL_DP).coerceIn(0.6f, 1f)
    }
}

/**
 * The lower half of the suggestion strip, just after a key press, belongs to
 * the top row. Nobody reads a new suggestion and taps it within a quarter of a
 * second of the last key; a tap there is an "e" aimed high, and picking the
 * word under it would replace what they are typing.
 */
internal object StripDeadZone {
    const val WINDOW_MS = 250L

    /** A tap at [yFraction] of the strip's height (0 top, 1 bottom) types a key instead. */
    fun typesKey(nowMs: Long, lastKeyDownMs: Long, keysDown: Int, yFraction: Float): Boolean =
        yFraction >= 0.5f && (keysDown > 0 || nowMs - lastKeyDownMs in 0..WINDOW_MS)

    /** A letter key and its horizontal extent, top edge, in root pixels. */
    data class KeySpan<K>(val key: K, val left: Float, val right: Float, val top: Float)

    /**
     * The top-row letter under [x], or the nearest one to it. The top row is
     * the letter keys with the smallest top edge, so a number row above the
     * letters is not mistaken for it.
     */
    fun <K> topRowKey(x: Float, keys: List<KeySpan<K>>): K? {
        if (keys.isEmpty()) return null
        val top = keys.minOf { it.top }
        val row = keys.filter { it.top - top < 1f }
        row.firstOrNull { x >= it.left && x < it.right }?.let { return it.key }
        return row.minByOrNull { kotlin.math.abs((it.left + it.right) / 2f - x) }?.key
    }
}

/**
 * Where a key is drawn inside the rectangle that takes its touches.
 *
 * The rectangles tile the key area, so the gap between two keys or two rows,
 * the margin at the screen edge and the half-key space beside a short row all
 * type the nearest key, as they do on Gboard. Before this each key took
 * touches only where it was drawn, and a finger that came down between two
 * rows typed nothing. Tiling also puts every letter on one column grid: a
 * row's keys no longer drift with how many gaps that row happens to have.
 *
 * Sides are dp. [leadShare] and [trailShare] are the space beside a short row
 * (the home row's `a` and `l`), as a share of the rectangle's width.
 */
internal data class KeyCell(
    val leftDp: Float,
    val topDp: Float,
    val rightDp: Float,
    val bottomDp: Float,
    val leadShare: Float = 0f,
    val trailShare: Float = 0f,
) {
    /** Left, top, right and bottom of the drawn key inside a rectangle [widthPx] wide, into [out]. */
    fun insets(widthPx: Int, density: Float, out: IntArray) {
        out[0] = (widthPx * leadShare).toInt() + Math.round(leftDp * density)
        out[1] = Math.round(topDp * density)
        out[2] = (widthPx * trailShare).toInt() + Math.round(rightDp * density)
        out[3] = Math.round(bottomDp * density)
    }

    companion object {
        /** Between two keys in a row: Gboard's is 5.3 dp. */
        const val KEY_GAP_DP = 5f

        /**
         * Between two rows: Gboard's, which puts rows 59 dp apart with 47 dp
         * keys. It was 5 dp, which made the keyboard look cramped and shorter
         * than the system one. The gap types the nearest key (cells), so it
         * costs no touch area.
         */
        const val ROW_GAP_DP = 12f

        /** Left of the first key and right of the last, on top of half a key gap. */
        const val EDGE_DP = 2f

        /**
         * The cell of a key of [weight]. [leadingSpace] and [trailingSpace] are
         * the row's, in key weights, and belong to its first and last key.
         * [aboveDp] and [belowDp] are what the first and last row take of the
         * space outside the key area.
         */
        fun of(
            firstRow: Boolean,
            lastRow: Boolean,
            firstKey: Boolean,
            lastKey: Boolean,
            weight: Float,
            leadingSpace: Float = 0f,
            trailingSpace: Float = 0f,
            aboveDp: Float = 0f,
            belowDp: Float = 0f,
            rowGapDp: Float = ROW_GAP_DP,
        ): KeyCell {
            val lead = if (firstKey) leadingSpace else 0f
            val trail = if (lastKey) trailingSpace else 0f
            val total = lead + weight + trail
            return KeyCell(
                leftDp = KEY_GAP_DP / 2,
                topDp = if (firstRow) aboveDp else rowGapDp / 2,
                rightDp = KEY_GAP_DP / 2,
                bottomDp = if (lastRow) belowDp else rowGapDp / 2,
                leadShare = if (total > 0f) lead / total else 0f,
                trailShare = if (total > 0f) trail / total else 0f,
            )
        }

        /** How much row weight the cell takes: the key's, and its row's space if it is at an end. */
        fun weight(firstKey: Boolean, lastKey: Boolean, weight: Float, leadingSpace: Float, trailingSpace: Float): Float =
            weight + (if (firstKey) leadingSpace else 0f) + (if (lastKey) trailingSpace else 0f)

        /** The height of a row of cells around keys [keyHeightDp] tall. */
        fun rowHeightDp(
            keyHeightDp: Float,
            firstRow: Boolean,
            lastRow: Boolean,
            aboveDp: Float = 0f,
            belowDp: Float = 0f,
        ): Float = keyHeightDp +
            (if (firstRow) aboveDp else ROW_GAP_DP / 2) +
            (if (lastRow) belowDp else ROW_GAP_DP / 2)
    }
}

/** "Sound on keypress": the system's own key clicks. */
internal object KeyClick {
    fun effectFor(type: KeyboardKeyType): Int = when (type) {
        KeyboardKeyType.DELETE -> AudioManager.FX_KEYPRESS_DELETE
        KeyboardKeyType.SPACE -> AudioManager.FX_KEYPRESS_SPACEBAR
        KeyboardKeyType.RETURN -> AudioManager.FX_KEYPRESS_RETURN
        else -> AudioManager.FX_KEYPRESS_STANDARD
    }
}

/**
 * Key-down feedback the keys share: one object for the life of the keyboard,
 * so turning the sound on does not recompose forty keys. [play] is a one-way
 * call into the audio service; nothing is loaded on the press.
 *
 * The switches here are read by the gestures when a finger moves, never
 * during composition, so flipping one in Settings does not restart forty
 * `pointerInput` blocks.
 */
internal class KeyFeedback(private val audio: AudioManager?) {
    @Volatile
    var soundOn: Boolean = false

    /** "Haptic feedback on keypress". On, the system `KEYBOARD_TAP` (which follows the system's own switch). */
    @Volatile
    var hapticsOn: Boolean = true

    /** "Space-bar cursor control": a held space bar becomes a trackpad. */
    @Volatile
    var spaceCursorOn: Boolean = true

    /** More than one typing layout is on, so a sideways swipe on space changes layout. */
    @Volatile
    var layoutSwipeOn: Boolean = false

    /** Space-bar drags so far: tells the service where one ends and the next begins. */
    var cursorDrags: Int = 0

    fun play(type: KeyboardKeyType) {
        if (!soundOn) return
        runCatching { audio?.playSoundEffect(KeyClick.effectFor(type), -1f) }
    }
}
