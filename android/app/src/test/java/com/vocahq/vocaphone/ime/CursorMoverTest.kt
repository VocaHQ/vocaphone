package com.vocahq.vocaphone.ime

import android.view.KeyEvent
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class CursorMoverTest {
    /** A field on hard lines only, that reports a move when [deliver] is called, as a real one does later. */
    private class Field(var text: String, var at: Int) : CursorMover.Editor {
        var raw = false
        var refuses = false
        var answersReads = true
        var ignoresSet = false
        var reads = 0
        val keys = mutableListOf<Int>()
        var escaped = 0
        var clock = 0L
        private var forecast = at
        private var anchor = at
        private var reportedStart = at
        private var reportedEnd = at

        override val wantsRawKeys get() = raw
        override val selectionStart get() = reportedStart
        override val selectionEnd get() = reportedEnd
        override val cursor get() = forecast

        fun select(start: Int, end: Int) {
            anchor = start
            at = end
            reportedStart = start
            reportedEnd = end
            forecast = -1
        }

        fun neverReported() {
            reportedStart = -1
            reportedEnd = -1
            forecast = -1
        }

        override fun read(cursor: Int): CursorWindow? {
            reads++
            if (!answersReads) return null
            val from = (cursor - CursorWindow.EACH_SIDE).coerceAtLeast(0)
            val to = (cursor + CursorWindow.EACH_SIDE).coerceAtMost(text.length)
            return CursorWindow(text.substring(from, to), from, from == 0, to == text.length)
        }

        override fun setCursor(position: Int): Boolean {
            if (refuses) return false
            if (!ignoresSet) {
                at = position
                anchor = position
            }
            forecast = position
            return true
        }

        override fun sendKey(keyCode: Int) {
            keys += keyCode
            forecast = -1
            val line = text.lastIndexOf('\n', at - 1) + 1
            when (keyCode) {
                KeyEvent.KEYCODE_DPAD_UP -> when {
                    line > 0 -> at = text.lastIndexOf('\n', line - 2) + 1
                    at > 0 -> at = 0
                    else -> escaped++
                }
                KeyEvent.KEYCODE_DPAD_DOWN -> {
                    val next = text.indexOf('\n', at)
                    when {
                        next >= 0 -> at = next + 1
                        at < text.length -> at = text.length
                        else -> escaped++
                    }
                }
                KeyEvent.KEYCODE_DPAD_LEFT -> if (at > 0) at-- else escaped++
                KeyEvent.KEYCODE_DPAD_RIGHT -> if (at < text.length) at++ else escaped++
            }
            anchor = at
        }

        override fun uptimeMillis() = clock

        fun deliver(mover: CursorMover) {
            val ownMove = forecast == at
            reportedStart = minOf(anchor, at)
            reportedEnd = maxOf(anchor, at)
            forecast = at
            mover.selectionReported(ownMove)
        }
    }

    @Test
    fun `sideways steps set the position and read the text once`() {
        val field = Field("hello world", 5)
        val mover = CursorMover(field)
        // Two moves before the editor has answered the first both count.
        mover.move(2, 0)
        mover.move(-1, 0)
        assertEquals(6, field.at)
        assertEquals(emptyList<Int>(), field.keys)
        assertEquals(1, field.reads)
    }

    @Test
    fun `sideways stops at both ends instead of leaving the field`() {
        val field = Field("hey", 1)
        val mover = CursorMover(field)
        mover.move(9, 0)
        assertEquals(3, field.at)
        mover.move(4, 0)
        mover.move(-12, 0)
        assertEquals(0, field.at)
        mover.move(-3, 0)
        assertEquals(emptyList<Int>(), field.keys)
        assertEquals(0, field.escaped)
    }

    @Test
    fun `a step is a whole character`() {
        val field = Field("a\uD83D\uDE00b", 1)
        CursorMover(field).move(1, 0)
        assertEquals(3, field.at)
        CursorMover(field).move(-1, 0)
        assertEquals(1, field.at)
    }

    @Test
    fun `right goes toward the start in a right-to-left line, as the arrow does`() {
        val field = Field("one\n\u05E9\u05DC\u05D5\u05DD", 6)
        val mover = CursorMover(field)
        mover.move(1, 0)
        assertEquals(5, field.at)
        field.at = 1
        field.deliver(mover)
        mover.move(1, 0)
        assertEquals(2, field.at)
    }

    @Test
    fun `up and down never send a key the text has no line for`() {
        val field = Field("one\ntwo\nthree", 9)
        val mover = CursorMover(field)
        mover.move(0, -10)
        repeat(6) { field.deliver(mover) }
        assertEquals(0, field.at)
        mover.move(0, -3)
        assertEquals(0, field.escaped)
        mover.move(0, 10)
        repeat(6) { field.deliver(mover) }
        assertEquals(field.text.length, field.at)
        mover.move(0, 5)
        assertEquals(0, field.escaped)
    }

    @Test
    fun `line keys wait for the editor's answer, but not for ever`() {
        val field = Field("a long line that wraps on the screen", 20)
        val mover = CursorMover(field)
        mover.move(0, -1)
        assertEquals(1, field.keys.size)
        mover.move(0, -1)
        assertEquals("still waiting", 1, field.keys.size)
        field.clock += CursorMover.ANSWER_MS
        mover.move(0, -1)
        assertTrue(field.keys.size > 1)
    }

    @Test
    fun `an arrow's answer is not mistaken for that of a position set before it`() {
        val field = Field("ab\ncd\nef", 7)
        val mover = CursorMover(field)
        mover.move(-1, -4)
        val sent = field.keys.size
        mover.selectionReported(ownMove = true)
        assertEquals(sent, field.keys.size)
    }

    @Test
    fun `the first step drops a selection at the side it goes to`() {
        val right = Field("hello world", 0).apply { select(2, 5) }
        CursorMover(right).move(1, 0)
        assertEquals(5, right.at)
        val left = Field("hello world", 0).apply { select(2, 5) }
        CursorMover(left).move(-2, 0)
        assertEquals(1, left.at)
    }

    @Test
    fun `a terminal and an editor that reports nothing get arrow keys`() {
        val terminal = Field("", 0).apply { raw = true }
        CursorMover(terminal).move(-2, 1)
        assertEquals(
            listOf(KeyEvent.KEYCODE_DPAD_LEFT, KeyEvent.KEYCODE_DPAD_LEFT, KeyEvent.KEYCODE_DPAD_DOWN),
            terminal.keys,
        )
        val silent = Field("hello", 2).apply { neverReported() }
        CursorMover(silent).move(1, 0)
        assertEquals(listOf(KeyEvent.KEYCODE_DPAD_RIGHT), silent.keys)
        assertEquals(0, silent.reads)
    }

    @Test
    fun `arrow keys stand in when the text or the move is refused or ignored`() {
        val unread = Field("hello", 2).apply { answersReads = false }
        CursorMover(unread).move(1, 0)
        assertEquals(listOf(KeyEvent.KEYCODE_DPAD_RIGHT), unread.keys)
        val refusing = Field("hello", 2).apply { refuses = true }
        CursorMover(refusing).move(1, 0)
        assertEquals(listOf(KeyEvent.KEYCODE_DPAD_RIGHT), refusing.keys)
        val ignoring = Field("a".repeat(200), 100).apply { ignoresSet = true }
        val mover = CursorMover(ignoring)
        repeat(CursorMover.MAX_UNANSWERED) { mover.move(1, 0) }
        assertEquals(emptyList<Int>(), ignoring.keys)
        mover.move(1, 0)
        assertEquals(listOf(KeyEvent.KEYCODE_DPAD_RIGHT), ignoring.keys)
    }

    @Test
    fun `the read is repeated near a cut edge and when it is old`() {
        val field = Field("a".repeat(2_000), 1_000)
        val mover = CursorMover(field)
        repeat(20) {
            mover.move(12, 0)
            field.deliver(mover)
        }
        assertEquals(1_240, field.at)
        assertEquals(2, field.reads)
        field.clock += CursorMover.WINDOW_MS
        mover.move(1, 0)
        assertEquals(3, field.reads)
    }

    @Test
    fun `stepping from inside a character goes to its edge`() {
        val window = CursorWindow("a\uD83D\uDE00b", start = 10, reachesStart = true, reachesEnd = true)
        assertEquals(13, window.step(12, 1))
        assertEquals(11, window.step(12, -1))
        assertEquals(14, window.step(12, 2))
        assertEquals(10, CursorWindow("", start = 10, reachesStart = true, reachesEnd = true).step(10, 3))
    }

    @Test
    fun `a window covers the cursor only away from where it was cut`() {
        val window = CursorWindow("a".repeat(200), start = 50, reachesStart = false, reachesEnd = true)
        assertFalse(window.covers(60))
        assertTrue(window.covers(50 + CursorWindow.MARGIN))
        assertTrue(window.covers(250))
        assertFalse(window.covers(251))
    }
}
