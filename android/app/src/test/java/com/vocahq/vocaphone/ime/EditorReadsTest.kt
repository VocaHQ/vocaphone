package com.vocahq.vocaphone.ime

import android.text.InputType
import android.view.inputmethod.EditorInfo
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
        assertEquals(1, EditorReads.startingCapsMode(1, sentences, "hello", 32, ask))
        assertEquals(InputType.TYPE_TEXT_FLAG_CAP_SENTENCES, EditorReads.startingCapsMode(0, sentences, "", 32, ask))
        assertEquals(0, EditorReads.startingCapsMode(0, sentences, "hello ", 32, ask))
        // No capitals asked for: nothing to find out.
        assertEquals(0, EditorReads.startingCapsMode(0, InputType.TYPE_CLASS_TEXT, null, 32, ask))
        assertNull(EditorReads.startingCapsMode(0, sentences, null, 32, ask))
    }

    @Test
    fun `no text is read in a password or PIN, nor with suggestions off`() {
        fun config(type: Int) = KeyboardEditorConfig.from(EditorInfo().apply { inputType = type }, sessionId = 1)
        for (type in listOf(
            InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_PASSWORD,
            InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_VISIBLE_PASSWORD,
            InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_WEB_PASSWORD,
            InputType.TYPE_CLASS_NUMBER or InputType.TYPE_NUMBER_VARIATION_PASSWORD,
        )) {
            assertFalse(EditorReads.mayReadText(config(type), suggestionsEnabled = true))
        }
        assertTrue(EditorReads.mayReadText(config(sentences), suggestionsEnabled = true))
        assertFalse(EditorReads.mayReadText(config(sentences), suggestionsEnabled = false))
    }

    @Test
    fun `a cut window of nothing but spaces does not start a sentence`() {
        assertTrue(EditorReads.capsNeedMoreText(" ".repeat(32), 32))
        assertTrue(EditorReads.capsNeedMoreText(" ".repeat(30) + "(\"", 32))
        // The start of the field, or a word in sight, settles it.
        assertFalse(EditorReads.capsNeedMoreText(" ".repeat(31), 32))
        assertFalse(EditorReads.capsNeedMoreText("", 32))
        assertFalse(EditorReads.capsNeedMoreText("a" + " ".repeat(31), 32))
        assertNull(EditorReads.startingCapsMode(0, sentences, " ".repeat(32), 32) { 1 })
    }
}
