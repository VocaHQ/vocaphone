import Foundation

/// Words this user typed and kept.
///
/// A keyboard that never learns feels broken by the second day: it corrects the
/// same surname away every time, and the user gives up and turns autocorrect off.
///
/// Two rules make this safe rather than creepy:
///
/// 1. **Never `UITextChecker.learnWord(_:)`.** That writes into the user's
///    system-wide dictionary and changes behaviour in every other app on the
///    phone. A keyboard doing that silently is a bug whatever its intentions.
/// 2. **Nothing here is ever logged or listed.** The UI shows a count and a
///    reset button; the words themselves are not a feature. The one way out
///    is the settings file the person exports themselves (`SettingsBackup`),
///    saved where they choose.
///
/// Without Full Access there is no App Group, so the store degrades to memory
/// for the lifetime of the keyboard instance — and the Keyboard settings screen
/// says so rather than pretending it persisted.
struct LearnedWords: Codable, Equatable, Sendable {
    struct Entry: Codable, Equatable, Sendable {
        var word: String
        var count: Int
        var lastUsedAt: Date
    }

    /// Enough for a vocabulary, small enough that reading the file is never
    /// something the user waits for.
    static let capacity = 2_000
    /// Words seen fewer than ``repetitionsBeforeLearning`` times, kept apart
    /// from ``capacity`` so they never crowd out a learned word.
    static let sightingCapacity = 500
    /// How many times an unknown word has to survive being typed before the
    /// keyboard concludes the user meant it.
    static let repetitionsBeforeLearning = 3

    /// Every word seen, learned or not. A sighting is not a learned word: the
    /// keyboard notes each word its list does not know, which is mostly typos,
    /// so everything below reads only the entries that reached
    /// ``repetitionsBeforeLearning``.
    private(set) var entries: [String: Entry] = [:]

    /// Typos the user fixed by hand, by what they typed. Optional so files
    /// written before it decode. A typo fixed the same way
    /// ``fixesBeforeLearning`` times, and never another way, becomes a fix
    /// that space applies (`TypingCandidates.autocorrectDecision`); one fixed
    /// two ways, or whose fix was turned down, never does.
    private(set) var fixes: [String: Fix]?

    struct Fix: Codable, Equatable, Sendable {
        var fix: String
        var count: Int
        /// Fixed another way, or the applied fix was taken back.
        var conflicted: Bool
        var lastUsedAt: Date
    }

    static let fixesBeforeLearning = 2
    static let fixCapacity = 500

    /// Words the user long-pressed off the suggestion strip, by lowercase
    /// word, with when. Optional so files written before it decode.
    ///
    /// Kept here rather than in a file of its own because it is the same kind
    /// of thing — what this user has taught the keyboard — and it lives and
    /// dies with the same Full Access. Never listed in the app, for the same
    /// reason the learned words are not: a count and a reset are the feature.
    private(set) var blocked: [String: Date]?

    /// Enough for every word anyone would bother to block; the oldest go first.
    static let blockedCapacity = 500

    var blockedCount: Int { blocked?.count ?? 0 }

    /// Every blocked word, lowercased, for a keyboard to hold as a set rather
    /// than build one per keystroke.
    var blockedWords: Set<String> { blocked.map { Set($0.keys) } ?? [] }

    func isBlocked(_ word: String) -> Bool {
        blocked?[Self.key(word)] != nil
    }

    /// Never offer `word` again, and never correct to it.
    ///
    /// It also stops being a word this keyboard learned, and any typo fix that
    /// led to it is forgotten: a word the user asked not to see must not come
    /// back as a completion three sentences later because they once typed it.
    mutating func block(_ word: String, now: Date = Date()) {
        let key = Self.key(word)
        guard !key.isEmpty else { return }
        var all = blocked ?? [:]
        all[key] = now
        if all.count > Self.blockedCapacity {
            let doomed = all.sorted { $0.value < $1.value }.prefix(all.count - Self.blockedCapacity)
            for (word, _) in doomed { all.removeValue(forKey: word) }
        }
        blocked = all
        entries.removeValue(forKey: key)
        uses?.removeValue(forKey: Self.useKey(word))
        fixes = fixes?.filter { Self.key($0.value.fix) != key }
    }

    mutating func removeAllBlocked(now: Date = Date()) {
        blocked = nil
        blocksClearedAt = now
    }

    /// When every word was last unblocked, so that a keyboard still waiting to
    /// save an older block does not bring it back. Optional so files written
    /// before it decode.
    private(set) var blocksClearedAt: Date?

    /// Makes the blocks and unblocks that turned `old` into `new` again, on a
    /// list that may have changed since. Nothing learned comes with them.
    mutating func repeatBlocking(from old: [String: Date], to new: [String: Date]) {
        // Missing from a full list, a word was pushed out rather than unblocked,
        // and `block` below makes that room itself where it is still needed.
        if new.count < Self.blockedCapacity {
            for (word, date) in old where new[word] == nil && blocked?[word] == date {
                blocked?.removeValue(forKey: word)
            }
        }
        if blocked?.isEmpty == true { blocked = nil }
        for (word, date) in new where old[word] != date && date > blocksClearedAt ?? .distantPast {
            // Added to the dictionary since, by the app perhaps.
            if contains(word), let entry = entries[word], entry.lastUsedAt > date { continue }
            block(word, now: date)
        }
    }

    /// What blocking a word took away, so Undo can put it back exactly: the
    /// learned entry and the typo fixes that led to it.
    struct Blocking: Equatable, Sendable {
        let word: String
        let entry: Entry?
        let fixes: [String: Fix]
        let wasBlocked: Bool
        var uses: Int?
    }

    /// What ``block(_:now:)`` would take away, read before it does.
    func blocking(_ word: String) -> Blocking {
        let key = Self.key(word)
        return Blocking(
            word: word,
            entry: entries[key],
            fixes: fixes?.filter { Self.key($0.value.fix) == key } ?? [:],
            wasBlocked: isBlocked(word),
            uses: uses?[Self.useKey(word)]
        )
    }

    /// Undo for a block: the word can be offered again, and what it took
    /// away comes back.
    mutating func undo(_ blocking: Blocking) {
        let key = Self.key(blocking.word)
        guard !key.isEmpty else { return }
        if !blocking.wasBlocked {
            blocked?.removeValue(forKey: key)
            if blocked?.isEmpty == true { blocked = nil }
        }
        if let entry = blocking.entry { entries[key] = entry }
        if let count = blocking.uses {
            uses = uses ?? [:]
            uses?[Self.useKey(blocking.word)] = count
        }
        if !blocking.fixes.isEmpty {
            fixes = (fixes ?? [:]).merging(blocking.fixes) { _, restored in restored }
        }
    }

    /// How often this person types or picks an ordinary word, by lowercase
    /// word, so theirs are suggested first. Only words the shipped list has:
    /// anything else is an ``Entry``. Optional so files written before it
    /// decode. Never listed and never exported; "Reset learned words" erases
    /// it with the rest.
    private(set) var uses: [String: Int]?

    static let usesCapacity = 1_000
    /// Counts are halved past this many words, so what somebody typed a lot
    /// last year gives way to what they type now.
    static let usesBeforeHalving = 5_000

    func uses(of word: String) -> Int { uses?[Self.useKey(word)] ?? 0 }

    /// Counts `word` once.
    mutating func noteUse(_ word: String) {
        let key = Self.useKey(word)
        // Asked here too: the keyboard may count a word before it has read
        // which ones are blocked.
        guard !key.isEmpty, !isBlocked(key),
              !isBlocked(key.replacingOccurrences(of: "'", with: "\u{2019}"))
        else { return }
        uses = uses ?? [:]
        // Before counting this one, so that taking it back (``forgetUse(_:)``)
        // leaves what was there.
        if let total = uses?.values.reduce(0, +), total >= Self.usesBeforeHalving {
            uses = uses?.compactMapValues { $0 > 1 ? $0 / 2 : nil }
        }
        uses?[key, default: 0] += 1
        // A little over before trimming, so a full store does not sort itself
        // at every word.
        if let count = uses?.count, count > Self.usesCapacity + 100 {
            let kept = (uses ?? [:]).sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
                .prefix(Self.usesCapacity)
            uses = Dictionary(uniqueKeysWithValues: kept.map { ($0.key, $0.value) })
        }
    }

    /// Takes one count back: the word was a correction the user undid.
    mutating func forgetUse(_ word: String) {
        let key = Self.useKey(word)
        guard let count = uses?[key] else { return }
        uses?[key] = count > 1 ? count - 1 : nil
    }

    private var learned: some Collection<Entry> {
        entries.values.lazy.filter { $0.count >= Self.repetitionsBeforeLearning }
    }

    var count: Int { learned.count }

    var words: [String] { learned.map(\.word) }

    func contains(_ word: String) -> Bool {
        (entries[Self.key(word)]?.count ?? 0) >= Self.repetitionsBeforeLearning
    }

    /// Words starting with `prefix`, most used first — someone who has typed a
    /// name forty times should see it before one they typed twice.
    func completions(for prefix: String, limit: Int) -> [String] {
        guard !prefix.isEmpty, limit > 0 else { return [] }
        return mostUsed(startingWith: prefix, limit: limit).map(\.word)
    }

    /// The same with their counts, for ranking them among other words.
    ///
    /// Compared by the key each entry is stored under, which is the word in
    /// lowercase already: this runs on every keystroke, over up to two
    /// thousand words.
    func mostUsed(startingWith prefix: String, limit: Int) -> [Entry] {
        let lowered = Self.key(prefix)
        guard !lowered.isEmpty, limit > 0 else { return [] }
        var found: [Entry] = []
        for (key, entry) in entries
        where entry.count >= Self.repetitionsBeforeLearning && key.hasPrefix(lowered) && key != lowered {
            found.append(entry)
        }
        found.sort { $0.count == $1.count ? $0.lastUsedAt > $1.lastUsedAt : $0.count > $1.count }
        return Array(found.prefix(limit))
    }

    /// Records one sighting, and reports whether the word is now learned.
    @discardableResult
    mutating func note(_ word: String, now: Date = Date()) -> Bool {
        let key = Self.key(word)
        guard !key.isEmpty else { return false }
        var entry = entries[key] ?? Entry(word: word, count: 0, lastUsedAt: now)
        entry.count += 1
        entry.lastUsedAt = now
        entries[key] = entry
        evictIfNeeded()
        return entry.count >= Self.repetitionsBeforeLearning
    }

    /// Learns a word outright — the user tapped their own spelling in the strip,
    /// which is as explicit as an instruction gets.
    mutating func learn(_ word: String, now: Date = Date()) {
        let key = Self.key(word)
        guard !key.isEmpty else { return }
        // Asserting a word is the opposite of blocking it, and the newer of
        // the two instructions is the one that stands.
        blocked?.removeValue(forKey: key)
        var entry = entries[key] ?? Entry(word: word, count: 0, lastUsedAt: now)
        entry.word = word
        entry.count = max(entry.count, Self.repetitionsBeforeLearning)
        entry.lastUsedAt = now
        entries[key] = entry
        evictIfNeeded()
    }

    /// Forgets learned words, fixes and how often words were used. Blocked words stay: "Reset learned
    /// words" promises nothing else is affected, and they have their own reset.
    mutating func removeAll() {
        entries.removeAll()
        fixes = nil
        uses = nil
    }

    /// The user turned `typo` into `fix` by hand: picked it from the strip, or
    /// erased the word and typed it again.
    mutating func noteFix(typo: String, fix: String, now: Date = Date()) {
        let key = Self.key(typo)
        let fixed = fix.trimmingCharacters(in: .whitespaces)
        guard !key.isEmpty, !fixed.isEmpty, Self.key(fixed) != key else { return }
        var all = fixes ?? [:]
        if var known = all[key] {
            if Self.key(known.fix) == Self.key(fixed) {
                known.count += 1
                known.fix = fixed
            } else {
                known.conflicted = true
            }
            known.lastUsedAt = now
            all[key] = known
        } else {
            all[key] = Fix(fix: fixed, count: 1, conflicted: false, lastUsedAt: now)
        }
        if all.count > Self.fixCapacity {
            let doomed = all.sorted { $0.value.lastUsedAt < $1.value.lastUsedAt }
                .prefix(all.count - Self.fixCapacity)
            for (typo, _) in doomed { all.removeValue(forKey: typo) }
        }
        fixes = all
    }

    /// A learned fix was applied and then taken back: it never applies again.
    mutating func rejectFix(typo: String) {
        let key = Self.key(typo)
        guard var known = fixes?[key] else { return }
        known.conflicted = true
        fixes?[key] = known
    }

    /// What `typo` has been fixed to consistently, if it has.
    func learnedFix(for typo: String) -> String? {
        guard let known = fixes?[Self.key(typo)],
              !known.conflicted,
              known.count >= Self.fixesBeforeLearning
        else { return nil }
        return known.fix
    }

    /// Every fix space applies today, typo → fix, for the settings file the
    /// person exports.
    var learnedFixes: [(typed: String, fix: String)] {
        (fixes ?? [:]).keys.sorted().compactMap { typo in learnedFix(for: typo).map { (typo, $0) } }
    }

    /// Whether `typo` has been fixed by hand before, whichever way. An
    /// imported fix never overrides this iPhone's own history for a typo.
    func hasFixHistory(for typo: String) -> Bool {
        fixes?[Self.key(typo)] != nil
    }

    /// Whether some typo fix on this iPhone produces `word`. Blocking the word
    /// forgets those fixes, so an imported block must not land on it.
    func isFixTarget(_ word: String) -> Bool {
        let key = Self.key(word)
        return fixes?.values.contains { Self.key($0.fix) == key } ?? false
    }

    /// Typos with a fix history, learned or not: what ``fixCapacity`` bounds.
    var fixHistoryCount: Int { fixes?.count ?? 0 }

    var learnedFixCount: Int {
        fixes?.values.count { !$0.conflicted && $0.count >= Self.fixesBeforeLearning } ?? 0
    }

    /// Least-recently-used eviction, learned words and sightings each within
    /// their own bound: a run of typos never pushes out a name the user typed
    /// three times, and a store full of learned words still has room for a
    /// new word to be seen three times.
    private mutating func evictIfNeeded() {
        let threshold = Self.repetitionsBeforeLearning
        let learnedCount = entries.values.count { $0.count >= threshold }
        let sightings = entries.count - learnedCount
        if learnedCount > Self.capacity { evictOldest(learnedCount - Self.capacity) { $0.count >= threshold } }
        if sightings > Self.sightingCapacity { evictOldest(sightings - Self.sightingCapacity) { $0.count < threshold } }
    }

    private mutating func evictOldest(_ n: Int, where matches: (Entry) -> Bool) {
        let doomed = entries.values.filter(matches).sorted { $0.lastUsedAt < $1.lastUsedAt }.prefix(n)
        for entry in doomed { entries.removeValue(forKey: Self.key(entry.word)) }
    }

    private static func key(_ word: String) -> String { word.lowercased() }

    /// ``uses`` go by the word list's spelling, which has straight apostrophes.
    private static func useKey(_ word: String) -> String {
        key(word).replacingOccurrences(of: "\u{2019}", with: "'")
    }
}

/// Reads and writes ``LearnedWords`` in the App Group, and holds them in memory
/// when there is no App Group to write to.
///
/// Deliberately not part of `SharedStore`: that one carries dictation sessions,
/// which are transient and notify observers on every change. Learned words are
/// neither, and a Darwin notification per typed word would be absurd.
final class LearnedWordStore: @unchecked Sendable {
    static let fileName = "learned-words.json"

    private let fileURL: URL?
    private var cached: LearnedWords
    /// Guards `cached` and nothing else, so reading or changing the words
    /// never waits behind a file write.
    private let queue = DispatchQueue(label: "com.vocahq.vocaphone.learned-words")
    /// Where the file is written, behind the change and never in front of it.
    private let writer = DispatchQueue(label: "com.vocahq.vocaphone.learned-words.writer", qos: .utility)
    /// Whether a save is on its way. A burst of learned words is written once,
    /// as whatever the last of them left, rather than once per word.
    private var isSaving = false
    /// Whether a save found words another process wrote, which whoever reloads
    /// this store has not been told about.
    private var hasUnreportedWords = false
    /// Whether `cached` started from the file. A store made with `readsNow`
    /// off reads it at the head of its first job on `writer`, so nothing on
    /// the caller's thread waits for it and no write can land before it.
    private var hasRead: Bool
    /// Whether whoever reloads this store has been told about that first read.
    private var hasReported: Bool
    /// What was changed since the last save. A save makes these again on top
    /// of the file, never writing `cached` over it: Settings may have reset or
    /// imported words since, and this store's copy would undo that.
    private var unwrittenChanges: [@Sendable (inout LearnedWords) -> Void] = []
    /// The blocked words the file was last seen to have, for a save that can
    /// neither read nor write it. On `writer` only.
    private var blocksOnDisk: [String: Date] = [:]

    /// `nil` container means no Full Access: everything still works, nothing
    /// survives the keyboard being torn down.
    var isPersistent: Bool { fileURL != nil }

    init(containerURL: URL? = FileManager.default.containerURL(
        forSecurityApplicationGroupIdentifier: AppConfiguration.appGroupIdentifier
    ), readsNow: Bool = true) {
        fileURL = containerURL?.appendingPathComponent(Self.fileName)
        cached = readsNow ? Self.read(from: fileURL) ?? LearnedWords() : LearnedWords()
        blocksOnDisk = cached.blocked ?? [:]
        hasRead = readsNow
        hasReported = readsNow
    }

    /// On `writer` only, before anything there reads or writes `cached`.
    private func readIfNeeded() {
        guard !queue.sync(execute: { hasRead }) else { return }
        let onDisk = readFile()
        queue.sync {
            cached = withUnwrittenChanges(onDisk ?? LearnedWords())
            hasRead = true
        }
    }

    func snapshot() -> LearnedWords {
        queue.sync { cached }
    }

    /// Applies `change` at once and writes the file behind it.
    ///
    /// The write used to happen inside the same `sync`, so the keyboard's main
    /// thread encoded up to two thousand entries and wrote the file atomically
    /// before the next keystroke — once for every new word typed. The change
    /// is still immediate; the encoding and the write happen on their own
    /// queue, and ``flush(timeout:)`` is for the moment the keyboard leaves
    /// the screen.
    func update(_ change: @escaping @Sendable (inout LearnedWords) -> Void) {
        let needsWrite = queue.sync {
            change(&cached)
            unwrittenChanges.append(change)
            return queueWrite()
        }
        if needsWrite { writeQueued() }
    }

    /// The same for something that happens at every word and is no loss when
    /// the last few are missing: the change is immediate, and reaches the
    /// file with the next ``update(_:)`` or ``flush(timeout:)``.
    ///
    /// Or once ``changesBeforeWriting`` are waiting, so a long session does
    /// not hold one for every word typed in it.
    func updateLater(_ change: @escaping @Sendable (inout LearnedWords) -> Void) {
        let needsWrite = queue.sync { () -> Bool in
            change(&cached)
            unwrittenChanges.append(change)
            return unwrittenChanges.count.isMultiple(of: Self.changesBeforeWriting) && queueWrite()
        }
        if needsWrite { writeQueued() }
    }

    static let changesBeforeWriting = 100

    /// How many changes are waiting to be written.
    var unwrittenCount: Int { queue.sync { unwrittenChanges.count } }

    /// On `queue` only. Whether a write has to be started for it.
    private func queueWrite() -> Bool {
        defer { isSaving = true }
        return !isSaving
    }

    private func writeQueued() {
        writer.async { [self] in
            let onDisk = readFile()
            let words = queue.sync { () -> LearnedWords in
                // No file, or nowhere to have one: the copy in memory is all
                // there is.
                let words = onDisk.map(withUnwrittenChanges) ?? cached
                if words != cached { hasUnreportedWords = true }
                cached = words
                hasRead = true
                isSaving = false
                unwrittenChanges = []
                return words
            }
            guard !write(words), fileURL != nil else { return }
            // What was learned is gone: kept, it could come back after a
            // reset, and a few lost words are the lesser harm. A word the user
            // blocked is not, so only that is made again with the next save.
            let old = blocksOnDisk
            let new = words.blocked ?? [:]
            guard old != new else { return }
            queue.sync { unwrittenChanges.insert({ $0.repeatBlocking(from: old, to: new) }, at: 0) }
        }
    }

    /// On `queue` only. `words` with what this store changed since its last save.
    private func withUnwrittenChanges(_ words: LearnedWords) -> LearnedWords {
        var words = words
        for change in unwrittenChanges { change(&words) }
        return words
    }

    /// Waits for queued writes to reach the file, for at most `timeout`.
    @discardableResult
    func flush(timeout: DispatchTimeInterval = .milliseconds(150)) -> Bool {
        if queue.sync(execute: { !unwrittenChanges.isEmpty && queueWrite() }) { writeQueued() }
        let done = DispatchSemaphore(value: 0)
        writer.async { done.signal() }
        return done.wait(timeout: .now() + timeout) == .success
    }

    /// Forgets every word and returns only once the empty list is on disk.
    ///
    /// Unlike a learned word, this is something the user asked for and was
    /// told had happened. Queued like a word, a reset the app was suspended
    /// before writing left the old file in place, and every word came back.
    ///
    /// Starts from the file, not from this store's copy: Settings loads its
    /// store when it opens, and the keyboard may have blocked or learned
    /// words since. Writing the stale copy back would undo those.
    ///
    /// Returns whether it is, so the screen that asked can say what is true.
    @discardableResult
    func removeAll() -> Bool {
        rewrite { $0.removeAll() }
    }

    /// Unblocks every word, the same way: on disk before it returns, and
    /// starting from the file, so words learned since are not lost.
    func removeAllBlocked() {
        rewrite { $0.removeAllBlocked() }
    }

    /// Merges an imported settings file (`SettingsRestore`) the same way as
    /// the resets: starting from the file, on disk before it returns.
    ///
    /// Returns whether the file was written. Import tells the user what it
    /// added, so a full disk or a missing App Group must not read as success.
    func restore(_ change: (inout LearnedWords) -> Void) -> Bool {
        rewrite(change)
    }

    /// Applies `change` to the file as it is now and writes the result,
    /// behind any write already queued so an older list cannot land after.
    @discardableResult
    private func rewrite(_ change: (inout LearnedWords) -> Void) -> Bool {
        writer.sync {
            readIfNeeded()
            let onDisk = readFile()
            let remaining = queue.sync { () -> LearnedWords in
                var words = onDisk.map(withUnwrittenChanges) ?? cached
                change(&words)
                cached = words
                unwrittenChanges = []
                return words
            }
            return write(remaining)
        }
    }

    /// Picks up what another process wrote — Settings' resets above — so a
    /// long-lived keyboard does not write its old copy back over them.
    ///
    /// Read on the writer queue, behind any write of this store's own, and
    /// handed back on the main queue. A change of this store's still waiting
    /// to be written is newer than the file, so it is made again on top.
    ///
    /// The completion's second value says whether the words differ from the
    /// ones this store held before.
    func reload(_ completion: @escaping @Sendable (LearnedWords, Bool) -> Void) {
        writer.async { [self] in
            // The first read of all belongs to this call, whoever made it.
            let isFirst = queue.sync { () -> Bool in
                defer { hasReported = true }
                return !hasReported
            }
            if isFirst {
                readIfNeeded()
                let words = snapshot()
                DispatchQueue.main.async { completion(words, words != LearnedWords()) }
                return
            }
            // No file (no Full Access, or nothing written yet): the copy in
            // memory is all there is.
            guard let onDisk = readFile() else { return }
            let (words, changed) = queue.sync { () -> (LearnedWords, Bool) in
                let words = withUnwrittenChanges(onDisk)
                defer {
                    cached = words
                    hasUnreportedWords = false
                }
                return (words, words != cached || hasUnreportedWords)
            }
            DispatchQueue.main.async { completion(words, changed) }
        }
    }

    /// Whether `words` reached the file. Without one (no Full Access) there
    /// is nothing to write to, which counts as not written.
    @discardableResult
    private func write(_ words: LearnedWords) -> Bool {
        guard let fileURL, let data = try? JSONEncoder().encode(words) else { return false }
        do {
            try data.write(to: fileURL, options: .atomic)
            blocksOnDisk = words.blocked ?? [:]
            return true
        } catch {
            return false
        }
    }

    /// On `writer` only.
    private func readFile() -> LearnedWords? {
        guard let words = Self.read(from: fileURL) else { return nil }
        blocksOnDisk = words.blocked ?? [:]
        return words
    }

    private static func read(from fileURL: URL?) -> LearnedWords? {
        guard let fileURL,
              let data = try? Data(contentsOf: fileURL),
              let words = try? JSONDecoder().decode(LearnedWords.self, from: data)
        else { return nil }
        return words
    }
}
