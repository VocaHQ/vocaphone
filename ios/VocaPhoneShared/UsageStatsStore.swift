import Foundation

struct UsageEvent: Codable, Equatable, Sendable {
    let id: UUID
    let dayKey: String
    let words: Int
    let seconds: Double
}

private struct StoredSummary: Codable {
    var stats: UsageStats
    var consumedIDs: [UUID]
}

final class UsageStatsStore: @unchecked Sendable {
    static let shared = UsageStatsStore()

    private let fileManager: FileManager
    private let rootOverride: URL?
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    /// Home folds in the background while Stats may be folding, reading or
    /// resetting. Only one of them touches the files at a time.
    private let lock = NSLock()

    /// How many folded sessions the summary remembers. The keyboard can record
    /// a session again if it is interrupted after inserting, and the event may
    /// come back several folds later.
    private static let rememberedIDs = 200

    init(fileManager: FileManager = .default, rootOverride: URL? = nil) {
        self.fileManager = fileManager
        self.rootOverride = rootOverride
        encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
    }

    @discardableResult
    func record(
        transcript: String,
        seconds: Double?,
        id: UUID = UUID(),
        now: Date = Date(),
        timeZone: TimeZone = .current
    ) throws -> UsageEvent? {
        let words = UsageStats.wordCount(transcript)
        guard words > 0 else { return nil }
        let event = UsageEvent(
            id: id,
            dayKey: UsageStats.dayKey(now, timeZone: timeZone),
            words: words,
            seconds: max(seconds ?? 0, 0)
        )
        let directory = try eventsDirectory()
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try encoder.encode(event)
        try data.write(to: directory.appendingPathComponent("\(event.id.uuidString).json"), options: .atomic)
        return event
    }

    @discardableResult
    func fold() throws -> UsageStats {
        try lock.withLock { try foldLocked() }
    }

    private func foldLocked() throws -> UsageStats {
        var summary = loadSummary()
        let pending = try eventsOnDisk()
        guard !pending.isEmpty else { return summary.stats }

        let alreadyCounted = Set(summary.consumedIDs)
        let fresh = pending
            .filter { !alreadyCounted.contains($0.event.id) }
            .sorted { $0.event.dayKey < $1.event.dayKey }

        var stats = summary.stats
        for entry in fresh {
            stats = stats.recording(
                dayKey: entry.event.dayKey,
                words: entry.event.words,
                seconds: entry.event.seconds
            )
        }

        summary.stats = stats
        // Every event on disk, whose files are only removed below, and then
        // those before them. Newest first, so the ones let go are the oldest:
        // a directory lists its files in no useful order.
        let onDisk = pending
            .sorted { ($0.event.dayKey, $0.written) > ($1.event.dayKey, $1.written) }
            .map(\.event.id)
        let earlier = summary.consumedIDs.filter { !onDisk.contains($0) }
        summary.consumedIDs = onDisk + earlier.prefix(max(0, Self.rememberedIDs - onDisk.count))
        try writeSummary(summary)

        for entry in pending {
            try? fileManager.removeItem(at: entry.url)
        }
        return stats
    }

    func current() -> UsageStats {
        lock.withLock { currentLocked() }
    }

    private func currentLocked() -> UsageStats {
        // Events before the summary: the keyboard reads this while the app, in
        // another process, may be folding. A fold writes the summary before it
        // removes an event, so in this order each is found in one or the other.
        let pending = (try? eventsOnDisk()) ?? []
        let summary = loadSummary()
        guard !pending.isEmpty else { return summary.stats }
        let alreadyCounted = Set(summary.consumedIDs)
        var stats = summary.stats
        for entry in pending
            .filter({ !alreadyCounted.contains($0.event.id) })
            .sorted(by: { $0.event.dayKey < $1.event.dayKey }) {
            stats = stats.recording(
                dayKey: entry.event.dayKey,
                words: entry.event.words,
                seconds: entry.event.seconds
            )
        }
        return stats
    }

    func reset() throws {
        try lock.withLock {
            let directory = try usageDirectory()
            guard fileManager.fileExists(atPath: directory.path) else { return }
            try fileManager.removeItem(at: directory)
        }
    }


    private func loadSummary() -> StoredSummary {
        guard let url = try? summaryURL(),
              let data = try? Data(contentsOf: url),
              let stored = try? decoder.decode(StoredSummary.self, from: data)
        else {
            return StoredSummary(stats: UsageStats(), consumedIDs: [])
        }
        return stored
    }

    private func writeSummary(_ summary: StoredSummary) throws {
        let directory = try usageDirectory()
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        try encoder.encode(summary).write(to: try summaryURL(), options: .atomic)
    }

    private func eventsOnDisk() throws -> [(url: URL, event: UsageEvent, written: Date)] {
        let directory = try eventsDirectory()
        guard fileManager.fileExists(atPath: directory.path) else { return [] }
        let urls = try fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey]
        )
        return urls.compactMap { url in
            guard url.pathExtension == "json",
                  let data = try? Data(contentsOf: url),
                  let event = try? decoder.decode(UsageEvent.self, from: data)
            else { return nil }
            let written = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            return (url: url, event: event, written: written ?? .distantPast)
        }
    }

    private func summaryURL() throws -> URL {
        try usageDirectory().appendingPathComponent("summary.json")
    }

    private func eventsDirectory() throws -> URL {
        try usageDirectory().appendingPathComponent("events", isDirectory: true)
    }

    private func usageDirectory() throws -> URL {
        let root = try rootOverride ?? SharedStore.shared.rootDirectory()
        return root.appendingPathComponent("usage", isDirectory: true)
    }
}
