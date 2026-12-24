package com.vocahq.vocaphone.ime

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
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
        // Typed on since it was offered: nothing is deleted.
        assertEquals("hbdx 🎂", after("hbdx", "🎂"))
        assertEquals("🍕 ", EmojiCommit.insertText("I want pizza ", "🍕", "now"))
        assertEquals("🍕", EmojiCommit.insertText("I want pizza ", "🍕", ", now"))
        assertEquals("board gamer 🎲", after("board gamer", "🎲"))
        assertEquals("", after("thanks", "🙏🏽").removeSuffix("🙏🏽"))
    }
}
