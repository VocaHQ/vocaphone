import Foundation

/// Writes the punctuation and layout a speaker dictates by name: "comma",
/// "period" / "full stop", "question mark", "exclamation mark", "colon",
/// "semicolon", "new line" and "new paragraph".
///
/// Every one of those is also an ordinary English word, so a name is only
/// taken for a mark when its neighbours say it is one, and left as spoken
/// otherwise:
///
/// - A mark needs a word right before it: "comma" opening a dictation is the
///   word. Nor a determiner ("the period", "a comma", "my period") or, for
///   "period", a word it makes a span of time with ("trial period", "the
///   Jurassic period": a capital in mid-sentence is a name's). A word after
///   it that makes it a noun ("period of", "comma separated", "colon cancer")
///   leaves it alone too.
/// - A mark the engine already wrote beside the name is not doubled: "see
///   you tomorrow, comma we should" types one comma, and a different mark the
///   engine guessed from the pause gives way to the one the speaker named.
/// - "new line" and "new paragraph" follow VocaMac's guards: not after a
///   determiner or preposition ("draw a new line", "skip to next paragraph"),
///   and not before a word that makes the phrase a subject ("new line of
///   thinking").
///
/// A sentence a named mark ends opens with a capital when the text writes
/// capitals at all (its first letter is one), which is what the gateway's
/// already-styled text needs; on-device text is styled after this anyway.
///
/// English only, and a setting of its own: VocaMac writes dictated marks only
/// through its opt-in cleanup model, and line breaks only in the styles that
/// ask for them, so this is off until the user turns it on. Mirrors Android's
/// `SpokenPunctuation`; both read `assets/dictation/spoken_punctuation.json`.
enum SpokenPunctuation {

    /// What a dictated name writes.
    private enum Command {
        case mark(String)
        case layout(String)
    }

    /// Names, longest first so "new paragraph" is not read as "new" and "full
    /// stop" is matched whole.
    private static let commands: [([String], Command)] = [
        (["exclamation", "mark"], .mark("!")),
        (["exclamation", "point"], .mark("!")),
        (["question", "mark"], .mark("?")),
        (["full", "stop"], .mark(".")),
        (["new", "paragraph"], .layout("\n\n")),
        (["next", "paragraph"], .layout("\n\n")),
        (["new", "line"], .layout("\n")),
        (["next", "line"], .layout("\n")),
        (["newline"], .layout("\n")),
        (["comma"], .mark(",")),
        (["period"], .mark(".")),
        (["colon"], .mark(":")),
        (["semicolon"], .mark(";")),
    ]

    /// Words that make the name after them a noun: "the period", "a new line".
    static let determiners: Set<String> = [
        "a", "an", "the", "this", "that", "these", "those", "each", "every", "another",
        "my", "your", "our", "their", "its", "his", "her", "some", "any", "per", "no",
        "same", "whole", "entire", "single", "blank", "empty", "one", "first", "last",
        "extra", "missing",
    ]

    /// Prepositions that make "new line" / "next paragraph" a place: "skip to
    /// next paragraph", "on new line".
    static let layoutPrepositions: Set<String> = [
        "to", "on", "in", "at", "from", "into", "onto", "for", "with", "by",
    ]

    /// Words that make "period" a span of time rather than a full stop.
    static let periodModifiers: Set<String> = [
        "trial", "grace", "waiting", "time", "cooling", "notice", "probation", "probationary",
        "billing", "reporting", "transition", "transitional", "warranty", "holding", "review",
        "lockup", "rest", "refractory", "incubation", "gestation", "study", "school", "class",
        "second", "third", "fourth", "fifth", "next", "short", "long", "brief", "extended",
        "specified", "given", "certain", "set", "initial", "early", "late", "historical",
        "historic", "medieval", "modern", "colonial", "classical", "ice", "free", "sample",
        "payment", "accounting", "fiscal", "summer", "winter", "spring", "autumn", "fall",
        "busy", "quiet", "peak", "off", "post", "pre", "interim", "recovery", "settling",
        "honeymoon", "adjustment", "evaluation", "assessment", "election", "voting", "final",
    ]

    /// Words that make the name of another mark after them the mark itself:
    /// "the serial comma", "a decimal point".
    static let markModifiers: Set<String> = [
        "oxford", "serial", "inverted", "decimal", "trailing", "leading", "double", "single",
        "stray", "extra", "missing", "big", "huge", "little", "small",
    ]

    /// Words that, right after a name, make it a noun or a subject.
    static let continuations: Set<String> = [
        "of", "between", "across", "through", "versus", "vs", "is", "was", "are", "were",
        "has", "have", "had", "reads", "read", "looks", "seems", "means", "works", "counts",
        "separated", "delimited", "splice", "splices", "key", "sign", "symbol", "symbols",
        "character", "characters", "button", "cancer", "pain", "pains", "cramps", "tracker",
        "marks", "points", "ends", "ended", "starts", "started", "lasts", "lasted", "covers",
    ]

    /// Words that, right after a mark's name, make it a noun: "comma
    /// separated", "colon cancer". Narrower than `continuations`, which guards
    /// "new line": a verb after a mark is the next clause ("Hi Sam comma are
    /// you free"), so only nouns and participles that compound with the name
    /// count. "period of" is checked on its own.
    static let markNouns: Set<String> = [
        "separated", "delimited", "splice", "splices", "key", "sign", "symbol", "symbols",
        "character", "characters", "button", "cancer", "pain", "pains", "cramps", "tracker",
        "marks", "points",
    ]

    /// Sentence and clause marks the engine may have written beside a name.
    private static let replaceableMarks: Set<Character> = [",", ".", ";", ":", "!", "?", "…"]

    // MARK: - Entry point

    /// `text` with every dictated name its neighbours prove is a command
    /// written as its mark or break.
    static func apply(_ text: String) -> String {
        var chunks = split(text)
        guard !chunks.isEmpty else { return text }
        let capitalizes = text.first(where: \.isLetter)?.isUppercase ?? false
        var index = 0
        while index < chunks.count {
            guard let (length, command) = match(chunks, at: index) else {
                index += 1
                continue
            }
            // Inside quotes or brackets a name is what someone said or wrote:
            // `He wrote "milk comma eggs"` keeps its words.
            if isQuoted(chunks, before: index) {
                index += 1
                continue
            }
            switch command {
            case .mark(let mark):
                guard isMark(chunks, at: index, length: length, mark: mark) else {
                    index += 1
                    continue
                }
                let target = markTarget(chunks, before: index)
                var previous = chunks[target]
                while let last = previous.trailing.last, replaceableMarks.contains(last) {
                    previous.trailing.removeLast()
                }
                previous.trailing += mark
                chunks[target] = previous
                chunks.removeSubrange(index..<(index + length))
                if index < chunks.count {
                    if capitalizes, ".?!".contains(mark) { capitalizeFirstLetter(&chunks[index]) }
                    if chunks[index].space.isEmpty { chunks[index].space = " " }
                }
            case .layout(let lineBreak):
                guard isLayout(chunks, at: index, length: length) else {
                    index += 1
                    continue
                }
                // A break already written before this one stays: "new line
                // new line" is a blank line, not one break.
                let breaks = String(chunks[index].space.filter { $0 == "\n" }) + lineBreak
                chunks.removeSubrange(index..<(index + length))
                if index < chunks.count {
                    chunks[index].space = breaks
                    if capitalizes { capitalizeFirstLetter(&chunks[index]) }
                } else {
                    chunks.append(Chunk(space: breaks, leading: "", core: "", trailing: ""))
                }
            }
        }
        var result = ""
        for (position, chunk) in chunks.enumerated() {
            result += position == 0 && !chunk.space.contains("\n") ? "" : chunk.space
            result += chunk.leading + chunk.core + chunk.trailing
        }
        return result
    }

    /// `text` with `transform` applied to each line on its own, empty lines
    /// kept, for the stages that read a dictation as one line of sentences.
    ///
    /// A line that a break follows and that ends in a comma, colon or
    /// semicolon keeps it: "Dear Sam,", "Items:". Repair and the styles read a
    /// line as a sentence and would drop it and end the line with a full stop,
    /// so the mark is set aside while `transform` runs, and any full stop
    /// `transform` added in its place goes.
    static func eachLine(_ text: String, _ transform: (String) -> String) -> String {
        guard text.contains("\n") else { return transform(text) }
        let source = text.components(separatedBy: "\n")
        var lines: [String] = []
        for (position, line) in source.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                lines.append("")
            } else if position < source.count - 1, let mark = trimmed.last, ",:;".contains(mark),
                      trimmed.dropLast().contains(where: { $0.isLetter || $0.isNumber })
            {
                lines.append(keeping(mark, after: String(trimmed.dropLast()), transform))
            } else {
                lines.append(transform(trimmed))
            }
        }
        return lines.joined(separator: "\n")
    }

    /// `transform` of `body`, then `mark`, without a sentence stop
    /// `transform` added that `body` did not have.
    private static func keeping(_ mark: Character, after body: String, _ transform: (String) -> String) -> String {
        var finished = transform(body)
        let had = body.reversed().prefix { ".!?…".contains($0) }.count
        while finished.reversed().prefix(while: { ".!?…".contains($0) }).count > had {
            finished.removeLast()
        }
        return finished + String(mark)
    }

    // MARK: - Words

    /// A whitespace-delimited piece of the text: the whitespace before it, and
    /// the punctuation around the word inside.
    private struct Chunk {
        var space: String
        var leading: String
        var core: String
        var trailing: String

        var key: String { core.lowercased() }
        var isWord: Bool { core.contains { $0.isLetter || $0.isNumber } }
    }

    private static func split(_ text: String) -> [Chunk] {
        var chunks: [Chunk] = []
        var space = ""
        var word = ""
        func flush() {
            guard !word.isEmpty else { return }
            let characters = Array(word)
            var start = 0
            while start < characters.count, !isWordCharacter(characters[start]) { start += 1 }
            var end = characters.count
            while end > start, !isWordCharacter(characters[end - 1]) { end -= 1 }
            chunks.append(Chunk(
                space: space,
                leading: String(characters[0..<start]),
                core: String(characters[start..<end]),
                trailing: String(characters[end...])
            ))
            space = ""
            word = ""
        }
        for character in text {
            if character.isWhitespace {
                flush()
                space.append(character)
            } else {
                word.append(character)
            }
        }
        flush()
        return chunks
    }

    private static func isWordCharacter(_ character: Character) -> Bool {
        character.isLetter || character.isNumber || character == "'" || character == "’"
    }

    /// The command whose words start at `index`, and how many words it is.
    private static func match(_ chunks: [Chunk], at index: Int) -> (Int, Command)? {
        for (words, command) in commands where index + words.count <= chunks.count {
            var matches = true
            for offset in 0..<words.count {
                let chunk = chunks[index + offset]
                // A phrase is one phrase only when nothing but a space parts its words.
                if chunk.key != words[offset]
                    || (offset > 0 && (!chunk.leading.isEmpty || chunk.space.contains("\n")))
                    || (offset < words.count - 1 && !chunk.trailing.isEmpty)
                {
                    matches = false
                    break
                }
            }
            if matches, chunks[index].leading.isEmpty { return (words.count, command) }
        }
        return nil
    }

    /// Hesitations a speaker may say before naming a mark. Repair drops them,
    /// and the commas around them, so the mark goes on the word before:
    /// "hello um comma there" is "hello, um there", then "hello, there".
    static let hesitations: Set<String> = ["um", "umm", "uh", "uhh", "uhm", "er", "erm", "hm", "hmm"]

    /// The word a mark named at `index` attaches to: the one before it, past
    /// any hesitation sounds.
    private static func markTarget(_ chunks: [Chunk], before index: Int) -> Int {
        var target = index - 1
        while target > 0, hesitations.contains(chunks[target].key), chunks[target].leading.isEmpty,
              !chunks[target].space.contains("\n")
        {
            var onlyMarks = true
            for character in chunks[target].trailing where !replaceableMarks.contains(character) { onlyMarks = false }
            guard onlyMarks else { break }
            target -= 1
        }
        return target
    }

    private static func isMark(_ chunks: [Chunk], at index: Int, length: Int, mark: String) -> Bool {
        guard index > 0, !chunks[index].space.contains("\n") else { return false }
        let target = markTarget(chunks, before: index)
        let previous = chunks[target]
        guard previous.isWord, !determiners.contains(previous.key) else { return false }
        // Punctuation that is not a sentence mark — a bracket, a quote — says
        // the word is part of something the speaker quoted.
        for character in previous.trailing where !replaceableMarks.contains(character) { return false }
        // A capital in mid-sentence is a name's, and a name before a mark's
        // name is usually one it belongs to: "the Jurassic period", "the
        // Oxford comma". "Hi Sarah comma" still types its comma, since only
        // "period" or a determiner before the name makes that call.
        let name = chunks[index].key
        let capitalized = previous.core.first?.isUppercase == true && previous.core != "I"
            && !opensSentence(chunks, at: target)
        let determined = target >= 1 && chunks[target - 1].trailing.isEmpty
            && determiners.contains(chunks[target - 1].key)
        if name == "period" {
            if periodModifiers.contains(previous.key) || capitalized { return false }
        } else if markModifiers.contains(previous.key) || (capitalized && determined) {
            return false
        }
        // A mark trailing the name is the engine's pause; anything else is not.
        let last = chunks[index + length - 1]
        for character in last.trailing where !replaceableMarks.contains(character) { return false }
        if index + length < chunks.count {
            let next = chunks[index + length]
            if last.trailing.isEmpty, !next.space.contains("\n"),
               markNouns.contains(next.key) || (name == "period" && next.key == "of")
            {
                return false
            }
        }
        return true
    }

    private static func isLayout(_ chunks: [Chunk], at index: Int, length: Int) -> Bool {
        if index > 0 {
            let previous = chunks[index - 1]
            if previous.trailing.isEmpty,
               determiners.contains(previous.key) || layoutPrepositions.contains(previous.key)
            {
                return false
            }
        }
        let last = chunks[index + length - 1]
        for character in last.trailing where !",.".contains(character) { return false }
        if index + length < chunks.count {
            let next = chunks[index + length]
            if last.trailing.isEmpty, continuations.contains(next.key) { return false }
        }
        return true
    }

    /// Whether a quote or bracket opened before the word at `index` is still
    /// open. Straight double quotes toggle; curly ones and brackets nest.
    /// Single quotes are left out: an apostrophe cannot be told from one.
    private static func isQuoted(_ chunks: [Chunk], before index: Int) -> Bool {
        var straight = false
        var depth = 0
        for chunk in chunks[..<index] {
            for character in chunk.leading + chunk.trailing {
                switch character {
                case "\"": straight.toggle()
                case "“", "(", "[", "{": depth += 1
                case "”", ")", "]", "}": depth = max(0, depth - 1)
                default: break
                }
            }
        }
        return straight || depth > 0
    }

    /// Whether the word at `index` is the first of its sentence.
    private static func opensSentence(_ chunks: [Chunk], at index: Int) -> Bool {
        guard index > 0 else { return true }
        if chunks[index].space.contains("\n") { return true }
        guard let last = chunks[index - 1].trailing.last else { return false }
        return ".!?".contains(last)
    }

    private static func capitalizeFirstLetter(_ chunk: inout Chunk) {
        guard let first = chunk.core.first, first.isLowercase else { return }
        chunk.core = first.uppercased() + chunk.core.dropFirst()
    }
}
