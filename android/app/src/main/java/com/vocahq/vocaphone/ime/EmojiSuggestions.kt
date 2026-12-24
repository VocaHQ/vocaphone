package com.vocahq.vocaphone.ime

import android.content.res.AssetManager

/** The emoji for the text before the cursor, best first. */
internal data class EmojiMatch(
    val glyphs: List<String>,
    /**
     * More than one word matched ("good night"). The emoji is then added after
     * the words: putting it in place of the last one would leave "good 🌙".
     */
    val isPhrase: Boolean,
)

/**
 * Emoji offered for what was just typed: "lol" offers 😂, "good night" 🌙,
 * "flamingo" 🦩. The table is [EmojiStripTable]; the policy is here, and the
 * iOS keyboard's `EmojiSuggestions` follows the same rules, checked by one
 * fixture (`assets/dictation/emoji_suggestions.json`).
 *
 * The longest phrase that ends at the cursor wins. At most one space and a few
 * closing marks may follow it, so the offer goes once the sentence moves on.
 *
 * Not a lookup into [EmojiCatalog], whose keywords exist for a deliberate
 * search: matched against prose they answer "the" with 🤣.
 *
 * Whole words only, and never a guess at a typo. Near-misses used to match
 * too, and real words outside the ten-thousand-word list are near-misses:
 * "rabbi" offered 🐰, "aunt" 🐜, "beard" 🐻. A typo gets its emoji once space
 * has corrected it.
 */
internal object EmojiSuggestions {
    /** Words looked at before the cursor: the phrase, and what it may be denied by. */
    private const val TAIL_WORDS = 8

    /** Marks that may close the phrase: "Happy birthday!! ". */
    private const val CLOSING_MARKS = ".,!?;:…)\""
    private const val MAX_CLOSING_MARKS = 3

    /** In front of a word, these make it a handle, a link or an address. */
    private const val NOT_PROSE = "@/\\_.&"

    fun glyph(word: String): String? = glyphs(word).firstOrNull()

    fun glyphs(word: String): List<String> = match(word)?.glyphs.orEmpty()

    /**
     * The emoji for the end of [before], or null. [recents] are the emoji the
     * user picked lately, newest first; one that fits goes to the front.
     */
    fun match(
        before: CharSequence,
        recents: List<String> = emptyList(),
        table: EmojiStripTable = EmojiStripTable.shared,
    ): EmojiMatch? {
        if (table.entries.isEmpty()) return null
        val words = tail(before)
        if (words.isEmpty()) return null
        for (count in minOf(table.widestPhrase, words.size) downTo 1) {
            val start = words.size - count
            // The table writes "t-rex" as two words.
            val key = words.subList(start, words.size).joinToString(" ").replace('-', ' ')
            val glyphs = table.entries[key] ?: continue
            if (glyphs.isEmpty() || isDenied(words, start, table)) return null
            return EmojiMatch(favouritesFirst(glyphs, recents), isPhrase = ' ' in key)
        }
        return null
    }

    /** "not so happy", or a sentence about a death. */
    private fun isDenied(words: List<String>, start: Int, table: EmojiStripTable): Boolean {
        var index = start - 1
        while (index >= 0 && words[index] in table.skipped) index--
        if (index >= 0 && words[index] in table.negators) return true
        return (0 until start).any { words[it] in table.somber }
    }

    /**
     * The last few words before the cursor, lowercase, back to the first mark
     * that is not a space. A compound is one word: "third-party" is no party.
     */
    private fun tail(before: CharSequence): List<String> {
        var end = before.length
        if (end > 0 && before[end - 1] == ' ') end--
        var marks = 0
        while (end > 0 && marks < MAX_CLOSING_MARKS && before[end - 1] in CLOSING_MARKS) {
            end--
            marks++
        }
        val words = ArrayList<String>(TAIL_WORDS)
        while (words.size < TAIL_WORDS) {
            var start = end
            while (start > 0 && isWordChar(before[start - 1])) start--
            val word = before.subSequence(start, end).toString()
                .replace('’', '\'').trim('\'', '-').lowercase()
            if (word.isEmpty()) break
            val previous = if (start > 0) before[start - 1] else ' '
            if (previous in NOT_PROSE) break
            words.add(word)
            if (start == 0 || previous != ' ') break
            end = start - 1
        }
        words.reverse()
        return words
    }

    private fun isWordChar(character: Char): Boolean =
        character.isLetterOrDigit() || character == '\'' || character == '’' || character == '-'

    /** The emoji used most recently, of those that fit, leads. Tones do not matter. */
    private fun favouritesFirst(glyphs: List<String>, recents: List<String>): List<String> {
        if (glyphs.size < 2 || recents.isEmpty()) return glyphs
        val favourite = recents.firstNotNullOfOrNull { recent ->
            val key = EmojiTones.key(recent)
            glyphs.firstOrNull { EmojiTones.key(it) == key }
        } ?: return glyphs
        return listOf(favourite) + (glyphs - favourite)
    }

    fun load(assets: AssetManager) = EmojiStripTable.load(assets)
}

/**
 * Replace the word while the cursor is still on it; insert once anything
 * follows, and after a phrase, which is kept.
 */
internal object EmojiCommit {
    fun shouldReplaceTrigger(composing: String, before: CharSequence): Boolean {
        val text = if (before.endsWith(composing)) before else before.toString() + composing
        if (text.isEmpty() || !isWordChar(text.last())) return false
        return EmojiSuggestions.match(text)?.isPhrase == false
    }

    fun insertText(before: CharSequence, emoji: String): String {
        val prefix = if (before.isEmpty() || before.last().isWhitespace()) "" else " "
        return prefix + emoji
    }

    private fun isWordChar(character: Char): Boolean =
        character.isLetterOrDigit() || character == '\''
}
