package com.vocahq.vocaphone.ime

import com.vocahq.vocaphone.core.EmojiTable
import java.io.File
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * `assets/dictation/emoji_suggestions.json`, which `EmojiFixtureTests.swift`
 * reads too, through the whole strip with the shipped dictionary: what a user
 * sees, near-misses included.
 */
class EmojiFixtureTest {
    private val document = JSONObject(repository("assets/dictation/emoji_suggestions.json").readText())
    private val dictionary = SuggestionDictionary(
        words = repository("assets/keyboard/en.txt").readLines().map { it.trim().substringBefore(' ') }.filter { it.isNotEmpty() },
        bigrams = emptyMap(),
    )
    private val catalog = EmojiCatalog.parse(repository("assets/keyboard/emoji/catalog.tsv").readLines().asSequence())
    private val tones = EmojiTones.build(catalog)

    private fun JSONArray.strings() = List(length()) { getString(it) }
    private fun cases(name: String) = document.getJSONArray(name).let { array -> List(array.length()) { array.getJSONObject(it) } }

    /** [text] as the keyboard holds it: the last word composing, the rest in the editor. */
    private fun offered(text: String): List<String> {
        val composing = text.takeLastWhile { it.isLetterOrDigit() || it == '\'' }
        return dictionary.strip(composing, text.removeSuffix(composing), "", correctionsEnabled = false).emojis
    }

    @Test
    fun `everyday words and phrases offer their emoji first`() {
        val cases = cases("offers")
        assertTrue(cases.size > 700)
        val misses = cases.mapNotNull { case ->
            val offered = offered(case.getString("text"))
            "${case.getString("text")} -> $offered".takeIf { offered.firstOrNull() !in case.getJSONArray("anyOf").strings() }
        }
        println("emoji fixture: ${cases.size - misses.size}/${cases.size} offered")
        assertEquals(emptyList<String>(), misses)
    }

    @Test
    fun `other text offers none`() {
        val texts = document.getJSONArray("none").strings()
        assertTrue(texts.size > 600)
        val wrong = texts.mapNotNull { text -> offered(text).takeIf { it.isNotEmpty() }?.let { "$text -> $it" } }
        println("emoji fixture: ${wrong.size}/${texts.size} false")
        assertEquals(emptyList<String>(), wrong)
    }

    @Test
    fun `an emoji never protects a typo`() {
        for (case in cases("correctable")) {
            val typed = case.getString("typed")
            val strip = dictionary.strip(
                typed, "I am ", "", correctionsEnabled = true,
                options = StripOptions(autocorrect = AutocorrectTuning.NORMAL),
            )
            assertEquals(typed, case.getString("to"), strip.autocorrection)
        }
    }

    /** Only names and chat spellings are exempt from correction, never a word that is merely on the strip. */
    @Test
    fun `the strip table exempts nothing from autocorrect`() {
        val stripOnly = EmojiStripTable.shared.entries.keys.filter { ' ' !in it && EmojiTable.glyphForKey(it) == null }
        assertTrue(stripOnly.size > 500)
        for (word in stripOnly) {
            val decision = Autocorrect.decide(AutocorrectContext(typed = word))
            assertTrue(word, (decision as? AutocorrectDecision.Refused)?.reason != "a word with an emoji of its own")
        }
    }

    @Test
    fun `search answers names, synonyms, endings and typos`() {
        val misses = cases("search").mapNotNull { case ->
            val query = case.getString("query")
            val found = EmojiSearch.search(catalog, query, tones)
            "$query -> ${found.take(3)}".takeIf { found.firstOrNull() !in case.getJSONArray("anyOf").strings() }
        }
        assertEquals(emptyList<String>(), misses)
    }

    /** A new letter in the panel cancels the search for the last one. */
    @Test
    fun `a cancelled search stops within one batch of words`() {
        for (stopAt in 1..120) {
            var asked = 0
            EmojiSearch.search(catalog, "elephnt runing", tones, shouldAbort = { ++asked >= stopAt })
            assertTrue("$stopAt: $asked", asked <= stopAt)
        }
    }

    private fun repository(path: String): File =
        generateSequence(File("").absoluteFile) { it.parentFile }.map { File(it, path) }.first { it.isFile }
}
