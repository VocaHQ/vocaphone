import Testing

/// `assets/dictation/spoken_punctuation.json`, which Android's
/// `SpokenPunctuationTest` reads too.
struct SpokenPunctuationTests {
    @Test func stage() {
        let cases = FinishingFixtures.cases("spoken_punctuation.json", "apply")
        #expect(cases.count > 40)
        for c in cases {
            let text = c["text"] as! String
            #expect(SpokenPunctuation.apply(text) == c["expected"] as! String, "\(text)")
        }
    }

    @Test func funnel() {
        let cases = FinishingFixtures.cases("spoken_punctuation.json", "funnel")
        #expect(!cases.isEmpty)
        for c in cases {
            let text = c["text"] as! String
            let style = WritingStyle(rawValue: Self.style(c["style"] as! String))!
            let finished = DictatedTranscript.finished(
                text,
                style: style,
                language: c["language"] as? String ?? "en",
                repairSpeech: true,
                spokenPunctuation: true,
                numbersAsDigits: false,
                spokenEmoji: false,
                snippets: [],
                vocabulary: [],
                replacements: []
            )
            #expect(finished == c["expected"] as! String, "\(text) · \(style)")
        }
    }

    /// A dictated break at either end reaches the field; ordinary trimming
    /// of a transcript is unchanged without the setting.
    @Test func insertion() {
        let cases = FinishingFixtures.cases("spoken_punctuation.json", "insertion")
        #expect(!cases.isEmpty)
        for c in cases {
            let text = c["text"] as! String
            let finished = DictatedTranscript.finished(
                text, style: .formal, language: "en", repairSpeech: true, spokenPunctuation: true,
                numbersAsDigits: false, spokenEmoji: false, snippets: [], vocabulary: [], replacements: []
            )
            let inserted = TextInsertion.prepare(
                finished, before: c["before"] as? String, after: c["after"] as? String, keepsEdgeBreaks: true
            ).text
            #expect(inserted == c["expected"] as! String, "\(text)")
        }
        #expect(TextInsertion.prepare("Hello.\n", before: "", after: "").text == "Hello.")
        // In a one-line field a break-only dictation leaves nothing to write,
        // and the keyboard then writes nothing (no insertText("") over a selection).
        #expect(TextInsertion.prepare(
            "\n\n", before: "Dear ", after: "Sam", hasSelection: true, field: .singleLine, keepsEdgeBreaks: true
        ).text.isEmpty)
    }

    /// The insertion fit and a dictated break together: after a break the
    /// text starts a new line and before one it ends its line, so neither side
    /// is fitted to the sentence around the cursor; a one-line field trims them.
    @Test func insertionWithFit() {
        let cases = FinishingFixtures.cases("spoken_punctuation.json", "insertionFit")
        #expect(!cases.isEmpty)
        let style = InsertionFit.Style(capitalizes: true, english: true)
        for c in cases {
            let text = c["text"] as! String
            let finished = DictatedTranscript.finished(
                text, style: .formal, language: "en", repairSpeech: true, spokenPunctuation: true,
                numbersAsDigits: false, spokenEmoji: false, snippets: [], vocabulary: [], replacements: []
            )
            let inserted = TextInsertion.prepare(
                finished,
                before: c["before"] as? String,
                after: c["after"] as? String,
                field: InsertionFit.Field(rawValue: c["field"] as! String)!,
                fit: style,
                keepsEdgeBreaks: true
            ).text
            #expect(inserted == c["expected"] as! String, "\(text) · \(c["field"] as! String)")
        }
    }

    /// Off, the names stay words: the setting is what turns them into marks.
    @Test func offByDefault() {
        #expect(KeyboardDefaults.spokenPunctuation == false)
        let finished = DictatedTranscript.finished(
            "hi dana comma thanks", style: .formal, language: "en", repairSpeech: true,
            numbersAsDigits: false, spokenEmoji: false, snippets: [], vocabulary: [], replacements: []
        )
        #expect(finished == "Hi dana comma thanks.")
    }

    /// The fixtures name styles as Kotlin does; Swift's raw values differ for one.
    private static func style(_ name: String) -> String {
        name == "veryCasual" ? WritingStyle.veryCasual.rawValue : name
    }
}
