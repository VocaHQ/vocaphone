import Foundation
import Testing

/// Every way a Retry, a new recording and a displaced session can meet.
struct DictationDeskTests {
    private enum Phase: CaseIterable { case idle, starting, recording, stopping, uploading, ready }

    private let mine = SessionRecord()
    private let other = SessionRecord()
    private let root = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)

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

    // MARK: A request without a link

    private func request(at date: Date) throws -> SessionRecord {
        try ShortcutDictation.makeRequest(language: "en", style: "casual", now: date)
    }

    /// Siri or the Action button, while the last dictation is transcribed.
    @Test func aRequestIsFoundBehindTheSessionAtWork() throws {
        let now = Date()
        let old = SessionRecord(now: now - 30)
        let request = try request(at: now)
        // The older one can well have been written last.
        for recent in [[request, old], [old, request]] {
            #expect(desk(old, .uploading).requestToStart(in: recent, now: now) == request.sessionID)
            #expect(desk(old, .idle).requestToStart(in: recent, now: now) == request.sessionID)
            #expect(desk(old, .recording).requestToStart(in: recent, now: now) == request.sessionID)
            #expect(desk(old, .starting).requestToStart(in: recent, now: now) == nil)
        }
    }

    /// Dates are stored in whole seconds, and the older session can well have
    /// been written last.
    @Test func requestsOfOneSecondKeepTheirOrder() throws {
        let store = SharedStore(rootOverride: root)
        defer { try? FileManager.default.removeItem(at: root) }
        let second = Date(timeIntervalSinceReferenceDate: Date().timeIntervalSinceReferenceDate.rounded(.down))
        let old = try store.save(SessionRecord(now: second + 0.1))
        let first = try store.save(request(at: second + 0.3))
        let last = try store.save(request(at: second + 0.6))
        #expect(old.createdAt == last.createdAt)
        func found() throws -> [UUID?] {
            let recent = try store.recent(limit: 8)
            return [recent, recent.reversed()].map { desk(old, .uploading).requestToStart(in: $0, now: second + 1) }
        }
        #expect(try found() == [last.sessionID, last.sessionID])
        // The user has changed their mind. The one before does not come back.
        var canceled = last
        try canceled.transition(to: .canceled)
        try store.save(canceled)
        #expect(try store.load(first.sessionID)?.state == .launchingApp)
        #expect(try found() == [nil, nil])
    }

    private func startedRecording(in store: SharedStore) throws -> SessionRecord {
        var record = SessionRecord()
        try record.transition(to: .launchingApp)
        try record.transition(to: .recording)
        record.localAudioReference = record.sessionID.uuidString + ".wav"
        record = try store.save(record)
        let file = try #require(store.pendingAudioURL(for: record))
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try Data([1]).write(to: file)
        return record
    }

    /// Ended by its keyboard, with the recorder still going and a start that
    /// failed on screen. Only what Retry can still use is kept.
    @Test func aRecordingEndedElsewhereIsNoticed() throws {
        let store = SharedStore(rootOverride: root)
        defer { try? FileManager.default.removeItem(at: root) }
        let ends: [(SessionState, DictationDesk.RecordingEnd)] = [
            (.finalizing, .keep), (.canceled, .discard), (.expired, .discard),
        ]
        for (state, end) in ends {
            let running = try startedRecording(in: store)
            let recording = desk(running, .recording)
            #expect(recording.endOfRecording(in: store) == nil)

            var ended = running
            try ended.transition(to: state)
            try store.save(ended)
            var failed = try request(at: Date())
            try failed.transition(to: .canceled)
            try store.save(failed)
            #expect(recording.endOfRecording(in: store) == end)
            #expect(desk(running, .uploading).endOfRecording(in: store) == nil)
            // A start under way settles it itself.
            var starting = recording
            starting.starting = failed.sessionID
            #expect(starting.endOfRecording(in: store) == nil)

            // Nor is one with no record left to finish.
            guard end == .discard else { continue }
            try store.delete(running.sessionID)
            #expect(recording.endOfRecording(in: store) == .discard)
        }
    }

    @Test func aRecordingTakenOverIsKeptOnlyForRetry() throws {
        let store = SharedStore(rootOverride: root)
        defer { try? FileManager.default.removeItem(at: root) }
        var running = try startedRecording(in: store)
        let recording = desk(running, .recording)
        running.recoveryCount = 1
        try running.transition(to: .finalizing)
        try running.transition(to: .uploadFailedRecoverable)
        running = try store.save(running)
        #expect(recording.endOfRecording(in: store) == .keep)
        try running.transition(to: .expired)
        try store.save(running)
        #expect(recording.endOfRecording(in: store) == .discard)
    }

    @Test func aDiscardedSessionsAudioIsDeleted() throws {
        let store = SharedStore(rootOverride: root)
        defer { try? FileManager.default.removeItem(at: root) }
        func isKept(_ path: [SessionState], inKeyboard: Bool = false) throws -> Bool {
            var record = try startedRecording(in: store)
            record.capturedInKeyboard = inKeyboard ? true : nil
            for state in path { try record.transition(to: state) }
            record = try store.save(record)
            store.deleteAudioOfDiscardedSession(record.sessionID)
            let file = try #require(store.pendingAudioURL(for: record))
            return FileManager.default.fileExists(atPath: file.path)
        }
        #expect(try !isKept([.canceled]))
        #expect(try !isKept([.expired]))
        #expect(try !isKept([.finalizing, .uploadFailedRecoverable, .expired]))
        #expect(try isKept([]))
        #expect(try isKept([.finalizing]))
        #expect(try isKept([.finalizing, .uploadFailedRecoverable]))
        // The keyboard's own recording is the keyboard's to delete.
        #expect(try isKept([.canceled], inKeyboard: true))
    }

    /// With a failed or cancelled start on screen there was no polling at all,
    /// and one lost signal left the microphone open.
    @Test func theRecorderIsWatchedWhateverIsOnScreen() {
        for state in [SessionState.canceled, .completed, .expired, nil] {
            #expect(SessionPollingPolicy.interval(for: state) == nil)
            #expect(SessionPollingPolicy.interval(for: state, isRecording: true) != nil)
        }
    }

    @Test func aRequestThatIsOverIsNotStarted() throws {
        let now = Date()
        let working = desk(other, .uploading)
        let before = try request(at: other.createdAt - 10)
        #expect(working.requestToStart(in: [other, before], now: now) == nil)

        var claimed = try request(at: now + 1)
        claimed.claimedAt = now + 1
        var canceled = try request(at: now + 1)
        try canceled.transition(to: .canceled)
        #expect(working.requestToStart(in: [claimed, other], now: now + 2) == nil)
        #expect(working.requestToStart(in: [canceled, other], now: now + 2) == nil)

        // The keyboard's own come with a link, or it records them itself.
        var keyboards = SessionRecord(now: now + 1)
        try keyboards.transition(to: .launchingApp)
        #expect(working.requestToStart(in: [keyboards, other], now: now + 2) == nil)

        let stale = try request(at: now + 1)
        let later = now + SessionExpiryPolicy.handoffWindow + 5
        #expect(working.requestToStart(in: [stale, other], now: later) == nil)
    }

    // MARK: The status line

    @Test func anOlderDictationsNewsWaitsUntilItIsOnScreen() {
        var line = StatusLine()
        line.say("Recording.")
        line.say("Upload failed.", about: other.sessionID, onScreen: false)
        #expect(line.text == "Recording.")
        // Another session's text is neither this one's nor kept on screen.
        line.show(mine.sessionID)
        #expect(line.text == nil)
        line.show(other.sessionID)
        #expect(line.text == "Upload failed.")
        // Said once.
        line.show(mine.sessionID)
        line.show(other.sessionID)
        #expect(line.text == nil)
    }

    @Test func newsOnScreenReplacesWhatWasHeld() {
        var line = StatusLine()
        line.say("Uploading.", about: other.sessionID, onScreen: false)
        line.say("Transcript ready.", about: other.sessionID, onScreen: true)
        #expect(line.text == "Transcript ready.")
        line.say(nil)
        line.show(other.sessionID)
        #expect(line.text == nil)
    }
}
