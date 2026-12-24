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

    /// `names` are words that are only ever names, with their capitals.
    init(names: [String]) {
        var forms: [String: String] = [:]
        forms.reserveCapacity(names.count + 128)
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
        self.init(names: spelling.names { words.contains($0) })
    }

    /// The contraction a word without its apostrophe stands for, lowercase as
    /// the data is, or nil for a word that is one already.
    static func contraction(for word: String) -> String? {
        guard let written = ShortWordCorrections.replacement(for: word), written.contains("'") else { return nil }
        return written.lowercased()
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

    /// The common contractions, with the rank each would have in the word
    /// list. For a list that has none (``TypingWordList/parse(words:bigrams:addingContractions:)``).
    static let contractions: [(word: String, rank: Int)] = [
        ("i'm", 30), ("it's", 40), ("don't", 45), ("i'll", 80), ("that's", 80), ("can't", 100),
        ("you're", 110), ("i've", 110), ("didn't", 130), ("let's", 180), ("we're", 180), ("i'd", 190),
        ("what's", 200), ("he's", 200), ("she's", 220), ("there's", 220), ("they're", 230), ("isn't", 260),
        ("doesn't", 260), ("won't", 260), ("we'll", 280), ("you'll", 300), ("wasn't", 300),
        ("couldn't", 330), ("wouldn't", 350), ("haven't", 380), ("we've", 400), ("you've", 400),
        ("aren't", 450), ("shouldn't", 500), ("it'll", 600), ("they'll", 600), ("you'd", 600),
        ("hasn't", 600), ("here's", 600), ("who's", 600), ("how's", 600), ("he'll", 700), ("she'll", 700),
        ("we'd", 700), ("they've", 700), ("weren't", 700), ("hadn't", 900), ("where's", 900),
        ("they'd", 900), ("he'd", 900), ("she'd", 900),
    ]
}
