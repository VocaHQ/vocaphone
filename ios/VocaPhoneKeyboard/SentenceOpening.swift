import Foundation

/// The words to offer where there is no word before to go by: at the start of
/// a message or a sentence, and after a comma. The strip used to be empty
/// there.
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
        if SentenceBoundary.endsSentence(String(text) + (isSpaced ? " " : "")) {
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
