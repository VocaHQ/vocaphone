import Foundation

/// What each way of mistyping a word costs, in nats: how surprising the slip
/// is. Zero is what was typed; about six is one ordinary slip.
struct SlipCosts {
    /// A finger on the key next door, in the middle of it.
    static let neighbour: Float = 5.5
    /// A key nowhere near the one meant.
    static let stranger: Float = 9
    /// A letter too many, or one missing.
    static let extra: Float = 6.5
    static let missing: Float = 6.5
    /// The same for a doubled letter, and for two letters the wrong way
    /// round: the commonest slips there are.
    static let doubled: Float = 5
    static let swapped: Float = 5
    /// An apostrophe left out is hardly a slip at all.
    static let apostrophe: Float = 0.5
    /// People look at the first letter; getting it wrong costs this on top.
    static let firstLetter: Float = 2.5
    /// The cheapest a neighbouring key gets when the tap was on its side.
    static let edgeOfKey: Float = 1.5

    /// For each typed letter, what it costs to have meant each ASCII letter.
    fileprivate let substitutions: [Float]
    fileprivate let extra: Float
    fileprivate let missing: Float
    fileprivate let doubled: Float
    fileprivate let swapped: Float
    fileprivate let apostrophe: Float
    fileprivate let firstLetter: Float

    /// Plain edits, one each: ``TypingCandidates/editDistance(_:_:maximum:)``
    /// against the whole list at once.
    static let edits = SlipCosts(
        substitutions: [], extra: 1, missing: 1, doubled: 1, swapped: 1, apostrophe: 1, firstLetter: 0
    )

    private init(
        substitutions: [Float], extra: Float, missing: Float, doubled: Float,
        swapped: Float, apostrophe: Float, firstLetter: Float
    ) {
        self.substitutions = substitutions
        self.extra = extra
        self.missing = missing
        self.doubled = doubled
        self.swapped = swapped
        self.apostrophe = apostrophe
        self.firstLetter = firstLetter
    }

    /// The costs for one word being typed on `keys`, from where each finger
    /// landed when that is known: a tap on the edge of "r" next to "t" was
    /// very likely a "t", one in the middle of "r" was not.
    init(typed: [UInt8], taps: [TapOffset?], keys: KeyMap) {
        var substitutions = [Float](repeating: Self.stranger, count: typed.count * 128)
        for (index, byte) in typed.enumerated() where byte < 128 {
            let tap = taps.count == typed.count ? taps[index] : nil
            for (letter, near) in keys.neighbours[Int(byte)] {
                var cost = Self.neighbour
                if let tap {
                    let toMeant = (tap.dx - near.x) * (tap.dx - near.x) + (tap.dy - near.y) * (tap.dy - near.y)
                    let toPressed = tap.dx * tap.dx + tap.dy * tap.dy
                    let nats = (toMeant - toPressed) / (2 * TapSpatialScore.sigma * TapSpatialScore.sigma)
                    cost = min(Self.stranger, max(Self.edgeOfKey, Self.edgeOfKey + Float(nats)))
                }
                substitutions[index * 128 + Int(letter)] = cost
            }
        }
        self.init(
            substitutions: substitutions, extra: Self.extra, missing: Self.missing, doubled: Self.doubled,
            swapped: Self.swapped, apostrophe: Self.apostrophe, firstLetter: Self.firstLetter
        )
    }
}

/// Which keys touch which, and where they are from each other. Built once per
/// layout.
struct KeyMap: Sendable {
    /// For each ASCII letter, its neighbours and their offset in keys.
    fileprivate let neighbours: [[(letter: UInt8, offset: (x: Double, y: Double))]]

    init(rows: [String]) {
        let positions = TapSpatialScore.positions(rows: rows)
        var neighbours = [[(letter: UInt8, offset: (x: Double, y: Double))]](repeating: [], count: 128)
        for (character, position) in positions {
            guard let byte = character.asciiValue else { continue }
            for other in KeyProximity.neighbours(of: character, rows: rows) {
                guard let letter = other.asciiValue, let near = positions[other] else { continue }
                neighbours[Int(byte)].append((letter, (near.x - position.x, near.y - position.y)))
            }
        }
        self.neighbours = neighbours
    }
}

/// Finds the words that start with nearly what was typed.
///
/// A completion used to need every letter so far to be right: "tomprr" had
/// none, though it is plainly the start of "tomorrow". This is an edit
/// distance (with neighbouring keys, doubled and swapped letters priced as in
/// ``SlipCosts``) between what was typed and the start of every word in the
/// list.
///
/// Walking the list in alphabetical order makes that affordable on a
/// keystroke. A word keeps the rows worked out for the letters it shares with
/// the one before it, and once a beginning is too far off, every word with
/// that beginning is passed over.
enum SlipSearch {
    static func run(
        typed: [UInt8],
        costs: SlipCosts,
        limit: Float,
        wholeWords: Bool,
        words: PackedWords,
        alphabetical: [Int32],
        shared: [UInt8],
        found: (Int32, Float) -> Void
    ) {
        let n = typed.count
        guard n > 0, n <= 32, !alphabetical.isEmpty else { return }
        let width = n + 1
        // No letter past this many can bring a beginning back under the limit.
        let deepest = n + Int(limit / min(costs.missing, costs.doubled)) + 1
        var rows = [Float](repeating: 0, count: (deepest + 1) * width)
        var best = [Float](repeating: .infinity, count: deepest + 1)
        for i in 1...n {
            let doubles = i > 1 && typed[i - 1] == typed[i - 2]
            rows[i] = rows[i - 1] + (doubles ? costs.doubled : costs.extra) + (i == 1 ? costs.firstLetter : 0)
        }
        rows.withUnsafeMutableBufferPointer { rows in
        best.withUnsafeMutableBufferPointer { best in
        words.bytes.withUnsafeBufferPointer { text in
        words.starts.withUnsafeBufferPointer { starts in
        costs.substitutions.withUnsafeBufferPointer { substitutions in
        typed.withUnsafeBufferPointer { typed in
            // How many letters of the current word have a row that stands, and
            // how long a beginning is out of reach.
            var valid = 0
            var dead = Int.max
            for index in alphabetical.indices {
                let kept = Int(shared[index])
                if kept >= dead { continue }
                dead = .max
                valid = min(valid, kept)
                let position = Int(alphabetical[index])
                let from = Int(starts[position])
                let length = Int(starts[position + 1]) - from
                let depth = min(length, deepest)
                if valid < depth {
                    for d in (valid + 1)...depth {
                        let letter = text[from + d - 1]
                        let row = d * width
                        let above = row - width
                        let first = d == 1 ? costs.firstLetter : 0
                        let missing = (letter == 0x27 ? costs.apostrophe
                            : d > 1 && text[from + d - 2] == letter ? costs.doubled : costs.missing) + first
                        rows[row] = rows[above] + missing
                        var lowest = rows[row]
                        for i in 1...n {
                            let key = typed[i - 1]
                            var cost = rows[above + i - 1]
                            if key != letter {
                                cost += substitutions.isEmpty ? 1
                                    : letter < 128 ? substitutions[(i - 1) * 128 + Int(letter)] : SlipCosts.stranger
                                if i == 1 { cost += first }
                            }
                            cost = min(cost, rows[above + i] + missing)
                            let doubles = i > 1 && typed[i - 2] == key
                            cost = min(cost, rows[row + i - 1] + (doubles ? costs.doubled : costs.extra))
                            if i > 1, d > 1, key != letter, key == text[from + d - 2], typed[i - 2] == letter {
                                cost = min(
                                    cost,
                                    rows[above - width + i - 2] + costs.swapped + (d == 2 ? costs.firstLetter / 2 : 0)
                                )
                            }
                            rows[row + i] = cost
                            lowest = min(lowest, cost)
                        }
                        best[d] = min(best[d - 1], rows[row + n])
                        valid = d
                        // A swap reaches two rows back, so one row out of
                        // reach is only final when the one before it is too.
                        if lowest > limit, wholeWords || best[d] > limit {
                            var above = Float.infinity
                            for i in 0...n { above = min(above, rows[row - width + i]) }
                            if above + costs.swapped > limit {
                                dead = d
                                break
                            }
                        }
                    }
                }
                if dead != .max { continue }
                if wholeWords {
                    if length == depth, rows[length * width + n] <= limit {
                        found(Int32(position), rows[length * width + n])
                    }
                } else if length > 0, best[depth] <= limit {
                    found(Int32(position), best[depth])
                }
            }
        }}}}}}
    }
}
