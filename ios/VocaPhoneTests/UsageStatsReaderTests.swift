import Foundation
import Testing

@MainActor
struct UsageStatsReaderTests {
    nonisolated private static func counted(_ words: Int) -> UsageStats {
        UsageStats().recording(dayKey: "2026-09-10", words: words, seconds: 1)
    }

    @Test func nothingIsShownAsZeroBeforeTheFirstRead() async {
        let reader = UsageStatsReader(read: { _ in Self.counted(3) }, clear: {})
        #expect(reader.stats == nil)
        await reader.refresh(folding: false)
        #expect(reader.stats?.totalWords == 3)
    }

    @Test func readsAndResetsStayOffTheMainThread() async throws {
        let reader = UsageStatsReader(
            read: { _ in Self.counted(Thread.isMainThread ? 1 : 2) },
            clear: { if Thread.isMainThread { throw CancellationError() } }
        )
        await reader.refresh(folding: true)
        #expect(reader.stats?.totalWords == 2)
        try await reader.reset()
    }

    /// A slow read that began before the reset comes back after it, carrying
    /// the numbers the user just deleted.
    @Test func aReadBegunBeforeAResetDoesNotBringTheNumbersBack() async throws {
        let started = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        // Only the slow read folds; the one the reset makes does not.
        let reader = UsageStatsReader(
            read: { folding in
                guard folding else { return UsageStats() }
                started.signal()
                release.wait()
                return Self.counted(3)
            },
            clear: {}
        )
        let slow = Task { await reader.refresh(folding: true) }
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                started.wait()
                continuation.resume()
            }
        }
        try await reader.reset()
        #expect(reader.stats?.hasAny == false)

        release.signal()
        await slow.value
        #expect(reader.stats?.hasAny == false)
    }

    @Test func aResetThatFailsKeepsTheNumbers() async {
        let reader = UsageStatsReader(read: { _ in Self.counted(3) }, clear: { throw CancellationError() })
        await reader.refresh(folding: false)
        await #expect(throws: CancellationError.self) { try await reader.reset() }
        #expect(reader.stats?.totalWords == 3)
    }
}
