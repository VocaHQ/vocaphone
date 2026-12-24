package com.vocahq.vocaphone.ime

import java.io.File
import java.util.Random
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test

/**
 * How often the strip holds the word being typed, on everyday sentences.
 *
 * Every number is the share of cases where the wanted word is one of the three
 * words offered. [DEV] is what the ranking was tuned on; [HELD_OUT] was only
 * read to report the result. The floors sit a little under what was measured,
 * so a change to the ranking or to the shared word files that makes the strip
 * clearly worse fails here. The report prints with `-i`.
 */
class SuggestionQualityTest {
    private data class Case(val before: String, val word: String)

    private class Tally(private val label: String) {
        var hits = 0
        var firsts = 0
        var total = 0

        fun add(words: List<String>, wanted: String) {
            val position = words.take(3).indexOfFirst { it.equals(wanted, ignoreCase = true) }
            total++
            if (position >= 0) hits++
            if (position == 0) firsts++
        }

        val top3: Double get() = 100.0 * hits / total

        override fun toString() =
            "%-26s top3 %5.1f%%   first %5.1f%%   (%d)".format(label, top3, 100.0 * firsts / total, total)
    }

    private val dictionary: SuggestionDictionary? by lazy {
        val assets = generateSequence(File("").absoluteFile) { it.parentFile }
            .map { File(it, "assets/keyboard") }
            .firstOrNull { File(it, "en.txt").isFile }
        assets?.let {
            SuggestionDictionary(
                words = File(it, "en.txt").readLines().map(String::trim).filter(String::isNotEmpty),
                bigrams = SuggestionDictionary.parseBigrams(
                    listOf("en-bigrams.txt", "en-trigrams.txt").map { name -> File(it, name) }
                        .filter(File::isFile).flatMap(File::readLines),
                ),
                neverSuggest = NeverSuggest.parse(File(it, "never-suggest.tsv").readLines()),
            )
        }
    }

    private fun cases(sentences: String): List<Case> = sentences.trim().lines().flatMap { line ->
        WORD.findAll(line).map { Case(line.substring(0, it.range.first), it.value) }.toList()
    }

    private fun strip(composing: String, before: String, taps: FloatArray? = null): SuggestionStrip =
        dictionary!!.strip(
            composing = composing,
            before = before,
            after = "",
            correctionsEnabled = true,
            options = StripOptions(taps = taps, autocorrect = AutocorrectTuning.NORMAL),
        )

    private class Report(
        val one: Tally,
        val two: Tally,
        val three: Tally,
        val next: Tally,
        val start: Tally,
        val typoWord: Tally,
        val typoPrefix: Tally,
        val tapWord: Tally,
        val tapPrefix: Tally,
        val swaps: Int,
        val dropped: Int,
    )

    private fun measure(name: String, sentences: String): Report {
        val cases = cases(sentences)
        val prefixes = List(3) { Tally("complete, ${it + 1} typed") }
        val next = Tally("next word")
        val start = Tally("sentence start")
        val typoWord = Tally("typo, whole word")
        val typoPrefix = Tally("typo in the prefix")
        val tapWord = Tally("stray tap, whole word")
        val tapPrefix = Tally("stray tap in the prefix")
        var swaps = 0
        var dropped = 0
        val random = Random(7)
        for (case in cases) {
            val typed = key(case.word)
            val wanted = case.word.lowercase()
            // An empty field shows no words, so a start is measured after a sentence.
            if (case.before.isEmpty()) {
                start.add(strip("", "Okay. ").words, case.word)
            } else {
                next.add(strip("", case.before).words, case.word)
            }
            if (typed.length < 3) continue
            for (length in 1..minOf(3, typed.length - 1)) {
                prefixes[length - 1].add(strip(typed.take(length), case.before).words, case.word)
            }
            // Among the words that still start with what is typed; the rest are ruled out by the new letter.
            var shown = emptyList<String>()
            var wasShown = false
            for (length in 1 until typed.length) {
                val now = strip(typed.take(length), case.before).words.map(String::lowercase).filter { key(it).startsWith(typed.take(length)) }
                val kept = shown.filter { it in now }
                if (kept != now.filter { it in shown }) swaps++
                if (wasShown && wanted !in now) dropped++
                wasShown = wanted in now
                shown = now
            }
            if (typed.length < 4) continue
            for (typo in typos(typed, random)) typoWord.add(strip(typo, case.before).words, case.word)
            // Three to six letters in, with the slip somewhere before the last of them.
            val stem = typed.take(maxOf(3, typed.length * 2 / 3))
            if (stem.length < typed.length) {
                for (typo in typos(stem, random)) typoPrefix.add(strip(typo, case.before).words, case.word)
            }
            strayTaps(typed, random)?.let { (text, taps) -> tapWord.add(strip(text, case.before, taps).words, case.word) }
            if (stem.length < typed.length) {
                strayTaps(stem, random)?.let { (text, taps) -> tapPrefix.add(strip(text, case.before, taps).words, case.word) }
            }
        }
        val report = Report(
            prefixes[0], prefixes[1], prefixes[2], next, start, typoWord, typoPrefix, tapWord, tapPrefix, swaps, dropped,
        )
        println("== $name: ${cases.size} words")
        (prefixes + listOf(next, start, typoWord, typoPrefix, tapWord, tapPrefix)).forEach(::println)
        println("order swaps between letters $swaps, wanted word dropped after it was shown $dropped")
        return report
    }

    /** One of each everyday slip: a neighbouring key, two keys swapped, a letter missed, a letter doubled. */
    private fun typos(word: String, random: Random): List<String> {
        val at = random.nextInt(word.length - 1)
        val near = SuggestionEngine.nearbyLetters(word[at]).sorted()
        return listOf(
            word.replaceRange(at, at + 1, near[random.nextInt(near.size)].toString()),
            word.substring(0, at) + word[at + 1] + word[at] + word.substring(at + 2),
            word.removeRange(at, at + 1),
            word.substring(0, at + 1) + word[at] + word.substring(at + 1),
        ).filter { it != word }
    }

    /** [word] tapped with a wobbly finger until one letter lands on another key; null if none did. */
    private fun strayTaps(word: String, random: Random): Pair<String, FloatArray>? {
        repeat(40) {
            val text = StringBuilder()
            val taps = FloatArray(word.length * 2)
            word.forEachIndexed { index, letter ->
                val (cx, cy) = CENTERS.getValue(letter)
                val x = cx + (random.nextGaussian() * 0.27).toFloat()
                val y = cy + (random.nextGaussian() * 0.22).toFloat()
                val (hit, at) = CENTERS.entries.minByOrNull { (_, c) ->
                    (c.first - x) * (c.first - x) + (c.second - y) * (c.second - y)
                }!!
                text.append(hit)
                taps[index * 2] = x - at.first
                taps[index * 2 + 1] = y - at.second
            }
            if (text.toString() != word) return text.toString() to taps
        }
        return null
    }

    @Test
    fun `the strip holds the word being typed`() {
        assumeTrue("assets/keyboard is only present in the repository", dictionary != null)
        for (report in listOf(measure("dev", DEV), measure("held out", HELD_OUT))) {
            fun floor(tally: Tally, percent: Int) = assertTrue("$tally is under $percent%", tally.top3 >= percent)
            floor(report.one, 34)
            floor(report.two, 50)
            floor(report.three, 73)
            floor(report.next, 16)
            floor(report.start, 25)
            floor(report.typoWord, 85)
            floor(report.typoPrefix, 55)
            floor(report.tapWord, 85)
            floor(report.tapPrefix, 65)
            // Only a pending correction taking the first place may reorder the strip.
            assertTrue("${report.swaps} order swaps", report.swaps <= 12)
            assertTrue("${report.dropped} words dropped", report.dropped <= 3)
        }
    }

    @Test
    fun `slips seen on a phone lead with the word meant`() {
        val words = dictionary
        assumeTrue("assets/keyboard is only present in the repository", words != null)
        for ((typed, wanted) in listOf("adn" to "and", "wory" to "worry", "teh" to "the", "tomoro" to "tomorrow", "beacuse" to "because")) {
            assertEquals(wanted, words!!.strip(typed, "", "", correctionsEnabled = true).words.first())
        }
        // On their way to another word, so space leaves them alone.
        for (start in listOf("daught", "amazin", "morn")) assertNull(start, strip(start, "").autocorrection)
    }

    private companion object {
        val WORD = Regex("[A-Za-z']+")

        fun key(word: String): String = word.lowercase().replace("'", "")

        val CENTERS: Map<Char, Pair<Float, Float>> = buildMap {
            fun row(y: Float, startX: Float, letters: String) =
                letters.forEachIndexed { index, letter -> put(letter, (startX + index) to y) }
            row(0f, 0f, "qwertyuiop")
            row(1f, 0.5f, "asdfghjkl")
            row(2f, 1.5f, "zxcvbnm")
        }

        const val DEV = """
Hey what are you doing tonight
I'll be there in about twenty minutes
Can you pick up some milk on the way home
Sorry I missed your call this morning
We should get together soon
That was the best pizza I have ever had
Thanks for helping me move last weekend
Do you want to watch a movie later
My phone was on silent all day
I think we need to talk about it
Let me check with my mom first
The kids are finally asleep
Are we still on for dinner tomorrow
I left my keys on the kitchen table
It started raining as soon as we got outside
Could you please send me the report before lunch
The meeting has been moved to Thursday afternoon
I wanted to follow up on our conversation from yesterday
Please let me know if you have any questions
We are still waiting for approval from the manager
I attached the latest version of the document
The customer asked for a refund last week
Our flight was delayed by three hours
I don't understand why this keeps happening
She said she would call back after work
You should have seen his face
He forgot his jacket at the restaurant
This is probably the worst weather of the year
I can't believe it is already December
Don't forget to bring your passport
Happy birthday hope you have a great day
I'm not sure if that is a good idea
Where did you put the remote
They are looking for a new apartment near the station
The doctor told me to drink more water
I have been working from home since Monday
Would you mind opening the window
Everything looks good to me
Just finished the first chapter of the book
Maybe we can meet for coffee next week
There is a problem with my account
What do you think about the blue one
My brother is getting married in the summer
I really appreciate your help with this
The train was so crowded this morning
Give me a second to find it
We need to order more paper for the printer
How long does it take to get there
I was worried about you
Nobody told me the office was closed
Take care of yourself and get some rest
The battery dies after two hours
I would love to but I have other plans
Did you hear about the accident on the highway
Remember to water the plants while we are away
She has been learning Spanish for a year
Sounds good see you then
The password does not work anymore
It was nice to meet you
You were right about the traffic
"""

        const val HELD_OUT = """
Running a bit late but I should be there by seven
Did you remember to lock the front door
The food was amazing and the people were friendly
I will send you the details in a few minutes
Can we change the time of our appointment
My daughter starts school on Wednesday
Honestly I have no idea what happened
Please review the changes and tell me what you think
There was nobody at the front desk
We went to the beach and then had lunch
I need a little more time to finish this
Is anyone else having trouble with the internet
The package should arrive before Friday
You always know how to make me laugh
He works at the hospital across the street
Thank you so much for the flowers
It doesn't matter which one you choose
I want to buy a different pair of shoes
Good luck with your interview
The new update made everything slower
Tell your sister I said hello
We could take the bus instead
I haven't heard anything from them yet
What a beautiful picture
Someone parked in front of our garage again
Let's try the place around the corner
I am going to the store do you need anything
They want us to finish the project by the end of the month
The weather is supposed to be better on Sunday
I guess we will find out tomorrow
"""
    }
}
