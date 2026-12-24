package com.vocahq.vocaphone.ime

import android.text.InputType
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class EditorReadsTest {
    private val sentences = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_CAP_SENTENCES

    @Test
    fun `one read splits into before, selected and after`() {
        assertEquals(EditorTextWindow("hel", "lo"), EditorReads.split("hello", 3, 3))
        assertEquals(EditorTextWindow("h", "o", "ell", hasSelection = true), EditorReads.split("hello", 4, 1))
        assertNull(EditorReads.split("hello", -1, 2))
        assertNull(EditorReads.split("hello", 2, 9))
    }

    @Test
    fun `the keyboard's own letter in a word needs no read, unless something follows the text`() {
        fun needed(own: Boolean = true, composing: Boolean = true, learning: Boolean = false, writing: Boolean = false) =
            EditorReads.neededAfterUpdate(own, composing, learning, writing)
        assertFalse(needed())
        assertTrue(needed(own = false))
        assertTrue(needed(composing = false))
        assertTrue(needed(learning = true))
        assertTrue(needed(writing = true))
    }

    @Test
    fun `a field's opening caps mode comes from what it sent`() {
        val ask = { text: CharSequence -> if (text.isEmpty()) InputType.TYPE_TEXT_FLAG_CAP_SENTENCES else 0 }
        assertEquals(1, EditorReads.startingCapsMode(1, sentences, "hello", ask))
        assertEquals(InputType.TYPE_TEXT_FLAG_CAP_SENTENCES, EditorReads.startingCapsMode(0, sentences, "", ask))
        assertEquals(0, EditorReads.startingCapsMode(0, sentences, "hello ", ask))
        // No capitals asked for: nothing to find out.
        assertEquals(0, EditorReads.startingCapsMode(0, InputType.TYPE_CLASS_TEXT, null, ask))
        assertNull(EditorReads.startingCapsMode(0, sentences, null, ask))
    }

    @Test
    fun `the composing word is put on the end of whatever the last read saw`() {
        assertEquals("say hello", SuggestionEngine.withComposing("say ", "hello"))
        assertEquals("say hello", SuggestionEngine.withComposing("say hel", "hello"))
        assertEquals("say hello", SuggestionEngine.withComposing("say hello", "hello"))
        assertEquals("say ", SuggestionEngine.withComposing("say ", ""))
    }
}
