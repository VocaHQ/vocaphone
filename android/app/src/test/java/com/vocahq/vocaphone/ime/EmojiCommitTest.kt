package com.vocahq.vocaphone.ime

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class EmojiCommitTest {

    @Test
    fun tapReplacesTheTriggerWhileStillOnTheWord() {
        assertTrue(EmojiCommit.shouldReplaceTrigger("sad", ""))
        assertTrue(EmojiCommit.shouldReplaceTrigger("sad", "I am "))
        assertTrue(EmojiCommit.shouldReplaceTrigger("", "I am sad"))
        assertTrue(EmojiCommit.shouldReplaceTrigger("", "sad"))
    }

    @Test
    fun tapInsertsOnceAnythingFollowsTheTrigger() {
        assertFalse(EmojiCommit.shouldReplaceTrigger("", "sad "))
        assertFalse(EmojiCommit.shouldReplaceTrigger("", "sad."))
        assertFalse(EmojiCommit.shouldReplaceTrigger("", "sad!"))
        assertFalse(EmojiCommit.shouldReplaceTrigger("", "sad,"))
        assertFalse(EmojiCommit.shouldReplaceTrigger("", "I am sad "))
    }

    @Test
    fun aNonTriggerWordIsNeverReplaced() {
        assertFalse(EmojiCommit.shouldReplaceTrigger("the", ""))
        assertFalse(EmojiCommit.shouldReplaceTrigger("", "the"))
        assertFalse(EmojiCommit.shouldReplaceTrigger("hap", ""))
    }

    @Test
    fun insertKeepsASpaceAfterPunctuationAndNotAfterASpace() {
        assertEquals("😢", EmojiCommit.insertText("sad ", "😢"))
        assertEquals(" 😢", EmojiCommit.insertText("sad.", "😢"))
        assertEquals("😢", EmojiCommit.insertText("", "😢"))
    }

    @Test
    fun `only the word itself is replaced`() {
        fun after(before: String, emoji: String): String {
            val replaced = EmojiCommit.replacedLength(before, emoji)
            return before.dropLast(replaced) + if (replaced > 0) emoji else EmojiCommit.insertText(before, emoji)
        }
        assertEquals("my ❤️", after("my valentine’s", "❤️"))
        assertEquals("a '🍕", after("a 'pizza", "🍕"))
        assertEquals("‘pizza’ 🍕", after("‘pizza’", "🍕"))
        assertEquals("good night 🌙", after("good night", "🌙"))
        // A compound is one word, "t rex" is two.
        assertEquals("a 🦖", after("a T-Rex", "🦖"))
        assertEquals("a T Rex 🦖", after("a T Rex", "🦖"))
        // Typed on since it was offered: nothing is deleted.
        assertEquals("hbdx 🎂", after("hbdx", "🎂"))
        assertEquals("🍕 ", EmojiCommit.insertText("I want pizza ", "🍕", "now"))
        assertEquals("🍕", EmojiCommit.insertText("I want pizza ", "🍕", ", now"))
        assertEquals("board gamer 🎲", after("board gamer", "🎲"))
        assertEquals("", after("thanks", "🙏🏽").removeSuffix("🙏🏽"))
    }

    private fun edit(before: String, after: String) = EmojiCommit.edit(EditorTextWindow(before, after), "🔥")

    /** The row was drawn at "fire|"; the cursor is somewhere else by the tap. */
    @Test
    fun `a stale tap never splits a word`() {
        for ((before, after) in listOf("fire" to "man", "my fire" to "-man", "fire" to "’s", "fire." to "com", "fire" to "\u0301")) {
            assertNull("$before|$after", edit(before, after))
        }
        assertEquals(EmojiCommit.Edit(4, "🔥"), edit("fire", ""))
        assertEquals(EmojiCommit.Edit(4, "🔥"), edit("fire", " man"))
        assertEquals(EmojiCommit.Edit(0, "🔥 "), edit("fire ", "man"))
    }

    /** "fire[ and ]man": the letters on either side are not one word. */
    @Test
    fun `over a selection only that is replaced`() {
        val around = EditorTextWindow("fire", "man", " and ", hasSelection = true)
        assertEquals(EmojiCommit.Edit(0, " 🔥 "), EmojiCommit.edit(around, "🔥"))
    }

    /** Left composing, "fire" would be replaced by the next letter typed. */
    @Test
    fun `a rejected tap still finishes the word being composed`() {
        val editor = FakeWritingEditor("fireman", 4)
        assertNull(EmojiCommit.apply(editor.connection, EditorTextWindow("fire", "man"), "🔥", composingActive = true))
        assertEquals("fireman", editor.text)
        assertEquals(listOf("beginBatchEdit", "finishComposingText", "endBatchEdit"), editor.calls)
    }
}
