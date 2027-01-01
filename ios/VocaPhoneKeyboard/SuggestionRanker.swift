import Foundation

/// What this person types, for ranking: how often each word has been typed or
/// picked, and the words the keyboard learned from them.
struct PersonalWords {
    /// Ordinary words by how often they were used, lowercase.
    var uses: [String: Int] = [:]
    var totalUses = 0
    /// Learned words that start with what is being typed.
    var learned: [(word: String, count: Int)] = []

    /// How much of the ranking is this person's own once there is plenty to
    /// go on, and how many words it takes to get half way there.
    private static let share = 0.4
    private static let settling = 200.0

    /// How likely the next word is to be one used `count` times, going by
    /// this person alone. Three uses early on put a word among the dozen
    /// commonest; later it has to keep being used.
    func likelihood(uses count: Int) -> Double {
        Self.share * Double(count) / (Double(totalUses) + Self.settling)
    }
}

/// Orders the words a half-typed one may turn into.
///
/// One number decides: how likely the word is here, less what the slips cost
/// to have typed it this way (``SlipCosts``). How likely comes from how
/// common the word is, whether it often follows the word before, and how much
/// this person uses it. So "see yo" is "you" before "york", "tomprr" is
/// "tomorrow", and an exact beginning stays ahead of a corrected one unless
/// the corrected one is a far likelier word.
///
/// Nothing here depends on the letters typed apart from the slips, so words
/// that still fit keep their order from one key to the next.
struct SuggestionRanker {
    struct Match: Equatable {
        let word: String
        /// Whether the word starts with exactly what was typed.
        let isExact: Bool
    }

    let list: TypingWordList
    let keys: KeyMap

    /// The part of a word's likelihood that comes from the word before, when
    /// the table has a line for it.
    private static let contextShare = 0.5
    /// Slips are looked for from this many letters on. Below it there is
    /// nothing to compare, and every word is one slip away.
    static let shortestSlip = 3
    /// One slip in a short beginning; two once there are five letters.
    private static let oneSlip: Float = 8
    private static let twoSlips: Float = 12
    /// When what was typed is a word already, reading it as a slip for
    /// another takes this much more.
    private static let listedWord = 3.0

    /// How likely a word is by its rank alone. Word frequencies fall off as
    /// one over the rank, near enough.
    private static func general(_ rank: Int) -> Double { 0.12 / (Double(rank) + 8) }

    /// How likely the follower in this place of the table's line is.
    private static func following(_ place: Int) -> Double { 0.5 / (Double(place) + 2) }

    func matches(
        for typed: String,
        followers: [TypingWordList.Follower],
        personal: PersonalWords,
        taps: [TapOffset?] = [],
        limit: Int
    ) -> [Match] {
        let key = TypingWordList.key(typed)
        guard !key.isEmpty, limit > 0 else { return [] }
        var scored: [String: (score: Double, isExact: Bool)] = [:]
        let general = followers.isEmpty ? 1 : 1 - Self.contextShare

        func likelihood(_ word: String, rank: Int?) -> Double {
            var likelihood = rank.map { general * Self.general($0) } ?? 0
            if let place = followers.firstIndex(where: { $0.word == word }) {
                likelihood += Self.contextShare * Self.following(place)
            }
            if let count = personal.uses[word] { likelihood += personal.likelihood(uses: count) }
            return likelihood
        }

        func consider(_ word: String, rank: Int?, slips: Double) {
            let likelihood = likelihood(word, rank: rank)
            guard likelihood > 0 else { return }
            let score = log(likelihood) - slips
            if let known = scored[word], known.score >= score { return }
            scored[word] = (score, slips == 0)
        }

        // The commonest words that start this way, then the ones that would
        // not be among them but for the word before or this person.
        for position in list.mostCommon(startingWith: key, limit: limit) {
            consider(list.word(at: Int(position)), rank: Int(position), slips: 0)
        }
        let typedWord = String(decoding: key, as: UTF8.self)
        for follower in followers where follower.word.hasPrefix(typedWord) && follower.word != typedWord {
            consider(follower.word, rank: follower.position.map(Int.init), slips: 0)
        }
        for word in personal.uses.keys where word.hasPrefix(typedWord) && word != typedWord {
            consider(word, rank: list.rank(of: word), slips: 0)
        }
        for (word, count) in personal.learned {
            // On top of what the word is worth anyway: teaching the keyboard a
            // word it had must not move it down. Their spelling of it stands.
            let listed = word.lowercased()
            scored[listed] = nil
            scored[word] = (log(likelihood(listed, rank: list.rank(of: listed)) + personal.likelihood(uses: count)), true)
        }

        if key.count >= Self.shortestSlip, key.allSatisfy({ $0 < 128 }) {
            let already = list.position(of: key) == nil ? 0 : Self.listedWord
            var slips: [(position: Int32, cost: Float, score: Double)] = []
            // The most the word before and this person could add to any word.
            // One that would not be among the best few even with all of it is
            // passed over before it costs a string.
            let mostAdded = (followers.isEmpty ? 0 : Self.contextShare * Self.following(0))
                + personal.likelihood(uses: personal.uses.values.max() ?? 0)
            list.search(
                for: key,
                costs: SlipCosts(typed: key, taps: taps, keys: keys),
                limit: key.count >= 5 ? Self.twoSlips : Self.oneSlip
            ) { position, cost in
                guard cost > 0 else { return }
                let rank = Int(position)
                if slips.count == limit, let last = slips.last,
                   last.score >= log(general * Self.general(rank) + mostAdded) - Double(cost) { return }
                let score = log(likelihood(list.word(at: rank), rank: rank)) - Double(cost)
                if slips.count == limit, let last = slips.last, last.score >= score { return }
                var slot = slips.count
                while slot > 0, slips[slot - 1].score < score { slot -= 1 }
                slips.insert((position, cost, score), at: slot)
                if slips.count > limit { slips.removeLast() }
            }
            for slip in slips {
                let word = list.word(at: Int(slip.position))
                if word == typedWord { continue }
                consider(word, rank: Int(slip.position), slips: Double(slip.cost) + already)
            }
        }

        let ordered = scored.sorted { left, right in
            left.value.score == right.value.score ? left.key < right.key : left.value.score > right.value.score
        }
        return ordered.prefix(limit).map { Match(word: $0.key, isExact: $0.value.isExact) }
    }

    /// The words that follow, the ones this person uses a little earlier.
    func nextWords(_ followers: [TypingWordList.Follower], personal: PersonalWords) -> [String] {
        guard !personal.uses.isEmpty else { return followers.map(\.word) }
        var scored: [(word: String, score: Double)] = []
        for (place, follower) in followers.enumerated() {
            let own = personal.uses[follower.word].map { personal.likelihood(uses: $0) } ?? 0
            scored.append((follower.word, Self.contextShare * Self.following(place) + own))
        }
        // `sorted` keeps no promise about equals, so the place settles them.
        let order = scored.indices.sorted { left, right in
            scored[left].score == scored[right].score ? left < right : scored[left].score > scored[right].score
        }
        return order.map { scored[$0].word }
    }
}
