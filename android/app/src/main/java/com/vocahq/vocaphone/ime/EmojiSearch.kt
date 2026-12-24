package com.vocahq.vocaphone.ime

/**
 * Skin tones, from the catalog alone. `catalog.tsv` lists every toned form
 * inline after its base (👍 then 👍🏻…👍🏿), so the tone picker needs no new
 * data: toned entries are grouped under their base and kept out of the grid,
 * and a held emoji offers its five tones.
 *
 * Built once off the main thread with the catalog ([build]); lookups are map
 * reads. Multi-person emoji with two different tones (🧑🏻‍🤝‍🧑🏿) are not
 * offered: the picker is one tone per emoji, as Gboard's default is.
 */
internal class EmojiTones private constructor(
    /** Base glyph → its five uniform-tone forms, light to dark. */
    private val variants: Map<String, List<String>>,
    /** Glyphs carrying any tone modifier: left out of the grid and search. */
    private val toned: Set<String>,
) {
    fun variantsOf(glyph: String): List<String>? = variants[glyph]

    fun hasTones(glyph: String): Boolean = glyph in variants

    fun isToned(glyph: String): Boolean = glyph in toned

    /** [glyph] in [tone] (1-5), or [glyph] itself for 0 or an emoji without tones. */
    fun applied(glyph: String, tone: Int): String {
        if (tone !in 1..5) return glyph
        return variants[glyph]?.getOrNull(tone - 1) ?: glyph
    }

    companion object {
        val EMPTY = EmojiTones(emptyMap(), emptySet())

        /** U+1F3FB..U+1F3FF, light to dark. */
        private val MODIFIERS = (0x1F3FB..0x1F3FF).toList()
        private const val VARIATION_SELECTOR = 0xFE0F

        /** Which tone (1-5) a code point is, or 0. */
        fun toneOf(codePoint: Int): Int = MODIFIERS.indexOf(codePoint) + 1

        /** The glyph with its tones and variation selectors gone: what base and toned forms share. */
        fun key(glyph: String): String {
            val out = StringBuilder(glyph.length)
            var index = 0
            while (index < glyph.length) {
                val cp = glyph.codePointAt(index)
                if (toneOf(cp) == 0 && cp != VARIATION_SELECTOR) out.appendCodePoint(cp)
                index += Character.charCount(cp)
            }
            return out.toString()
        }

        private fun tones(glyph: String): Set<Int> {
            val found = HashSet<Int>()
            var index = 0
            while (index < glyph.length) {
                val cp = glyph.codePointAt(index)
                toneOf(cp).takeIf { it > 0 }?.let(found::add)
                index += Character.charCount(cp)
            }
            return found
        }

        fun build(entries: List<EmojiEntry>): EmojiTones {
            val baseByKey = HashMap<String, String>()
            val byKey = HashMap<String, Array<String?>>()
            val toned = HashSet<String>()
            for (entry in entries) {
                val glyph = entry.glyph
                val found = tones(glyph)
                if (found.isEmpty()) {
                    baseByKey.putIfAbsent(key(glyph), glyph)
                    continue
                }
                toned.add(glyph)
                if (found.size != 1) continue
                val slots = byKey.getOrPut(key(glyph)) { arrayOfNulls(5) }
                val tone = found.first()
                if (slots[tone - 1] == null) slots[tone - 1] = glyph
            }
            val variants = HashMap<String, List<String>>()
            for ((key, slots) in byKey) {
                val base = baseByKey[key] ?: continue
                if (slots.all { it != null }) variants[base] = slots.map { it!! }
            }
            return EmojiTones(variants, toned)
        }
    }
}

/**
 * Emoji search. The strip's own answer for the words leads ("congrats" → 🎉),
 * then the catalog's CLDR names and keywords: an emoji whose name starts with
 * the query, one with a keyword equal to each word, one with a keyword starting
 * with each, in the catalog's order. When a word starts no keyword it is read
 * as its singular or stem, and then as a typo of the nearest keyword.
 * Toned forms are left out, as in the grid; the tone comes from the default.
 */
internal object EmojiSearch {
    private const val MAX_NEAREST = 4
    private const val MAX_READINGS = 8
    private const val MIN_TYPO_LENGTH = 4
    private const val TWO_TYPOS_LENGTH = 8
    private val ENDINGS = listOf("ies" to "y", "es" to "", "s" to "", "ing" to "", "ing" to "e", "ed" to "", "ed" to "e")

    fun search(
        entries: List<EmojiEntry>,
        query: String,
        tones: EmojiTones = EmojiTones.EMPTY,
        limit: Int = 60,
        strip: EmojiStripTable = EmojiStripTable.shared,
        shouldAbort: () -> Boolean = { false },
    ): List<String> {
        val words = query.lowercase().replace('’', '\'').split(' ', '\t', '-').filter { it.isNotEmpty() }
        if (words.isEmpty()) return emptyList()
        val exact = find(entries, words, tones, limit, strip, shouldAbort) ?: return emptyList()
        if (exact.isNotEmpty()) return exact
        for (fixed in repairs(entries, words, tones, strip, shouldAbort)) {
            val found = find(entries, fixed, tones, limit, strip, shouldAbort) ?: return emptyList()
            if (found.isNotEmpty()) return found
        }
        return emptyList()
    }

    private fun find(
        entries: List<EmojiEntry>,
        words: List<String>,
        tones: EmojiTones,
        limit: Int,
        strip: EmojiStripTable,
        shouldAbort: () -> Boolean,
    ): List<String>? {
        val phrase = words.joinToString(" ")
        val named = ArrayList<String>()
        val whole = ArrayList<String>()
        val partial = ArrayList<String>()
        for ((index, entry) in entries.withIndex()) {
            if (index % 128 == 0 && shouldAbort()) return null
            if (tones.isToned(entry.glyph)) continue
            val keywords = entry.keywords
            if (!words.all { startsAWord(keywords, it) }) continue
            when {
                keywords.startsWith(phrase) -> named.add(entry.glyph)
                words.all { startsAWord(keywords, it, whole = true) } -> whole.add(entry.glyph)
                else -> partial.add(entry.glyph)
            }
        }
        return (strip.entries[phrase].orEmpty() + named + whole + partial).distinct().take(limit)
    }

    /**
     * Other readings of [words], likeliest first: each word as it is when some
     * keyword starts with it, without its ending, or as its nearest keywords.
     */
    private fun repairs(
        entries: List<EmojiEntry>,
        words: List<String>,
        tones: EmojiTones,
        strip: EmojiStripTable,
        shouldAbort: () -> Boolean,
    ): List<List<String>> {
        val vocabulary = LinkedHashSet<String>()
        var scanned = 0
        for ((key, glyphs) in strip.entries) {
            if (scanned++ % 128 == 0 && shouldAbort()) return emptyList()
            if (glyphs.isNotEmpty() && ' ' !in key) vocabulary.add(key)
        }
        for ((index, entry) in entries.withIndex()) {
            if (index % 128 == 0 && shouldAbort()) return emptyList()
            if (!tones.isToned(entry.glyph)) vocabulary.addAll(entry.keywords.split(' '))
        }
        var readings = listOf(emptyList<String>())
        for (word in words) {
            var known: String? = null
            for ((index, token) in vocabulary.withIndex()) {
                if (index % 128 == 0 && shouldAbort()) return emptyList()
                if (token.startsWith(word)) {
                    known = word
                    break
                }
            }
            val options = listOfNotNull(known, stem(word, vocabulary)).ifEmpty {
                nearest(word, vocabulary, shouldAbort).flatMap { listOfNotNull(it, stem(it, vocabulary)) }
            }
            if (options.isEmpty()) return emptyList()
            readings = readings.flatMap { reading -> options.map { reading + it } }.take(MAX_READINGS)
        }
        return readings - setOf(words)
    }

    private fun stem(word: String, vocabulary: Set<String>): String? =
        ENDINGS.firstNotNullOfOrNull { (ending, replacement) ->
            (word.removeSuffix(ending) + replacement)
                .takeIf { word.endsWith(ending) && it.length >= 3 && it in vocabulary }
        }

    private fun nearest(word: String, vocabulary: Set<String>, shouldAbort: () -> Boolean): List<String> {
        if (word.length < MIN_TYPO_LENGTH) return emptyList()
        val max = if (word.length >= TWO_TYPOS_LENGTH) 2 else 1
        val scratch = SuggestionEngine.EditDistanceScratch(word.length + max)
        val letters = word.toList().sorted()
        val found = ArrayList<Pair<Int, String>>()
        for ((index, candidate) in vocabulary.withIndex()) {
            if (index % 128 == 0 && shouldAbort()) return emptyList()
            // People rarely miss the first letter.
            if (candidate.isEmpty() || candidate[0] != word[0]) continue
            if (kotlin.math.abs(candidate.length - word.length) > max) continue
            val distance = SuggestionEngine.editDistance(word, candidate, max, scratch)
            if (distance > max) continue
            // Likeliest first: two letters swapped, one left out or doubled, a wrong one.
            val slip = when {
                candidate.length != word.length -> 1
                candidate.toList().sorted() == letters -> 0
                else -> 2
            }
            found.add(distance * 3 + slip to candidate)
        }
        return found.sortedBy { it.first }.take(MAX_NEAREST).map { it.second }
    }

    /** [text] has a space-separated word starting with [prefix], or equal to it when [whole]. */
    private fun startsAWord(text: String, prefix: String, whole: Boolean = false): Boolean {
        var from = 0
        while (true) {
            val at = text.indexOf(prefix, from)
            if (at < 0) return false
            val end = at + prefix.length
            if ((at == 0 || text[at - 1] == ' ') && (!whole || end == text.length || text[end] == ' ')) return true
            from = at + 1
        }
    }
}
