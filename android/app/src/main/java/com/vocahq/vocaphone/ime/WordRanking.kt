package com.vocahq.vocaphone.ime

import java.util.Locale

/**
 * What the words before the cursor say about the next one: the last word, the
 * one before it ([START] for the first word of a sentence), or that a sentence
 * starts here. Words are lowercase, as [lower] has them.
 */
internal class WordContext(
    val previous: String,
    val earlier: String = "",
    val sentenceStart: Boolean = false,
) {
    companion object {
        /** The table's row for the start of a sentence, when it has one. */
        const val START = "<s>"

        /** The table's row for a word without a row of its own, when it has one. */
        const val ANY = "<*>"

        /** [before] is the text in front of the word being typed, or in front of the cursor after a space. */
        fun of(before: String): WordContext {
            if (isStart(before)) return WordContext("", sentenceStart = true)
            val end = before.trimEnd().length
            val start = wordStart(before, end)
            val previous = lower(before.substring(start, end))
            if (previous.none(Char::isLetter)) return WordContext("")
            // Only a plain space joins two words: "see you, John" is not "you John".
            var gap = start
            while (gap > 0 && before[gap - 1] == ' ') gap--
            if (isStart(before.substring(0, start))) return WordContext(previous, START)
            val earlier = if (gap == start) "" else lower(before.substring(wordStart(before, gap), gap))
            return WordContext(previous, earlier.takeIf { it.any(Char::isLetter) }.orEmpty())
        }

        /** Any number of spaces after the full stop or the new line. */
        private fun isStart(before: String): Boolean {
            val line = before.trimEnd(' ')
            return line.endsWith('\n') || SentenceBoundary.endsSentence("$line ")
        }

        /** [word] in lowercase with a straight apostrophe. The same instance when it already is. */
        fun lower(word: String): String =
            if (word.all { it in 'a'..'z' }) word else word.lowercase(Locale.ROOT).replace('’', '\'')

        /** [word] as the ranking compares it: lowercase, no apostrophes. The same instance when it already is. */
        fun key(word: String): String {
            if (word.all { it in 'a'..'z' }) return word
            return word.lowercase(Locale.ROOT).filter { it != '\'' && it != '’' }
        }

        private fun wordStart(text: String, end: Int): Int {
            var start = end
            while (start > 0 && (text[start - 1].isLetterOrDigit() || text[start - 1] == '\'' || text[start - 1] == '’')) start--
            return start
        }
    }
}

/**
 * How likely a word is before a letter of it is typed, as a share of all words.
 *
 * Word lists give an order, not counts, so the shares are Zipf's: the word in
 * place `rank` is about `0.1 / (rank + 2.7)` of ordinary English. The next-word
 * table and the user's own words add their share on top, which is what lets a
 * rare word win where the sentence asks for it and nowhere else. None of it
 * depends on how much of the word has been typed, so two words on the strip
 * never trade places because of another letter.
 */
internal object WordRanking {
    /** A word of the user's personal dictionary: as likely as the fortieth word. */
    const val PERSONAL_SHARE = 0.0025f

    private const val PAIR_SHARE = 0.06f
    private const val TRIPLE_SHARE = 0.2f

    fun listShare(rank: Int): Float = 0.1f / (rank + 2.7f)

    /** The follower in [place] (from 0) after the last word, or after the last two. */
    fun followerShare(place: Int, afterTwo: Boolean): Float = (if (afterTwo) TRIPLE_SHARE else PAIR_SHARE) / (place + 1)

    /** How sentences start, for a table with no row for it. */
    val STARTERS = listOf(
        "i", "the", "we", "it", "you", "this", "that", "can", "what", "thanks",
        "please", "how", "my", "he", "she", "they", "do", "is", "are", "let",
        "there", "when", "where", "if", "just", "sorry", "yes", "no", "did", "not",
    )

    /** What follows a word the table knows nothing about: the words that join any two others. */
    val JOINERS = listOf("and", "to", "is", "the", "in", "for", "of", "a", "i")

    /** Always written with a capital. "may", "march" and "august" are words too and stay as typed. */
    private val CAPITALIZED: Map<String, String> = listOf(
        "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday",
        "January", "February", "April", "June", "July", "September", "October", "November", "December",
    ).associateBy { it.lowercase(Locale.ROOT) }

    /** [word] as it is written: "dont" is "don't", "i'll" is "I'll", "monday" is "Monday". */
    fun spelling(word: String): String =
        ShortWordCorrections.replacement(word)
            ?: CAPITALIZED[word]
            ?: if (word.startsWith("i'")) "I" + word.substring(1) else word

    /**
     * A contraction's other spelling, lowercase: "don't" for "dont" and back.
     * Null for "we'll", whose bare spelling is another word.
     */
    fun twin(word: String): String? {
        if ('\'' !in word) return WordContext.lower(spelling(word)).takeIf { '\'' in it }
        return WordContext.key(word).takeIf { WordContext.lower(spelling(it)) == word }
    }

    /**
     * What the apostrophe of [word] costs for the letters [typed], both
     * lowercase, when the letters alone fit. Most people leave it out, so a
     * contraction is found without it, but "shel" is a little likelier to be
     * a word spelled that way than "she'll". One that was typed is meant.
     */
    fun apostropheCost(typed: String, word: String): Float = when {
        word.startsWith(typed) -> 0f
        '\'' in typed -> MISPLACED_APOSTROPHE
        else -> word.indexOf('\'').let { if (it in 0 until typed.length) SKIPPED_APOSTROPHE else 0f }
    }

    private const val SKIPPED_APOSTROPHE = 2f
    private const val MISPLACED_APOSTROPHE = 4f
}

/**
 * How well a word explains the letters typed so far, allowing for the ways
 * fingers miss. The result is a cost in natural-log units (0: the letters are
 * the start of the word; 4.5: a slip made about once in ninety letters), so it
 * is subtracted from the log of [WordRanking]'s share.
 *
 * It is the cheapest edit distance between the typed letters and any *start*
 * of the word, so "tomoro" costs "tomorrow" one missed double and nothing for
 * the letters still to come. With [taps] (see [TapTrace]) a wrong letter costs
 * what the finger's distance from the right key says; without, a flat price.
 *
 * One instance belongs to one scan: it reuses its rows.
 */
internal class SlipCost(typed: String, taps: FloatArray?) {
    private val typed: CharArray
    private val wrongLetter: FloatArray

    /** The letters typed, without apostrophes. */
    val length: Int

    /** What the slips together may cost: one slip in a short start, two in a longer one. */
    val budget: Float

    private var older: FloatArray
    private var old: FloatArray
    private var row: FloatArray

    init {
        val kept = typed.indices.filter { typed[it] != '\'' && typed[it] != '’' }
        this.typed = CharArray(kept.size) { typed[kept[it]].lowercaseChar() }
        length = kept.size
        budget = when {
            length < 2 -> 0f
            length < 5 -> ONE_SLIP
            else -> TWO_SLIPS
        }
        wrongLetter = FloatArray(length * LETTERS)
        for (i in 0 until length) {
            val x = taps?.getOrNull(kept[i] * 2) ?: Float.NaN
            val y = taps?.getOrNull(kept[i] * 2 + 1) ?: Float.NaN
            for (letter in 0 until LETTERS) {
                val price = substitution(this.typed[i], 'a' + letter, x, y)
                wrongLetter[i * LETTERS + letter] = if (i == 0) price + FIRST_LETTER else price
            }
        }
        older = FloatArray(length + BAND + 1)
        old = FloatArray(length + BAND + 1)
        row = FloatArray(length + BAND + 1)
    }

    /** The cost of reading the typed letters as the start of [word], or [NO_MATCH] above [limit]. */
    fun of(word: String, limit: Float = budget): Float {
        val columns = minOf(word.length, length + BAND)
        if (columns < maxOf(1, length - BAND) || !startsAlike(word)) return NO_MATCH
        old[0] = 0f
        for (j in 1..columns) old[j] = if (j <= BAND) old[j - 1] + missed(word, j - 1) else NO_MATCH
        older.fill(NO_MATCH)
        var bestBefore = 0f
        for (i in 1..length) {
            row.fill(NO_MATCH)
            var best = NO_MATCH
            val letter = typed[i - 1]
            val from = maxOf(0, i - BAND)
            val to = minOf(columns, i + BAND)
            for (j in from..to) {
                var value = old[j] + extra(i - 1, word, j)
                if (j > 0) {
                    val wanted = word[j - 1]
                    value = minOf(value, row[j - 1] + missed(word, j - 1), old[j - 1] + wrong(i - 1, letter, wanted))
                    if (i > 1 && j > 1 && letter == word[j - 2] && typed[i - 2] == wanted && letter != wanted) {
                        value = minOf(value, older[j - 2] + SWAPPED)
                    }
                }
                row[j] = value
                if (value < best) best = value
            }
            // A swap skips a row, so both have to be past the limit.
            if (minOf(best, bestBefore + SWAPPED) > limit) return NO_MATCH
            bestBefore = best
            val spare = older
            older = old
            old = row
            row = spare
        }
        var best = NO_MATCH
        for (j in maxOf(0, length - BAND)..columns) if (old[j] < best) best = old[j]
        return if (best > limit) NO_MATCH else best
    }

    /**
     * The first letter is right, on the key next to it, swapped with the
     * second, missed or one too many. A word that starts some other way is
     * never meant, and most of the list does.
     */
    private fun startsAlike(word: String): Boolean {
        val first = word[0]
        return first == typed[0] || isNear(typed[0], first) ||
            (length > 1 && first == typed[1]) || (word.length > 1 && word[1] == typed[0])
    }

    private fun wrong(index: Int, letter: Char, wanted: Char): Float {
        if (letter == wanted) return 0f
        val offset = wanted - 'a'
        return if (offset in 0 until LETTERS) wrongLetter[index * LETTERS + offset] else FAR
    }

    /** The typed letter at [index] is not in the word, whose next letter is at [at]. */
    private fun extra(index: Int, word: String, at: Int): Float {
        val letter = typed[index]
        if (index > 0 && typed[index - 1] == letter) return DOUBLED
        val near = (at > 0 && isNear(letter, word[at - 1])) || (at < word.length && isNear(letter, word[at]))
        return if (near) BRUSHED else EXTRA
    }

    private fun missed(word: String, index: Int): Float =
        if (index > 0 && word[index - 1] == word[index]) MISSED_DOUBLE else MISSED

    companion object {
        const val NO_MATCH = 1e6f

        /** No slip costs less, so a scan in frequency order knows when to stop. */
        const val CHEAPEST = 1f

        private const val LETTERS = 26
        private const val BAND = 2
        private const val ONE_SLIP = 8f
        private const val TWO_SLIPS = 10f

        private const val NEIGHBOUR = 4.5f
        private const val FAR = 8f
        private const val SWAPPED = 4f
        private const val DOUBLED = 4.5f
        private const val BRUSHED = 5.5f

        /** As much as a wrong letter: at the end of what is typed the two look the same. */
        private const val EXTRA = FAR
        /** Often a spelling, not a slip: "wory", "tomorow". */
        private const val MISSED_DOUBLE = 2.5f
        private const val MISSED = 5f

        /** Fingers seldom miss the first letter, and nothing before it hints at the miss. */
        private const val FIRST_LETTER = 0.5f

        /** The neighbours of each letter as a bitmap: asked a few times for every word scanned. */
        private val NEAR = IntArray(LETTERS) { SuggestionEngine.letterBits(SuggestionEngine.nearbyLetters('a' + it)) }

        private fun isNear(left: Char, right: Char): Boolean {
            val offset = left - 'a'
            return offset in 0 until LETTERS && NEAR[offset] and SuggestionEngine.letterBit(right) != 0
        }

        private fun substitution(typed: Char, wanted: Char, x: Float, y: Float): Float {
            val likelihood = if (x.isNaN() || y.isNaN()) null else TapRanking.letterFit(typed, wanted, x, y)
            return when {
                likelihood != null -> (-likelihood).coerceIn(CHEAPEST, FAR)
                isNear(typed, wanted) -> NEIGHBOUR
                else -> FAR
            }
        }
    }
}
