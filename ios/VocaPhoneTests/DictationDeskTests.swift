import Foundation
import Testing

/// Every way a Retry, a new recording and a displaced session can meet.
struct DictationDeskTests {
    private enum Phase: CaseIterable { case idle, starting, recording, stopping, uploading, ready }

    private let mine = SessionRecord()
    private let other = SessionRecord()

    private func takenOver(_ record: SessionRecord) -> SessionRecord {
        var record = record
        record.recoveryCount = (record.recoveryCount ?? 0) + 1
        return record
    }

    private func desk(_ record: SessionRecord, _ phase: Phase) -> DictationDesk {
        let claim = SessionClaim(record)
        switch phase {
        case .idle: return DictationDesk()
        case .starting: return DictationDesk(starting: record.sessionID)
        case .recording: return DictationDesk(recording: claim, capture: claim)
        // The microphone is free again, and the stream is still this one's.
        case .stopping, .uploading: return DictationDesk(capture: claim, pipeline: claim)
        case .ready: return DictationDesk(capture: claim)
        }
    }

    @Test func aRetryStartsOnlyWithNobodyElseAtWork() {
        let claim = SessionClaim(mine)
        for phase in Phase.allCases {
            let desk = desk(other, phase)
            #expect(desk.admitsRetry(claim) == [.idle, .ready].contains(phase))
            // Whatever is decided, the other's words are out of reach.
            #expect(!desk.ownsCapture(claim))
        }
    }

    @Test func aRecordingStartsUnlessAnotherHasTheMicrophone() {
        for phase in Phase.allCases {
            let admitted = desk(other, phase).admitsRecording(mine.sessionID)
            #expect(admitted == ![.starting, .recording].contains(phase))
        }
    }

    @Test func theSessionAtWorkIsTheOneOnScreen() {
        for phase in Phase.allCases {
            let desk = desk(other, phase)
            let working = ![.idle, .ready].contains(phase)
            #expect(desk.current == (working ? other.sessionID : nil))
            #expect(desk.isAtWork(other.sessionID) == working)
            #expect(desk.mayShow(other.sessionID))
            #expect(desk.mayShow(mine.sessionID) == !working)
        }
    }

    /// The new recording takes the recorder, stream and decoder; the one still
    /// being transcribed keeps only its file, and is settled when the new one's
    /// transcription begins.
    @Test func aNewRecordingTakesTheCaptureFromOneBeingTranscribed() {
        let old = SessionClaim(other)
        let new = SessionClaim(mine)
        var desk = desk(other, .uploading)

        desk.starting = mine.sessionID
        #expect(desk.current == mine.sessionID)
        #expect(!desk.mayShow(other.sessionID))
        #expect(desk.ownsCapture(old))

        desk.starting = nil
        desk.recording = new
        desk.capture = new
        #expect(!desk.ownsCapture(old))
        #expect(desk.ownsCapture(new))
        #expect(desk.current == mine.sessionID)
        #expect(!desk.admitsRetry(old))

        desk.recording = nil
        #expect(desk.displaced(by: new) == old)
        #expect(desk.superseded(by: new) == nil)
        desk.pipeline = new
        #expect(desk.displaced(by: new) == nil)
    }

    /// A Retry of a session taken from this app, whose first attempt is still
    /// going: let in, once that attempt is stood down, and never given its
    /// stream.
    @Test func aRetryReplacesItsOwnFirstAttempt() {
        let retry = SessionClaim(takenOver(mine))
        for phase in [Phase.recording, .stopping, .uploading] {
            let desk = desk(mine, phase)
            #expect(desk.admitsRetry(retry))
            #expect(desk.superseded(by: retry) == SessionClaim(mine))
            #expect(desk.displaced(by: retry) == nil)
            #expect(!desk.ownsCapture(retry))
        }
        // The same attempt again is a second tap.
        #expect(!desk(mine, .uploading).admitsRetry(SessionClaim(mine)))
    }

    @Test func aRecordingIsDeletedOnlyByItsOwnSession() {
        var record = mine
        record.localAudioReference = "mine.wav"
        let own = URL(fileURLWithPath: "/pending-audio/mine.wav")
        let others = URL(fileURLWithPath: "/pending-audio/other.wav")
        #expect(DictationDesk.mayDelete(own, of: record, stored: record))
        #expect(DictationDesk.mayDelete(own, of: record, stored: nil))
        #expect(!DictationDesk.mayDelete(others, of: record, stored: record))
        #expect(!DictationDesk.mayDelete(own, of: record, stored: takenOver(record)))
        record.localAudioReference = nil
        #expect(!DictationDesk.mayDelete(own, of: record, stored: record))
    }
}
