import Foundation
import Testing

/// `assets/dictation/capitals.json`, which DictationCapitalsFixtureTest.kt reads
/// too, so both apps capitalize finished dictation the same way. Every file in
/// `assets/dictation/` is read from the repository like this one, not bundled.
struct DictationCapitalsFixtureTests {
    static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("assets/dictation")

    nonisolated(unsafe) static let document: [String: Any] = try! JSONSerialization.jsonObject(
        with: Data(contentsOf: root.appendingPathComponent("capitals.json"))
    ) as! [String: Any]

    static func cases(_ name: String) -> [[String: Any]] { document[name] as? [[String: Any]] ?? [] }

    @Test func nonTerminalWords() {
        #expect(!Self.cases("nonTerminal").isEmpty)
        for c in Self.cases("nonTerminal") {
            let word = c["word"] as! String
            #expect(
                SentenceAbbreviations.isNonTerminal(Substring(word)) == (c["expected"] as! Bool),
                "\(word)"
            )
        }
    }

    @Test func pronoun() {
        #expect(!Self.cases("pronoun").isEmpty)
        for c in Self.cases("pronoun") {
            #expect(
                PronounCasing.capitalizingPronoun(c["text"] as! String) == c["expected"] as! String,
                "\(c["text"] as! String)"
            )
        }
    }

    @Test func finished() {
        #expect(!Self.cases("finished").isEmpty)
        for c in Self.cases("finished") {
            let name = c["name"] as! String
            let expected = c["expected"] as! [String: String]
            for (styleName, output) in expected.sorted(by: { $0.key < $1.key }) {
                let style = WritingStyle(rawValue: styleName)!
                let finished = DictatedTranscript.finished(
                    c["raw"] as? String,
                    style: style,
                    language: c["language"] as? String ?? "en",
                    styledUpstream: c["styledUpstream"] as? Bool ?? false,
                    repairSpeech: c["repairSpeech"] as? Bool ?? false,
                    numbersAsDigits: false,
                    spokenEmoji: false,
                    snippets: [],
                    vocabulary: [],
                    replacements: [],
                    isDictionaryWord: { _ in false }
                )
                #expect(finished == output, "\(name) · \(styleName)")
            }
        }
    }
}
