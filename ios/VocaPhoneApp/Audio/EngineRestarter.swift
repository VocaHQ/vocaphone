import Foundation

/// How often, and how soon, a microphone engine that iOS stopped is started
/// again.
///
/// The count carries over from one stop to the next until an engine has kept
/// running for ``stablePeriod``. Connecting AirPods can change the hardware
/// more than once in a second, and starting the engine can itself cause a
/// change, so an engine that keeps dying has to run out of attempts rather
/// than be rebuilt for ever.
struct EngineRestartBudget {
    /// The wait before each attempt. The first is what lets a burst of
    /// notifications settle, and it is audio lost, so it is short; the rest
    /// give a Bluetooth route about two seconds to finish changing.
    static let delays: [Duration] = [100, 150, 300, 500, 500, 500].map { .milliseconds($0) }
    static let stablePeriod: Duration = .seconds(2)

    private var used = 0
    private var lastStart: ContinuousClock.Instant?

    mutating func engineStopped(at now: ContinuousClock.Instant) {
        if let lastStart, now - lastStart < Self.stablePeriod { return }
        used = 0
    }

    /// Nil once the attempts have run out.
    mutating func nextDelay() -> Duration? {
        guard used < Self.delays.count else { return nil }
        defer { used += 1 }
        return Self.delays[used]
    }

    mutating func engineStarted(at now: ContinuousClock.Instant) {
        lastStart = now
    }
}

/// Restarts the microphone engine after iOS stopped it for a hardware change.
/// It decides when to try; what a restart does belongs to `AudioRecorder`.
@MainActor
final class EngineRestarter {
    private let sleep: @MainActor (Duration) async -> Void
    private let now: () -> ContinuousClock.Instant
    private var budget = EngineRestartBudget()
    private var isInterrupted = false
    private var task: Task<Void, Never>? {
        didSet {
            if (oldValue == nil) != (task == nil) { onPendingChanged?(isPending) }
        }
    }

    var onPendingChanged: ((Bool) -> Void)?
    /// A restart is waiting or being retried.
    var isPending: Bool { task != nil }

    init(
        sleep: @escaping @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) },
        now: @escaping () -> ContinuousClock.Instant = { .now }
    ) {
        self.sleep = sleep
        self.now = now
    }

    /// Any number of calls while a restart is pending are one restart. Ignored
    /// during an interruption: the microphone belongs to the call, and the
    /// interruption's own handling decides what comes back after it.
    func engineStopped(
        restart: @escaping @MainActor () throws -> Void,
        gaveUp: @escaping @MainActor () -> Void
    ) {
        guard task == nil, !isInterrupted else { return }
        budget.engineStopped(at: now())
        task = Task { [weak self] in
            // Cancelled first: a restart cancelled before it ran must not
            // spend an attempt of the one that replaced it.
            while !Task.isCancelled, let delay = self?.budget.nextDelay() {
                await self?.sleep(delay)
                // Whoever cancelled owns the engine now, and may already have
                // scheduled another restart, so nothing here is touched.
                guard let self, !Task.isCancelled else { return }
                do {
                    try restart()
                    self.budget.engineStarted(at: self.now())
                    self.task = nil
                    return
                } catch {
                    continue
                }
            }
            guard let self, !Task.isCancelled else { return }
            // Still pending while the owner cleans up, which keeps the app
            // awake for it in the background.
            gaveUp()
            if !Task.isCancelled { self.task = nil }
        }
    }

    /// Returns once no restart is pending: it worked, gave up or was cancelled.
    func settled() async {
        while let task { await task.value }
    }

    /// The engine was opened on purpose, for standby or a new recording. Its
    /// attempts are its own, and a microphone that opened is not interrupted,
    /// which matters because iOS does not promise an end for every
    /// interruption.
    func openedOnPurpose() {
        budget = EngineRestartBudget()
        isInterrupted = false
    }

    func cancel() {
        task?.cancel()
        task = nil
    }

    /// - Parameter report: tells the owner, before the pending restart is
    ///   dropped. Standby waiting for one was running as far as the user is
    ///   concerned, and is only brought back after the call if it reads so.
    func interruptionBegan(report: () -> Void) {
        isInterrupted = true
        report()
        cancel()
    }

    func interruptionEnded() {
        isInterrupted = false
    }
}
