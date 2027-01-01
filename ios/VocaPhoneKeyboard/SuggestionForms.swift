import Foundation

/// How a word from the shipped data is written.
///
/// The word list and the next-word table are lowercase and mostly without
/// apostrophes. Offered as they are, "i", "dont" and "monday" went into the
/// message that way.
struct SuggestionForms: Sendable {
    /// Written forms by the word as the data has it, where the two differ.
    private var forms: [String: String]

    /// What is known without the spelling dictionary, which loads later.
    static let basic = SuggestionForms(names: [])

    /// `names` are words that are only ever names, with their capitals, and
    /// `table` the capitals the next-word table has, by the word without them.
    init(names: [String], table: [String: String] = [:]) {
        var forms = table
        forms.reserveCapacity(table.count + names.count + 128)
        for name in names { forms[name.lowercased()] = name }
        for word in Self.capitals { forms[word.lowercased()] = word }
        // "dont" is never a word on its own; "ill" and "id" are.
        for (word, contraction) in ShortWordCorrections.table { forms[word] = contraction }
        for contraction in ShortWordCorrections.table.values where contraction.first == "I" {
            forms[contraction.lowercased()] = contraction
        }
        forms["i'll"] = "I'll"
        forms["i'd"] = "I'd"
        self.forms = forms
    }

    /// The names among `words`, read from the spelling dictionary. A few
    /// milliseconds, so not on the main thread.
    init(words: TypingWordList, spelling: WritingSpelling) {
        self.init(names: spelling.names { words.contains($0) }, table: words.capitalized)
    }

    /// As people write it: "Monday", "I'm".
    func written(_ word: String) -> String { forms[word] ?? word }

    /// Names and abbreviations the spelling dictionary also has as ordinary
    /// words, or accepts in any case, and that people mean as names.
    private static let capitals = [
        "Amazon", "Billy", "Bobby", "Carter", "Charlie", "China", "Google", "Graham", "Hamburg", "Japan",
        "Jenny", "Jimmy", "John", "Johnny", "Josh", "Morocco", "Nelson", "Oxford", "PayPal", "Randy",
        "Rick", "Roger", "Shanghai", "Ted", "Teddy", "Terry", "Thanksgiving", "Timothy", "Tom", "Tony",
        "Wales", "Wellington", "Yahoo", "Mr", "Mrs", "Dr", "TV", "PC", "UK", "USA", "CD", "DVD", "FBI",
        "CIA", "BBC", "CEO", "GPS", "USB", "PDF", "ATM", "NYC", "DNA", "NBA", "NFL",
    ]
}
