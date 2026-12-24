import Foundation

/// The right to work on a session, as it was when the work began.
///
/// A process that looked dead and was not — suspended past its background
/// time, say — wakes up holding one of these. If the session has been taken
/// over since, everything it still wants to write belongs to nobody.
struct SessionClaim: Equatable, Sendable {
    let sessionID: UUID
    private let recoveryCount: Int

    init(_ record: SessionRecord) {
        sessionID = record.sessionID
        recoveryCount = record.recoveryCount ?? 0
    }

    func wasTakenOver(in stored: SessionRecord) -> Bool {
        wasTakenOver(by: SessionClaim(stored))
    }

    /// Whether `newer` is for the same session after it was taken from this
    /// one. Work under this claim has to stop before `newer` begins: both would
    /// otherwise use the one recorder, decoder and gateway stream.
    func wasTakenOver(by newer: SessionClaim) -> Bool {
        newer.sessionID == sessionID && newer.recoveryCount != recoveryCount
    }
}

/// A session vocaphone was recording or transcribing when iOS ended it.
///
/// Nothing moved such a session on until ``SessionExpiryPolicy`` did, ten or
/// more minutes later: every keyboard adopted it, the dictation surface stood
/// where the keys should be, and the only way out was the Cancel that threw
/// the recording away. The app now touches a file while it works
/// (``SessionHeartbeat``), and a keyboard that sees it stop turns the session
/// into a failure with Retry, over keys that work.
///
/// Sessions the keyboard records itself have their own heartbeat, in
/// `KeyboardDictation`.
enum AbandonedSession {
    static let errorCode = "dictation_interrupted"

    /// States in which vocaphone is running for this session.
    static let workingStates: Set<SessionState> = [.recording, .finalizing, .uploading, .transcribing]

    static func isAppWork(_ record: SessionRecord) -> Bool {
        record.capturedInKeyboard != true && workingStates.contains(record.state)
    }

    /// Whether a relaunched app, which knows it is not working on `record`,
    /// should take it over now. Not one whose Retry the keyboard has just asked
    /// this launch for, which only `retryRequestedAt` can tell from an upload
    /// that was cut off a moment ago.
    static func isLeftover(_ record: SessionRecord, heartbeat: Date?, now: Date = Date()) -> Bool {
        guard isAppWork(record) else { return false }
        let age = now.timeIntervalSince(max(heartbeat ?? .distantPast, record.updatedAt))
        guard age <= SessionExpiryPolicy.pendingUserActionWindow else { return false }
        return !isRequestedRetry(record, now: now)
    }

    private static func isRequestedRetry(_ record: SessionRecord, now: Date) -> Bool {
        guard record.state == .uploading, let requested = record.retryRequestedAt else { return false }
        return abs(now.timeIntervalSince(requested)) <= SessionHeartbeat.timeout
    }

    /// How long a working app may spend in one state before it counts as hung.
    /// The heartbeat says only that the process runs, so without a limit an app
    /// stuck for good would hold the keys for good. A recording has a longest
    /// length; for the rest, three times what expiry allows with no heartbeat.
    static func workLimit(for state: SessionState) -> TimeInterval {
        state == .recording ? SessionExpiryPolicy.captureWindow : 3 * SessionExpiryPolicy.processingWindow
    }

    /// Settles a session whose transcription was displaced by another's, so it
    /// does not wait in `uploading` for nobody. Only the attempt that was
    /// displaced: one that got further, ended, was taken over since or has a
    /// newer Retry waiting for the app is left as it is.
    static func returnToRetry(_ claim: SessionClaim, in store: SharedStore, now: Date = Date()) {
        guard let stored = try? store.load(claim.sessionID), isAppWork(stored),
              SessionClaim(stored) == claim, stored.retryRequestedAt == nil
        else { return }
        _ = recover(stored, in: store, now: now)
    }

    /// The session a keyboard that knows of none should show: the recording in
    /// progress, if vocaphone is making one. Otherwise the most recent, which
    /// alone would be wrong: anything written to an older session in the
    /// meantime makes that one the most recent, and leaves the recording with
    /// no Finish.
    ///
    /// A microphone test is no keyboard's business, and does not stand in front
    /// of a dictation that is.
    static func sessionToAdopt(in store: SharedStore, now: Date = Date()) throws -> SessionRecord? {
        guard let mostRecent = try store.mostRecent() else { return nil }
        func isTest(_ record: SessionRecord) -> Bool { record.sourceDocumentID == SessionOrigin.microphoneTest }
        if mostRecent.state == .recording, !isTest(mostRecent) { return mostRecent }
        let recent = try store.recent(limit: 6, where: { !isTest($0) })
        let newest = recent.first ?? mostRecent
        let running = recent.first { record in
            guard record.state == .recording, isAppWork(record),
                  let heartbeat = store.lastHeartbeat(for: record.sessionID)
            else { return false }
            return abs(now.timeIntervalSince(heartbeat)) <= SessionHeartbeat.timeout
        }
        return running ?? newest
    }

    /// Takes the session over: Retry when there is audio to send, ended when
    /// there is not. Only over the copy the decision was made from, so work
    /// that finished in the meantime wins. Returns the session as it now is.
    static func recover(
        _ record: SessionRecord,
        in store: SharedStore,
        now: Date = Date()
    ) -> SessionRecord {
        var recovered = record
        let audio = store.pendingAudioURL(for: record)
        do {
            if let audio, RecordingWAV.hasAudio(at: audio) {
                if recovered.state == .recording { try recovered.transition(to: .finalizing, now: now) }
                recovered.error = SessionFailure(
                    code: errorCode,
                    message: "vocaphone stopped before this dictation finished. "
                        + "Retry to transcribe what was recorded.",
                    recoverable: true
                )
                if recovered.recordedSeconds == nil { recovered.recordedSeconds = RecordingWAV.seconds(at: audio) }
                try recovered.transition(
                    to: recovered.state == .transcribing
                        ? .transcriptionFailedRecoverable : .uploadFailedRecoverable,
                    now: now
                )
            } else {
                try recovered.transition(to: .expired, now: now)
            }
            recovered.retryRequestedAt = nil
            recovered.recoveryCount = (record.recoveryCount ?? 0) + 1
            let saved = try store.save(recovered, expectingRevision: record.revision)
            DiagnosticLog.record(.operationFailed, metadata: .reason(.orphanRecovered))
            return saved
        } catch SharedStoreError.revisionConflict {
            return (try? store.load(record.sessionID)) ?? record
        } catch {
            return record
        }
    }
}

/// The keyboard's side: decides that vocaphone is gone, slowly.
///
/// Wrongly taking a session from a working app costs more than waiting, so it
/// takes two things: a last beat older than ``SessionHeartbeat/timeout``, and
/// that same beat still being the last after watching for a few more. The
/// second covers a phone that has just woken, or whose clock was set, where the
/// first look finds an old date from an app about to beat again.
struct AppSessionWatch {
    enum Verdict: Equatable {
        /// Not the app's work, or no heartbeat to judge by. Expiry decides.
        case unknown
        case alive
        /// Looks dead. Not yet to be taken over, and not to be expired either:
        /// expiry would end a session that is about to become a Retry.
        case suspected
        /// Gone, or running and past ``AbandonedSession/workLimit(for:)``.
        case abandoned

        /// Whether ``SessionExpiryPolicy`` still has a say. Its clock is the
        /// last save, and long work saves nothing.
        var leavesExpiryInCharge: Bool { self != .alive && self != .suspected }
    }

    /// Three beats.
    static let confirmation: TimeInterval = 6

    private var suspicion: (sessionID: UUID, heartbeat: Date, since: TimeInterval)?

    /// Call when the keyboard goes away. Time it did not spend looking is not
    /// time watched, and the next appearance starts over.
    mutating func stopWatching() { suspicion = nil }

    /// - Parameter uptime: a clock that stops while the phone sleeps, as the
    ///   app's beats do.
    mutating func verdict(
        for record: SessionRecord,
        heartbeat: Date?,
        now: Date = Date(),
        uptime: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) -> Verdict {
        guard AbandonedSession.isAppWork(record), let heartbeat,
              now.timeIntervalSince(heartbeat) <= SessionExpiryPolicy.pendingUserActionWindow
        else {
            suspicion = nil
            return .unknown
        }
        // Either way round: a beat from the future is a clock that was moved,
        // and a living app corrects it within two seconds.
        guard abs(now.timeIntervalSince(heartbeat)) > SessionHeartbeat.timeout else {
            suspicion = nil
            return now.timeIntervalSince(record.updatedAt) > AbandonedSession.workLimit(for: record.state)
                ? .abandoned : .alive
        }
        guard let suspicion, suspicion.sessionID == record.sessionID, suspicion.heartbeat == heartbeat else {
            suspicion = (record.sessionID, heartbeat, uptime)
            return .suspected
        }
        return uptime - suspicion.since >= Self.confirmation ? .abandoned : .suspected
    }
}

/// The app's side: touches a session's file for as long as it works on it. One
/// timer a session, since a new recording can start while the last one is still
/// being transcribed, and a keyboard may be watching either.
///
/// On a queue of its own, so neither a busy main actor nor a model decoding on
/// every cooperative thread can hold it up. It says the process is running,
/// not that the work is getting anywhere; that is all a slow model load or a
/// long transcription can honestly say.
final class SessionHeartbeat: @unchecked Sendable {
    static let interval: TimeInterval = 2
    /// Fifteen missed beats.
    static let timeout: TimeInterval = 30

    private let store: SharedStore
    private let interval: TimeInterval
    private let queue = DispatchQueue(label: "com.vocahq.vocaphone.session-heartbeat", qos: .userInitiated)
    private let lock = NSLock()
    private var timers: [UUID: DispatchSourceTimer] = [:]

    init(store: SharedStore, interval: TimeInterval = SessionHeartbeat.interval) {
        self.store = store
        self.interval = interval
    }

    deinit { timers.values.forEach { $0.cancel() } }

    /// Call after saving the session in a working state: saving it in any
    /// other deletes the file, and the beating ends with it.
    func start(for id: UUID) {
        // Without the file nobody can judge this session, which is safe: it
        // falls back to expiry.
        guard store.startHeartbeat(for: id) else { return stop(for: id) }
        let next = DispatchSource.makeTimerSource(queue: queue)
        next.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(250))
        next.setEventHandler { [store, weak next] in
            if !store.beat(for: id) { next?.cancel() }
        }
        replaceTimer(for: id, with: next)
        next.resume()
    }

    /// Stops beating and leaves the file: a session that was saved as finished
    /// has none, and one that was not is now abandoned.
    func stop(for id: UUID) { replaceTimer(for: id, with: nil) }

    private func replaceTimer(for id: UUID, with next: DispatchSourceTimer?) {
        lock.lock()
        defer { lock.unlock() }
        timers[id]?.cancel()
        timers[id] = next
    }
}
