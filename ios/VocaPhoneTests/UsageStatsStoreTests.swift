import Foundation
import Testing

struct UsageStatsStoreTests {
    private func makeStore() throws -> (UsageStatsStore, URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return (UsageStatsStore(rootOverride: root), root)
    }

    private let utc = TimeZone(identifier: "UTC")!

    private func at(_ year: Int, _ month: Int, _ day: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc
        return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12))!
    }

    private func eventFiles(in root: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(
            at: root.appendingPathComponent("usage/events"),
            includingPropertiesForKeys: nil
        )) ?? []
    }

    @Test func nothingIsCountedBeforeAnythingIsDictated() throws {
        let (store, _) = try makeStore()
        #expect(!store.current().hasAny)
    }

    @Test func aRecordedDictationShowsUpBeforeItIsEverFolded() throws {
        let (store, _) = try makeStore()
        try store.record(transcript: "one two three", seconds: 6, now: at(2026, 9, 10), timeZone: utc)

        let stats = store.current()
        #expect(stats.totalWords == 3)
        #expect(stats.totalDictations == 1)
        #expect(stats.totalSeconds == 6)
    }

    @Test func foldingTurnsEventsIntoASummaryAndClearsTheFiles() throws {
        let (store, root) = try makeStore()
        try store.record(transcript: "one two", seconds: 4, now: at(2026, 9, 10), timeZone: utc)
        try store.record(transcript: "three four", seconds: 4, now: at(2026, 9, 10), timeZone: utc)

        let folded = try store.fold()
        #expect(folded.totalWords == 4)
        #expect(folded.totalDictations == 2)
        #expect(eventFiles(in: root).isEmpty, "folded events are removed")
        #expect(store.current().totalWords == 4, "and the summary carries them")
    }

    @Test func foldingIsIdempotent() throws {
        let (store, _) = try makeStore()
        try store.record(transcript: "one two three", seconds: 6, now: at(2026, 9, 10), timeZone: utc)
        _ = try store.fold()
        _ = try store.fold()
        #expect(store.current().totalWords == 3)
    }

    @Test func recordingTheSameSessionTwiceIsIdempotent() throws {
        let (store, _) = try makeStore()
        let sessionID = UUID()
        try store.record(
            transcript: "one two three",
            seconds: 6,
            id: sessionID,
            now: at(2026, 9, 10),
            timeZone: utc
        )
        try store.record(
            transcript: "one two three",
            seconds: 6,
            id: sessionID,
            now: at(2026, 9, 10),
            timeZone: utc
        )
        #expect(store.current().totalWords == 3)
        #expect(store.current().totalDictations == 1)
    }

    @Test func anInterruptedFoldDoesNotCountTwice() throws {
        let (store, root) = try makeStore()
        try store.record(transcript: "one two three", seconds: 6, now: at(2026, 9, 10), timeZone: utc)
        let files = eventFiles(in: root)
        let saved = try files.map { (url: $0, data: try Data(contentsOf: $0)) }

        _ = try store.fold()

        for file in saved { try file.data.write(to: file.url) }

        #expect(store.current().totalWords == 3, "the read path skips them")
        #expect(try store.fold().totalWords == 3, "and so does the next fold")
    }

    /// Home folds in the background while Stats folds and Home reads: every
    /// dictation is counted once, whoever gets there first, and no reader
    /// catches a fold half done.
    @Test func foldsAndReadsAtTheSameTimeCountEverythingOnce() async throws {
        let (store, root) = try makeStore()
        for _ in 0..<150 {
            try store.record(transcript: "one two", seconds: 1, now: at(2026, 9, 10), timeZone: utc)
        }
        let totals = await withTaskGroup(of: Int?.self) { group in
            for index in 0..<16 {
                group.addTask {
                    index.isMultiple(of: 2) ? (try? store.fold())?.totalWords : store.current().totalWords
                }
            }
            return await group.reduce(into: [Int?]()) { $0.append($1) }
        }
        #expect(totals.count == 16)
        #expect(totals.allSatisfy { $0 == 300 })
        #expect(store.current().totalDictations == 150)
        #expect(eventFiles(in: root).isEmpty)
    }

    /// The keyboard records a session again when it was interrupted after
    /// inserting, which can be folds later now that Home folds each time.
    @Test func aSessionRecordedAgainAfterLaterFoldsIsNotCountedTwice() throws {
        let (store, _) = try makeStore()
        let interrupted = UUID()
        func record(_ id: UUID) throws {
            try store.record(transcript: "one two", seconds: 1, id: id, now: at(2026, 9, 10), timeZone: utc)
        }
        try record(interrupted)
        _ = try store.fold()
        try record(UUID())
        _ = try store.fold()

        try record(interrupted)
        #expect(store.current().totalDictations == 2)
        #expect(try store.fold().totalDictations == 2)
    }

    /// Two hundred in one fold fill the memory; the next one pushes out the
    /// oldest of them, never the newest, whatever order the files list in.
    @Test func theOldestSessionIsForgottenFirst() throws {
        let (store, root) = try makeStore()
        let ids = (0..<200).map { _ in UUID() }
        let start = at(2026, 9, 10)
        for (index, id) in ids.enumerated() {
            try store.record(transcript: "one", seconds: 1, id: id, now: start, timeZone: utc)
            try FileManager.default.setAttributes(
                [.modificationDate: start.addingTimeInterval(Double(index))],
                ofItemAtPath: root.appendingPathComponent("usage/events/\(id.uuidString).json").path
            )
        }
        _ = try store.fold()
        try store.record(transcript: "one", seconds: 1, now: at(2026, 9, 11), timeZone: utc)
        #expect(try store.fold().totalDictations == 201)

        for id in ids.suffix(199) {
            try store.record(transcript: "one", seconds: 1, id: id, now: start, timeZone: utc)
        }
        #expect(store.current().totalDictations == 201, "the newest 199 are still remembered")
        try store.record(transcript: "one", seconds: 1, id: ids[0], now: start, timeZone: utc)
        #expect(store.current().totalDictations == 202, "only the oldest was let go")
    }

    /// A summary written before the order meant anything.
    @Test func aSummaryAlreadyOnDiskIsStillRead() throws {
        let (store, root) = try makeStore()
        let id = UUID()
        try store.record(transcript: "one two", seconds: 1, id: id, now: at(2026, 9, 10), timeZone: utc)
        _ = try store.fold()
        let url = root.appendingPathComponent("usage/summary.json")
        let object = try #require(
            try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        )
        #expect(Set(object.keys) == ["stats", "consumedIDs"], "the format main reads and writes")
        #expect(object["consumedIDs"] as? [String] == [id.uuidString])

        try store.record(transcript: "one two", seconds: 1, id: id, now: at(2026, 9, 10), timeZone: utc)
        try store.record(transcript: "three", seconds: 1, now: at(2026, 9, 11), timeZone: utc)
        #expect(try store.fold().totalDictations == 2)
    }

    @Test func eventsFoldOldestDayFirstSoStreaksAreSequential() throws {
        let (store, _) = try makeStore()
        try store.record(transcript: "third day", seconds: 3, now: at(2026, 9, 12), timeZone: utc)
        try store.record(transcript: "first day", seconds: 3, now: at(2026, 9, 10), timeZone: utc)
        try store.record(transcript: "second day", seconds: 3, now: at(2026, 9, 11), timeZone: utc)

        let stats = try store.fold()
        #expect(stats.currentStreak == 3)
        #expect(stats.lastDayKey == "2026-09-12")
    }

    @Test func aSilentDictationIsNotRecordedAtAll() throws {
        let (store, root) = try makeStore()
        try store.record(transcript: "   ", seconds: 4, now: at(2026, 9, 10), timeZone: utc)
        #expect(eventFiles(in: root).isEmpty)
        #expect(!store.current().hasAny)
    }

    @Test func aDictationWithNoRecordedDurationStillCountsItsWords() throws {
        let (store, _) = try makeStore()
        try store.record(transcript: "one two", seconds: nil, now: at(2026, 9, 10), timeZone: utc)
        let stats = store.current()
        #expect(stats.totalWords == 2)
        #expect(stats.averageWordsPerMinute == 0, "no audio, no speed")
    }

    @Test func resettingRemovesTotalsAndPendingEventsAlike() throws {
        let (store, root) = try makeStore()
        try store.record(transcript: "one two", seconds: 4, now: at(2026, 9, 10), timeZone: utc)
        _ = try store.fold()
        try store.record(transcript: "three", seconds: 2, now: at(2026, 9, 10), timeZone: utc)

        try store.reset()
        #expect(!store.current().hasAny)
        #expect(eventFiles(in: root).isEmpty)
    }

    @Test func totalsSurviveDeletingEveryTranscript() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let usage = UsageStatsStore(rootOverride: root)
        let sessions = SharedStore(rootOverride: root)

        try sessions.save(SessionRecord(state: .idle))
        try usage.record(transcript: "one two three", seconds: 6, now: at(2026, 9, 10), timeZone: utc)
        _ = try usage.fold()

        _ = try sessions.deleteAllSessions()

        #expect(usage.current().totalWords == 3)
    }
}
