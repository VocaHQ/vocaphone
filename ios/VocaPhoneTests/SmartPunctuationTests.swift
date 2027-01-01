import Testing
import UIKit

struct SmartPunctuationTests {
    private let all = SmartPunctuation.Traits.all

    @Test func quotesOpenAndCloseFromWhatPrecedesThem() {
        #expect(
            SmartPunctuation.substitution(for: "\"", before: "he said ", traits: all)?.insertion
                == SmartPunctuation.leftDoubleQuote
        )
        #expect(
            SmartPunctuation.substitution(for: "\"", before: "he said “yes", traits: all)?.insertion
                == SmartPunctuation.rightDoubleQuote
        )
        #expect(
            SmartPunctuation.substitution(for: "'", before: "", traits: all)?.insertion
                == SmartPunctuation.leftSingleQuote
        )
    }

    /// The apostrophe in "don't" is a closing quote, and getting it right is the
    /// whole reason curly quotes exist.
    @Test func anApostropheInsideAWordCloses() {
        #expect(
            SmartPunctuation.substitution(for: "'", before: "don", traits: all)?.insertion
                == SmartPunctuation.rightSingleQuote
        )
    }

    @Test func dashesAndEllipsesCollapse() {
        let dash = SmartPunctuation.substitution(for: "-", before: "wait-", traits: all)
        #expect(dash == SmartPunctuation.Substitution(deletions: 1, insertion: "—"))

        let ellipsis = SmartPunctuation.substitution(for: ".", before: "well..", traits: all)
        #expect(ellipsis == SmartPunctuation.Substitution(deletions: 2, insertion: "…"))

        // A third dash is a deliberate rule, not a longer dash.
        #expect(SmartPunctuation.substitution(for: "-", before: "wait--", traits: all) == nil)
    }

    /// A field that turns smart quotes off did so deliberately — a code editor
    /// does it precisely so a keyboard does not curl them into something that
    /// will not compile.
    @Test func theFieldCanRefuseEachSubstitution() {
        let noQuotes = SmartPunctuation.Traits(allowsQuotes: false, allowsDashes: true)
        #expect(SmartPunctuation.substitution(for: "\"", before: "", traits: noQuotes) == nil)
        #expect(SmartPunctuation.substitution(for: "-", before: "a-", traits: noQuotes) != nil)

        #expect(SmartPunctuation.substitution(for: "\"", before: "", traits: .none) == nil)
        #expect(SmartPunctuation.substitution(for: "-", before: "a-", traits: .none) == nil)
    }

    /// Curling a quote inside a path or a URL turns working text into text that
    /// looks right and no longer works.
    @Test func codeAndPathsAreLeftExactlyAsTyped() {
        for context in ["src/main", "user@host", "snake_case", "https://x.com", "a<b"] {
            #expect(
                SmartPunctuation.substitution(for: "'", before: context, traits: all) == nil,
                "\(context) should not be curled"
            )
        }
        // …but ordinary prose containing a slash earlier is still prose.
        #expect(SmartPunctuation.substitution(for: "'", before: "and/or then it", traits: all) != nil)
    }

    @Test func ordinaryCharactersAreNeverSubstituted() {
        #expect(SmartPunctuation.substitution(for: "a", before: "", traits: all) == nil)
        #expect(SmartPunctuation.substitution(for: ",", before: "hello", traits: all) == nil)
    }
}

/// Sentence capitalization that knows an abbreviation from a full stop. Each of
/// these is a small annoyance that arrives several times a day.
struct SentenceBoundaryTests {
    @Test func aRealFullStopEndsASentence() {
        #expect(SentenceBoundary.endsSentence("That is done. "))
        #expect(SentenceBoundary.endsSentence("Really! "))
        #expect(SentenceBoundary.endsSentence("Who? "))
        #expect(SentenceBoundary.endsSentence(""))
        #expect(SentenceBoundary.endsSentence("A line\n"))
    }

    @Test func abbreviationsDoNotEndASentence() {
        for abbreviation in ["e.g. ", "Mr. ", "vs. ", "etc. ", "i.e. ", "Dr. "] {
            #expect(
                !SentenceBoundary.endsSentence("see \(abbreviation)"),
                "\(abbreviation) should not capitalize the next word"
            )
        }
    }

    @Test func aNumberedListItemDoesNotEndASentence() {
        #expect(!SentenceBoundary.endsSentence("3. "))
        #expect(!SentenceBoundary.endsSentence("first\n12. "))
        #expect(!SentenceBoundary.endsSentence("first\n  4. "))
    }

    /// A number that ends a sentence is not a list item: only the first
    /// token on its line is.
    @Test func aNumberMidLineEndsASentence() {
        #expect(SentenceBoundary.endsSentence("I'm 25. "))
        #expect(SentenceBoundary.endsSentence("It costs 40. "))
        #expect(SentenceBoundary.endsSentence("first\nWe won 3. "))
    }

    /// "no" is far likelier the word than the abbreviation.
    @Test func noIsAWordNotAnAbbreviation() {
        #expect(SentenceBoundary.endsSentence("I said no. "))
        #expect(SentenceBoundary.endsSentence("No. "))
    }

    @Test func midSentenceIsNotASentenceStart() {
        #expect(!SentenceBoundary.endsSentence("hello "))
        #expect(!SentenceBoundary.endsSentence("hello"))
    }
}

struct SymbolAlternativesTests {
    /// Without these, the only way to type "€" is to leave vocaphone.
    @Test func symbolsOfferTheAlternatesPeopleHuntFor() {
        #expect(KeyAlternatives.options(for: "$", shift: .off).contains("€"))
        #expect(KeyAlternatives.options(for: "-", shift: .off).contains("—"))
        #expect(KeyAlternatives.options(for: "?", shift: .off).contains("¿"))
        // The base always leads, so lifting without moving types the key itself.
        #expect(KeyAlternatives.options(for: "$", shift: .off).first == "$")
    }

    /// Symbols have no case, so Shift must not turn "€" into anything else.
    @Test func shiftDoesNotChangeSymbols() {
        #expect(
            KeyAlternatives.options(for: "$", shift: .locked)
                == KeyAlternatives.options(for: "$", shift: .off)
        )
    }

    @Test func domainsAppearOnlyInFieldsThatWantThem() {
        #expect(KeyAlternatives.options(for: ".", shift: .off, keyboardType: .URL).contains(".com"))
        #expect(
            KeyAlternatives.options(for: ".", shift: .off, keyboardType: .emailAddress)
                .contains(".org")
        )
        let plain = KeyAlternatives.options(for: ".", shift: .off, keyboardType: .default)
        #expect(!plain.contains(".com"))
        // In ordinary prose a full stop still offers the ellipsis.
        #expect(plain.contains("…"))
    }
}

/// The shift key's third answer.
///
/// `UITextDocumentProxy` returns `nil` for its context whenever the host has not
/// answered. Reading that as an empty document meant "start of a sentence", so
/// Shift came on — on whichever keystroke the host happened to skip, which is
/// how a capital letter turned up in the middle of a word.
struct AutomaticShiftTests {
    /// The bug, stated directly: mid-sentence, an unanswered read must change
    /// nothing.
    @Test func anUnansweredContextLeavesTheShiftKeyAlone() {
        #expect(
            AutomaticShift.state(
                documentBefore: nil,
                autocapitalization: .sentences,
                current: .off
            ) == nil
        )
        #expect(
            AutomaticShift.state(
                documentBefore: nil,
                autocapitalization: .words,
                current: .off
            ) == nil
        )
    }

    /// A genuinely empty document really is the start of a sentence, and that
    /// behaviour has to survive the fix.
    @Test func anEmptyDocumentStillStartsASentence() {
        #expect(
            AutomaticShift.state(
                documentBefore: "",
                autocapitalization: .sentences,
                current: .off
            ) == .on
        )
    }

    /// The reported case: typing on through a sentence stays lowercase.
    @Test func typingThroughASentenceStaysLowercase() {
        for before in ["how ", "how are ", "I am the ", "hello wor"] {
            #expect(
                AutomaticShift.state(
                    documentBefore: before,
                    autocapitalization: .sentences,
                    current: .off
                ) == .off,
                "\(before) should not capitalise the next letter"
            )
        }
    }

    @Test func aSentenceEndStillCapitalises() {
        #expect(
            AutomaticShift.state(
                documentBefore: "Done. ",
                autocapitalization: .sentences,
                current: .off
            ) == .on
        )
        // Abbreviations are not sentence ends, which `SentenceBoundary` owns.
        #expect(
            AutomaticShift.state(
                documentBefore: "Mr. ",
                autocapitalization: .sentences,
                current: .off
            ) == .off
        )
    }

    /// A word-capitalising field still capitalises every word, and a field that
    /// asked for none still gets none.
    @Test func theFieldsOwnRequestIsHonoured() {
        #expect(
            AutomaticShift.state(
                documentBefore: "John ",
                autocapitalization: .words,
                current: .off
            ) == .on
        )
        #expect(
            AutomaticShift.state(
                documentBefore: "",
                autocapitalization: .none,
                current: .on
            ) == .off
        )
        #expect(
            AutomaticShift.state(
                documentBefore: "anything",
                autocapitalization: .allCharacters,
                current: .off
            ) == .locked
        )
    }

    /// The switch in Settings. Off means Shift never arms itself, wherever the
    /// cursor is, while a field that demands capitals is still obeyed.
    @Test func theSwitchTurnsSentenceCapitalsOff() {
        let off = AutomaticShift.Context(isEnabled: false)
        for before in ["", "Done. ", "line\n"] {
            #expect(
                AutomaticShift.state(
                    documentBefore: before,
                    autocapitalization: .sentences,
                    current: .on,
                    context: off
                ) == .off
            )
        }
        #expect(
            AutomaticShift.state(
                documentBefore: "John ",
                autocapitalization: .words,
                current: .on,
                context: off
            ) == .off
        )
        #expect(
            AutomaticShift.state(
                documentBefore: "",
                autocapitalization: .allCharacters,
                current: .off,
                context: off
            ) == .locked
        )
    }

    /// The keyboard opening over a draft. The host has not said where the
    /// cursor is, the field has text in it, and Shift used to stay on from
    /// wherever it was last: a capital in the middle of a sentence.
    @Test func arrivingInAFieldWithTextAndNoAnswerDoesNotCapitalise() {
        #expect(
            AutomaticShift.state(
                documentBefore: nil,
                autocapitalization: .sentences,
                current: .on,
                context: .init(isArrival: true, documentHasText: true)
            ) == .off
        )
    }

    /// An empty field hands back `nil` too, and that one is a sentence start.
    @Test func arrivingInAnEmptyFieldCapitalises() {
        #expect(
            AutomaticShift.state(
                documentBefore: nil,
                autocapitalization: .sentences,
                current: .off,
                context: .init(isArrival: true, documentHasText: false)
            ) == .on
        )
        // Text after the cursor and none before: the top of the document.
        #expect(
            AutomaticShift.state(
                documentBefore: nil,
                autocapitalization: .sentences,
                current: .off,
                context: .init(isArrival: true, documentHasText: true, documentAfter: "world")
            ) == .on
        )
        // Mid-typing, "no text" from a proxy that has stopped answering is not
        // believed. That inference is what capitalised "how Are you".
        #expect(
            AutomaticShift.state(
                documentBefore: nil,
                autocapitalization: .sentences,
                current: .off,
                context: .init(documentHasText: false)
            ) == nil
        )
    }

    /// A lock set for an all-capitals field ends with that field. A lock the
    /// user set does not.
    @Test func aLockTheFieldAskedForDoesNotFollowTheUser() {
        #expect(
            AutomaticShift.state(
                documentBefore: "hello ",
                autocapitalization: .sentences,
                current: .locked,
                context: .init(lockIsAutomatic: true)
            ) == .off
        )
        #expect(
            AutomaticShift.state(
                documentBefore: nil,
                autocapitalization: .sentences,
                current: .locked,
                context: .init(lockIsAutomatic: true)
            ) == .off
        )
        #expect(
            AutomaticShift.state(
                documentBefore: "hello ",
                autocapitalization: .sentences,
                current: .locked,
                context: .init(isEnabled: false)
            ) == nil
        )
    }

    /// A caps lock the user engaged outranks every automatic decision, and an
    /// unanswered read must not quietly cancel it either.
    @Test func anEngagedCapsLockIsNeverOverridden() {
        #expect(
            AutomaticShift.state(
                documentBefore: "hello ",
                autocapitalization: .sentences,
                current: .locked
            ) == nil
        )
        #expect(
            AutomaticShift.state(
                documentBefore: nil,
                autocapitalization: .sentences,
                current: .locked
            ) == nil
        )
    }
}

/// The space after a tapped suggestion or a swiped word belongs to the
/// keyboard, which takes it back when punctuation follows.
struct AutomaticSpaceTests {
    /// Whether `typed` takes back the space left after "hello", with the
    /// document unchanged since unless `now` says otherwise.
    private static func replaced(
        _ typed: String,
        before: String = "say hello ",
        now: DocumentSnapshot? = nil,
        layoutID: String = "en",
        selected: Bool = false
    ) -> Bool {
        let document = DocumentSnapshot(before: before, after: "")
        return AutomaticSpace(
            after: "hello", previous: DocumentSnapshot(before: String(before.dropLast(6))), document: document
        )?.isReplaced(
            by: typed, in: now ?? document, layoutID: layoutID, hasSelection: selected
        ) == true
    }

    @Test(arguments: [".", ",", "!", "?", ";", ":", ")", "]", "}", "\u{2026}"])
    func closingPunctuationReplacesIt(mark: String) {
        #expect(Self.replaced(mark))
        // The deletion would take the selection and leave the space.
        #expect(!Self.replaced(mark, selected: true))
    }

    @Test(arguments: ["a", "(", "-", "@", "/", "&", "5", "'", ".com"])
    func anythingElseKeepsIt(text: String) {
        #expect(!Self.replaced(text))
    }

    /// Any move or edit since, and the space there may be the user's own,
    /// even after the very same word.
    @Test func aSpaceIsOnlyTakenWhereItWasPut() {
        for before in ["say hello", "say help ", "", "say hello  ", "hello ", "please say hello "] {
            #expect(!Self.replaced(".", now: DocumentSnapshot(before: before, after: "")))
        }
        #expect(!Self.replaced(".", now: DocumentSnapshot(before: "say hello ", after: "there")))
        #expect(!Self.replaced(".", now: .unknown))
        // An empty rest of the field is read both ways.
        #expect(Self.replaced(".", now: DocumentSnapshot(before: "say hello ", after: nil)))
    }

    /// An app may turn the word away, or show only the end of a long one. The
    /// space on screen may then be the user's own.
    @Test(arguments: [
        ("hello", "say ", "say hello"),
        ("hello", "say ", "say help "),
        ("hello", "say ", nil),
        ("sushi", "hi ", "hi "),
        ("hi", "hi ", "hi "),
        ("Best regards,\nJohn", "", "John "),
        ("don", "lon", "london"),
    ] as [(String, String, String?)])
    func aSpaceTheFieldDoesNotShowIsNotRemembered(inserted: String, previous: String, now: String?) {
        #expect(AutomaticSpace(
            after: inserted,
            previous: DocumentSnapshot(before: previous),
            document: DocumentSnapshot(before: now)
        ) == nil)
    }

    @Test(arguments: [
        ("London", "lon", "london ", "", true),
        ("the", "teh", "tehthe ", "", true),
        // In front of a word the space is what keeps the two apart.
        ("hello", "say ", "say hello ", "there", false),
        ("hello", "say ", "say hello ", " there", true),
    ])
    func aSpaceIsRememberedForThePickedWord(
        inserted: String, previous: String, before: String, after: String, remembered: Bool
    ) {
        #expect((AutomaticSpace(
            after: inserted,
            previous: DocumentSnapshot(before: previous, after: after),
            document: DocumentSnapshot(before: before, after: after)
        ) != nil) == remembered)
    }

    /// Which way round a quotation is written differs by language. Only a
    /// line that is plainly closing one takes the space back.
    @Test(arguments: [
        ("\u{BB}", "\u{AB}hello ", true),
        ("\u{BB}", "\u{AB}outer \u{AB}inner\u{BB} hello ", true),
        ("\u{BB}", "say hello ", false),
        ("\u{BB}", "\u{AB}a\u{BB} hello ", false),
        ("\u{BB}", "\u{AB}a\nhello ", false),
        ("\u{BB}", "\u{BB}A\u{AB} hello ", false),
        ("\u{BB}", "\u{BB}A\u{AB} \u{AB}B\u{BB} hello ", false),
        ("\u{BB}", "\u{AB}A\u{BB} \u{BB}B\u{AB} hello ", false),
        ("\u{201D}", "\u{201C}hello ", true),
        ("\u{201D}", "say hello ", false),
        ("\u{201D}", "\u{201D}A\u{201D} hello ", false),
        ("\u{201D}", "\u{201E}hello ", false),
        ("\u{2019}", "\u{201A}A\u{2018} hello ", false),
        ("'", "\u{201A}A\u{2018} hello ", false),
        // Only the line being typed counts.
        ("\u{2019}", "\u{201A}A\u{2018}\n\u{2018}hello ", true),
        ("\u{201D}", "\u{201E}A\u{201C}\n\u{201C}hello ", true),
        ("\u{BB}", "\u{BB}A\u{AB}\n\u{AB}hello ", true),
        ("\u{201D}", "\u{201C}A\nhello ", false),
    ])
    func aQuotationIsClosedOnlyWhenItsDirectionIsClear(mark: String, before: String, takes: Bool) {
        #expect(Self.replaced(mark, before: before) == takes)
    }

    @Test(arguments: ["'", "\u{2019}"])
    func aSingleQuoteReplacesItOnlyWhenOneIsOpen(mark: String) {
        #expect(Self.replaced(mark, before: "\u{2018}hello "))
        // An apostrophe on the way does not close it.
        #expect(Self.replaced(mark, before: "\u{2018}don\u{2019}t say hello "))
        #expect(!Self.replaced(mark, before: "\u{2018}a\u{2019} hello "))
        #expect(!Self.replaced(mark, before: "\u{2018}a\nhello "))
        #expect(!Self.replaced(mark))
    }

    @Test func aQuoteReplacesItOnlyWhenOneIsOpen() {
        #expect(Self.replaced("\"", before: "say \u{201C}hello "))
        #expect(Self.replaced("\"", before: "say \"hello "))
        #expect(!Self.replaced("\""))
        #expect(!Self.replaced("\"", before: "\"a\" hello "))
        #expect(!Self.replaced("\"", before: "say \"\nhello "))
    }

    /// French sets a space before these on purpose.
    @Test func frenchKeepsItBeforeItsHighPunctuation() {
        for mark in [";", ":", "!", "?", "\u{BB}"] {
            #expect(!Self.replaced(mark, before: "\u{AB}hello ", layoutID: "fr"))
        }
        #expect(Self.replaced(".", layoutID: "fr"))
        #expect(Self.replaced(",", layoutID: "fr"))
    }

    @Test(arguments: ["I", "say hello", "in 5", "hello,", "Done.", "ok?", "(yes)", "\"hi\"", "\u{201C}hi\u{201D}", "\u{1F602}",
                      "\u{201C}hi\nthere\u{201D}", "\u{201C}hi\nthere!\u{201D}", "\u{201E}hi\u{201D}", "\u{AB}hi\nthere\u{BB}",
                      "\u{201A}A\u{2018}\n\u{2018}hello\u{2019}", "\u{AB}yes\u{BB}", "\u{AB} oui \u{BB}", "\u{2018}hi\u{2019}"])
    func aSwipeAfterAWordNeedsASpace(before: String) {
        #expect(AutomaticSpace.isNeededBeforeSwipe(in: DocumentSnapshot(before: before)))
        #expect(AutomaticSpace.isNeededBeforeSwipe(in: DocumentSnapshot(before: before, after: " there")))
        // Inside a word, or right in front of one.
        #expect(!AutomaticSpace.isNeededBeforeSwipe(in: DocumentSnapshot(before: before, after: "lo")))
    }

    @Test(arguments: ["", "hello ", "line\n", "(", "\u{201C}", "say \"", "well-", "and/", "@", "#", "snake_", "example.com/a.",
                      "l\u{2019}", "say \u{BB}", "say \u{201D}", "(\u{201D}", "\u{2013}\u{BB}", "\u{2013}\u{201D}", "\u{BB}A\u{AB} \u{BB}"])
    func aSwipeAfterAnythingElseDoesNot(before: String) {
        #expect(!AutomaticSpace.isNeededBeforeSwipe(in: DocumentSnapshot(before: before)))
    }

    @Test func anUnansweredReadAddsNoSpace() {
        #expect(!AutomaticSpace.isNeededBeforeSwipe(in: .unknown))
    }
}

/// Which keys end a word, and so may correct it.
struct WordBoundaryTests {
    private static func ends(_ typed: String, _ composition: String, _ before: String) -> Bool {
        WordBoundary.endsWord(typed, composition: composition, before: before)
    }

    @Test(arguments: [".", ",", "!", "?", ";", ":"])
    func sentencePunctuationAlwaysDoes(mark: String) {
        #expect(Self.ends(mark, "teh", "teh"))
        #expect(Self.ends(mark, "", ""))
    }

    @Test(arguments: [
        (")", "see (teh"), (")", "(see teh"), (")", "it (see f(x) and teh"),
        ("\"", "say \u{201C}teh"), ("\"", "say \"teh"), ("\u{201D}", "say \u{201C}teh"),
        ("/", "this teh"), ("/", "(teh"),
    ])
    func aClosingMarkDoesAroundAWordInProse(mark: String, before: String) {
        #expect(Self.ends(mark, "teh", before))
    }

    /// Lists, abbreviations, calls, paths and links are spelt on purpose.
    @Test func itLeavesCodeAndAbbreviationsAlone() {
        #expect(!Self.ends(")", "i", "(i"))
        #expect(!Self.ends("/", "w", "w"))
    }

    /// The last one is prose, and the price of leaving the others alone.
    @Test(arguments: [
        (")", "f(teh"), (")", "f(x, teh"), (")", "f(g(x), teh"), (")", "f(\"(x teh"),
        (")", "let args = [(teh"), (")", "let args = [(x, teh"), (")", "((teh"),
        (")", "no bracket teh"), (")", "(on another line\nteh"), (")", "src/teh"), (")", "(self.teh"),
        ("\"", "[\"teh"), ("\"", "f(\"teh"), ("\"", "a.teh"),
        ("/", "src/teh"), ("/", "example.teh"), ("/", "well-teh"), ("/", "[teh"),
        (")", "\u{201C}(teh"),
    ])
    func itLeavesAnythingThatMayBeCodeAlone(mark: String, before: String) {
        #expect(!Self.ends(mark, "teh", before))
    }

    @Test(arguments: ["a", "(", "'", "\u{2019}", "-", "@", "..", ""])
    func nothingElseDoes(text: String) {
        #expect(!Self.ends(text, "teh", "teh"))
    }

    /// The first quote of a pair, or one with no word before it.
    @Test func aMarkWithNoWordBeforeItDoesNot() {
        #expect(!Self.ends("\"", "", "say "))
        #expect(!Self.ends(")", "", "() "))
        #expect(!Self.ends(")", "teh", ""))
    }
}
