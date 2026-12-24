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
        stored.sessionID == sessionID && (stored.recoveryCount ?? 0) != recoveryCount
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
    /// should take it over now. An `uploading` session with a recent sign of
    /// life is a Retry the keyboard has just asked this launch for.
    static func isLeftover(_ record: SessionRecord, heartbeat: Date?, now: Date = Date()) -> Bool {
        guard isAppWork(record) else { return false }
        let age = now.timeIntervalSince(max(heartbeat ?? .distantPast, record.updatedAt))
        guard age <= SessionExpiryPolicy.pendingUserActionWindow else { return false }
        return record.state != .uploading || age > SessionHeartbeat.timeout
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
        case abandoned
    }

    /// Three beats.
    static let confirmation: TimeInterval = 6

    private var suspicion: (sessionID: UUID, heartbeat: Date, since: TimeInterval)?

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
            return .alive
        }
        guard let suspicion, suspicion.sessionID == record.sessionID, suspicion.heartbeat == heartbeat else {
            suspicion = (record.sessionID, heartbeat, uptime)
            return .suspected
        }
        return uptime - suspicion.since >= Self.confirmation ? .abandoned : .suspected
    }
}

/// The app's side: touches the session's file for as long as it works on it.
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
    private var timer: DispatchSourceTimer?

    init(store: SharedStore, interval: TimeInterval = SessionHeartbeat.interval) {
        self.store = store
        self.interval = interval
    }

    deinit { timer?.cancel() }

    /// Call after saving the session in a working state: saving it in any
    /// other deletes the file, and the beating ends with it.
    func start(for id: UUID) {
        // Without the file nobody can judge this session, which is safe: it
        // falls back to expiry.
        guard store.startHeartbeat(for: id) else { return stop() }
        let next = DispatchSource.makeTimerSource(queue: queue)
        next.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(250))
        next.setEventHandler { [store, weak next] in
            if !store.beat(for: id) { next?.cancel() }
        }
        replaceTimer(with: next)
        next.resume()
    }

    /// Stops beating and leaves the file: a session that was saved as finished
    /// has none, and one that was not is now abandoned.
    func stop() { replaceTimer(with: nil) }

    private func replaceTimer(with next: DispatchSourceTimer?) {
        lock.lock()
        defer { lock.unlock() }
        timer?.cancel()
        timer = next
    }
}
