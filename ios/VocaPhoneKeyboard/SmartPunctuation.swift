import UIKit

/// Curly quotes, em dashes and ellipses — and the field's right to refuse them.
///
/// `UITextInputTraits` exposes `smartQuotesType`, `smartDashesType` and
/// `smartInsertDeleteType` on the proxy, and fields set them deliberately: a
/// code editor turns smart quotes off precisely so that a keyboard does not curl
/// them into something that will not compile. Honouring the field is both the
/// native behaviour and the respectful one.
///
/// Pure, so every substitution can be checked against its preceding text without
/// a document.
enum SmartPunctuation {
    /// What a substitution does to the document: remove the characters already
    /// typed, then insert the replacement.
    struct Substitution: Equatable {
        let deletions: Int
        let insertion: String
    }

    /// What the field allows, resolved from its own traits.
    struct Traits: Equatable {
        var allowsQuotes = true
        var allowsDashes = true

        static let all = Traits()
        static let none = Traits(allowsQuotes: false, allowsDashes: false)

        @MainActor
        static func resolve(for proxy: UITextDocumentProxy, enabled: Bool) -> Traits {
            guard enabled else { return .none }
            // URL and email fields are typed into by machines as often as by
            // people, and a curled apostrophe in a query string is a broken link.
            switch proxy.keyboardType ?? .default {
            case .URL, .emailAddress, .webSearch, .asciiCapable:
                return .none
            default:
                break
            }
            return Traits(
                allowsQuotes: (proxy.smartQuotesType ?? .default) != .no,
                allowsDashes: (proxy.smartDashesType ?? .default) != .no
            )
        }
    }

    static let leftSingleQuote = "\u{2018}"
    static let rightSingleQuote = "\u{2019}"
    static let leftDoubleQuote = "\u{201C}"
    static let rightDoubleQuote = "\u{201D}"
    static let emDash = "\u{2014}"
    static let ellipsis = "\u{2026}"

    /// The substitution for one typed character, or `nil` to insert it as typed.
    static func substitution(
        for typed: String,
        before: String,
        traits: Traits
    ) -> Substitution? {
        // Anything that smells of a path, a handle, a URL or an identifier is
        // left exactly as typed. Getting this wrong turns working text into
        // text that looks right and no longer works.
        guard !looksLikeCode(before) else { return nil }

        switch typed {
        case "'":
            guard traits.allowsQuotes else { return nil }
            return Substitution(
                deletions: 0,
                insertion: opensQuote(after: before) ? leftSingleQuote : rightSingleQuote
            )
        case "\"":
            guard traits.allowsQuotes else { return nil }
            return Substitution(
                deletions: 0,
                insertion: opensQuote(after: before) ? leftDoubleQuote : rightDoubleQuote
            )
        case "-":
            guard traits.allowsDashes, before.hasSuffix("-"), !before.hasSuffix("--") else {
                return nil
            }
            return Substitution(deletions: 1, insertion: emDash)
        case ".":
            guard traits.allowsDashes, before.hasSuffix(".."), !before.hasSuffix("...") else {
                return nil
            }
            return Substitution(deletions: 2, insertion: ellipsis)
        default:
            return nil
        }
    }

    /// Whether a quote here opens or closes.
    ///
    /// Opening after nothing, after whitespace, or after an opening bracket;
    /// closing after a word or its punctuation — which is what makes "don't"
    /// come out with the right apostrophe without anyone thinking about it.
    static func opensQuote(after before: String) -> Bool {
        guard let last = before.last else { return true }
        if last.isWhitespace { return true }
        return "([{\u{201C}\u{2018}".contains(last)
    }

    /// Whether the token the cursor sits in looks like code rather than prose.
    static func looksLikeCode(_ before: String) -> Bool {
        let token = before.reversed().prefix { !$0.isWhitespace }
        guard !token.isEmpty else { return false }
        return token.contains { "/\\_@#$<>{}[]|~^=".contains($0) }
    }
}

/// The space the keyboard adds by itself after a suggestion or a swiped word.
///
/// It is there so the next word can start straight away. When punctuation
/// comes next instead, the space was a wrong guess and is taken back, as
/// Apple's keyboard does: "hello." and not "hello .".
struct AutomaticSpace: Equatable {
    /// The text around the cursor as the space went in. Any difference since
    /// means a move or an edit, and the space there now may be the user's.
    private let document: DocumentSnapshot

    /// `nil` when the field does not show `inserted` and its space. A long or
    /// multi-line snippet may show only its end.
    init?(after inserted: String, document: DocumentSnapshot) {
        guard let before = document.before, before.last == " ",
              before.hasSuffix(inserted + " ") || (inserted + " ").hasSuffix(before)
        else { return nil }
        self.document = document
    }

    /// Whether the cursor and the text are still as the space left them.
    func stands(in now: DocumentSnapshot) -> Bool {
        now.before == document.before && (now.after ?? "") == (document.after ?? "")
    }

    /// Whether typing `typed` takes the space back first. Never over a
    /// selection, which is what a deletion would remove instead.
    func isReplaced(
        by typed: String,
        in now: DocumentSnapshot,
        layoutID: String,
        hasSelection: @autoclosure () -> Bool
    ) -> Bool {
        guard stands(in: now), let before = now.before,
              typed.count == 1, let character = typed.first,
              Self.closes(character, before: before, layoutID: layoutID)
        else { return false }
        return !hasSelection()
    }

    private static func closes(_ character: Character, before: String, layoutID: String) -> Bool {
        // French sets a space before these four marks, so it stays.
        if layoutID == "fr", ";:!?\u{BB}".contains(character) { return false }
        switch character {
        case "\"": return hasOpenQuote(before)
        case "'", "\u{2019}": return hasOpenSingleQuote(before)
        case "\u{BB}": return hasOpenGuillemet(before)
        default: return ".,!?;:)]}\u{2026}\u{201D}".contains(character)
        }
    }

    /// Whether the line has a \u{2018} still to be closed. A \u{2019} with a
    /// letter after it is an apostrophe and closes nothing.
    static func hasOpenSingleQuote(_ before: String) -> Bool {
        var next: Character?
        for character in before.reversed() {
            if character.isNewline { return false }
            if character == "\u{2018}" { return true }
            if character == "\u{2019}", next?.isLetter != true { return false }
            next = character
        }
        return false
    }

    private static func hasOpenGuillemet(_ before: String) -> Bool {
        var depth = 0
        for character in before {
            if character == "\u{AB}" { depth += 1 }
            if character == "\u{BB}" { depth = max(depth - 1, 0) }
            if character.isNewline { depth = 0 }
        }
        return depth > 0
    }

    /// Whether a straight quote typed after `before` ends a quotation. Only
    /// the current line counts. A line with „ closes with the mark that opens
    /// one in English, so there it says no.
    static func hasOpenQuote(_ before: String) -> Bool {
        let line = before.reversed().prefix { !$0.isNewline }
        guard !line.contains("\u{201E}") else { return false }
        let curly = line.reduce(0) { $0 + ($1 == "\u{201C}" ? 1 : $1 == "\u{201D}" ? -1 : 0) }
        return curly > 0 || !line.count(where: { $0 == "\"" }).isMultiple(of: 2)
    }

    /// Whether a swiped word needs a space of its own in front of it: the
    /// cursor is straight after a typed word or its punctuation. "I" and a
    /// swiped "am" are two words.
    ///
    /// Not after an opening bracket, a hyphen, a slash, "@" or "#", which join
    /// what follows, nor after a stop inside something like "example.com/a.".
    /// An unanswered read adds nothing.
    static func isNeededBeforeSwipe(after before: String?) -> Bool {
        guard let before, let last = before.last else { return false }
        if last.isLetter || last.isNumber { return true }
        if last == "\"" { return !hasOpenQuote(before) }
        // These two also open or join (French l\u{2019}), so only as closers.
        if last == "\u{2019}" { return hasOpenSingleQuote(String(before.dropLast())) }
        if last == "\u{BB}" { return hasOpenGuillemet(String(before.dropLast())) }
        if ".:".contains(last) { return !SmartPunctuation.looksLikeCode(before) }
        if ",!?;)]}%\u{2026}\u{201D}".contains(last) { return true }
        return last.unicodeScalars.contains { $0.properties.isEmojiPresentation }
    }
}

/// The keys that end a word, and so are the moment an autocorrect may fire.
enum WordBoundary {
    private static let openers = "([{\"\u{201C}\u{2018}\u{AB}"

    /// Whether `typed` ends the word being composed.
    ///
    /// Sentence punctuation always does. A closing bracket or quote and a
    /// slash do only around a word standing in prose: "(teh)" is a typo,
    /// `f(teh)` is an argument and "src/teh/" a path. A slash is stricter
    /// still, the word has to stand alone. One letter is never enough: "(i)"
    /// numbers a list and "w/" is written that way on purpose.
    static func endsWord(_ typed: String, composition: String, before: String) -> Bool {
        guard typed.count == 1, let character = typed.first else { return false }
        if ".,!?;:".contains(character) { return true }
        guard ")\"\u{201D}\u{BB}/".contains(character),
              composition.count >= 2,
              before.hasSuffix(composition)
        else { return false }
        if character == ")", !isInAside(before) { return false }
        let token = String(before.reversed().prefix { !$0.isWhitespace }.reversed())
        let lead = token.dropLast(composition.count)
        if lead.allSatisfy({ openers.contains($0) }) { return true }
        guard character != "/", !SmartPunctuation.looksLikeCode(String(lead)), lead.last != "."
        else { return false }
        // A bracket straight after a word is a call, not an aside.
        return !zip(lead, lead.dropFirst()).contains { ($0.isLetter || $0.isNumber) && $1 == "(" }
    }

    /// Whether the bracket still open on this line stands after a space, as
    /// in "it is (see teh", an opening quote between them or not. One joined
    /// to a word is a call: `f(x, teh`.
    private static func isInAside(_ before: String) -> Bool {
        var closed = 0
        var line = before[...]
        while let last = line.popLast(), !last.isNewline {
            if last == ")" { closed += 1 }
            if last == "(" {
                if closed == 0 {
                    while let mark = line.last, openers.contains(mark) { line.removeLast() }
                    return line.last?.isWhitespace != false
                }
                closed -= 1
            }
        }
        return false
    }
}

/// Whether the shift key should turn itself on, given what the document says.
///
/// Pure, and separated from the controller for one reason: the decision has a
/// third answer. As well as "on" and "off" there is **"do not touch it"**, and
/// collapsing that into one of the other two is what produced capital letters in
/// the middle of words.
///
/// `UITextDocumentProxy` returns `nil` for its context whenever the host has not
/// answered — while the keyboard is loading, and transiently while the host is
/// mid-update. This code used to read that as `""`, and an empty document is the
/// start of a sentence, so Shift came on. The host answers on most keystrokes
/// and not on others, so the capital landed on whichever letter happened to
/// follow a read the host skipped: "how Are you", "I am The good". Nothing about
/// it looked like a rule, which is exactly why it read as random.
///
/// The rest of this file already knew better — ``WordComposer/reconcile(documentBefore:)``
/// guards on the same `nil` and says so in its own comment. This is the one
/// place that did not.
enum AutomaticShift {
    /// What the keyboard knows about the moment it is deciding in.
    struct Context {
        /// The user's Auto-capitalization switch. Off means Shift only ever
        /// comes on by hand.
        var isEnabled = true
        /// The keyboard has just arrived in this field and nothing has been
        /// typed yet, so "leave it as it is" has nothing worth keeping: the
        /// state on screen belongs to the previous field, or to no field.
        var isArrival = false
        /// `UIKeyInput.hasText`. Read only on arrival, to tell a field that is
        /// empty from a host that has not answered: both hand back `nil`.
        var documentHasText = true
        /// Text after the cursor, when the host gave any.
        var documentAfter: String?
        /// The lock in force was set for a field that asked for capitals, not
        /// by a double tap, so it does not outlive that field.
        var lockIsAutomatic = false
    }

    /// The state to move to, or `nil` to leave the shift key exactly as it is.
    static func state(
        documentBefore: String?,
        autocapitalization: UITextAutocapitalizationType,
        current: ShiftState,
        context: Context = Context()
    ) -> ShiftState? {
        // The field wants everything capitalised, which it can say without the
        // keyboard knowing a thing about the document. This is the field's
        // requirement rather than a typing aid, so the switch does not apply.
        if autocapitalization == .allCharacters { return .locked }
        // A user-engaged caps lock outranks any automatic decision. One the
        // last field asked for does not: it would follow the user into every
        // field after it.
        let userLocked = current == .locked && !context.lockIsAutomatic
        guard !userLocked else { return nil }
        guard context.isEnabled else { return .off }

        guard let before = resolvedBefore(documentBefore, context: context) else {
            // The host did not answer. Mid-typing that is no information at
            // all, so the last decision — made from a context the host *did*
            // answer — stands. On arrival there is no last decision, and a
            // capital nobody asked for is worse than a lowercase letter at
            // what may have been the start of a sentence.
            if context.isArrival || current == .locked { return .off }
            return nil
        }

        switch autocapitalization {
        case .none:
            return .off
        case .words:
            return before.isEmpty || before.last?.isWhitespace == true
                ? .on
                : .off
        default:
            // "e.g. ", "Mr. " and "3. " all end in a full stop and none of them
            // ends a sentence. See `SentenceBoundary`.
            return SentenceBoundary.endsSentence(before) ? .on : .off
        }
    }

    /// The text before the cursor, with the two cases where `nil` can be read
    /// as "nothing there" filled in.
    private static func resolvedBefore(_ before: String?, context: Context) -> String? {
        if let before { return before }
        guard context.isArrival else { return nil }
        // Text after the cursor and none before it: the start of the document.
        if context.documentAfter != nil { return "" }
        // No text anywhere is an empty field. This is only trusted on arrival:
        // mid-typing, a proxy that has stopped answering reports no text too,
        // and believing it is what once capitalised the middle of sentences.
        return context.documentHasText ? nil : ""
    }
}

/// Sentence capitalization that knows an abbreviation from a full stop.
///
/// `updateAutomaticShift` treats ". " as the end of a sentence. So does "e.g. ",
/// "Mr. ", "vs. " and "3. " at the start of a numbered list — and capitalizing
/// after each of them is a small annoyance that arrives several times a day.
enum SentenceBoundary {
    /// Abbreviations that end in a full stop without ending a sentence.
    static let abbreviations: Set<String> = [
        "mr", "mrs", "ms", "dr", "prof", "sr", "jr", "st",
        "e.g", "i.e", "etc", "vs", "approx", "dept", "est",
        "fig", "vol", "p", "pp", "al", "inc", "ltd", "co",
    ]
    // Not "no": "I said no. We" is far commoner than "No. 5", and a sentence
    // that does not get its capital is the worse mistake.
    //
    // Dictation has its own, shorter list (`SentenceAbbreviations`): it leaves
    // out "inc", "co", "p" and the others that often do end a sentence,
    // because a typist presses Shift for a missed capital and nobody is there
    // to correct a dictation as it is written.

    /// Whether the text before the cursor genuinely ends a sentence.
    static func endsSentence(_ before: String) -> Bool {
        if before.isEmpty { return true }
        if before.hasSuffix("\n") { return true }
        guard before.hasSuffix(". ") || before.hasSuffix("! ") || before.hasSuffix("? ")
        else {
            return before.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        // "!" and "?" are never abbreviations.
        guard before.hasSuffix(". ") else { return true }

        let beforeStop = before.dropLast(2)
        let token = String(beforeStop.reversed().prefix { !$0.isWhitespace }.reversed())
        guard !token.isEmpty else { return true }

        // A numbered list item: "3. " at the start of its line starts an item,
        // not a sentence — though the item itself is usually capitalized
        // anyway, so this only avoids forcing it. Anywhere else a number is
        // the end of a sentence like any word: "I'm 25. My".
        if token.allSatisfy({ $0.isNumber }) {
            let line = beforeStop.dropLast(token.count).reversed().prefix { !$0.isNewline }
            return !line.allSatisfy(\.isWhitespace)
        }
        return !abbreviations.contains(token.lowercased())
    }
}
