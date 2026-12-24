import Darwin
import Foundation
import Testing
import UIKit

/// The order the strip's words come in, from the list and the next-word table
/// alone.
struct SuggestionRankerTests {
    private static let list = TypingWordList(
        words: [
            "the", "you", "your", "that", "this", "time", "world", "work", "york", "hello", "help",
            "tomorrow", "restaurant", "form", "from", "forms", "format", "rest", "test", "thwart",
        ],
        bigrams: ["see": ["york", "you"], "new": ["york"], "at": ["work", "home"], "dont": ["know", "i"]]
    )

    private func words(
        _ typed: String,
        after previous: String? = nil,
        personal: PersonalWords = PersonalWords(),
        taps: [TapOffset?] = [],
        list: TypingWordList = SuggestionRankerTests.list
    ) -> [String] {
        SuggestionRanker(list: list, keys: KeyMap(rows: TypingLayout.fallback.rows)).matches(
            for: typed,
            followers: previous.map { list.followers(of: $0, limit: 12) } ?? [],
            personal: personal,
            taps: taps,
            limit: 12
        ).map(\.word)
    }

    @Test func theWordBeforeDecidesBetweenTwoBeginnings() {
        #expect(words("yo").first == "you")
        #expect(words("yo", after: "new").first == "york")
        #expect(words("wo").first == "world")
        #expect(words("wo", after: "at").first == "work")
    }

    @Test func aSlipInTheBeginningStillLeadsToTheWord() {
        // A neighbouring key, a letter missing, one too many, two swapped.
        #expect(words("tomprr").first == "tomorrow")
        #expect(words("tomrr").first == "tomorrow")
        #expect(words("tommorr").first == "tomorrow")
        #expect(words("tomoorr").first == "tomorrow")
        #expect(words("resatu").first == "restaurant")
        // Two slips need five letters to be believed.
        #expect(!words("hrkl").contains("hello"))
        #expect(words("hrllp").contains("hello"))
    }

    @Test func aRealBeginningComesBeforeACorrectedOne() {
        // "from" is far commoner than "format" and one swap away.
        #expect(words("form").prefix(2) == ["forms", "format"])
        // Nothing that starts this way is a likelier word than "the".
        #expect(words("thw", list: SuggestionQualityTests.list).first == "the")
    }

    /// "rest" and "test" start on neighbouring keys. Where the finger landed
    /// says which was meant.
    @Test func whereTheFingerLandedSettlesASlip() {
        let middle = TapOffset(dx: 0, dy: 0)
        let towardsT = TapOffset(dx: 0.48, dy: 0)
        let list = TypingWordList(words: ["test", "rests"], bigrams: [:])
        #expect(words("res", taps: [middle, middle, middle], list: list).first == "rests")
        let costs = SlipCosts(
            typed: Array("res".utf8), taps: [towardsT, middle, middle], keys: KeyMap(rows: TypingLayout.fallback.rows)
        )
        let centred = SlipCosts(
            typed: Array("res".utf8), taps: [middle, middle, middle], keys: KeyMap(rows: TypingLayout.fallback.rows)
        )
        func cost(_ costs: SlipCosts) -> Float? {
            var found: Float?
            list.search(for: Array("res".utf8), costs: costs, limit: 12) { position, cost in
                if list.word(at: Int(position)) == "test" { found = cost }
            }
            return found
        }
        #expect(cost(costs)! < cost(centred)! - 3)
    }

    @Test func wordsThisPersonUsesMoveUp() {
        #expect(words("fo").first == "form")
        var personal = PersonalWords()
        personal.uses = ["format": 12]
        personal.totalUses = 200
        #expect(words("fo", personal: personal).first == "format")
        // Used once among many is not a habit.
        personal.uses = ["format": 1]
        personal.totalUses = 2_000
        #expect(words("fo", personal: personal).first == "form")
    }

    /// The same through a slip, where a rare word has the whole list to beat.
    @Test func aWordThisPersonUsesIsFoundThroughASlip() {
        let list = SuggestionQualityTests.list
        #expect(!words("fom", list: list).contains("formula"))
        var personal = PersonalWords()
        personal.uses = ["formula": 60]
        personal.totalUses = 200
        #expect(words("fom", personal: personal, list: list).prefix(3).contains("formula"))
    }

    @Test func anAccentIsOneEdit() {
        let list = TypingWordList(words: ["resume"], bigrams: [:])
        #expect(list.similarWords(to: "r\u{E9}sum\u{E9}", limit: 2) == ["resume"])
    }

    /// Three learned words used to take the whole strip from their first
    /// letter on.
    @Test func learnedWordsAreRankedAmongTheRest() {
        var personal = PersonalWords()
        personal.learned = [("tldr", 3), ("tmux", 3), ("tsconfig", 3)]
        #expect(words("t", personal: personal).prefix(3).contains("the"))
        // Teaching it a word it had does not move the word down.
        personal.learned = [("you", 3)]
        #expect(words("yo", personal: personal).first == "you")
        personal.learned = [("tldr", 3)]
        #expect(words("tl", personal: personal).first == "tldr")
    }

    /// Words that still fit keep their order from one key to the next, so the
    /// strip narrows down instead of shuffling.
    @Test func wordsKeepTheirOrderWhileTyping() {
        let list = SuggestionQualityTests.list
        for word in ["restaurant", "tomorrow", "something", "because", "please"] {
            for previous in [nil, "the", "see"] as [String?] {
                var last: [String] = []
                for length in 1..<word.count {
                    let typed = String(word.prefix(length))
                    let shown = words(typed, after: previous, list: list).filter { $0.hasPrefix(typed) }
                    let still = last.filter { shown.contains($0) }
                    #expect(shown.filter { still.contains($0) } == still, "\(typed) after \(previous ?? "nothing")")
                    last = shown
                }
            }
        }
    }

    @Test func followersThisPersonUsesComeEarlier() {
        let ranker = SuggestionRanker(list: Self.list, keys: KeyMap(rows: TypingLayout.fallback.rows))
        let followers = Self.list.followers(of: "at", limit: 12)
        #expect(ranker.nextWords(followers, personal: PersonalWords()) == ["work", "home"])
        var personal = PersonalWords()
        personal.uses = ["home": 80]
        personal.totalUses = 200
        #expect(ranker.nextWords(followers, personal: personal) == ["home", "work"])
    }

    // MARK: - The list underneath

    /// The walk through the sorted list has to find exactly what comparing
    /// every word would.
    @Test func theSearchAgreesWithComparingEveryWord() {
        let list = SuggestionQualityTests.list
        let some = (0..<list.count).filter { $0 % 7 == 0 }.map { list.word(at: $0) }
        let small = TypingWordList(words: some, bigrams: [:])
        for typed in ["teh", "recieve", "hwllo", "tomorow", "a", "zzzz", "acommodate", "ingredeint"] {
            let expected = some.filter { TypingCandidates.editDistance(typed, $0, maximum: 2) <= 2 }
            var found: [String] = []
            small.search(for: Array(typed.utf8), costs: .edits, limit: 2, wholeWords: true) { position, edits in
                let word = small.word(at: Int(position))
                #expect(Int(edits) == TypingCandidates.editDistance(typed, word, maximum: 2), "\(typed) \(word)")
                found.append(word)
            }
            #expect(found.sorted() == expected.sorted(), "\(typed)")
        }
    }

    @Test func theTableIsReadWithAndWithoutTheApostrophe() {
        #expect(Self.list.nextWords(after: "don't", limit: 3) == ["know", "i"])
        #expect(Self.list.nextWords(after: "Don\u{2019}t", limit: 1) == ["know"])
        let own = TypingWordList.parse(words: "know\nwe", bigrams: "don't\twe\ndont\tknow")
        #expect(own.nextWords(after: "don't", limit: 3) == ["we"])
        // A follower the list does not have is still a follower.
        #expect(Self.list.followers(of: "at", limit: 2).map(\.position) == [7, nil])
    }

    /// The shipped files in a Debug build, and a larger set. Opt in with
    /// `TEST_RUNNER_VOCA_MEMPROBE=1`; it prints rather than asserts, because a
    /// simulator's footprint is not a phone's.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["VOCA_MEMPROBE"] == "1"))
    func whatALargerListCosts() throws {
        let folder = WritingCheckTests.root.appendingPathComponent("keyboard")
        let shipped = try Data(contentsOf: folder.appendingPathComponent("en.txt"))
        let table = try Data(contentsOf: folder.appendingPathComponent("en-bigrams.txt"))
            + Data(contentsOf: folder.appendingPathComponent("en-trigrams.txt"))
        let spelling = try String(contentsOf: folder.appendingPathComponent("en-spelling.txt"), encoding: .utf8)
        var words = String(decoding: shipped, as: UTF8.self).split(separator: "\n").map(String.init)
        let spelled: [Substring] = spelling.split(separator: "\n").filter { (line: Substring) -> Bool in
            !line.hasPrefix("#") && !line.hasPrefix("@")
        }
        words += spelled.prefix(40_000).map(String.init)
        // Spelled out: Xcode 26 gives up on this as one expression.
        var contexts: [String] = []
        for (index, word) in words.prefix(5_000).enumerated() {
            var followers: [String] = []
            for step in 0..<10 {
                let position: Int = (index * 31 + step * 97) % 10_000
                followers.append(words[position])
            }
            contexts.append("\(word)\t\(followers.joined(separator: ","))")
        }
        let large = (Data(words.joined(separator: "\n").utf8), Data(contexts.joined(separator: "\n").utf8))
        for (name, data) in [("shipped", (shipped, table)), ("50k words, 5k contexts", large)] {
            let start = WritingCheckMemoryTests.footprint()
            var list = TypingWordList.empty
            let elapsed = ContinuousClock().measure { list = TypingWordList.parse(words: data.0, bigrams: data.1) }
            print("SUGGESTION_MEMPROBE \(name): \(list.count) words, +\(WritingCheckMemoryTests.footprint() - start) MB in \(elapsed)")
            withExtendedLifetime(list) {}
        }
    }
}

/// The same through the engine: what reaches the strip, and what the keyboard
/// remembers about the words that were used. Inside the other suite so the two
/// never run at once: both set the keyboard's preferences.
extension SuggestionQualityTests {
@Suite(.serialized)
@MainActor
struct SuggestionEngineTests {
    private func withEngine(
        store: LearnedWordStore = LearnedWordStore(containerURL: nil),
        list: TypingWordList = SuggestionQualityTests.list,
        _ body: (TypingEngine) async throws -> Void
    ) async rethrows {
        let suggestions = KeyboardPreferences.typingSuggestionsEnabled
        let autocorrect = KeyboardPreferences.autocorrectEnabled
        let prediction = KeyboardPreferences.nextWordPredictionEnabled
        let strength = KeyboardPreferences.autocorrectStrength
        let emoji = KeyboardPreferences.emojiSuggestionsEnabled
        let learns = KeyboardPreferences.learnAsITypeEnabled
        let capitals = KeyboardPreferences.autoCapitalizationEnabled
        defer {
            KeyboardPreferences.typingSuggestionsEnabled = suggestions
            KeyboardPreferences.autocorrectEnabled = autocorrect
            KeyboardPreferences.nextWordPredictionEnabled = prediction
            KeyboardPreferences.autocorrectStrength = strength
            KeyboardPreferences.emojiSuggestionsEnabled = emoji
            KeyboardPreferences.learnAsITypeEnabled = learns
            KeyboardPreferences.autoCapitalizationEnabled = capitals
        }
        KeyboardPreferences.typingSuggestionsEnabled = true
        KeyboardPreferences.autocorrectEnabled = true
        KeyboardPreferences.nextWordPredictionEnabled = true
        KeyboardPreferences.autocorrectStrength = .normal
        KeyboardPreferences.emojiSuggestionsEnabled = false
        KeyboardPreferences.learnAsITypeEnabled = true
        KeyboardPreferences.autoCapitalizationEnabled = true
        let engine = TypingEngine(learned: store, wordList: list, availableLanguages: { ["en_US"] })
        engine.installCustomVocabulary("")
        defer { engine.suspend() }
        try await body(engine)
    }

    private func strip(_ engine: TypingEngine, _ typed: String, after before: String = "") -> [String] {
        engine.resetComposition(document: DocumentSnapshot(before: before))
        if !typed.isEmpty { engine.insert(typed, document: DocumentSnapshot(before: before + typed)) }
        return engine.strip.candidates.map(\.text)
    }

    /// The list with no line for the start of a sentence, so these do not
    /// depend on what the shipped table says there.
    private static let plain = TypingWordList(
        words: ["the", "hello", "help", "to", "later", "have", "you", "see", "york", "your", "new"],
        bigrams: ["you": ["have", "to"], "see": ["you"], "new": ["york"], "see you": ["later"]]
    )
    private let openers = ["I", "The", "We"]

    // MARK: - The words before

    /// The document already ends in what is being typed. The engine used to
    /// take that for the word before, so nothing before it ever counted.
    @Test func theWordBeforeCountsWhileTyping() async {
        await withEngine(list: Self.plain) { engine in
            #expect(strip(engine, "yo", after: "see ").first == "you")
            #expect(strip(engine, "yo", after: "new ").first == "york")
        }
    }

    @Test func twoWordsBeforeSayMoreThanOne() async {
        await withEngine(list: Self.plain) { engine in
            #expect(strip(engine, "", after: "do you ").prefix(2) == ["have", "to"])
            #expect(strip(engine, "", after: "see you ") == ["later", "have", "to"])
        }
    }

    @Test func theTableMayHaveItsOwnOpenersAndLastResort() async {
        let list = TypingWordList(
            words: ["i", "what", "yeah", "and", "is"], bigrams: ["<s>": ["what", "I", "yeah"], "<*>": ["and", "is"]]
        )
        await withEngine(list: list) { engine in
            #expect(strip(engine, "") == ["What", "I", "Yeah"])
            #expect(strip(engine, "", after: "zzq ").prefix(2) == ["and", "is"])
            engine.documentChanged(policy: .allowed, autocapitalization: .none)
            #expect(strip(engine, "") == ["what", "I", "yeah"])
        }
    }

    // MARK: - Spelled as it should be written

    @Test func aPickedWordKeepsTheCapitalItWasStartedWith() async {
        await withEngine { engine in
            #expect(strip(engine, "Hel").allSatisfy { $0.first == "H" })
            #expect(strip(engine, "HEL").allSatisfy { $0 == $0.uppercased() })
            #expect(strip(engine, "hel", after: "please ").contains("help"))
        }
    }

    @Test func contractionsAndNamesAreWrittenProperly() async {
        await withEngine { engine in
            #expect(strip(engine, "don", after: "I ").first == "don't")
            #expect(strip(engine, "couldn", after: "I ").first == "couldn't")
            #expect(!strip(engine, "don", after: "I ").contains("dont"))
            #expect(strip(engine, "Goog").contains("Google"))
            // The names come from the spelling dictionary, a moment later.
            engine.localSpelling = WritingCheckTests.spelling
            for _ in 0..<400 where !strip(engine, "mond", after: "on ").contains("Monday") {
                try? await Task.sleep(for: .milliseconds(10))
            }
            #expect(strip(engine, "mond", after: "on ").contains("Monday"))
            // "march" is a word as well as a month.
            #expect(strip(engine, "marc", after: "the ").contains("march"))
        }
    }

    /// The next-word table is in lowercase and without apostrophes.
    @Test func followersAreWrittenProperly() async {
        let list = TypingWordList.parse(words: "yes\ni\nwell\ndont", bigrams: "yes\ti,dont,well")
        await withEngine(list: list) { engine in
            #expect(strip(engine, "", after: "yes ") == ["I", "don't", "well"])
            engine.documentChanged(policy: .allowed, autocapitalization: .words)
            #expect(strip(engine, "", after: "yes ") == ["I", "Don't", "Well"])
        }
        // The list has no capitals; the table's own are kept, for a word being
        // completed too.
        let table = TypingWordList.parse(words: "an\nuber\nuse", bigrams: "an\tUber,use")
        await withEngine(list: table) { engine in
            #expect(strip(engine, "", after: "an ").prefix(2) == ["Uber", "use"])
            #expect(strip(engine, "ub", after: "zzq ").first == "Uber")
        }
    }

    // MARK: - Before the first word

    /// The word list loads off the main thread, usually after the field has
    /// been read, and nothing has to change in the field for the row to fill.
    @Test func aListThatArrivesLateStillOpensTheMessage() async {
        await withEngine(list: .empty) { engine in
            engine.reconcile(document: DocumentSnapshot(before: ""))
            #expect(engine.strip.isEmpty)
            engine.installResources(wordList: Self.plain, emojiTable: .empty)
            #expect(engine.strip.candidates.map(\.text) == openers)
        }
    }

    @Test func aSentenceHasSomethingToStartWith() async {
        await withEngine(list: Self.plain) { engine in
            #expect(strip(engine, "") == openers)
            #expect(strip(engine, "", after: "See you there. ") == openers)
            #expect(strip(engine, "", after: "Hello\n") == openers)
            #expect(strip(engine, "", after: "if so, ") == ["I", "and", "but"])
            // Extra spaces and an indent change nothing.
            // The words are as Shift has the keys there, which is lowercase.
            #expect(strip(engine, "", after: "See you there.  ") == ["I", "the", "we"])
            #expect(strip(engine, "", after: "Hello\u{2028}") == ["I", "the", "we"])
            #expect(strip(engine, "", after: "Hello\n  ") == ["I", "the", "we"])
            // A mark inside the quote ends it too. Shift stays off there.
            #expect(strip(engine, "", after: "She said \u{201C}Thanks!\u{201D} ") == ["I", "the", "we"])
            #expect(strip(engine, "", after: "He left (at last.) ") == ["I", "the", "we"])
            #expect(SentenceOpening(after: "The abbreviation \u{201C}e.g.\u{201D} ") == nil)
            // Sent from there, the empty field starts with capitals again.
            #expect(strip(engine, "", after: "See you there.  ") == ["I", "the", "we"])
            engine.reconcile(document: .unknown, isFieldEmpty: true)
            #expect(engine.strip.candidates.map(\.text) == openers)
            // An abbreviation does not end a sentence, nor does a bare mark.
            #expect(strip(engine, "", after: "Mr. ").isEmpty)
            #expect(strip(engine, "", after: "there.").isEmpty)
            KeyboardPreferences.autoCapitalizationEnabled = false
            #expect(strip(engine, "", after: "See you there. ") == ["I", "the", "we"])
        }
    }

    @Test func anAddressFieldIsNotASentence() async {
        await withEngine { engine in
            engine.documentChanged(policy: TypingFieldPolicy.resolve(
                isSecureTextEntry: false, contentType: nil, keyboardType: .emailAddress
            ))
            #expect(strip(engine, "").isEmpty)
        }
    }

    @Test func openersFollowTheFieldAndTheLayout() async {
        await withEngine(list: Self.plain) { engine in
            engine.documentChanged(policy: .allowed, autocapitalization: .none)
            #expect(strip(engine, "") == ["I", "the", "we"])
            engine.documentChanged(policy: .allowed, autocapitalization: .allCharacters)
            #expect(strip(engine, "") == openers.map { $0.uppercased() })
            // The field's own demand, whatever the switch says, as for Shift.
            KeyboardPreferences.autoCapitalizationEnabled = false
            #expect(strip(engine, "") == openers.map { $0.uppercased() })
            KeyboardPreferences.autoCapitalizationEnabled = true
            // English words are no way to start a Russian message.
            guard let russian = TypingLayout.catalogue.first(where: { $0.id == "ru" }) else {
                Issue.record("no Russian layout")
                return
            }
            engine.layout = russian
            engine.documentChanged(policy: .allowed)
            #expect(strip(engine, "").isEmpty)
        }
    }

    /// iOS often says nothing at all about an empty field. The field itself is
    /// asked then, and only for this: the word being typed stays.
    @Test func anEmptyFieldThatSaysNothingStillStarts() async {
        await withEngine(list: Self.plain) { engine in
            engine.reconcile(document: .unknown)
            #expect(engine.strip.isEmpty)
            // A draft cleared after a comma starts over too.
            #expect(strip(engine, "", after: "if so, ") == ["I", "and", "but"])
            engine.reconcile(document: .unknown, isFieldEmpty: true)
            #expect(engine.strip.candidates.map(\.text) == openers)
            engine.reconcile(document: .unknown)
            #expect(engine.strip.candidates.map(\.text) == openers)
            engine.insert("he", document: .unknown)
            engine.reconcile(document: .unknown, isFieldEmpty: true)
            #expect(engine.composer.text == "he")
            #expect(engine.strip.candidates.allSatisfy { $0.kind == .completion })
            // Once the host has shown the word, the same answer means the
            // message was sent, and its last word goes with it.
            engine.insert("l", document: DocumentSnapshot(before: "hel"))
            #expect(!strip(engine, "hel").isEmpty)
            engine.reconcile(document: .unknown, isFieldEmpty: true)
            #expect(engine.composer.isEmpty)
            #expect(engine.strip.candidates.map(\.text) == openers)
            // Had the host only stopped answering, its next answer brings the
            // whole word back.
            engine.insert("p", document: .unknown)
            engine.reconcile(document: DocumentSnapshot(before: "help"))
            #expect(engine.composer.text == "help")
        }
    }

    // MARK: - Shortcuts, learned words

    @Test func aShortcutWaitsForItsSecondLetter() async {
        await withEngine { engine in
            engine.installLexicon([.init(userInput: "omw", documentText: "On my way!")])
            #expect(!strip(engine, "o").contains("On my way!"))
            #expect(strip(engine, "om").first == "On my way!")
        }
    }

    /// "Hel" gives "Help", "HEL" gives "HELP" and "hel" gives "help", in the
    /// row and in the document after a pick, whichever source had the word.
    @Test func aPickedWordKeepsTheCaseAsTyped() async throws {
        let cases = [("hel", "help"), ("Hel", "Help"), ("HEL", "HELP")]
        try await withEngine { engine in
            for (typed, meant) in cases {
                #expect(strip(engine, typed, after: "I need ").contains(meant), "\(typed)")
                let picked = try #require(engine.strip.candidates.first { $0.text == meant }).text
                // The steps the controller performs for a pick.
                let rewrite = engine.composer.rewrite(to: picked)
                let document = String("I need \(typed)".dropLast(rewrite.deletions)) + rewrite.insertion
                #expect(document == "I need \(meant)")
                #expect(typed + TypingCandidates.insertionOverSelection(of: picked, after: typed) == meant)
            }
        }
        let sources: [WritableKeyPath<TypingCandidates.Context, [String]>] = [
            \.rankedCompletions, \.listCompletions, \.systemCompletions, \.systemGuesses,
        ]
        for source in sources {
            for (typed, meant) in cases {
                var context = TypingCandidates.Context()
                context.composition = typed
                context[keyPath: source] = ["help"]
                #expect(TypingCandidates.rankedSuggestions(context) == [meant])
            }
        }
    }

    private struct CaseRow {
        let typed: String
        let word: String
        let shown: String
        var isAllCaps = false
        var isLearned = false
    }

    /// Every form that has gone wrong once, in one place, so that putting one
    /// right does not break another.
    @Test func theCaseOfACompletion() {
        let rows = [
            CaseRow(typed: "hel", word: "help", shown: "help"),
            CaseRow(typed: "Hel", word: "help", shown: "Help"),
            CaseRow(typed: "HEL", word: "help", shown: "HELP"),
            CaseRow(typed: "H", word: "help", shown: "Help"),
            CaseRow(typed: "H", word: "help", shown: "HELP", isAllCaps: true),
            CaseRow(typed: "o'", word: "o'clock", shown: "o'clock"),
            CaseRow(typed: "O'", word: "o'clock", shown: "O'clock"),
            CaseRow(typed: "O'C", word: "o'clock", shown: "O'CLOCK"),
            CaseRow(typed: "O'", word: "o'clock", shown: "O'CLOCK", isAllCaps: true),
            CaseRow(typed: "'t", word: "'tis", shown: "'tis", isLearned: true),
            CaseRow(typed: "'T", word: "'tis", shown: "'Tis", isLearned: true),
            CaseRow(typed: "'T", word: "'tis", shown: "'TIS", isAllCaps: true, isLearned: true),
            CaseRow(typed: "'TI", word: "'tis", shown: "'TIS", isLearned: true),
            CaseRow(typed: "i'", word: "I'm", shown: "I'm"),
            CaseRow(typed: "I'", word: "I'm", shown: "I'm"),
            CaseRow(typed: "I'", word: "I'm", shown: "I'M", isAllCaps: true),
            CaseRow(typed: "mond", word: "Monday", shown: "Monday"),
            CaseRow(typed: "MOND", word: "Monday", shown: "MONDAY"),
            CaseRow(typed: "GIT", word: "GitHub", shown: "GitHub", isLearned: true),
        ]
        for row in rows {
            var context = TypingCandidates.Context()
            context.composition = row.typed
            context.isAllCaps = row.isAllCaps
            context.rankedCompletions = [row.word]
            if row.isLearned { context.ownWords = [row.word] }
            #expect(TypingCandidates.rankedSuggestions(context) == [row.shown], "\(row)")
        }
    }

    /// And that the engine says which field it is in.
    @Test func anAllCapitalsFieldGetsCapitals() async {
        await withEngine { engine in
            #expect(strip(engine, "O'", after: "zzq ").contains("O'clock"))
            engine.documentChanged(policy: .allowed, autocapitalization: .allCharacters)
            #expect(strip(engine, "O'", after: "zzq ").contains("O'CLOCK"))
        }
    }

    /// The words offered next are in the case the keys show, and the row is
    /// drawn again when the user changes that.
    @Test func theRowFollowsShift() async {
        await withEngine(list: Self.plain) { engine in
            let row: () -> [String] = { engine.strip.candidates.map(\.text) }
            #expect(strip(engine, "") == openers)
            engine.shiftChosen(.off, at: DocumentSnapshot(before: ""))
            #expect(row() == ["I", "the", "we"])
            // The host saying the same again, or nothing, changes nothing.
            engine.reconcile(document: DocumentSnapshot(before: ""))
            engine.reconcile(document: .unknown)
            #expect(row() == ["I", "the", "we"])
            engine.reconcile(document: DocumentSnapshot(before: ""))
            #expect(row() == ["I", "the", "we"])
            engine.shiftChosen(.on, at: DocumentSnapshot(before: ""))
            #expect(row() == openers)
            engine.capsLockChanged(to: true)
            #expect(row() == ["I", "THE", "WE"])

            // Caps Lock lasts, for one letter of a word and for the next word.
            #expect(strip(engine, "H", after: "you ").contains("HELLO"))
            #expect(strip(engine, "", after: "you ") == ["HAVE", "TO", "AND"])
            engine.capsLockChanged(to: false)
            #expect(row() == ["have", "to", "and"])
            // By hand in the middle of a sentence, and gone once typed under.
            engine.shiftChosen(.on, at: DocumentSnapshot(before: "you "))
            #expect(row() == ["Have", "To", "And"])
            #expect(strip(engine, "", after: "new ") == ["york", "and", "to"])
            // A word begun without it keeps its case.
            #expect(strip(engine, "he", after: "you ").contains("hello"))
            engine.capsLockChanged(to: true)
            let begun: [String] = row()
            #expect(begun.contains("hello"))
        }
    }

    /// Typing goes through none of this: the changes the keyboard makes to
    /// Shift itself draw nothing.
    @Test func shiftAddsNothingToAKeyPress() async {
        await withEngine(list: Self.plain) { engine in
            _ = strip(engine, "")
            var drawn = 0
            engine.onStrip = { _ in drawn += 1 }
            for _ in 0..<5 { engine.capsLockChanged(to: false) }
            #expect(drawn == 0)
            engine.shiftChosen(.off, at: DocumentSnapshot(before: ""))
            engine.shiftChosen(.off, at: DocumentSnapshot(before: ""))
            #expect(drawn == 1)
            engine.insert("h", document: DocumentSnapshot(before: "h"))
            let typed = drawn
            engine.shiftChosen(.on, at: DocumentSnapshot(before: ""))
            engine.capsLockChanged(to: true)
            #expect(drawn == typed)
        }
    }

    /// Ranked words and an emoji share the row: the emoji comes last, once the
    /// word is whole, and takes the place of the least likely word.
    @Test func wordsKeepTheirPlacesBesideAnEmoji() async {
        await withEngine { engine in
            let words = strip(engine, "help", after: "I need ")
            let next = strip(engine, "", after: "I need help ")
            #expect(words.count == 3 && next.count == 3)
            KeyboardPreferences.emojiSuggestionsEnabled = true
            engine.installResources(
                wordList: SuggestionQualityTests.list, emojiTable: EmojiStripTable(entries: ["help": ["🆘"]])
            )
            #expect(strip(engine, "hel", after: "I need ").contains("help"))
            #expect(!strip(engine, "hel", after: "I need ").contains("🆘"))
            #expect(strip(engine, "help", after: "I need ") == words.prefix(2) + ["🆘"])
            #expect(strip(engine, "", after: "I need help ") == next.prefix(2) + ["🆘"])
            // The message was sent: opening words, and no emoji for its last word.
            engine.reconcile(document: .unknown, isFieldEmpty: true)
            let hasEmoji: Bool = engine.strip.candidates.map(\.text).contains("🆘")
            #expect(!hasEmoji)
        }
    }

    /// What the user saved goes in as they saved it, Caps Lock or not.
    @Test func capsLockReachesNamesButNotShortcuts() async {
        await withEngine { engine in
            #expect(strip(engine, "GOOG").contains("GOOGLE"))
            #expect(strip(engine, "I'", after: "so ").contains("I'm"))
            engine.installLexicon([.init(userInput: "xq", documentText: "example")])
            #expect(strip(engine, "XQ").contains("example"))
            #expect(!strip(engine, "XQ").contains("EXAMPLE"))
            // Only the shortcut itself. A correction that happens to match
            // another one's text follows the typed case.
            var context = TypingCandidates.Context()
            context.composition = "Recieve"
            context.lexiconEntries = ["receive"]
            context.systemGuesses = ["receive"]
            context.hasCheckerAnswer = true
            let corrected = TypingCandidates.strip(context)
            #expect(corrected.autocorrection == "receive")
            #expect(corrected.replacement(for: "Recieve", applying: "receive") == "Receive")
            // Space puts in what the row shows.
            #expect(engine.strip.autocorrection == "example")
            #expect(engine.strip.replacement(for: "XQ", applying: "example") == "example")
        }
    }

    /// The rule was there and never applied: the engine only looked for
    /// learned words longer than the one typed.
    @Test func aLearnedWordIsNotCorrectedAway() async {
        let store = LearnedWordStore(containerURL: nil)
        await withEngine(store: store, list: TypingWordList(words: ["tuna"], bigrams: [:])) { engine in
            engine.localSpelling = WritingCheckTests.spelling
            engine.insert("teh", document: DocumentSnapshot(before: "teh"))
            for _ in 0..<400 where engine.strip.autocorrection == nil {
                try? await Task.sleep(for: .milliseconds(10))
            }
            #expect(engine.strip.autocorrection == "the")
            store.update { $0.learn("teh") }
            engine.resetComposition(document: DocumentSnapshot(before: ""))
            engine.insert("teh", document: DocumentSnapshot(before: "teh"))
            #expect(engine.strip.autocorrection == nil)
        }
    }

    @Test func aLearnedSpellingIsOfferedAsTheySpellIt() async {
        let store = LearnedWordStore(containerURL: nil)
        store.update { $0.learn("dont") }
        await withEngine(store: store) { engine in
            #expect(strip(engine, "don", after: "zzq ").contains("dont"))
            store.update { $0.learn("GitHub") }
            #expect(strip(engine, "GIT", after: "zzq ").contains("GitHub"))
        }
    }

    // MARK: - What is remembered

    @Test func wordsInUseAreCountedAndMoveUp() async {
        let store = LearnedWordStore(containerURL: nil)
        await withEngine(store: store) { engine in
            let before = strip(engine, "re", after: "zzq ")
            #expect(!before.contains("resident"))
            for _ in 0..<12 { engine.wordCommitted("Resident") }
            #expect(store.snapshot().uses(of: "resident") == 12)
            #expect(strip(engine, "re", after: "zzq ").contains("resident"))
            engine.resetLearnedWords()
            #expect(store.snapshot().uses == nil)
            #expect(strip(engine, "re", after: "zzq ") == before)
        }
    }

    @Test func onlyOrdinaryWordsInOrdinaryFieldsAreCounted() async {
        let store = LearnedWordStore(containerURL: nil)
        await withEngine(store: store) { engine in
            engine.noteUse("hunter2")
            engine.noteUse("qwzxv")
            engine.noteUse("On my way!")
            #expect(store.snapshot().uses == nil)

            for (type, keyboard) in [
                (UITextContentType.password, UIKeyboardType.default), (.username, .default),
                (.emailAddress, .emailAddress), (.streetAddressLine1, .default), (.addressCity, .default),
                (.familyName, .default), (.creditCardName, .default),
                (.birthdate, .default), (.birthdateDay, .default), (.birthdateMonth, .default), (.birthdateYear, .default),
            ] {
                engine.documentChanged(policy: TypingFieldPolicy.resolve(
                    isSecureTextEntry: type == .password, contentType: type, keyboardType: keyboard
                ))
                engine.noteUse("hello")
            }
            // A search box that says so only on its Return key.
            engine.documentChanged(policy: TypingFieldPolicy.resolve(
                isSecureTextEntry: false, contentType: nil, keyboardType: .default, returnKeyType: .search
            ))
            engine.noteUse("hello")
            engine.documentChanged(policy: .allowed)
            KeyboardPreferences.learnAsITypeEnabled = false
            engine.noteUse("hello")
            #expect(store.snapshot().uses == nil)

            KeyboardPreferences.learnAsITypeEnabled = true
            for _ in 0..<12 { engine.noteUse("resident") }
            #expect(strip(engine, "re", after: "zzq ").contains("resident"))
            // Off means the ranking goes back to everybody's.
            KeyboardPreferences.learnAsITypeEnabled = false
            #expect(!strip(engine, "re", after: "zzq ").contains("resident"))
        }
    }

    @Test func aWordTheKeyboardDidNotTypeOrMayNotOfferIsNotCounted() async {
        let store = LearnedWordStore(containerURL: nil)
        await withEngine(store: store) { engine in
            // Dictated or already there: a space after it is not typing it.
            engine.resetComposition(document: DocumentSnapshot(before: ""))
            engine.reconcile(document: DocumentSnapshot(before: "hello"))
            #expect(engine.composer.origin == .recovered)
            engine.wordCommitted("hello")
            #expect(store.snapshot().uses(of: "hello") == 0)

            engine.resetComposition(document: DocumentSnapshot(before: ""))
            engine.insert("hello", document: DocumentSnapshot(before: "hello"))
            _ = engine.block("hello")
            engine.wordCommitted("hello")
            #expect(store.snapshot().uses(of: "hello") == 0)
        }
    }

    /// A correction the user takes back was not a word they used.
    @Test func anUndoneCorrectionIsNotCounted() async {
        let store = LearnedWordStore(containerURL: nil)
        await withEngine(store: store) { engine in
            engine.wordCommitted("the")
            engine.insert(" ", document: DocumentSnapshot(before: "the "))
            engine.noteCorrection(typed: "teh", replacement: "the", boundary: " ")
            #expect(store.snapshot().uses(of: "the") == 1)
            _ = engine.takeRevert(documentBefore: "the ")
            #expect(store.snapshot().uses(of: "the") == 0)

            // Nor does undoing one that was never counted take another away.
            engine.noteUse("the")
            engine.documentChanged(policy: TypingFieldPolicy.resolve(
                isSecureTextEntry: false, contentType: .givenName, keyboardType: .default
            ))
            engine.wordCommitted("the")
            engine.insert(" ", document: DocumentSnapshot(before: "the "))
            engine.noteCorrection(typed: "teh", replacement: "the", boundary: " ")
            _ = engine.takeRevert(documentBefore: "the ")
            #expect(store.snapshot().uses(of: "the") == 1)
        }
    }

    @Test func theCountsAreBoundedAndFade() {
        var words = LearnedWords()
        for index in 0..<(LearnedWords.usesCapacity + 500) { words.noteUse("word\(index)") }
        #expect((words.uses?.count ?? 0) <= LearnedWords.usesCapacity + 100)

        var habits = LearnedWords()
        habits.noteUse("once")
        for _ in 0..<LearnedWords.usesBeforeHalving { habits.noteUse("often") }
        #expect(habits.uses(of: "often") <= LearnedWords.usesBeforeHalving / 2 + 1)
        #expect(habits.uses(of: "once") == 0)

        // A correction undone at that very word leaves what was there.
        var undone = LearnedWords()
        for _ in 0..<2 { undone.noteUse("the") }
        for _ in 0..<(LearnedWords.usesBeforeHalving - 2) { undone.noteUse("often") }
        undone.noteUse("the")
        undone.forgetUse("the")
        #expect(undone.uses(of: "the") == 1)
    }

    @Test func blockingAWordForgetsItsCountAndUndoBringsItBack() {
        var words = LearnedWords()
        words.noteUse("it's")
        words.block("it\u{2019}s")
        #expect(words.uses(of: "it's") == 0)
        for _ in 0..<4 { words.noteUse("hello") }
        let blocking = words.blocking("hello")
        words.block("hello")
        #expect(words.uses(of: "hello") == 0)
        words.undo(blocking)
        #expect(words.uses(of: "hello") == 4)
    }

    /// A reset that could not be saved says so, and the words are still there
    /// for the screen to show.
    @Test func aResetThatCannotBeSavedSaysSo() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let writable = [FileAttributeKey.posixPermissions: 0o755]
        defer {
            try? FileManager.default.setAttributes(writable, ofItemAtPath: folder.path)
            try? FileManager.default.removeItem(at: folder)
        }
        let store = LearnedWordStore(containerURL: folder)
        store.updateLater { $0.noteUse("hello") }
        #expect(store.flush(timeout: .seconds(5)))
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        #expect(!LearnedWordStore(containerURL: folder).removeAll())
        #expect(LearnedWordStore(containerURL: folder).snapshot().uses(of: "hello") == 1)
        try FileManager.default.setAttributes(writable, ofItemAtPath: folder.path)
        #expect(LearnedWordStore(containerURL: folder).removeAll())
        #expect(LearnedWordStore(containerURL: folder).snapshot().uses == nil)
    }

    /// Counting a word starts no write of its own. It reaches the file with
    /// the next one, or when the keyboard leaves the screen.
    @Test func countsReachTheFileWhenTheKeyboardLeaves() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = LearnedWordStore(containerURL: folder)
        store.updateLater { $0.noteUse("hello") }
        #expect(store.snapshot().uses(of: "hello") == 1)
        #expect(LearnedWordStore(containerURL: folder).snapshot().uses(of: "hello") == 0)
        #expect(store.flush(timeout: .seconds(5)))
        #expect(LearnedWordStore(containerURL: folder).snapshot().uses(of: "hello") == 1)

        store.updateLater { $0.noteUse("hello") }
        store.update { $0.learn("vocaphone") }
        #expect(store.flush(timeout: .seconds(5)))
        #expect(LearnedWordStore(containerURL: folder).snapshot().uses(of: "hello") == 2)

        // And a reset in Settings starts from the file and leaves none.
        LearnedWordStore(containerURL: folder).removeAll()
        #expect(LearnedWordStore(containerURL: folder).snapshot().uses == nil)
    }

    /// A long session writes now and then, with or without a file to write to,
    /// so what is waiting stays few however much is typed.
    @Test func waitingCountsDoNotPileUp() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let limit = LearnedWordStore.changesBeforeWriting
        for container in [folder, nil] {
            let store = LearnedWordStore(containerURL: container)
            for _ in 1..<limit { store.updateLater { $0.noteUse("hello") } }
            #expect(store.unwrittenCount == limit - 1)
            store.updateLater { $0.noteUse("hello") }
            for _ in 0..<500 where store.unwrittenCount > 0 { try await Task.sleep(for: .milliseconds(10)) }
            #expect(store.unwrittenCount == 0)
            #expect(store.snapshot().uses(of: "hello") == limit)
        }
        let saved = { LearnedWordStore(containerURL: folder).snapshot().uses(of: "hello") }
        for _ in 0..<500 where saved() < limit { try await Task.sleep(for: .milliseconds(10)) }
        #expect(saved() == limit)
    }

    /// The keyboard is still holding the old counts when the user comes back
    /// from resetting them, and a word typed before it rereads the file must
    /// not write them all back.
    @Test func typingAfterAResetDoesNotUndoIt() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = LearnedWordStore(containerURL: folder)
        store.updateLater { $0.noteUse("hello") }
        store.update { $0.learn("vocaphone") }
        #expect(store.flush(timeout: .seconds(5)))
        #expect(LearnedWordStore(containerURL: folder).removeAll())

        store.updateLater { $0.noteUse("later") }
        await withCheckedContinuation { done in store.reload { _, _ in done.resume() } }
        #expect(store.flush(timeout: .seconds(5)))
        let saved = LearnedWordStore(containerURL: folder).snapshot()
        #expect(saved.uses(of: "hello") == 0)
        #expect(saved.uses(of: "later") == 1)
        #expect(!saved.contains("vocaphone"))
    }

    /// A save that comes before the keyboard rereads the file, as after a
    /// hundred words, adds to what is there: a reset stays a reset and an
    /// import stays imported.
    @Test func aSaveAddsToWhatTheFileHas() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = { LearnedWordStore(containerURL: folder).snapshot() }
        let store = LearnedWordStore(containerURL: folder)
        store.updateLater { $0.noteUse("hello") }
        store.update { $0.learn("vocaphone") }
        #expect(store.flush(timeout: .seconds(5)))

        #expect(LearnedWordStore(containerURL: folder).removeAll())
        #expect(LearnedWordStore(containerURL: folder).restore {
            $0.learn("imported")
            $0.block("unwanted")
        })
        for _ in 0..<LearnedWordStore.changesBeforeWriting { store.updateLater { $0.noteUse("later") } }
        for _ in 0..<500 where file().uses(of: "later") == 0 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(file().uses(of: "later") == LearnedWordStore.changesBeforeWriting)
        #expect(file().uses(of: "hello") == 0)
        #expect(!file().contains("vocaphone"))
        #expect(file().contains("imported"))

        // The same with a save at once, and the keyboard is still told about
        // the words it had not seen.
        store.update { $0.learn("another") }
        #expect(store.flush(timeout: .seconds(5)))
        #expect(file().contains("imported") && file().contains("another") && !file().contains("vocaphone"))
        let isToldOfThem = await withCheckedContinuation { done in
            store.reload { words, changed in done.resume(returning: changed && words.isBlocked("unwanted")) }
        }
        #expect(isToldOfThem)
    }

    /// A word the user blocked, or let back in, stays so when the save fails.
    /// What was learned does not come back with it after a reset.
    @Test func aBlockOutlivesASaveThatFailed() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let modes = { (mode: Int) in
            try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: folder.path)
        }
        defer {
            try? modes(0o755)
            try? FileManager.default.removeItem(at: folder)
        }
        let file = { LearnedWordStore(containerURL: folder).snapshot() }
        let store = LearnedWordStore(containerURL: folder)
        try await withEngine(store: store, list: Self.plain) { engine in
            store.update { $0.learn("vocaphone") }
            let learnedWord = try #require(engine.block("vocaphone"))
            #expect(store.flush(timeout: .seconds(5)))
            #expect(file().isBlocked("vocaphone"))

            try modes(0o555)
            engine.block("later")
            engine.undoBlock(learnedWord)
            store.updateLater { $0.noteUse("hello") }
            #expect(store.flush(timeout: .seconds(5)))
            #expect(!file().isBlocked("later"))
            try modes(0o755)
            #expect(LearnedWordStore(containerURL: folder).removeAll())

            // The keyboard comes back and reads the file.
            let words = await withCheckedContinuation { done in
                store.reload { words, _ in done.resume(returning: words) }
            }
            #expect(words.isBlocked("later") && !words.isBlocked("vocaphone"))
            // Written by the next save, and then no longer waiting.
            #expect(store.flush(timeout: .seconds(5)))
            #expect(store.unwrittenCount == 0)
            #expect(file().isBlocked("later") && !file().isBlocked("vocaphone"))
            #expect(!file().contains("vocaphone") && file().uses(of: "hello") == 0)
        }
    }

    /// Only the last of what the user said about a word is made again, and
    /// none of it once they unblocked every word in Settings.
    @Test func onlyTheLastWordOnABlockIsKept() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let modes = { (mode: Int) in
            try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: folder.path)
        }
        defer {
            try? modes(0o755)
            try? FileManager.default.removeItem(at: folder)
        }
        let file = { LearnedWordStore(containerURL: folder).snapshot() }
        let store = LearnedWordStore(containerURL: folder)
        await withEngine(store: store, list: Self.plain) { engine in
            store.update { words in
                words.learn("vocaphone")
                words.noteUse("vocaphone")
            }
            #expect(store.flush(timeout: .seconds(5)))
        }
        try await withEngine(store: store, list: Self.plain) { engine in
            try modes(0o555)
            let saved = { #expect(store.flush(timeout: .seconds(5))) }
            // Blocked and undone, each in a save that failed.
            let blocking = try #require(engine.block("vocaphone"))
            saved()
            engine.undoBlock(blocking)
            saved()
            // Blocked, then added.
            engine.block("later")
            saved()
            engine.learn("later")
            saved()
            engine.block("gone")
            saved()
            try modes(0o755)
            LearnedWordStore(containerURL: folder).removeAllBlocked()
            engine.block("newer")
            saved()
            #expect(file().blockedWords == ["newer"])
            #expect(file().contains("vocaphone") && file().uses(of: "vocaphone") == 1)
        }
    }

    /// Made again on a list that changed since: a word added after the block
    /// stays, and nothing is pushed out of a list with room again.
    @Test func aRepeatedBlockYieldsToWhatCameAfter() {
        let start = Date(timeIntervalSince1970: 1_000)
        let blocked = start.addingTimeInterval(1_000)
        var words = LearnedWords()
        words.learn("added", now: blocked.addingTimeInterval(1))
        words.learn("known", now: start)
        words.repeatBlocking(from: [:], to: ["added": blocked, "known": blocked])
        #expect(words.contains("added") && !words.isBlocked("added"))
        #expect(!words.contains("known") && words.isBlocked("known"))

        var full = LearnedWords()
        for i in 0..<LearnedWords.blockedCapacity {
            full.block("word\(i)", now: start.addingTimeInterval(Double(i)))
        }
        let old = full.blocked ?? [:]
        var tried = full
        tried.block("extra", now: blocked)
        full.learn("word7", now: blocked)
        full.repeatBlocking(from: old, to: tried.blocked ?? [:])
        #expect(full.isBlocked("word0") && full.isBlocked("extra") && !full.isBlocked("word7"))
    }

    /// Undone while the file could be neither read nor written.
    @Test func anUndoOutlivesAFileThatCannotBeRead() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let modes = { (mode: Int) in
            try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: folder.path)
        }
        defer {
            try? modes(0o755)
            try? FileManager.default.removeItem(at: folder)
        }
        let store = LearnedWordStore(containerURL: folder)
        let blocking = store.snapshot().blocking("later")
        store.update { $0.block("later") }
        #expect(store.flush(timeout: .seconds(5)))
        try modes(0o000)
        store.update { $0.undo(blocking) }
        #expect(store.flush(timeout: .seconds(5)))
        try modes(0o755)
        #expect(LearnedWordStore(containerURL: folder).snapshot().isBlocked("later"))
        #expect(store.flush(timeout: .seconds(5)))
        #expect(!LearnedWordStore(containerURL: folder).snapshot().isBlocked("later"))
    }

    /// Counted before the file said the word is blocked.
    @Test func aBlockedWordIsNotCountedBeforeTheFileIsRead() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let settings = LearnedWordStore(containerURL: folder)
        settings.update { $0.block("it\u{2019}s") }
        #expect(settings.flush(timeout: .seconds(5)))
        let store = LearnedWordStore(containerURL: folder, readsNow: false)
        store.updateLater { $0.noteUse("it's") }
        #expect(store.flush(timeout: .seconds(5)))
        #expect(LearnedWordStore(containerURL: folder).snapshot().uses(of: "it's") == 0)
    }
}
}
