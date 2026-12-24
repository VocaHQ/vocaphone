import Testing

@MainActor
struct EngineRestarterTests {
    private struct StartFailure: Error {}

    @MainActor
    private final class Harness {
        var clock = ContinuousClock.now
        var delays: [Duration] = []
        var restarts = 0
        var failures = 0
        var gaveUp = 0
        var pendingChanges: [Bool] = []
        var wasPendingWhenGivingUp = false
        private(set) var restarter: EngineRestarter!

        init() {
            restarter = EngineRestarter(
                sleep: { [unowned self] delay in
                    delays.append(delay)
                    clock += delay
                    await Task.yield()
                },
                now: { [unowned self] in MainActor.assumeIsolated { clock } }
            )
            restarter.onPendingChanged = { [unowned self] in pendingChanges.append($0) }
        }

        func stop() {
            restarter.engineStopped(
                restart: { [unowned self] in
                    restarts += 1
                    if failures > 0 {
                        failures -= 1
                        throw StartFailure()
                    }
                },
                gaveUp: { [unowned self] in
                    gaveUp += 1
                    wasPendingWhenGivingUp = restarter.isPending
                }
            )
        }

        /// Long enough for every attempt there could be.
        func settle() async {
            for _ in 0..<200 { await Task.yield() }
        }
    }

    @Test func aBurstOfNotificationsIsOneRestart() async {
        let harness = Harness()
        for _ in 0..<5 { harness.stop() }
        #expect(harness.restarter.isPending)
        await harness.settle()
        #expect(harness.restarts == 1)
        #expect(!harness.restarter.isPending)
        #expect(harness.gaveUp == 0)
        #expect(harness.pendingChanges == [true, false])
    }

    @Test func aFailedStartIsRetried() async {
        let harness = Harness()
        harness.failures = 2
        harness.stop()
        await harness.settle()
        #expect(harness.restarts == 3)
        #expect(harness.delays == Array(EngineRestartBudget.delays.prefix(3)))
        #expect(harness.gaveUp == 0)
    }

    @Test func itGivesUpOnceWhenNothingStarts() async {
        let harness = Harness()
        harness.failures = .max
        harness.stop()
        await harness.settle()
        #expect(harness.restarts == EngineRestartBudget.delays.count)
        #expect(harness.gaveUp == 1)
        // The background time is held until the owner has cleaned up.
        #expect(harness.wasPendingWhenGivingUp)
        #expect(!harness.restarter.isPending)
        #expect(harness.pendingChanges == [true, false])
    }

    /// The user finished or cancelled during the wait.
    @Test func nothingRestartsAfterACancel() async {
        let harness = Harness()
        harness.stop()
        harness.restarter.cancel()
        await harness.settle()
        #expect(harness.restarts == 0)
        #expect(harness.gaveUp == 0)
    }

    /// The cancelled restart must not run, or clear, the one that follows it.
    @Test func aNewRestartSurvivesTheCancelledOne() async {
        let harness = Harness()
        harness.stop()
        await Task.yield()
        harness.restarter.cancel()
        harness.stop()
        #expect(harness.restarter.isPending)
        await harness.settle()
        #expect(harness.restarts == 1)
        #expect(!harness.restarter.isPending)
    }

    @Test func nothingRestartsDuringAnInterruption() async {
        let harness = Harness()
        harness.stop()
        harness.restarter.interruptionBegan {}
        harness.stop()
        #expect(!harness.restarter.isPending)
        await harness.settle()
        #expect(harness.restarts == 0)
        #expect(harness.gaveUp == 0)

        harness.restarter.interruptionEnded()
        harness.stop()
        await harness.settle()
        #expect(harness.restarts == 1)
    }

    /// Each start succeeds and the engine dies again at once: it has to end in
    /// the audio-loss path, not go round for ever.
    @Test func anEngineThatKeepsDyingRunsOutOfAttempts() async {
        let harness = Harness()
        for _ in 0...EngineRestartBudget.delays.count {
            harness.stop()
            await harness.settle()
        }
        #expect(harness.restarts == EngineRestartBudget.delays.count)
        #expect(harness.gaveUp == 1)
    }

    @Test func anEngineThatKeptRunningEarnsItsAttemptsBack() async {
        let harness = Harness()
        for _ in 0..<(EngineRestartBudget.delays.count * 2) {
            harness.stop()
            await harness.settle()
            harness.clock += EngineRestartBudget.stablePeriod
        }
        #expect(harness.gaveUp == 0)
        #expect(harness.delays.allSatisfy { $0 == EngineRestartBudget.delays[0] })
    }

    /// Standby is brought back after a call only if it was active when the call
    /// came, and one waiting for its microphone was.
    @Test func anInterruptionIsReportedWhileTheRestartIsStillPending() async {
        let harness = Harness()
        harness.stop()
        var pendingWhenReported = false
        harness.restarter.interruptionBegan { pendingWhenReported = harness.restarter.isPending }
        #expect(pendingWhenReported)
        #expect(!harness.restarter.isPending)
        await harness.settle()
        #expect(harness.restarts == 0)
    }

    @Test func aRestartCancelledBeforeItRanSpendsNoAttempt() async {
        let harness = Harness()
        harness.stop()
        harness.restarter.cancel()
        harness.stop()
        await harness.settle()
        #expect(harness.delays == [EngineRestartBudget.delays[0]])
        #expect(harness.restarts == 1)
    }

    @Test func anEngineOpenedOnPurposeHasEveryAttempt() async {
        let harness = Harness()
        for _ in 0..<EngineRestartBudget.delays.count {
            harness.stop()
            await harness.settle()
        }
        harness.restarter.openedOnPurpose()
        harness.stop()
        await harness.settle()
        #expect(harness.gaveUp == 0)
        #expect(harness.delays.last == EngineRestartBudget.delays[0])
    }

    /// A dictation asked for while the microphone is changing waits for it.
    @Test func settledWaitsForTheRestart() async {
        let harness = Harness()
        harness.failures = 2
        harness.stop()
        await harness.restarter.settled()
        #expect(harness.restarts == 3)
        #expect(!harness.restarter.isPending)

        harness.failures = .max
        harness.stop()
        await harness.restarter.settled()
        #expect(harness.gaveUp == 1)

        harness.stop()
        harness.restarter.cancel()
        await harness.restarter.settled()
        #expect(!harness.restarter.isPending)
    }
}
