package com.vocahq.vocaphone.ime

/**
 * How often this user types each word, so their usual words come up sooner.
 *
 * Single words with a count, never the text they were in and never pairs, and
 * only words the word list or the personal dictionary already has: an unknown
 * word could be a code or a secret. The service decides what may be counted
 * ([com.vocahq.vocaphone.ime.VocaPhoneInputMethodService]); this only keeps it.
 *
 * Bounded by halving: past [CAPACITY] words or [MAX_TOTAL] counts every count
 * is halved and the ones that reach zero are gone, so old habits fade.
 *
 * Counted on the main thread and read by the strip on another.
 */
internal class WordUsage {
    /** The counts at one moment, as the ranking reads them. */
    class Snapshot(val counts: Map<String, Int>) {
        private val total = counts.values.sum()

        /** What [count] uses add to a word's share of all words; a new user's few words weigh little. */
        fun share(count: Int): Float = WEIGHT * count / (total + PRIOR)

        fun shareOf(key: String): Float = counts[key]?.let(::share) ?: 0f
    }

    private val counts = LinkedHashMap<String, Int>()
    private var total = 0
    private var snapshot: Snapshot? = null
    private var unsaved = false

    /** One more use of [word]. */
    @Synchronized
    fun note(word: String) {
        val key = WordContext.lower(word)
        if (key.isEmpty()) return
        add(key, 1)
        unsaved = true
    }

    @Synchronized
    fun snapshot(): Snapshot = snapshot ?: Snapshot(HashMap(counts)).also { snapshot = it }

    /** Saved counts, added to what was typed while they loaded. */
    @Synchronized
    fun load(raw: String?) {
        for (line in raw.orEmpty().split('\n')) {
            val tab = line.indexOf('\t')
            if (tab <= 0) continue
            val count = line.substring(tab + 1).toIntOrNull()?.takeIf { it > 0 } ?: continue
            add(WordContext.lower(line.substring(0, tab)), count)
        }
    }

    /** `word<TAB>count` lines, alphabetical so they do not tell the order of typing, if anything changed since the last call, else null. */
    @Synchronized
    fun takeUnsaved(): String? {
        if (!unsaved) return null
        unsaved = false
        return counts.entries.sortedBy { it.key }.joinToString("\n") { (word, count) -> "$word\t$count" }
    }

    /** The last [takeUnsaved] was not written after all. */
    @Synchronized
    fun saveFailed() {
        unsaved = true
    }

    @Synchronized
    fun clear() {
        counts.clear()
        total = 0
        snapshot = null
        unsaved = false
    }

    private fun add(key: String, count: Int) {
        if (key.isEmpty()) return
        counts[key] = (counts[key] ?: 0) + count
        total += count
        while (counts.size > CAPACITY || total > MAX_TOTAL) halve()
        snapshot = null
    }

    private fun halve() {
        total = 0
        val entries = counts.entries.iterator()
        while (entries.hasNext()) {
            val entry = entries.next()
            val half = entry.value / 2
            if (half == 0) entries.remove() else {
                entry.setValue(half)
                total += half
            }
        }
    }

    companion object {
        const val CAPACITY = 1_000
        const val MAX_TOTAL = 10_000

        private const val WEIGHT = 0.3f
        private const val PRIOR = 1_000f
    }
}

/**
 * A word just typed with a full stop, colon or semicolon after it. It counts
 * once the next key shows it has ended: "hello." and a space or Send is the
 * end of a word, "example." and a letter is the middle of an address.
 */
internal class StoppedWord {
    private var word: String? = null

    /**
     * [text] went in after [composing], which is empty when nothing was being
     * composed; [whole] is the word that makes, or null inside an address.
     * Returns the word to count now, if one ended.
     */
    fun boundary(whole: String?, composing: String, text: String): String? {
        val waiting = word
        word = null
        val first = text.firstOrNull() ?: return null
        val stops = first in ".;:"
        if (composing.isEmpty()) {
            if (stops) word = waiting
            return waiting.takeIf { first.isWhitespace() }
        }
        if (stops) word = whole
        return whole.takeIf { first.isWhitespace() || first in ",!?" }
    }

    fun take(): String? = word.also { word = null }

    fun forget() {
        word = null
    }
}
