package com.vocahq.vocaphone.ime

import android.view.KeyEvent
import java.text.BreakIterator

/**
 * The text around the cursor when a space-bar drag began: [text] starts at
 * editor position [start]. [reachesEnd] is false where the read was cut.
 */
internal class CursorWindow(text: String, private val start: Int, private val reachesEnd: Boolean) {
    private val stop = start + text.length

    /** Editor positions between whole characters, the last one included. */
    private val breaks: IntArray

    /** Arrow keys follow the screen, not the text, in mixed directions: such text is left to the editor. */
    val leftToRight: Boolean = text.none {
        when (Character.getDirectionality(it)) {
            Character.DIRECTIONALITY_RIGHT_TO_LEFT, Character.DIRECTIONALITY_RIGHT_TO_LEFT_ARABIC -> true
            else -> false
        }
    }

    init {
        val iterator = BreakIterator.getCharacterInstance().also { it.setText(text) }
        val found = ArrayList<Int>(text.length + 1)
        var at = iterator.first()
        while (at != BreakIterator.DONE) {
            found.add(start + at)
            at = iterator.next()
        }
        breaks = found.toIntArray()
    }

    fun isEnd(position: Int): Boolean = reachesEnd && position >= stop

    /** One character right of [position]; a unit at a time past where the read was cut. */
    fun next(position: Int): Int {
        if (isEnd(position)) return position
        if (position < start || position >= stop) return position + 1
        val found = breaks.binarySearch(position)
        return breaks[if (found >= 0) found + 1 else -found - 1]
    }

    fun previous(position: Int): Int {
        if (position <= 0) return 0
        if (position <= start || position > stop) return position - 1
        val found = breaks.binarySearch(position)
        return breaks[(if (found >= 0) found else -found - 1) - 1]
    }

    companion object {
        /** Characters read either side of the cursor, once per drag. */
        const val EACH_SIDE = 1_000

        /** [read] around a cursor at [position]; null when the two do not fit together. */
        fun of(read: EditorTextWindow, position: Int): CursorWindow? {
            val start = position - read.before.length
            if (read.hasSelection || start < 0) return null
            // A read that was not cut has to begin where the field does.
            if (read.before.length < EACH_SIDE && start != 0) return null
            return CursorWindow(read.before + read.after, start, reachesEnd = read.after.length < EACH_SIDE)
        }
    }
}

/**
 * Stops the arrow keys of a space-bar drag that would leave the field.
 *
 * The drag moves the cursor with arrow keys, which editors get right for
 * emoji, selections and mixed directions. But an arrow at the very start or
 * end of the text goes on to the app, which moves focus to another field.
 * This only counts how far the ends are and holds those keys back.
 *
 * It acts on plain left-to-right text at a known position, with no selection.
 * Anything else, and a field that may not be read (a password, a terminal),
 * gets its arrow keys as they come. Main thread only.
 */
internal class CursorGuard(private val send: (Int) -> Unit) {
    private var drag = -1
    private var window: CursorWindow? = null

    /** Where the keys sent so far leave the cursor. */
    private var at = 0

    /** The position the editor last reported. */
    private var reported = 0

    /**
     * An up or down key is out. Only the editor knows where it goes, since
     * wrapped lines cannot be seen from here, so the next one waits for a
     * report from outside the stretch the sideways keys covered.
     */
    private var awaitingLine = false
    private var coveredFrom = 0
    private var coveredTo = 0

    /** Keys went out and the editor has reported nothing since: its position cannot be trusted. */
    private var unanswered = false

    /** Another field, or an edit: the rest of the drag is not guarded. */
    fun reset() {
        window = null
        unanswered = false
    }

    /**
     * [characters] right (negative: left) and [lines] down of drag number
     * [drag]. [position] is the cursor, -1 when unknown or a selection; [read]
     * is asked once, as the drag starts, and may answer null.
     */
    fun move(drag: Int, characters: Int, lines: Int, position: Int, read: () -> EditorTextWindow?) {
        if (drag != this.drag) {
            this.drag = drag
            awaitingLine = false
            at = position
            reported = position
            window = if (position < 0 || unanswered) {
                null
            } else {
                read()?.let { CursorWindow.of(it, position) }?.takeIf { it.leftToRight }
            }
        }
        val right = characters.coerceIn(-MAX_STEPS, MAX_STEPS)
        val down = lines.coerceIn(-MAX_STEPS, MAX_STEPS)
        val text = window
        if (text == null) {
            repeat(kotlin.math.abs(right)) { sendKey(sideways(right)) }
            repeat(kotlin.math.abs(down)) { sendKey(vertical(down)) }
            return
        }
        for (step in 0 until kotlin.math.abs(right)) {
            val next = if (right > 0) text.next(at) else text.previous(at)
            if (next == at) break
            at = next
            coveredFrom = minOf(coveredFrom, at)
            coveredTo = maxOf(coveredTo, at)
            sendKey(sideways(right))
        }
        if (down == 0 || awaitingLine) return
        if (if (down > 0) text.isEnd(at) else at <= 0) return
        awaitingLine = true
        coveredFrom = minOf(reported, at)
        coveredTo = maxOf(reported, at)
        sendKey(vertical(down))
    }

    /** The editor reported its selection. */
    fun selectionReported(start: Int, end: Int) {
        unanswered = false
        if (start != end) {
            window = null
            return
        }
        reported = start
        if (awaitingLine && start !in coveredFrom..coveredTo) {
            awaitingLine = false
            at = start
        }
    }

    private fun sendKey(keyCode: Int) {
        unanswered = true
        send(keyCode)
    }

    private fun sideways(right: Int) = if (right > 0) KeyEvent.KEYCODE_DPAD_RIGHT else KeyEvent.KEYCODE_DPAD_LEFT

    private fun vertical(down: Int) = if (down > 0) KeyEvent.KEYCODE_DPAD_DOWN else KeyEvent.KEYCODE_DPAD_UP

    private companion object {
        /** Keys per pointer event and direction, however fast the finger. */
        const val MAX_STEPS = 12
    }
}
