import Foundation

/// The words to offer where there is no word before to go by: at the start of
/// a message or a sentence, and after a comma. The strip used to be empty
/// there.
enum SentenceOpening: Equatable {
    /// Nothing yet, or a sentence has just ended.
    case sentence
    /// After a comma, a colon or a semicolon.
    case clause

    func words(capitalized: Bool = true) -> [String] {
        switch self {
        case .sentence: capitalized ? ["I", "The", "We"] : ["I", "the", "we"]
        case .clause: ["I", "and", "but"]
        }
    }

    /// `nil` when the next word does not open anything: in a sentence, or
    /// straight after a mark with no space yet.
    init?(after before: String) {
        if SentenceBoundary.endsSentence(before) {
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
