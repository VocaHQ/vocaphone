import Foundation
import Observation

/// The usage numbers Home and Stats show, read off the main actor.
///
/// The store holds a lock while it folds, which with a backlog is long enough
/// to feel, so no screen may wait for it. One instance for both screens: Stats
/// opens on the numbers Home already has, and a reset reaches Home at once.
@MainActor
@Observable
final class UsageStatsReader {
    static let shared = UsageStatsReader()

    /// Nil until the first read lands, which is not the same as no dictations.
    private(set) var stats: UsageStats?

    @ObservationIgnored private var generation = 0
    @ObservationIgnored private let read: @Sendable (_ folding: Bool) -> UsageStats
    @ObservationIgnored private let clear: @Sendable () throws -> Void

    init(
        read: @escaping @Sendable (_ folding: Bool) -> UsageStats = { folding in
            let store = UsageStatsStore.shared
            if folding, let folded = try? store.fold() { return folded }
            return store.current()
        },
        clear: @escaping @Sendable () throws -> Void = { try UsageStatsStore.shared.reset() }
    ) {
        self.read = read
        self.clear = clear
    }

    /// The latest read wins, in whatever order they finish.
    func refresh(folding: Bool) async {
        generation += 1
        let mine = generation
        let read = read
        let found = await Task.detached(priority: .userInitiated) { read(folding) }.value
        guard mine == generation else { return }
        stats = found
    }

    /// Any read begun before the reset finished may hold the old numbers, so
    /// all of them are dropped.
    func reset() async throws {
        let clear = clear
        try await Task.detached(priority: .userInitiated) { try clear() }.value
        generation += 1
        stats = UsageStats()
        await refresh(folding: false)
    }
}
