import Foundation

/// The words to offer where there is no word before to go by: at the start of
/// a message or a sentence, and after a comma. The strip used to be empty
/// there. A next-word table with a line for the start of a sentence is asked
/// first (``PrecedingWord/sentenceStart``).
enum SentenceOpening: Equatable {
    /// Nothing yet, or a sentence has just ended.
    case sentence
    /// After a comma, a colon or a semicolon.
    case clause

    /// `capitalized` is whether the keyboard would start a sentence with a
    /// capital here.
    func words(capitalized: Bool = true) -> [String] {
        switch self {
        case .sentence: capitalized ? ["I", "The", "We"] : ["I", "the", "we"]
        case .clause: ["I", "and", "but"]
        }
    }

    private static let closing: Set<Character> = ["\"", "'", "\u{201D}", "\u{2019}", "\u{BB}", ")", "]"]

    private static let openingMarks: Set<Character> = ["\"", "'", "\u{201C}", "\u{2018}", "\u{AB}", "(", "["]

    /// `nil` when the next word does not open anything: in a sentence, or
    /// straight after a mark with no space yet.
    init?(after before: String) {
        // Any run of spaces reads as one: a second space, or a new line's
        // indent, changes nothing about what comes next.
        var text = Substring(before)
        while let last = text.last, last.isWhitespace, !last.isNewline { text.removeLast() }
        if text.isEmpty || text.last?.isNewline == true {
            self = .sentence
            return
        }
        let isSpaced = text.endIndex < before.endIndex
        // The mark may be inside a quote or brackets: She said "Thanks!"
        var ended = text
        while let last = ended.last, Self.closing.contains(last) { ended.removeLast() }
        if ended.endIndex == text.endIndex || !isSpaced || ![".", "!", "?"].contains(ended.last) { ended = text }
        // Without the quote that opened it, "e.g." is still an abbreviation.
        let plain = ended.endIndex == text.endIndex ? String(ended) : ended.filter { !Self.openingMarks.contains($0) }
        if SentenceBoundary.endsSentence(plain + (isSpaced ? " " : "")) {
            self = .sentence
            return
        }
        guard before.last?.isWhitespace == true,
              let mark = before.last(where: { !$0.isWhitespace }),
              [",", ";", ":"].contains(mark)
        else { return nil }
        self = .clause
    }
}

extension PrecedingWord {
    /// How the next-word table writes the start of a sentence.
    static let sentenceStart = "<s>"

    /// What the next-word table is asked about: the last word and the one
    /// before it, oldest first, with ``sentenceStart`` where the sentence
    /// begins. Empty after a comma, or in a document nothing is known about.
    static func context(in documentBefore: String?) -> [String] {
        guard let documentBefore else { return [] }
        guard let last = lastWord(in: documentBefore) else {
            return SentenceOpening(after: documentBefore) == .sentence ? [sentenceStart] : []
        }
        let start = documentBefore.reversed()
            .drop { $0.isWhitespace && !$0.isNewline }
            .drop(while: WordComposer.isWordCharacter)
        let lead = String(start.reversed())
        if let earlier = lastWord(in: lead) { return [earlier, last] }
        return SentenceOpening(after: lead) == .sentence ? [sentenceStart, last] : [last]
    }
}
