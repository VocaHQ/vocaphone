import Foundation

/// Many short strings in two flat arrays: their UTF-8, end to end, and where
/// each one starts.
///
/// A dictionary of Swift strings costs the keyboard several times the text it
/// holds, and the word list is meant to grow. This is the text and four bytes
/// a word.
struct PackedWords: Sendable {
    private(set) var bytes: [UInt8] = []
    private(set) var starts: [UInt32] = [0]

    var count: Int { starts.count - 1 }

    mutating func reserve(words: Int, bytes byteCount: Int) {
        starts.reserveCapacity(words + 1)
        bytes.reserveCapacity(byteCount)
    }

    mutating func append(_ word: some Collection<UInt8>) {
        bytes.append(contentsOf: word)
        starts.append(UInt32(bytes.count))
    }

    func range(of index: Int) -> Range<Int> { Int(starts[index])..<Int(starts[index + 1]) }

    func length(of index: Int) -> Int { Int(starts[index + 1] - starts[index]) }

    subscript(index: Int) -> String { String(decoding: bytes[range(of: index)], as: UTF8.self) }

    /// Orders the word at `index` against `other`, byte by byte: below zero
    /// when it comes first, zero when they are the same. With `prefix` on,
    /// a word that starts with `other` counts as the same.
    func compare(_ index: Int, _ other: [UInt8], prefix: Bool = false) -> Int {
        let range = range(of: index)
        let shared = min(range.count, other.count)
        for offset in 0..<shared {
            let difference = Int(bytes[range.lowerBound + offset]) - Int(other[offset])
            if difference != 0 { return difference }
        }
        if prefix, range.count >= other.count { return 0 }
        return range.count - other.count
    }

    /// Whether the word at `index` starts with `prefix`.
    func hasPrefix(_ index: Int, _ prefix: [UInt8]) -> Bool { compare(index, prefix, prefix: true) == 0 }

    /// The positions of the words in alphabetical order, equal words in the
    /// order they came.
    func alphabetical() -> [Int32] {
        bytes.withUnsafeBufferPointer { text in
            starts.withUnsafeBufferPointer { starts in
                (0..<Int32(count)).sorted { left, right in
                    let from = Int(starts[Int(left)])
                    let other = Int(starts[Int(right)])
                    let length = Int(starts[Int(left) + 1]) - from
                    let otherLength = Int(starts[Int(right) + 1]) - other
                    for offset in 0..<min(length, otherLength) {
                        let a = text[from + offset]
                        let b = text[other + offset]
                        if a != b { return a < b }
                    }
                    return length == otherLength ? left < right : length < otherLength
                }
            }
        }
    }
}

/// Which words follow which, as positions in the word list.
///
/// Built a line at a time and never through a dictionary of strings: that
/// took several megabytes for the shipped tables, and the extension's memory
/// does not come back when it is freed.
struct NextWordTable: Sendable {
    /// The words with a line in the table, as they came.
    private var contexts = PackedWords()
    /// Where each context's followers start in ``followers``.
    private var followerStarts: [UInt32] = [0]
    /// A position in the word list, or, below zero, `-1 - n` for the nth of
    /// ``unlisted``.
    private var followers: [Int32] = []
    /// Followers the word list does not have.
    private(set) var unlisted = PackedWords()
    /// ``contexts`` in alphabetical order. Set by ``finish()``.
    private var alphabetical: [Int32] = []

    static let empty = NextWordTable()

    /// Adds the line for `context`. Followed by ``add(position:)`` or
    /// ``add(unlisted:)`` for each word, then ``endLine()``.
    mutating func beginLine(_ context: some Collection<UInt8>) { contexts.append(context) }
    mutating func add(position: Int32) { followers.append(position) }
    mutating func add(unlisted word: some Collection<UInt8>) {
        unlisted.append(word)
        followers.append(Int32(-unlisted.count))
    }
    mutating func endLine() { followerStarts.append(UInt32(followers.count)) }

    /// Sorts the contexts, after which they can be looked up.
    mutating func finish() { alphabetical = contexts.alphabetical() }

    var contextCount: Int { contexts.count }

    /// What follows `context`, most likely first. Empty when it has no line.
    func followers(of context: [UInt8]) -> ArraySlice<Int32> {
        var low = 0
        var high = alphabetical.count
        while low < high {
            let middle = (low + high) / 2
            let line = Int(alphabetical[middle])
            let order = contexts.compare(line, context)
            if order == 0 { return followers[Int(followerStarts[line])..<Int(followerStarts[line + 1])] }
            if order < 0 { low = middle + 1 } else { high = middle }
        }
        return []
    }
}
