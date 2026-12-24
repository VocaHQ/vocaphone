package com.vocahq.vocaphone.ime

import android.view.KeyEvent
import java.text.BreakIterator

/**
 * The text around the cursor while a space-bar drag moves it: [text] starts at
 * editor position [start]. [reachesStart] and [reachesEnd] say whether it is
 * cut there or the field really ends.
 */
internal class CursorWindow(
    private val text: String,
    val start: Int,
    private val reachesStart: Boolean,
    private val reachesEnd: Boolean,
) {
    private val end: Int get() = start + text.length

    /** Where each whole character starts, and the end of the text: found once for the window. */
    private val breaks: IntArray by lazy {
        val iterator = BreakIterator.getCharacterInstance().also { it.setText(text) }
        val found = ArrayList<Int>(text.length + 1)
        var at = iterator.first()
        while (at != BreakIterator.DONE) {
            found.add(at)
            at = iterator.next()
        }
        found.toIntArray()
    }

    /** [cursor] is inside, and far enough from a cut edge that a drag step will not reach it. */
    fun covers(cursor: Int): Boolean =
        cursor in start..end &&
            (reachesStart || cursor - start >= MARGIN) &&
            (reachesEnd || end - cursor >= MARGIN)

    /**
     * Where [characters] whole characters right of [cursor] is (negative:
     * left), stopping at the ends of the field. In a right-to-left line, right
     * is toward the start of the text, as the arrow keys go there.
     */
    fun step(cursor: Int, characters: Int): Int {
        val steps = if (isRightToLeft(cursor)) -characters else characters
        if (steps == 0) return cursor
        val found = breaks.binarySearch(cursor - start)
        val target = when {
            found >= 0 -> found + steps
            // Inside a character: the first step goes to its nearer end that way.
            steps > 0 -> -found - 1 + steps - 1
            else -> -found - 1 + steps
        }
        return start + breaks[target.coerceIn(0, breaks.lastIndex)]
    }

    /**
     * How many up ([down] false) or down keys the editor is sure to use for
     * moving the cursor. Wrapped lines cannot be seen from here, but each line
     * break is at least one line, and an editor on its first or last line goes
     * to the very start or end of the text. At that end already the answer is
     * 0: the key would go to the app and move focus to another field.
     */
    fun safeLines(cursor: Int, down: Boolean): Int {
        val at = cursor - start
        if (down) {
            if (at >= text.length && reachesEnd) return 0
        } else {
            if (at <= 0 && reachesStart) return 0
        }
        val breaksThatWay = if (down) {
            (at.coerceAtLeast(0) until text.length).count { text[it] == '\n' }
        } else {
            (0 until at.coerceAtMost(text.length)).count { text[it] == '\n' }
        }
        return breaksThatWay.coerceAtLeast(1)
    }

    /** The cursor's line is written right to left: its first letter with a direction decides. */
    private fun isRightToLeft(cursor: Int): Boolean {
        val at = (cursor - start).coerceIn(0, text.length)
        var index = if (at == 0) 0 else text.lastIndexOf('\n', at - 1) + 1
        while (index < text.length && text[index] != '\n') {
            when (Character.getDirectionality(text[index])) {
                Character.DIRECTIONALITY_LEFT_TO_RIGHT -> return false
                Character.DIRECTIONALITY_RIGHT_TO_LEFT,
                Character.DIRECTIONALITY_RIGHT_TO_LEFT_ARABIC,
                -> return true
            }
            index++
        }
        return false
    }

    companion object {
        /** Characters read either side of the cursor. */
        const val EACH_SIDE = 256
        const val MARGIN = 64
    }
}

/**
 * Moves the cursor for a held space bar and the text-editing panel's arrows
 * without letting it leave the field.
 *
 * Arrow keys were the only way it moved, and an arrow the editor has no use
 * for, at either end of the text, goes on to the app, which moves focus to
 * another field. Sideways it now sets the position itself, a whole character
 * at a time. Up and down stay arrow keys, since only the editor knows its
 * lines, but no more of them than the text is sure to have; the rest wait
 * until the editor has said where the cursor went.
 *
 * An editor that reports no position, or that wants raw keys (a terminal), is
 * sent arrow keys as before. The text is read once per drag, not per step.
 * Main thread only.
 */
internal class CursorMover(private val editor: Editor) {
    interface Editor {
        /** Wants key events, not edits: arrows are input to it. */
        val wantsRawKeys: Boolean

        /** The selection as last reported; -1 when never. */
        val selectionStart: Int
        val selectionEnd: Int

        /** Where the cursor will be once every edit sent has landed; -1 when unknown. */
        val cursor: Int

        /** The text around [cursor], one blocking read; null when the editor will not say. */
        fun read(cursor: Int): CursorWindow?

        /** False when the editor turned the move down. */
        fun setCursor(position: Int): Boolean

        fun sendKey(keyCode: Int)

        fun uptimeMillis(): Long
    }

    private var window: CursorWindow? = null
    private var windowReadAt = 0L
    private var owedCharacters = 0
    private var owedLines = 0

    /** Arrow keys are out and the editor has not said where they went. */
    private var awaiting = false
    private var awaitingSince = 0L

    /** Positions set since the editor last reported one. */
    private var unanswered = 0

    /** A new field, or an edit: what was read no longer holds and nothing is owed. */
    fun reset() {
        window = null
        owedCharacters = 0
        owedLines = 0
        awaiting = false
        unanswered = 0
    }

    fun move(characters: Int, lines: Int) {
        val right = characters.coerceIn(-MAX_STEPS, MAX_STEPS)
        val down = lines.coerceIn(-MAX_STEPS, MAX_STEPS)
        if (editor.wantsRawKeys || editor.selectionStart < 0 || editor.selectionEnd < 0) {
            sendCharacters(right)
            sendLines(down)
            return
        }
        owedCharacters = (owedCharacters + right).coerceIn(-MAX_OWED, MAX_OWED)
        owedLines = (owedLines + down).coerceIn(-MAX_OWED, MAX_OWED)
        pump()
    }

    /** The editor reported a selection; [ownMove] when it is one [Editor.setCursor] set, not an arrow key's. */
    fun selectionReported(ownMove: Boolean) {
        unanswered = 0
        if (!awaiting || ownMove) return
        awaiting = false
        pump()
    }

    private fun pump() {
        if (awaiting && editor.uptimeMillis() - awaitingSince < ANSWER_MS) return
        awaiting = false
        if (owedCharacters == 0 && owedLines == 0) return
        val from = minOf(editor.selectionStart, editor.selectionEnd)
        val to = maxOf(editor.selectionStart, editor.selectionEnd)
        val selecting = editor.cursor < 0 && from != to
        var at = if (editor.cursor >= 0) editor.cursor else from

        val characters = owedCharacters
        owedCharacters = 0
        if (characters != 0) {
            // As an arrow key does, the first step over a selection drops it.
            val start = if (selecting && characters > 0) to else at
            val steps = if (selecting) characters - (if (characters > 0) 1 else -1) else characters
            val target = windowAt(start)?.step(start, steps)
            if (target == null || unanswered >= MAX_UNANSWERED) {
                sendCharacters(characters)
                at = -1
            } else if (selecting || target != start) {
                unanswered += 1
                if (editor.setCursor(target)) {
                    at = target
                } else {
                    sendCharacters(characters)
                    at = -1
                }
            }
        }
        if (owedLines == 0) return
        val down = owedLines > 0
        if (selecting && characters == 0 && down) at = to
        val near = if (at >= 0) windowAt(at) else null
        if (near == null) {
            sendLines(owedLines)
            owedLines = 0
            return
        }
        val count = minOf(kotlin.math.abs(owedLines), near.safeLines(at, down))
        if (count == 0) {
            owedLines = 0
            return
        }
        val signed = if (down) count else -count
        owedLines -= signed
        awaiting = true
        awaitingSince = editor.uptimeMillis()
        sendLines(signed)
    }

    private fun windowAt(cursor: Int): CursorWindow? {
        val now = editor.uptimeMillis()
        window?.takeIf { now - windowReadAt < WINDOW_MS && it.covers(cursor) }?.let { return it }
        // Kept only if it covers the cursor: an editor that answers for
        // somewhere else is one to send arrow keys to.
        val read = editor.read(cursor)?.takeIf { it.covers(cursor) }
        window = read
        windowReadAt = now
        return read
    }

    private fun sendCharacters(count: Int) {
        val key = if (count > 0) KeyEvent.KEYCODE_DPAD_RIGHT else KeyEvent.KEYCODE_DPAD_LEFT
        repeat(kotlin.math.abs(count)) { editor.sendKey(key) }
    }

    private fun sendLines(count: Int) {
        val key = if (count > 0) KeyEvent.KEYCODE_DPAD_DOWN else KeyEvent.KEYCODE_DPAD_UP
        repeat(kotlin.math.abs(count)) { editor.sendKey(key) }
    }

    companion object {
        const val MAX_STEPS = 12
        private const val MAX_OWED = 24

        /** How long to wait for an arrow key's answer before going on without it. */
        const val ANSWER_MS = 150L

        /** How long a read is trusted: an app can change its text under a drag. */
        const val WINDOW_MS = 2_000L

        /** Positions set with no word back: this editor ignores them, so send arrow keys. */
        const val MAX_UNANSWERED = 16
    }
}
