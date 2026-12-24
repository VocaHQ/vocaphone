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

    /// Whether `file` may go now that `record` is settled: only a session's own
    /// recording, and only while the session is still the one that read it.
    static func mayDelete(_ file: URL, of record: SessionRecord, stored: SessionRecord?) -> Bool {
        guard file.lastPathComponent == record.localAudioReference else { return false }
        return stored.map { !SessionClaim(record).wasTakenOver(in: $0) } ?? true
    }
}
