package com.vocahq.vocaphone.ime

import com.vocahq.vocaphone.core.EmojiTable
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class EmojiSuggestionsTest {

    @Test
    fun expectedWordsOfferTheirEmoji() {
        assertEquals("😂", EmojiSuggestions.glyph("lol"))
        assertEquals("🍕", EmojiSuggestions.glyph("pizza"))
        assertEquals("🎂", EmojiSuggestions.glyph("birthday"))
        assertEquals("🙏", EmojiSuggestions.glyph("thanks"))
        assertEquals("🔥", EmojiSuggestions.glyph("fire"))
        assertEquals("😊", EmojiSuggestions.glyph("happy"))
        assertEquals("😢", EmojiSuggestions.glyph("sad"))
        assertEquals("💀", EmojiSuggestions.glyph("skull"))
        assertEquals("🦩", EmojiSuggestions.glyph("flamingo"))
        assertEquals("🎷", EmojiSuggestions.glyph("saxophone"))
        assertEquals("👍", EmojiSuggestions.glyph("thumbsup"))
        assertEquals("🦖", EmojiSuggestions.glyph("trex"))
    }

    @Test
    fun matchingIgnoresCase() {
        assertEquals("😂", EmojiSuggestions.glyph("LOL"))
        assertEquals("🍕", EmojiSuggestions.glyph("Pizza"))
    }

    @Test
    fun onlyWholeWordsMatch() {
        assertNull(EmojiSuggestions.glyph("lolly"))
        assertNull(EmojiSuggestions.glyph("carefully"))
        assertEquals("🚗", EmojiSuggestions.glyph("car"))
        assertNull(EmojiSuggestions.glyph("l"))
        assertNull(EmojiSuggestions.glyph(""))
    }

    @Test
    fun aNearMissOffersNothing() {
        // Real words the shipped list does not know, which the old prefix and
        // one-letter matching answered with a rabbit, an ant, a bear and a hand.
        for (word in listOf("rabbi", "aunt", "beard", "monk", "they", "read", "pile", "hap", "pizz", "piza")) {
            assertNull(word, EmojiSuggestions.glyph(word))
        }
        assertEquals("👋", EmojiSuggestions.glyph("hey"))
    }

    @Test
    fun ordinaryProseGetsNothing() {
        for (word in listOf(
            "the", "and", "is", "was", "of", "to", "it", "that", "this", "with",
            "have", "from", "they", "there", "about", "would", "should",
            "good", "yes", "no", "time", "work", "day", "code", "check", "key",
        )) {
            assertNull(word, EmojiSuggestions.glyph(word))
        }
    }

    @Test
    fun noonOffersNothing() {
        // "noon" is a two-letter prefix of `noone` (no one under eighteen),
        // which put 🔞 on the strip after "see you at noon."; with that gone,
        // one deleted letter reached `non` (non-potable water) and 🚱.
        assertNull(EmojiSuggestions.glyph("noon"))
        assertNull(EmojiSuggestions.glyph("Noon"))
    }

    @Test
    fun everydayWordsNeverOfferAdultOrObsceneEmoji() {
        for (word in listOf(
            "noon", "middle", "finger", "fingers", "lip", "lips", "biting",
            "eighteen", "under", "peach", "peaches", "eggplant", "tongue",
            "sweat", "droplets", "hot", "face", "one", "none",
        )) {
            val offered = EmojiSuggestions.glyphs(word)
            assertTrue("$word offered $offered", offered.none { it in NEVER_OFFERED })
        }
        assertTrue(EmojiStripTable.shared.entries.values.flatten().none { it in NEVER_OFFERED })
    }

    @Test
    fun aTypoPathNeverTurnsAWordIntoPoo() {
        // One dropped letter is "shit" and "poo". 💩 stays on the exact words.
        for (word in listOf("shift", "shifts", "poor", "pool", "pile", "crape", "craps")) {
            assertTrue(word, "💩" !in EmojiSuggestions.glyphs(word))
        }
        assertEquals("💩", EmojiSuggestions.glyph("poop"))
        assertEquals("💩", EmojiSuggestions.glyph("shit"))
    }

    /** The keyboard's own word list, swept through the strip's matching. */
    @Test
    fun noListedWordOffersAnAdultOrObsceneEmoji() {
        val list = generateSequence(java.io.File("").absoluteFile) { it.parentFile }
            .map { java.io.File(it, "assets/keyboard/en.txt") }
            .firstOrNull(java.io.File::isFile)
        org.junit.Assume.assumeTrue("assets/keyboard is only present in the repository", list != null)
        val words = list!!.readLines().mapNotNull { it.trim().substringBefore(' ').takeIf(String::isNotEmpty) }
        assertTrue("the word list looks empty", words.size > 1_000)
        val poo = EmojiStripTable.shared.entries.filterValues { "💩" in it }.keys
        val offending = words.filter { word ->
            val offered = EmojiSuggestions.glyphs(word)
            offered.any { it in NEVER_OFFERED } || ("💩" in offered && word.lowercase() !in poo)
        }
        assertEquals(emptyList<String>(), offending)
    }

    @Test
    fun feelingWordsOfferRelatedEmoji() {
        assertEquals(listOf("😢", "😭", "😞"), EmojiSuggestions.glyphs("sad"))
        assertEquals(listOf("😊", "😄", "😁"), EmojiSuggestions.glyphs("happy"))
        assertTrue(EmojiSuggestions.glyphs("skull").contains("💀"))
        assertTrue(EmojiSuggestions.glyphs("skull").size > 1)
    }

    @Test
    fun aliasesShareTheSameGlyphAndRelatedChips() {
        assertEquals("😂", EmojiSuggestions.glyph("laugh"))
        assertEquals("😂", EmojiSuggestions.glyph("lol"))
        assertEquals("😢", EmojiSuggestions.glyph("unhappy"))
        assertEquals(EmojiSuggestions.glyphs("sad"), EmojiSuggestions.glyphs("upset"))
        assertEquals("🙏", EmojiSuggestions.glyph("thx"))
        assertEquals("🎂", EmojiSuggestions.glyph("bday"))
        assertEquals("🤷", EmojiSuggestions.glyph("idk"))
    }

    @Test
    fun everyEntryIsOneEmojiForOneLowercaseWord() {
        for ((word, glyph) in EmojiTable.triggers) {
            assertEquals(word, word.lowercase())
            assertTrue(word.length >= EmojiTable.MINIMUM_LENGTH)
            // Letters, or digits for the handful of curated keys that are a
            // number — "100" is 💯, and SpokenEmoji needs it because a model
            // writes a spoken "hundred" that way. The generator still refuses
            // anything else, and its auto path is alphabetic regardless.
            assertTrue(word, word.all { it.isLetterOrDigit() })
            assertTrue(glyph.isNotEmpty())
            assertTrue(word, glyph.any { !it.isLetter() })
        }
    }

    @Test
    fun distinctiveNamesAreOffered() {
        assertEquals("🌵", EmojiSuggestions.glyph("cactus"))
        assertEquals("🐧", EmojiSuggestions.glyph("penguin"))
        assertEquals("🦄", EmojiSuggestions.glyph("unicorn"))
        assertEquals("🧮", EmojiSuggestions.glyph("abacus"))
        assertEquals("🐉", EmojiSuggestions.glyph("dragon"))
        assertEquals("🌭", EmojiSuggestions.glyph("hotdog"))
    }

    @Test
    fun theTableCoversMostNamedEmoji() {
        assertTrue(EmojiTable.triggers.size > 2_000)
        assertTrue(EmojiTable.triggers.values.toSet().size > 1_500)
        assertTrue(EmojiStripTable.shared.entries.size > 2_500)
    }

    /**
     * Every glyph the strip can offer is one the shipped catalog also carries.
     *
     * The table is generated from the same Unicode release as the catalog, plus
     * a short override list. CLDR's keywords stay out of it -- matched against
     * ordinary prose they answer "the" with an emoji. Agreeing with the
     * catalog is what rules out a draft codepoint that renders as a blank box
     * on every phone in the field.
     */
    @Test
    fun `every offered emoji exists in the shipped catalog`() {
        val catalog = generateSequence(java.io.File("").absoluteFile) { it.parentFile }
            .map { java.io.File(it, "assets/keyboard/emoji/catalog.tsv") }
            .firstOrNull(java.io.File::isFile)
        org.junit.Assume.assumeTrue(
            "assets/keyboard is only present in the repository",
            catalog != null,
        )
        val known = catalog!!.readLines()
            .mapNotNull { line -> line.substringBefore('\t').takeIf { it.isNotEmpty() } }
            .toSet()

        val offered = EmojiStripTable.shared.entries.values.flatten()
            .toSortedSet()
        assertTrue("the catalog looks empty", known.size > 1_000)
        val missing = offered.filterNot { it in known }
        assertEquals("offered but not in the catalog", emptyList<String>(), missing)
    }

    @Test
    fun aPhraseIsKeptAndASingleWordReplaced() {
        assertEquals(EmojiMatch(listOf("🌙", "😴", "💤"), isPhrase = true), EmojiSuggestions.match("Good night"))
        assertEquals(false, EmojiSuggestions.match("I want pizza")?.isPhrase)
        assertFalse(EmojiCommit.shouldReplaceTrigger("night", "good "))
        assertFalse(EmojiCommit.shouldReplaceTrigger("", "good night"))
    }

    @Test
    fun theEmojiPickedLatelyLeads() {
        val recents = listOf("🚀", "😭", "😢")
        assertEquals(listOf("😭", "😢", "😞"), EmojiSuggestions.match("sad", recents = recents)?.glyphs)
        // Whatever the tone it was used in, and never one that does not fit.
        assertEquals("👍", EmojiSuggestions.match("sounds good", recents = listOf("👍🏽"))?.glyphs?.first())
        assertEquals(listOf("🍕"), EmojiSuggestions.match("pizza", recents = recents)?.glyphs)
    }

    @Test
    fun nothingInsideAWord() {
        val dictionary = SuggestionDictionary(listOf("fire", "fireman"), emptyMap())
        assertEquals(listOf("🔥", "🤩"), dictionary.strip("", "fire", "", correctionsEnabled = false).emojis)
        fun offers(before: String, after: String) =
            dictionary.strip("", before, after, correctionsEnabled = false).emojis.isNotEmpty()
        for (after in listOf("man", "-man", "'s", "’s")) assertFalse(after, offers("fire", after))
        assertFalse(offers("fire.", "com"))
        // The space ended the word, and a closing quote is not part of it.
        for (after in listOf("now", "- out")) assertTrue(after, offers("fire ", after))
        for (after in listOf("’", "' and", ", now")) assertTrue(after, offers("fire", after))
        assertTrue(offers("fire!", "-man"))
    }

    @Test
    fun oldTextSelectorsAreNotAccents() {
        assertEquals("🍕", EmojiSuggestions.glyph("♥\uFE0Epizza"))
        assertEquals("🍕", EmojiSuggestions.glyph("❤\uFE0Fpizza"))
    }

    @Test
    fun theFirstEmojiIsTheThirdChipAtTheLatest() {
        val strip = SuggestionStrip(listOf("one", "two", "three"), emojis = listOf("😂", "🤣"))
        assertEquals(listOf("one", "two", "😂", "three", "🤣"), strip.items.map { it.text })
        assertEquals(listOf("one", "😂"), SuggestionStrip(listOf("one"), emojis = listOf("😂")).items.map { it.text })
    }

    private companion object {
        /** Mirrors STRIP_NEVER in tools/generate-emoji-catalog.py. */
        val NEVER_OFFERED = setOf("🔞", "🍆", "🍑", "💦", "👅", "🫦", "🥵", "🖕")
    }
}
