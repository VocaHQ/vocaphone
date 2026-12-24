package com.vocahq.vocaphone.ime

import android.content.res.AssetManager
import android.view.inputmethod.InputConnection
import java.text.Normalizer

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
    private const val CLOSING_MARKS = ".,!?;:…)\"”"
    private const val MAX_CLOSING_MARKS = 3

    /** Between words of one sentence, these end the phrase but not the sentence. */
    private const val CLAUSE_MARKS = ",;:()\"“”‘–—"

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
        val (words, phrase, clause) = tail(before)
        if (words.isEmpty()) return null
        for (count in minOf(table.widestPhrase, words.size - clause) downTo 1) {
            val start = words.size - count
            // The table writes "t-rex" as two words.
            val key = words.subList(start, words.size).joinToString(" ").replace('-', ' ')
            val glyphs = table.entries[key] ?: continue
            if (glyphs.isEmpty() || isDenied(words, clause, start, table)) return null
            // Across a quote a phrase may rule an emoji out, never offer one.
            if (start < phrase) continue
            return EmojiMatch(favouritesFirst(glyphs, recents), isPhrase = ' ' in key)
        }
        return null
    }

    /** "not so happy", or a sentence about a death. */
    private fun isDenied(words: List<String>, clause: Int, start: Int, table: EmojiStripTable): Boolean {
        var index = start - 1
        while (index >= clause && words[index] in table.skipped) index--
        if (index >= clause && words[index] in table.negators) return true
        return (0 until start).any { words[it] in table.somber }
    }

    /**
     * The last few words of the sentence before the cursor, lowercased, and
     * where a phrase, then the clause, may start among them. A phrase that
     * offers stops at a comma or a quote; one that denies, and a "not", only at
     * the comma (not “happy”, lost the “baby”). A compound
     * is one word: "third-party" is no party.
     */
    private fun tail(before: CharSequence): Triple<List<String>, Int, Int> {
        var end = before.length
        if (end > 0 && before[end - 1] == ' ') end--
        var marks = 0
        while (end > 0 && marks < MAX_CLOSING_MARKS && before[end - 1] in CLOSING_MARKS) {
            end--
            marks++
        }
        val words = ArrayList<String>(TAIL_WORDS)
        // Counted from the end, as they are read.
        var inPhrase = -1
        var inClause = -1
        // "cat-" is the start of a compound.
        if (end > 0 && before[end - 1] == '-') return Triple(words, 0, 0)
        while (words.size < TAIL_WORDS) {
            var start = end
            while (start > 0 && isWordChar(before[start - 1])) start--
            val word = before.subSequence(start, end).toString()
                .replace('’', '\'').trim('\'', '-').lowercase()
                .let { if (it.any(::isMark)) Normalizer.normalize(it, Normalizer.Form.NFC) else it }
            if (word.isEmpty()) break
            if (start > 0 && before[start - 1] in NOT_PROSE) break
            words.add(word)
            end = start
            while (end > 0 && (before[end - 1] == ' ' || before[end - 1] in CLAUSE_MARKS)) {
                val mark = before[end - 1]
                if (mark != ' ' && inPhrase < 0) inPhrase = words.size
                if (mark !in " \"“”‘" && inClause < 0) inClause = words.size
                end--
            }
            if (end == start) break
        }
        words.reverse()
        return Triple(
            words,
            if (inPhrase < 0) 0 else words.size - inPhrase,
            if (inClause < 0) 0 else words.size - inClause,
        )
    }

    private fun isWordChar(character: Char): Boolean =
        character.isLetterOrDigit() || character == '\'' || character == '’' || character == '-' || isMark(character)

    /** An accent written after its letter: "n" and U+0303 for "ñ". */
    fun isMark(character: Char): Boolean =
        character > '\u02FF' && character !in '\uFE00'..'\uFE0F' && character.category == CharCategory.NON_SPACING_MARK

    /** The emoji used most recently, of those that fit, leads. Tones do not matter. */
    private fun favouritesFirst(glyphs: List<String>, recents: List<String>): List<String> {
        if (glyphs.size < 2 || recents.isEmpty()) return glyphs
        val favourite = recents.firstNotNullOfOrNull { recent ->
            val key = EmojiTones.key(recent)
            glyphs.firstOrNull { EmojiTones.key(it) == key }
        } ?: return glyphs
        return listOf(favourite) + (glyphs - favourite)
    }

    /**
     * Whether the cursor splits something: "fire|man", "valentine|’s",
     * "cat|-scan", "pizza.|com". Not once a space ended the word, and not
     * before a closing quote.
     */
    fun isInsideWord(before: CharSequence, after: CharSequence): Boolean {
        val next = after.firstOrNull() ?: return false
        if (before.isEmpty() || before.last() == ' ') return false
        return when (next) {
            '\'', '’' -> after.length > 1 && after[1].isLetterOrDigit()
            '-' -> before.last().isLetterOrDigit()
            else -> next.isLetterOrDigit()
        }
    }

    fun load(assets: AssetManager) = EmojiStripTable.load(assets)
}

/**
 * Replace the word while the cursor is still on it; insert once anything
 * follows, and after a phrase, which is kept.
 */
internal object EmojiCommit {
    /** Characters to delete before the cursor, then what to type. */
    data class Edit(val deleted: Int, val text: String)

    /**
     * What tapping [emoji] does to the text as it is now, or null for nothing:
     * the cursor may have moved into a word since the row was drawn, and
     * "fire|man" must stay whole. Over a selection only that is replaced, and
     * the words on either side of it stay.
     */
    fun edit(around: EditorTextWindow, emoji: String): Edit? {
        if (around.hasSelection) return Edit(0, insertText(around.before, emoji, around.after))
        if (EmojiSuggestions.isInsideWord(around.before, around.after)) return null
        val replaced = replacedLength(around.before, emoji)
        return Edit(replaced, if (replaced > 0) emoji else insertText(around.before, emoji, around.after))
    }

    /**
     * Makes the [edit], and returns the text before the cursor after it, or
     * null when nothing was typed. The word being composed is finished either
     * way: the keyboard has let go of it, and the next letter would otherwise
     * replace it.
     */
    fun apply(connection: InputConnection, around: EditorTextWindow, emoji: String, composingActive: Boolean): String? {
        val edit = edit(around, emoji)
        connection.beginBatchEdit()
        if (composingActive) connection.finishComposingText()
        if (edit != null) {
            if (edit.deleted > 0) connection.deleteSurroundingText(edit.deleted, 0)
            connection.commitText(edit.text, 1)
        }
        connection.endBatchEdit()
        return edit?.let { around.before.dropLast(it.deleted) + it.text }
    }

    fun shouldReplaceTrigger(composing: String, before: CharSequence): Boolean =
        replacedLength(if (before.endsWith(composing)) before else before.toString() + composing) > 0

    /**
     * How much before the cursor the emoji stands in for: the word it is on,
     * without an opening quote. 0 to insert. Nothing after the cursor goes,
     * since an emoji is never offered inside a word. Nor does a word typed on
     * since [emoji] was offered: 🎲 for "board game" is not about "gamer".
     */
    fun replacedLength(before: CharSequence, emoji: String? = null): Int {
        if (before.isEmpty() || !before.last().isLetterOrDigit()) return 0
        val match = EmojiSuggestions.match(before)?.takeUnless { it.isPhrase } ?: return 0
        if (emoji != null && match.glyphs.none { EmojiTones.key(it) == EmojiTones.key(emoji) }) return 0
        return before.takeLastWhile { it.isLetterOrDigit() || it in APOSTROPHES || EmojiSuggestions.isMark(it) }.dropWhile { it in APOSTROPHES }.length
    }

    fun insertText(before: CharSequence, emoji: String, after: CharSequence = ""): String {
        val prefix = if (before.isEmpty() || before.last().isWhitespace()) "" else " "
        // "pizza |now": the space before the cursor is no longer beside "now".
        val suffix = if (after.firstOrNull()?.isLetterOrDigit() == true) " " else ""
        return prefix + emoji + suffix
    }

    private const val APOSTROPHES = "'’"
}
