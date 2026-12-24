import Foundation
import Testing

/// How often the strip shows the word that was meant, measured through the
/// engine with the shipped word list and next-word table: the numbers a change
/// to the ranking or to the data has to improve.
///
/// The system checker is silenced. It reads the device's own dictionaries, so
/// it would make the numbers differ from one machine to the next, and at typing
/// speed it has not answered yet anyway.
///
/// Each run prints its table, on lines that start with "SUGGESTIONS". The
/// floors sit a little under it, so better data does not need them moved.
@Suite(.serialized)
@MainActor
struct SuggestionQualityTests {
    private final class SilentSpellChecker: SpellChecking {
        func completions(for prefix: String, language: String) -> [String] { [] }
        func guesses(for word: String, language: String) -> [String] { [] }
        func isKnown(_ word: String, language: String) -> Bool { false }
    }

    /// The shipped files, read as the keyboard reads them.
    nonisolated static let list: TypingWordList = {
        let folder = WritingCheckTests.root.appendingPathComponent("keyboard")
        let read = { (name: String) in (try? Data(contentsOf: folder.appendingPathComponent(name))) ?? Data() }
        return TypingWordList.parse(
            words: read("en.txt"), bigrams: read("en-bigrams.txt"), trigrams: read("en-trigrams.txt"),
            addingContractions: true
        )
    }()

    /// Hits out of tries, by the name of what was measured.
    private struct Tally {
        private(set) var hits: [String: Int] = [:]
        private(set) var tries: [String: Int] = [:]

        mutating func add(_ name: String, _ hit: Bool) {
            tries[name, default: 0] += 1
            if hit { hits[name, default: 0] += 1 }
        }

        func rate(_ name: String) -> Double {
            Double(hits[name] ?? 0) / Double(max(1, tries[name] ?? 0))
        }

        func report() {
            for name in tries.keys.sorted() {
                let share = String(format: "%.1f%%", rate(name) * 100)
                print("SUGGESTIONS \(name): \(share) (\(hits[name] ?? 0)/\(tries[name] ?? 0))")
            }
        }
    }

    private func withEngine(_ body: (TypingEngine) async -> Void) async {
        let suggestions = KeyboardPreferences.typingSuggestionsEnabled
        let autocorrect = KeyboardPreferences.autocorrectEnabled
        let prediction = KeyboardPreferences.nextWordPredictionEnabled
        let strength = KeyboardPreferences.autocorrectStrength
        let emoji = KeyboardPreferences.emojiSuggestionsEnabled
        let learns = KeyboardPreferences.learnAsITypeEnabled
        defer {
            KeyboardPreferences.typingSuggestionsEnabled = suggestions
            KeyboardPreferences.autocorrectEnabled = autocorrect
            KeyboardPreferences.nextWordPredictionEnabled = prediction
            KeyboardPreferences.autocorrectStrength = strength
            KeyboardPreferences.emojiSuggestionsEnabled = emoji
            KeyboardPreferences.learnAsITypeEnabled = learns
        }
        KeyboardPreferences.typingSuggestionsEnabled = true
        KeyboardPreferences.autocorrectEnabled = true
        KeyboardPreferences.nextWordPredictionEnabled = true
        KeyboardPreferences.autocorrectStrength = .normal
        KeyboardPreferences.emojiSuggestionsEnabled = false
        KeyboardPreferences.learnAsITypeEnabled = false
        let engine = TypingEngine(
            checker: SilentSpellChecker(),
            learned: LearnedWordStore(containerURL: nil),
            wordList: Self.list,
            availableLanguages: { ["en_US"] }
        )
        defer { engine.suspend() }
        await body(engine)
    }

    private static func offers(_ strip: TypingStrip, _ word: String) -> Bool {
        strip.candidates.contains { $0.text.caseInsensitiveCompare(word) == .orderedSame }
    }

    private static func offersAsWritten(_ strip: TypingStrip, _ word: String) -> Bool {
        strip.candidates.contains { $0.text == word }
    }

    /// Each word of `sentence` with the text in front of it.
    static func words(of sentence: String) -> [(before: String, word: String)] {
        var result: [(before: String, word: String)] = []
        var before = ""
        var word = ""
        for character in sentence + " " {
            if WordComposer.isWordCharacter(character) {
                word.append(character)
                continue
            }
            if !word.isEmpty { result.append((before, word)) }
            before += word
            before.append(character)
            word = ""
        }
        return result
    }

    @Test func theStripShowsTheWordThatWasMeant() async {
        var tally = Tally()
        var keys = 0
        var plainKeys = 0
        var computing = Duration.zero
        var computed = 0
        let clock = ContinuousClock()
        await withEngine { engine in
            for sentence in SuggestionQualityFixtures.sentences {
                for (before, word) in Self.words(of: sentence) {
                    engine.resetComposition(document: DocumentSnapshot(before: before))
                    let isStart = before.isEmpty
                    tally.add(isStart ? "sentence start, top 3" : "next word, top 3", Self.offers(engine.strip, word))
                    tally.add("next word, as written", Self.offersAsWritten(engine.strip, word))
                    var typed = 0
                    var isOffered = Self.offers(engine.strip, word)
                    for length in 1...word.count {
                        let isScored = length <= 3 && length < word.count
                        guard isScored || !isOffered else { break }
                        let prefix = String(word.prefix(length))
                        engine.resetComposition(document: DocumentSnapshot(before: before))
                        computing += clock.measure {
                            engine.insert(prefix, document: DocumentSnapshot(before: before + prefix))
                        }
                        computed += 1
                        let hit = Self.offers(engine.strip, word)
                        if isScored {
                            tally.add("completion after \(length), top 3", hit)
                            tally.add("completion, as written", Self.offersAsWritten(engine.strip, word))
                        }
                        if !isOffered { typed = length }
                        if hit { isOffered = true }
                    }
                    // A tapped word is one key and brings its own space.
                    keys += typed + 1
                    plainKeys += word.count + 1
                }
            }
        }
        tally.report()
        let saved = 1 - Double(keys) / Double(plainKeys)
        print("SUGGESTIONS keys saved: \(String(format: "%.1f%%", saved * 100)) (\(keys)/\(plainKeys))")
        print("SUGGESTIONS per key: \(computing / max(1, computed)) over \(computed) keys")

        #expect(tally.rate("sentence start, top 3") > 0.25)
        #expect(tally.rate("next word, top 3") > 0.2)
        #expect(tally.rate("completion after 1, top 3") > 0.4)
        #expect(tally.rate("completion after 2, top 3") > 0.54)
        #expect(tally.rate("completion after 3, top 3") > 0.77)
        #expect(tally.rate("completion, as written") > 0.54)
        #expect(saved > 0.44)
    }

    @Test func aSlipStillLeadsToTheWord() async {
        var tally = Tally()
        await withEngine { engine in
            engine.localSpelling = WritingCheckTests.spelling
            let cases = SuggestionQualityFixtures.slipsInAPrefix.map { ("slip in a prefix", $0.typed, $0.meant) }
                + SuggestionQualityFixtures.typos.map { ("typo", $0.typed, $0.meant) }
            for (name, typed, meant) in cases {
                engine.resetComposition(document: DocumentSnapshot(before: ""))
                engine.insert(typed, document: DocumentSnapshot(before: typed))
                tally.add("\(name), at once, top 3", Self.offers(engine.strip, meant))
                // Then with the shipped dictionaries' answer, which comes from
                // another thread.
                for _ in 0..<60 where !Self.offers(engine.strip, meant) {
                    try? await Task.sleep(for: .milliseconds(10))
                }
                tally.add("\(name), top 3", Self.offers(engine.strip, meant))
            }
        }
        tally.report()
        for name in ["slip in a prefix", "typo"] {
            #expect(tally.rate("\(name), at once, top 3") > 0.9)
            #expect(tally.rate("\(name), top 3") > 0.9)
        }
    }
}
