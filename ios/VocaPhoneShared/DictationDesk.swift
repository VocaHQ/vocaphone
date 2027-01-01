import Foundation

/// Who has what in the app, and so what each session may touch.
///
/// There is one recorder, one gateway stream, one early decoder and one
/// session on screen, and two sessions can want them at once: a Retry, a new
/// recording, and one that is still being transcribed. Every such meeting is
/// decided here:
///
/// | The other session is | a Retry | a new recording | what becomes of the other |
/// | --- | --- | --- | --- |
/// | starting | refused | refused | nothing |
/// | recording | refused | refused | nothing |
/// | stopping, uploading, transcribing | refused | starts, and takes the capture | goes on from its own file; back to Retry once the new one is transcribed |
/// | ready, failed or ended | starts | starts | nothing |
///
/// A refusal writes nothing: a write would make the refused session the most
/// recent, and put it on screen over the one at work.
struct DictationDesk: Equatable {
    /// Whose microphone is being opened.
    var starting: UUID?
    /// Whose recording is running.
    var recording: SessionClaim?
    /// Who the recorder was last started for. The stream and the early decoder
    /// opened with it hold this session's words, and nobody else's.
    var capture: SessionClaim?
    /// Who is being transcribed.
    var pipeline: SessionClaim?

    /// The session at work, which is the one on screen and the one Finish, the
    /// time limit and Cancel are about.
    var current: UUID? { recording?.sessionID ?? starting ?? pipeline?.sessionID }

    func isAtWork(_ id: UUID) -> Bool {
        [recording?.sessionID, starting, pipeline?.sessionID].contains(id)
    }

    func mayShow(_ id: UUID) -> Bool { current == nil || current == id }

    /// Only with nobody else at work. A session's own superseded attempt is not
    /// somebody else: see ``superseded(by:)``.
    func admitsRetry(_ claim: SessionClaim) -> Bool {
        guard pipeline != claim else { return false }
        return [recording?.sessionID, starting, pipeline?.sessionID].allSatisfy { $0 == nil || $0 == claim.sessionID }
    }

    func admitsRecording(_ id: UUID) -> Bool {
        (recording == nil || recording?.sessionID == id) && (starting == nil || starting == id)
    }

    /// Whether the stream, the decoder and the recorder hold what `claim` said.
    func ownsCapture(_ claim: SessionClaim) -> Bool { capture == claim }

    /// An attempt at the same session that was taken over and is still going.
    /// It has to be stood down before `claim` begins.
    func superseded(by claim: SessionClaim) -> SessionClaim? {
        [recording, pipeline].compactMap { $0 }.first { $0.wasTakenOver(by: claim) }
    }

    /// Whose transcription ends when `claim`'s begins, to be settled as a Retry.
    func displaced(by claim: SessionClaim) -> SessionClaim? {
        pipeline?.sessionID == claim.sessionID ? nil : pipeline
    }

    /// A dictation Siri or the Action button asked for and nobody has taken up:
    /// they only save one and open vocaphone, with no link to say which. The
    /// keyboard's come with a link, and some it records itself. Only the newest
    /// thing asked for, whichever session was written last: anything newer means
    /// the user has moved on. While another records it is found all the same, to
    /// be refused now and not to open the microphone later.
    func requestToStart(in recent: [SessionRecord], now: Date = Date()) -> UUID? {
        guard starting == nil, let newest = recent.max(by: { $0.creationOrder < $1.creationOrder }),
              newest.isFromShortcut, newest.claimedAt == nil,
              [.launchingApp, .awaitingReturn].contains(newest.state),
              !SessionExpiryPolicy.isStale(newest, now: now)
        else { return nil }
        return newest.sessionID
    }

    /// What becomes of a recording that ended without its recorder knowing.
    enum RecordingEnd: Equatable {
        /// Thrown away: cancelled, expired, or with no record left. No Retry
        /// can reach it, so the audio goes with it.
        case discard
        /// To be transcribed, now or by Retry.
        case keep
    }

    /// Set once the running recording is over according to `store`, and only the
    /// recorder does not know yet. One that cannot be read may still be wanted.
    func endOfRecording(in store: SharedStore) -> RecordingEnd? {
        guard starting == nil, let recording else { return nil }
        do {
            guard let stored = try store.load(recording.sessionID) else { return .discard }
            if stored.state.isTerminal { return .discard }
            return stored.state != .recording || recording.wasTakenOver(in: stored) ? .keep : nil
        } catch {
            return nil
        }
    }

    /// Whether `file` may go now that `record` is settled: only a session's own
    /// recording, and only while the session is still the one that read it.
    static func mayDelete(_ file: URL, of record: SessionRecord, stored: SessionRecord?) -> Bool {
        guard file.lastPathComponent == record.localAudioReference else { return false }
        return stored.map { !SessionClaim(record).wasTakenOver(in: $0) } ?? true
    }
}

/// The app's one line of status, and which session it is about.
///
/// An older dictation can finish or fail while a newer one records. What it has
/// to say is kept for when that dictation is the one on screen.
struct StatusLine: Equatable {
    private(set) var text: String?
    private var held: Held?

    private struct Held: Equatable {
        let sessionID: UUID
        let text: String
    }

    /// About the app, or about the session on screen.
    mutating func say(_ text: String?) { self.text = text }

    mutating func say(_ text: String, about id: UUID, onScreen: Bool) {
        if onScreen {
            self.text = text
            if held?.sessionID == id { held = nil }
        } else {
            held = Held(sessionID: id, text: text)
        }
    }

    /// `id` takes the screen from another session, whose text goes with it.
    mutating func show(_ id: UUID) {
        text = held?.sessionID == id ? held?.text : nil
        if held?.sessionID == id { held = nil }
    }
}
