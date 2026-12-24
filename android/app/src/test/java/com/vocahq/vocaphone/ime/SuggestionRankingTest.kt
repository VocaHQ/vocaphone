package com.vocahq.vocaphone.ime

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class SuggestionRankingTest {
    /** Frequency order, padded so that ranks are far apart as in a real list. */
    private fun dictionary(vararg words: Pair<Int, String>, bigrams: Map<String, List<String>> = emptyMap()) =
        SuggestionDictionary(
            words = words.toMap().let { at ->
                List(at.keys.max() + 1) { at[it] ?: "zq" + it.toString().map { digit -> 'a' + (digit - '0') }.joinToString("") }
            },
            bigrams = bigrams,
        )

    private val english = dictionary(
        0 to "the", 2 to "and", 10 to "i", 80 to "work", 160 to "word", 300 to "wonder", 700 to "tomorrow",
        1000 to "monday", 1500 to "dont", 5000 to "worry", 5100 to "asn",
        bigrams = mapOf(
            "dont" to listOf("worry", "know"),
            "see you" to listOf("tomorrow"),
            "you" to listOf("the", "and", "i"),
        ),
    )

    private fun SuggestionDictionary.words(
        composing: String,
        before: String = "",
        options: StripOptions = StripOptions(),
        personal: String = "",
    ) = strip(composing, before, "", correctionsEnabled = true, personalRaw = personal, options = options).words

    @Test
    fun `two swapped keys on a common word beat a neighbouring key on a rare one`() {
        assertEquals("and", english.words("adn").first())
    }

    @Test
    fun `a missed double letter beats a wrong letter far from the key`() {
        assertEquals("worry", english.words("wory").first())
    }

    @Test
    fun `a slip in the first letters still completes the word`() {
        assertEquals("tomorrow", english.words("tomoe").first())
        assertEquals("tomorrow", english.words("tmoor").first())
        assertTrue(english.strip("tomoe", "", "", correctionsEnabled = false).words.isEmpty())
    }

    @Test
    fun `the word before decides between completions`() {
        assertEquals(listOf("work", "word", "wonder"), english.words("wo"))
        assertEquals("worry", english.words("wo", before = "I don't ").first())
    }

    @Test
    fun `two words before the cursor outrank one`() {
        assertEquals("tomorrow", english.words("", before = "see you ").first())
        assertEquals("the", english.words("", before = "for you ").first())
        // Punctuation between them breaks the pair.
        assertEquals("the", english.words("", before = "see, you ").first())
    }

    @Test
    fun `guesses follow a space, never the word itself`() {
        assertTrue(english.strip("", "you", "", correctionsEnabled = false).words.isEmpty())
        assertTrue(english.words("", before = "you, ").isEmpty())
    }

    @Test
    fun `an unknown word is followed by the words that join any two`() {
        assertEquals(listOf("and", "the", "I"), english.words("", before = "Kanishk "))
    }

    @Test
    fun `guesses at the start of a sentence are cased as shift is`() {
        assertEquals(listOf("I", "the"), english.words("", before = "Okay. ").take(2))
        assertEquals(listOf("I", "The"), english.words("", "Okay. ", StripOptions(shift = ShiftState.ONCE)).take(2))
        assertEquals(listOf("I", "THE"), english.words("", "Okay. ", StripOptions(shift = ShiftState.LOCKED)).take(2))
    }

    @Test
    fun `one capital is a capital, not caps lock`() {
        assertEquals("Work", english.words("W").first())
        assertEquals("WORK", english.words("W", options = StripOptions(shift = ShiftState.LOCKED)).first())
        assertEquals("WORK", english.words("WO").first())
    }

    @Test
    fun `days and contractions are written properly`() {
        assertEquals("Monday", english.words("mon").first())
        assertEquals("don't", english.words("don").first())
        assertEquals("Don't", english.words("Don").first())
    }

    @Test
    fun `a word typed in full is not offered another nobody would mean`() {
        assertTrue("word" !in english.words("work"))
        // A rare list entry one slip from a very common word is a different matter.
        assertEquals("and", english.words("asn").first())
    }

    @Test
    fun `another letter never reorders the words that stay`() {
        val shown = "wor".indices.map { english.words("wor".take(it + 1)) }
        shown.zipWithNext { before, after ->
            assertEquals(before.filter { it in after }, after.filter { it in before })
        }
    }

    @Test
    fun `a word typed often moves up and a word typed once does not`() {
        val usage = WordUsage()
        usage.note("wonder")
        assertEquals("work", english.words("wo", options = StripOptions(usage = usage.snapshot())).first())
        repeat(20) { usage.note("Wonder") }
        assertEquals("wonder", english.words("wo", options = StripOptions(usage = usage.snapshot())).first())
        // A block still wins over habit.
        val blocked = StripOptions(usage = usage.snapshot(), blocked = setOf("wonder"))
        assertFalse("wonder" in english.words("wo", options = blocked))
    }

    @Test
    fun `a contraction is blocked, turned down and counted as it is written`() {
        val blocked = StripOptions(blocked = setOf("don't"), autocorrect = AutocorrectTuning.NORMAL)
        val list = dictionary(0 to "the", 3 to "dont", bigrams = mapOf("please" to listOf("dont")))
        for (typed in listOf("don", "dont", "dnot")) assertTrue(list.words(typed, options = blocked).none { it == "don't" })
        assertTrue(list.words("", before = "please ", options = blocked).none { it == "don't" })
        assertTrue(list.words("", before = "please ", options = blocked, personal = "dont").none { it == "don't" })
        assertTrue(list.words("", before = "donr", options = blocked, personal = "dont").none { it == "don't" })
        assertEquals("don't", list.words("", before = "please ").first())
        assertNull(list.strip("", "dnot", "", correctionsEnabled = true, options = blocked).words.firstOrNull())

        val undone = AutocorrectMemory.EMPTY.withRejection("dnot", "don't").withRejection("dnot", "don't")
        fun fix(memory: AutocorrectMemory) =
            list.strip("dnot", "", "", true, options = StripOptions(autocorrect = AutocorrectTuning.NORMAL, memory = memory)).autocorrection
        assertEquals("don't", fix(AutocorrectMemory.EMPTY))
        assertNull(fix(undone))

        assertTrue(list.isListed("Don't"))
        assertFalse(dictionary(0 to "well").isListed("we'll"))
    }

    @Test
    fun `contractions are found without the apostrophe and kept apart from other words`() {
        val list = dictionary(
            17 to "i'm", 35 to "it's", 60 to "she", 67 to "well", 204 to "its", 284 to "we'll",
            1661 to "she'll", 3137 to "shelter", 3774 to "shelf", 4668 to "shell",
            bigrams = mapOf(
                "think" to listOf("she'll", "it's"),
                "don't" to listOf("know"),
                "lost" to listOf("its"),
                "hope" to listOf("I'll", "Boston"),
            ),
        )
        assertEquals(listOf("shelter", "shelf", "shell"), list.words("shel"))
        assertEquals("she'll", list.words("shel", before = "I think ").first())
        assertEquals("she'll", list.words("she'").first())
        assertEquals("she'll", list.words("she'l").first())
        // Both spellings stay in reach, and the sentence decides.
        assertTrue("it's" in list.words("its"))
        assertEquals(listOf("it's", "its"), list.words("it").take(2))
        assertEquals("its", list.words("it", before = "we lost ").first())
        assertTrue("its" in list.strip("", "it's", "", true).words)
        assertTrue("it's" in list.strip("", "its", "", true).words)
        assertTrue("we'll" in list.words("well"))
        // Two spellings of the same letters do not make a typo ambiguous.
        val space = StripOptions(autocorrect = AutocorrectTuning.NORMAL)
        assertEquals("well", list.strip("wlel", "", "", true, options = space).autocorrection)
        // A row is found under either spelling, and shows its own capitals.
        assertEquals("know", list.words("", before = "we dont ").first())
        assertEquals(listOf("I'll", "Boston"), list.words("", before = "we hope ").take(2))
        assertEquals("I'm", list.words("im").first())
        assertNull(list.strip("", "well im ", "", true).saveWord)
    }

    @Test
    fun `the table's own rows for a sentence start and for any word are used`() {
        val table = SuggestionDictionary.parseBigrams(
            listOf("# note", "<s>\tyeah,I", "<*>\tand,is", "i\tam", "<s> i\tknow", "think i\twill"),
        )
        val list = SuggestionDictionary(listOf("i"), table)
        assertEquals(listOf("yeah", "I", "and"), list.words("", before = "Okay. "))
        assertEquals(listOf("know", "am", "and"), list.words("", before = "Okay. I "))
        assertEquals(listOf("will", "am", "and"), list.words("", before = "They think I "))
        assertEquals(listOf("and", "is"), list.words("", before = "Kanishk "))
    }

    @Test
    fun `a two-word row leads the last word's own row`() {
        val list = SuggestionDictionary(
            listOf("the", "a"),
            SuggestionDictionary.parseBigrams(
                listOf("you\thave,want,know,are", "see you\tlater,again,then", "are\tyou,the,a", "how are\tyou,things,the"),
            ),
        )
        assertEquals(listOf("later", "again", "then"), list.words("", before = "See you "))
        assertEquals(listOf("you", "things", "the"), list.words("", before = "how are "))
    }

    @Test
    fun `a picked contraction moves up where the table has its bare spelling`() {
        val list = dictionary(0 to "am", 1 to "was", 2 to "dont", bigrams = mapOf("i" to listOf("am", "was", "dont")))
        val usage = WordUsage()
        repeat(200) { usage.note("don't") }
        assertEquals("don't", list.words("", before = "I ", options = StripOptions(usage = usage.snapshot())).first())
    }

    @Test
    fun `a counted word is whole and no part of an address`() {
        assertEquals("hello", Autocorrect.wholeWord("well ", "hello"))
        assertEquals("hello", Autocorrect.wholeWord("(\"", "hello"))
        assertEquals("don't", Autocorrect.wholeWord("I (don'", "t"))
        assertNull(Autocorrect.wholeWord("mail work@", "example"))
        assertNull(Autocorrect.wholeWord("mail work@example.", "com"))
        assertNull(Autocorrect.wholeWord("www.", "example"))
        assertNull(Autocorrect.wholeWord("site.com/?", "example"))
        assertEquals("no", Autocorrect.wholeWord("yes,", "no"))
        assertNull(Autocorrect.wholeWord("a".repeat(31) + ",", "no"))
        // One apostrophe, the one the block list has.
        assertEquals("don't", Autocorrect.wholeWord("yes,don’", "t"))
        assertEquals("don't", Autocorrect.wholeWord("", "don’t"))
    }

    @Test
    fun `after an apostrophe the strip finishes the word and changes nothing before it`() {
        val list = dictionary(0 to "my", 1 to "me", 9 to "important", 20 to "she'll", 21 to "little", 22 to "shell")
        val strip = list.strip("l", "she said ‘she’", "", true)
        assertEquals(listOf("she'll"), strip.words)
        assertFalse(strip.replacesWord)
        assertEquals("ll", KeyboardChrome.suggestionText("she'll", "l", strip))
        assertEquals(listOf("SHE'LL"), list.strip("L", "SHE'", "", true).words)
        assertTrue(list.strip("l", "she'", "l", true).words.isEmpty())
        val crowd = "O'Neill\nOn'eil\nOn'eal\nOn'ell"
        assertEquals(listOf("O'Neill"), list.strip("N", "O'", "", true, crowd).words)
        assertEquals(listOf("O'Neill"), list.strip("N", "O'", "", true, "O'Neill").words)
        assertEquals(listOf("She'll"), list.strip("l", "She'", "", true).words)
        // The strip can be a letter behind, or left over from another word.
        assertEquals("ll", KeyboardChrome.suggestionText("she'll", "ll", strip))
        assertEquals("she'll", KeyboardChrome.suggestionText("she'll", "wo", strip))
        assertEquals("she'll", KeyboardChrome.suggestionText("she'll", "shel", list.strip("shel", "", "", true)))
        // No apostrophe moves, and "I'm" is not on its way to "my".
        assertTrue(list.words("hel", before = "s'").isEmpty())
        assertTrue(list.words("m", before = "well I'").isEmpty())
        // An opening quote is not part of the word.
        assertTrue("my" in list.words("m", before = "she said '"))
    }

    @Test
    fun `a blocked word does not take a contraction with it`() {
        val list = dictionary(67 to "well", 284 to "we'll")
        val space = StripOptions(autocorrect = AutocorrectTuning.NORMAL, blocked = setOf("well"))
        assertEquals("we'll", list.strip("wlel", "", "", true, options = space).autocorrection)
    }

    @Test
    fun `both spellings of a contraction do not block its correction`() {
        val list = dictionary(5 to "not", 40 to "dont")
        val space = StripOptions(autocorrect = AutocorrectTuning.NORMAL)
        assertEquals("don't", list.strip("dnot", "", "", true, "don't", options = space).autocorrection)
        // Two different words still are two.
        val two = AutocorrectContext(
            typed = "shlel",
            candidates = listOf(AutocorrectCandidate("shell", 1700, 1), AutocorrectCandidate("she'll", 300, 2)),
            tuning = AutocorrectTuning.NORMAL,
        )
        assertNull(Autocorrect.decide(two).replacement)
        // With both in the list, letters without an apostrophe mean the word without one.
        val both = dictionary(1661 to "she'll", 1700 to "shell")
        assertEquals("shell", both.strip("shlel", "a ", "", true, options = space).autocorrection)
    }

    @Test
    fun `a blocked spelling does not use up a place among the replacements`() {
        val list = dictionary(0 to "done", 1 to "dont", 2 to "door", 3 to "don")
        val options = StripOptions(blocked = setOf("don't"))
        assertEquals(setOf("done", "door", "don"), list.strip("", "donr", "", true, "dont", options = options).words.toSet())
    }

    @Test
    fun `a count alone does not bring back a word the user removed`() {
        val usage = StripOptions(usage = WordUsage().apply { repeat(9) { note("Wodehouse") } }.snapshot())
        assertEquals("Wodehouse", english.words("wod", options = usage, personal = "Wodehouse").first())
        assertTrue(english.words("wod", options = usage).none { it.equals("wodehouse", ignoreCase = true) })
    }

    @Test
    fun `one spelling takes one place, and the user's own spelling is kept`() {
        val list = dictionary(0 to "cant", 1 to "cane", 2 to "candy", bigrams = mapOf("the" to listOf("cant", "cane")))
        val words = list.words("can", before = "the ", personal = "can't, cane")
        assertEquals(setOf("can't", "cane", "candy"), words.toSet())
        assertTrue("cant" in list.words("can", personal = "cant"))
        // Blocking one spelling leaves the other.
        val blocked = StripOptions(blocked = setOf("can't"))
        assertTrue("cant" in list.words("can", personal = "cant", options = blocked))
        val lets = dictionary(0 to "the", 5 to "lets")
        assertTrue("lets" in lets.words("let", personal = "let's", options = StripOptions(blocked = setOf("let's"))))
        // Space keeps the saved spelling too.
        val options = StripOptions(autocorrect = AutocorrectTuning.NORMAL)
        assertEquals("oclock", english.strip("oclcok", "", "", true, personalRaw = "oclock", options = options).autocorrection)
    }

    @Test
    fun `spaces after a sentence do not hide the guesses`() {
        for (before in listOf("Okay.  ", "Okay.\n ", "Okay?   ")) {
            assertEquals(before, listOf("I", "the"), english.words("", before = before).take(2))
        }
    }

    @Test
    fun `personal words complete and forgive a slip, without crowding out the common ones`() {
        assertEquals("Wodehouse", english.words("wod", personal = "Wodehouse").first())
        assertEquals("Wodehouse", english.words("wodeju", personal = "Wodehouse").first())
        assertEquals("the", english.words("t", personal = "Tarun, Tanvi, Tejas").first())
    }

    @Test
    fun `usage survives a save and stays bounded`() {
        val usage = WordUsage()
        assertNull(usage.takeUnsaved())
        repeat(3) { usage.note("Hello") }
        usage.note("Don’t")
        val saved = usage.takeUnsaved()
        // Alphabetical: the order of typing is not kept.
        assertEquals("don't\t1\nhello\t3", saved)
        assertNull(usage.takeUnsaved())
        usage.saveFailed()
        assertEquals(saved, usage.takeUnsaved())

        val restored = WordUsage().apply { note("hello"); load(saved); load("broken\nx\t-1\n\t4") }
        assertEquals(mapOf("hello" to 4, "don't" to 1), restored.snapshot().counts)

        for (index in 0..WordUsage.CAPACITY) restored.note("w$index")
        assertTrue(restored.snapshot().counts.size <= WordUsage.CAPACITY)
        assertEquals(2, restored.snapshot().counts["hello"])

        restored.clear()
        assertTrue(restored.snapshot().counts.isEmpty())
        assertNull(restored.takeUnsaved())
    }

    @Test
    fun `the text after a word is known before the editor is read`() {
        val typing = EditorTextWindow(before = "I wa", composing = "wa")
        assertEquals(EditorTextWindow(before = "I want "), typing.afterWord("want", " ", limit = 32))
        // As long as a read would return, so that the read changes nothing.
        assertEquals("want ", typing.afterWord("want", " ", limit = 5).before)
    }

    @Test
    fun `a slip costs less where the finger was near the right key`() {
        fun cost(typed: String, word: String, taps: FloatArray? = null) = SlipCost(typed, taps).of(word)
        assertEquals(0f, cost("tom", "tomorrow"), 0f)
        assertEquals(0f, cost("don'", "dont"), 0f)
        assertEquals(SlipCost.NO_MATCH, cost("tom", "banana"), 0f)
        // A swap skips a row of the matrix, so a tight limit must not stop it half way.
        assertEquals(4f, SlipCost("adn", null).of("and", 4f), 0f)
        assertTrue(cost("tomoro", "tomorrow") < cost("tomxrr", "tomorrow"))
        val edge = floatArrayOf(0f, 0f, 0.45f, 0f, 0f, 0f)
        val middle = FloatArray(6)
        assertTrue(cost("tin", "tone", edge) < cost("tin", "tone", middle))
    }
}
