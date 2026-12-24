package com.vocahq.vocaphone.ime

import android.view.KeyEvent
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class CursorGuardTest {
    /** A field on hard lines only, moved by arrow keys, that reports when [report] is called. */
    private class Field(var text: String, var at: Int) {
        val keys = mutableListOf<Int>()
        var escaped = 0
        var reads = 0
        var reportedAt = at
        val guard = CursorGuard(::key)

        fun move(characters: Int, lines: Int, drag: Int = 1, position: Int = reportedAt, readable: Boolean = true) =
            guard.move(drag, characters, lines, position) {
                reads++
                if (readable) {
                    EditorTextWindow(
                        before = text.take(position).takeLast(CursorWindow.EACH_SIDE),
                        after = text.drop(position).take(CursorWindow.EACH_SIDE),
                    )
                } else {
                    null
                }
            }

        fun report(position: Int = at) {
            reportedAt = position
            guard.selectionReported(position, position)
        }

        private fun key(code: Int) {
            keys += code
            val line = if (at == 0) 0 else text.lastIndexOf('\n', at - 1) + 1
            val next = text.indexOf('\n', at)
            val to = when (code) {
                KeyEvent.KEYCODE_DPAD_LEFT ->
                    if (at > 1 && text[at - 1].isLowSurrogate()) at - 2 else at - 1
                KeyEvent.KEYCODE_DPAD_RIGHT ->
                    if (at < text.length && text[at].isHighSurrogate()) at + 2 else at + 1
                KeyEvent.KEYCODE_DPAD_UP ->
                    if (line > 0) text.lastIndexOf('\n', line - 2) + 1 else if (at > 0) 0 else -1
                else -> if (next >= 0) next + 1 else if (at < text.length) text.length else at + 1
            }
            if (to in 0..text.length) at = to else escaped++
        }
    }

    @Test
    fun `sideways keys stop at both ends before the editor has answered`() {
        val field = Field("hey", 1)
        field.move(1, 0)
        field.move(9, 0)
        field.move(4, 0)
        assertEquals(3, field.at)
        field.move(-12, 0)
        field.move(-3, 0)
        assertEquals(0, field.at)
        assertEquals(0, field.escaped)
        assertEquals(1, field.reads)
    }

    @Test
    fun `an emoji is one key`() {
        val field = Field("a\uD83D\uDE00b", 0)
        field.move(12, 0)
        assertEquals(3, field.keys.size)
        field.move(-12, 0)
        assertEquals(6, field.keys.size)
        assertEquals(0, field.escaped)
    }

    @Test
    fun `up and down stop at the first and last line`() {
        val field = Field("one\ntwo\nthree", 9)
        repeat(8) { field.move(0, -3); field.report() }
        assertEquals(0, field.at)
        repeat(8) { field.move(0, 3); field.report() }
        assertEquals(field.text.length, field.at)
        assertEquals(0, field.escaped)
        assertEquals(1, field.reads)
    }

    @Test
    fun `a second line key waits until the editor says where the first went`() {
        val field = Field("one line", 3)
        // Right, then down to the end of the last line, all before a report.
        field.move(2, 1)
        assertEquals(8, field.at)
        field.move(0, 1)
        // The report of the way there is not the answer.
        field.report(4)
        field.move(0, 1)
        field.report(5)
        field.move(0, 1)
        field.report(8)
        field.move(0, 1)
        assertEquals(0, field.escaped)
        assertEquals(3, field.keys.size)
    }

    @Test
    fun `an ignored down key does not stop sideways moves`() {
        val field = Field("one line", 3)
        field.move(0, 1)
        field.at = 3
        field.move(2, 0)
        assertEquals(5, field.at)
    }

    @Test
    fun `fields that may not be read, selections, unknown positions and right-to-left text get plain arrows`() {
        val all = listOf(KeyEvent.KEYCODE_DPAD_RIGHT, KeyEvent.KEYCODE_DPAD_RIGHT, KeyEvent.KEYCODE_DPAD_DOWN)
        val password = Field("ab", 2)
        password.move(2, 1, readable = false)
        assertEquals(all, password.keys)
        val unknown = Field("ab", 2)
        unknown.move(2, 1, position = -1)
        assertEquals(all, unknown.keys)
        assertEquals(0, unknown.reads)
        val hebrew = Field("abc \u05E9\u05DC\u05D5\u05DD", 8)
        hebrew.move(2, 1)
        assertEquals(all, hebrew.keys)
        // A selection made during the drag ends the guarding too.
        val selected = Field("ab", 2)
        selected.move(1, 0)
        selected.guard.selectionReported(0, 2)
        selected.move(2, 1)
        assertEquals(all, selected.keys)
    }

    @Test
    fun `an editor that reports nothing back is not trusted for the next drag`() {
        val field = Field("hey", 0)
        field.move(1, 0, drag = 1)
        field.move(-1, 0, drag = 2)
        field.move(-1, 0, drag = 2)
        assertEquals(3, field.keys.size)
        field.report(0)
        field.move(-1, 0, drag = 3)
        assertEquals(3, field.keys.size)
    }

    @Test
    fun `past what was read the keys go on`() {
        val field = Field("a".repeat(3_000), 0)
        repeat(100) { field.move(12, 0) }
        assertEquals(1_200, field.at)
        assertEquals(1, field.reads)
        repeat(200) { field.move(-12, 0) }
        assertEquals(0, field.at)
        assertEquals(0, field.escaped)
    }

    @Test
    fun `a read that does not fit the position is not used`() {
        assertEquals(null, CursorWindow.of(EditorTextWindow(before = "abc"), position = 2))
        assertEquals(null, CursorWindow.of(EditorTextWindow(before = "abc"), position = 9))
        assertTrue(CursorWindow.of(EditorTextWindow(before = "abc"), position = 3)!!.isEnd(3))
    }
}
