import AVFAudio
import Foundation
import Testing

/// vocaphone ended in the middle of a dictation, or only looked like it.
struct AbandonedSessionTests {
    private let root = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    private var store: SharedStore { SharedStore(rootOverride: root) }
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func record(_ state: SessionState, at date: Date? = nil) throws -> SessionRecord {
        var record = SessionRecord(now: date ?? now)
        let path: [SessionState] = [.launchingApp, .recording, .finalizing, .uploading, .transcribing]
        for step in path {
            try record.transition(to: step, now: date ?? now)
            if step == state { break }
        }
        return record
    }

    /// A session with a second of audio in a file its writer never closed.
    private func recording(_ state: SessionState) throws -> SessionRecord {
        var record = try record(state)
        record.localAudioReference = "\(record.sessionID.uuidString.lowercased()).wav"
        let url = try #require(store.pendingAudioURL(for: record))
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try Self.writeUnfinishedWAV(to: url, seconds: 1)
        return try store.save(record)
    }

    /// The bytes on disk while `AVAudioFile` still has the file open are the
    /// bytes a kill leaves.
    private static func writeUnfinishedWAV(to url: URL, seconds: Double) throws {
        // `AVAudioFile` picks the container by extension, so this has to be .wav.
        let open = url.deletingPathExtension().appendingPathExtension("open.wav")
        let file = try AVAudioFile(
            forWriting: open,
            settings: [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: 16_000,
                AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false,
            ],
            commonFormat: .pcmFormatFloat32,
            interleaved: false
        )
        let frames = AVAudioFrameCount(seconds * 16_000)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames))
        buffer.frameLength = frames
        for index in 0..<Int(frames) { buffer.floatChannelData![0][index] = index.isMultiple(of: 2) ? 0.5 : -0.5 }
        try file.write(from: buffer)
        try FileManager.default.copyItem(at: open, to: url)
        withExtendedLifetime(file) {}
        try FileManager.default.removeItem(at: open)
    }

    // MARK: Deciding

    @Test func aFreshHeartbeatIsAliveHoweverLongTheWorkTakes() throws {
        var watch = AppSessionWatch()
        for state in AbandonedSession.workingStates {
            // Nothing saved for nine minutes: a model loading, a long decode.
            let record = try record(state, at: now.addingTimeInterval(-540))
            #expect(watch.verdict(for: record, heartbeat: now.addingTimeInterval(-3), now: now, uptime: 0) == .alive)
        }
    }

    @Test func aStoppedHeartbeatIsBelievedOnlyAfterWatchingIt() throws {
        var watch = AppSessionWatch()
        let record = try record(.recording)
        let last = now.addingTimeInterval(-SessionHeartbeat.timeout - 1)
        #expect(watch.verdict(for: record, heartbeat: last, now: now, uptime: 100) == .suspected)
        #expect(watch.verdict(for: record, heartbeat: last, now: now + 5, uptime: 105) == .suspected)
        #expect(watch.verdict(for: record, heartbeat: last, now: now + 6, uptime: 106) == .abandoned)
    }

    /// The phone slept, or the app was held up: one beat clears it.
    @Test func aBeatWhileWatchingClearsTheSuspicion() throws {
        var watch = AppSessionWatch()
        let record = try record(.transcribing)
        let old = now.addingTimeInterval(-300)
        #expect(watch.verdict(for: record, heartbeat: old, now: now, uptime: 100) == .suspected)
        #expect(watch.verdict(for: record, heartbeat: now + 1, now: now + 2, uptime: 102) == .alive)
        // Stopping again starts the watch again.
        #expect(watch.verdict(for: record, heartbeat: now + 1, now: now + 60, uptime: 160) == .suspected)
    }

    /// The app's own beats stop while the phone sleeps, so sleep is not
    /// counted as watching.
    @Test func timeAsleepIsNotTimeSpentWatching() throws {
        var watch = AppSessionWatch()
        let record = try record(.transcribing)
        let last = now.addingTimeInterval(-60)
        #expect(watch.verdict(for: record, heartbeat: last, now: now, uptime: 100) == .suspected)
        #expect(watch.verdict(for: record, heartbeat: last, now: now + 600, uptime: 101) == .suspected)
    }

    @Test func aClockSetBackIsNotAliveForever() throws {
        var watch = AppSessionWatch()
        let record = try record(.recording)
        let future = now.addingTimeInterval(3_600)
        #expect(watch.verdict(for: record, heartbeat: future, now: now, uptime: 0) == .suspected)
        #expect(watch.verdict(for: record, heartbeat: future, now: now + 7, uptime: 7) == .abandoned)
    }

    @Test func nothingIsJudgedWithoutEvidenceOrOutsideTheAppsWork() throws {
        var watch = AppSessionWatch()
        let old = now.addingTimeInterval(-300)
        #expect(watch.verdict(for: try record(.recording), heartbeat: nil, now: now, uptime: 0) == .unknown)
        #expect(watch.verdict(for: try record(.launchingApp), heartbeat: old, now: now, uptime: 0) == .unknown)
        var keyboards = try record(.recording)
        keyboards.capturedInKeyboard = true
        #expect(watch.verdict(for: keyboards, heartbeat: old, now: now, uptime: 0) == .unknown)
        // Hours later it is expiry's.
        let ancient = now.addingTimeInterval(-SessionExpiryPolicy.pendingUserActionWindow - 1)
        #expect(watch.verdict(for: try record(.recording), heartbeat: ancient, now: now, uptime: 0) == .unknown)
    }

    @Test func aRelaunchedAppLeavesAFreshRetryAlone() throws {
        let recent = now.addingTimeInterval(-5)
        // A first upload cut off five seconds ago is not a request to retry.
        for state in AbandonedSession.workingStates {
            #expect(AbandonedSession.isLeftover(try record(state), heartbeat: recent, now: now))
        }
        var retry = try record(.uploading)
        retry.retryRequestedAt = now
        #expect(!AbandonedSession.isLeftover(retry, heartbeat: now, now: now + 5))
        #expect(AbandonedSession.isLeftover(retry, heartbeat: now, now: now + 31))
        #expect(!AbandonedSession.isLeftover(try record(.launchingApp), heartbeat: nil, now: now))
        #expect(!AbandonedSession.isLeftover(try record(.recording), heartbeat: nil, now: now + 3_601))
        var keyboards = try record(.recording)
        keyboards.capturedInKeyboard = true
        #expect(!AbandonedSession.isLeftover(keyboards, heartbeat: nil, now: now))
    }

    /// Reopening the keyboard is not the same as having watched all along.
    @Test func aKeyboardThatWentAwayStartsWatchingAgain() throws {
        var watch = AppSessionWatch()
        let record = try record(.transcribing)
        let last = now.addingTimeInterval(-60)
        #expect(watch.verdict(for: record, heartbeat: last, now: now, uptime: 100) == .suspected)
        watch.stopWatching()
        #expect(watch.verdict(for: record, heartbeat: last, now: now + 20, uptime: 120) == .suspected)
        #expect(watch.verdict(for: record, heartbeat: last, now: now + 26, uptime: 126) == .abandoned)
    }

    @Test func workingPastTheExpiryWindowIsNotExpired() throws {
        var watch = AppSessionWatch()
        for state in [SessionState.finalizing, .uploading, .transcribing] {
            let record = try record(state)
            let later = now + SessionExpiryPolicy.processingWindow + 60
            #expect(SessionExpiryPolicy.isStale(record, now: later))
            let verdict = watch.verdict(for: record, heartbeat: later - 1, now: later, uptime: 0)
            #expect(verdict == .alive)
            #expect(!verdict.leavesExpiryInCharge)
        }
        #expect(!AppSessionWatch.Verdict.suspected.leavesExpiryInCharge)
        #expect(AppSessionWatch.Verdict.unknown.leavesExpiryInCharge)
    }

    /// Hung but running: the keys come back in the end, with Retry.
    @Test func aHungAppDoesNotHoldTheKeysForever() throws {
        var watch = AppSessionWatch()
        for state in AbandonedSession.workingStates {
            let record = try record(state)
            let limit = AbandonedSession.workLimit(for: state)
            #expect(watch.verdict(for: record, heartbeat: now + limit, now: now + limit, uptime: 0) == .alive)
            let past = now + limit + 1
            #expect(watch.verdict(for: record, heartbeat: past, now: past, uptime: 0) == .abandoned)
        }
    }

    // MARK: Taking over

    @Test func everyStateBecomesARetryThatKeepsTheRecording() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        for state in AbandonedSession.workingStates {
            let dead = try recording(state)
            let recovered = AbandonedSession.recover(dead, in: store, now: now)
            #expect(recovered.canRetry)
            #expect(recovered.error?.code == AbandonedSession.errorCode)
            #expect(recovered.recordedSeconds == 1)
            #expect(try store.load(dead.sessionID)?.state == recovered.state)
            let audio = try #require(store.pendingAudioURL(for: recovered))
            #expect(FileManager.default.fileExists(atPath: audio.path))
            #expect(!DictationBarModel.surfaceOwnsKeyboard(recovered.state, hasFullAccess: true))
        }
    }

    @Test func withNoAudioThereIsNothingToRetry() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let dead = try store.save(record(.recording))
        #expect(AbandonedSession.recover(dead, in: store, now: now).state == .expired)
    }

    @Test func workThatFinishedFirstWins() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let seen = try recording(.transcribing)
        var finished = seen
        finished.transcript = "done"
        try finished.transition(to: .readyToInsert)
        try store.saveUnlessEnded(finished)

        let result = AbandonedSession.recover(seen, in: store, now: now)
        #expect(result.state == .readyToInsert)
        #expect(try store.load(seen.sessionID)?.transcript == "done")
    }

    /// The app was alive after all. Whatever it writes next is refused, before
    /// Retry and after it, when the state alone would look like its own.
    @Test func anAppThatWasAliveCannotWriteOverTheRecovery() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        var app = try recording(.transcribing)
        let claim = SessionClaim(app)
        var recovered = AbandonedSession.recover(app, in: store, now: now)
        #expect(claim.wasTakenOver(in: recovered))

        app.transcript = "late"
        try app.transition(to: .readyToInsert)
        #expect(throws: CancellationError.self) { try store.saveUnlessEnded(app) }

        try recovered.transition(to: .uploading)
        recovered = try store.save(recovered)
        #expect(throws: CancellationError.self) { try store.saveUnlessEnded(app) }

        // What makes Retry stop the first attempt before it starts its own.
        #expect(claim.wasTakenOver(by: SessionClaim(recovered)))
        #expect(!claim.wasTakenOver(by: claim))
        #expect(!claim.wasTakenOver(by: SessionClaim(SessionRecord())))

        // The pipeline Retry starts holds the session as it is now.
        #expect(!SessionClaim(recovered).wasTakenOver(in: recovered))
        try recovered.transition(to: .transcribing)
        #expect(try store.saveUnlessEnded(recovered).state == .transcribing)
    }

    // MARK: Displaced by another dictation

    @Test func aDisplacedAttemptIsARetryAgain() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        for state in AbandonedSession.workingStates {
            let displaced = try recording(state)
            AbandonedSession.returnToRetry(SessionClaim(displaced), in: store, now: now)
            let settled = try #require(try store.load(displaced.sessionID))
            #expect(settled.canRetry)
            let audio = try #require(store.pendingAudioURL(for: settled))
            #expect(FileManager.default.fileExists(atPath: audio.path))
            // What the displaced work still writes is refused.
            #expect(throws: CancellationError.self) { try store.saveUnlessEnded(displaced) }
        }
    }

    /// The attempt was taken over and Retry tapped again, and its link is on
    /// the way: that request is not the displaced attempt's to undo.
    @Test func aNewerRetrySurvivesTheAttemptBeforeIt() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let first = try recording(.transcribing)
        let displaced = SessionClaim(first)
        var newer = AbandonedSession.recover(first, in: store, now: now)
        newer.retryRequestedAt = now
        try newer.transition(to: .uploading)
        newer = try store.save(newer)

        AbandonedSession.returnToRetry(displaced, in: store, now: now)
        #expect(try store.load(first.sessionID)?.state == .uploading)
        // Nor by its own claim, until the app has taken it up.
        AbandonedSession.returnToRetry(SessionClaim(newer), in: store, now: now)
        #expect(try store.load(first.sessionID)?.retryRequestedAt != nil)
    }

    @Test func aDisplacedSessionThatGotFurtherIsLeftAlone() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        for end in [SessionState.readyToInsert, .canceled] {
            var record = try recording(.transcribing)
            let claim = SessionClaim(record)
            try record.transition(to: end)
            try store.save(record)
            AbandonedSession.returnToRetry(claim, in: store, now: now)
            #expect(try store.load(record.sessionID)?.state == end)
        }
    }

    /// An older session written to during a recording is the most recent, and
    /// a keyboard that adopted it would offer no Finish.
    @Test func aRunningRecordingIsAdoptedOverAnythingNewer() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(try AbandonedSession.sessionToAdopt(in: store) == nil)
        let running = try store.save(record(.recording))
        store.startHeartbeat(for: running.sessionID)
        var older = try record(.uploading)
        try older.transition(to: .uploadFailedRecoverable)
        older = try store.save(older)
        let directory = root.appendingPathComponent("sessions")
        func date(_ id: UUID, _ offset: TimeInterval) throws {
            let file = directory.appendingPathComponent(id.uuidString.lowercased()).appendingPathExtension("json")
            try FileManager.default.setAttributes([.modificationDate: Date() + offset], ofItemAtPath: file.path)
        }
        try date(running.sessionID, -20)
        try date(older.sessionID, -10)
        #expect(try store.mostRecent()?.sessionID == older.sessionID)
        #expect(try AbandonedSession.sessionToAdopt(in: store)?.sessionID == running.sessionID)
        // Not one nobody is making any more.
        #expect(try AbandonedSession.sessionToAdopt(in: store, now: Date() + 60)?.sessionID == older.sessionID)
    }

    @Test func aMicrophoneTestDoesNotHideAReadyTranscript() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        var ready = try record(.transcribing)
        ready.transcript = "done"
        try ready.transition(to: .readyToInsert)
        try store.save(ready)
        var test = SessionRecord(sourceDocumentID: SessionOrigin.microphoneTest)
        try test.transition(to: .launchingApp)
        try test.transition(to: .recording)
        try store.save(test)
        store.startHeartbeat(for: test.sessionID)
        func date(_ id: UUID, _ offset: TimeInterval) throws {
            let file = root.appendingPathComponent("sessions")
                .appendingPathComponent(id.uuidString.lowercased()).appendingPathExtension("json")
            try FileManager.default.setAttributes([.modificationDate: Date() + offset], ofItemAtPath: file.path)
        }
        // Whichever of the two was written last.
        for testAge in [-20.0, -5.0] {
            try date(ready.sessionID, -10)
            try date(test.sessionID, testAge)
            #expect(try AbandonedSession.sessionToAdopt(in: store)?.sessionID == ready.sessionID)
        }
        // However many tests there were.
        for _ in 0..<8 {
            var another = SessionRecord(sourceDocumentID: SessionOrigin.microphoneTest)
            try another.transition(to: .launchingApp)
            try another.transition(to: .canceled)
            try store.save(another)
        }
        #expect(try AbandonedSession.sessionToAdopt(in: store)?.sessionID == ready.sessionID)
    }

    // MARK: The heartbeat

    @Test func theHeartbeatLastsAsLongAsTheWork() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        var working = try store.save(record(.recording))
        #expect(store.lastHeartbeat(for: working.sessionID) == nil)
        #expect(store.startHeartbeat(for: working.sessionID))
        try working.transition(to: .finalizing)
        try store.save(working)
        #expect(store.lastHeartbeat(for: working.sessionID) != nil)
        try working.transition(to: .canceled)
        try store.save(working)
        #expect(store.lastHeartbeat(for: working.sessionID) == nil)
        // A last beat in flight does not bring it back.
        #expect(!store.beat(for: working.sessionID))
        #expect(store.lastHeartbeat(for: working.sessionID) == nil)
    }

    @Test func itKeepsBeatingUntilStoppedAndLeavesTheEvidence() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let id = try store.save(record(.transcribing)).sessionID
        let heartbeat = SessionHeartbeat(store: store, interval: 0.05)
        heartbeat.start(for: id)
        let first = try #require(store.lastHeartbeat(for: id))
        var latest = first
        for _ in 0..<100 where latest <= first {
            try await Task.sleep(for: .milliseconds(50))
            latest = try #require(store.lastHeartbeat(for: id))
        }
        #expect(latest > first)
        heartbeat.stop(for: id)
        #expect(store.lastHeartbeat(for: id) != nil)
    }

    /// A new recording starting, and ending, while the last dictation is still
    /// being transcribed.
    @Test func eachSessionHasItsOwnHeartbeat() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let old = try store.save(record(.transcribing)).sessionID
        let new = try store.save(record(.recording)).sessionID
        let heartbeat = SessionHeartbeat(store: store, interval: 0.05)
        func beatsAgain(_ id: UUID) async throws -> Bool {
            let before = try #require(store.lastHeartbeat(for: id))
            for _ in 0..<100 {
                try await Task.sleep(for: .milliseconds(50))
                if try #require(store.lastHeartbeat(for: id)) > before { return true }
            }
            return false
        }
        heartbeat.start(for: old)
        heartbeat.start(for: new)
        #expect(try await beatsAgain(old))
        #expect(try await beatsAgain(new))
        heartbeat.stop(for: new)
        #expect(try await beatsAgain(old))
        heartbeat.stop(for: old)
    }

    // MARK: The recording a killed process leaves

    @Test func anUnfinishedWAVReadsAsEmptyUntilItIsRepaired() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let url = root.appendingPathComponent("killed.wav")
        try Self.writeUnfinishedWAV(to: url, seconds: 2)
        #expect(try AVAudioFile(forReading: url).length == 0)
        #expect(RecordingWAV.seconds(at: url) == 2)

        #expect(RecordingWAV.repairIfUnfinished(at: url) == .repaired)
        let file = try AVAudioFile(forReading: url)
        #expect(file.length == 32_000)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 32_000))
        try file.read(into: buffer)
        #expect(buffer.frameLength == 32_000)
        #expect(abs(buffer.floatChannelData![0][31_998] - 0.5) < 0.001)

        // Closed properly now, so left alone.
        let bytes = try Data(contentsOf: url)
        #expect(RecordingWAV.repairIfUnfinished(at: url) == .notNeeded)
        #expect(try Data(contentsOf: url) == bytes)
    }

    /// Not writable just now: said as a failure, changed in nothing, and
    /// repaired by the next Retry.
    @Test func aFailedRepairIsNotAnEmptyRecording() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let files = FileManager.default
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        let url = root.appendingPathComponent("locked.wav")
        try Self.writeUnfinishedWAV(to: url, seconds: 1)
        let bytes = try Data(contentsOf: url)

        try files.setAttributes([.posixPermissions: 0o444], ofItemAtPath: url.path)
        #expect(RecordingWAV.repairIfUnfinished(at: url) == .failed)
        #expect(try Data(contentsOf: url) == bytes)
        try files.setAttributes([.posixPermissions: 0o000], ofItemAtPath: url.path)
        #expect(RecordingWAV.repairIfUnfinished(at: url) == .failed)

        try files.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        #expect(RecordingWAV.repairIfUnfinished(at: url) == .repaired)
        #expect(try AVAudioFile(forReading: url).length == 16_000)
    }

    /// Stopped between its two writes: the size of the whole file is in, the
    /// size of the audio is not.
    @Test func aHalfFinishedRepairIsFinishedByTheNext() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let url = root.appendingPathComponent("half.wav")
        try Self.writeUnfinishedWAV(to: url, seconds: 1)
        var bytes = try Data(contentsOf: url)
        let riffSize = UInt32(bytes.count - 8).littleEndian
        bytes.replaceSubrange(4..<8, with: withUnsafeBytes(of: riffSize) { Data($0) })
        try bytes.write(to: url)
        #expect(RecordingWAV.repairIfUnfinished(at: url) == .repaired)
        #expect(try AVAudioFile(forReading: url).length == 16_000)
    }

    @Test func whatIsNotAWAVIsNeitherRepairedNorGivenUpOn() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let url = root.appendingPathComponent("other.wav")
        #expect(!RecordingWAV.hasAudio(at: url))
        let bytes = Data("not a recording".utf8)
        try bytes.write(to: url)
        #expect(RecordingWAV.repairIfUnfinished(at: url) == .notNeeded)
        #expect(try Data(contentsOf: url) == bytes)
        #expect(RecordingWAV.hasAudio(at: url))
    }

    // MARK: A transcript that was ready before the field answered

    /// The keyboard looks twice as it appears. The first look cannot read the
    /// field and must not decide; the second inserts; a third finds nothing.
    @Test func aTranscriptGoesInOnceTheFieldAnswersAndOnlyOnce() throws {
        var ready = try record(.transcribing)
        ready.targetFingerprint = InsertionTargetFingerprint.make(
            sessionID: ready.sessionID, before: "Dear ", after: ""
        )
        try ready.transition(to: .readyToInsert, now: now)
        func action(before: String?, after: String?) -> PendingTranscriptPolicy.Action {
            PendingTranscriptPolicy.action(
                for: ready.state,
                target: InsertionTargetFingerprint.compare(
                    recorded: ready.targetFingerprint,
                    current: InsertionTargetFingerprint.make(
                        sessionID: ready.sessionID, before: before, after: after
                    )
                ),
                sameDocument: true,
                interrupted: false,
                autoInsert: true
            )
        }
        #expect(action(before: nil, after: nil) == .offer)
        #expect(action(before: "Dear ", after: "") == .insert)
        for step in [SessionState.inserting, .inserted, .completed] {
            try ready.transition(to: step, now: now)
            #expect(action(before: "Dear ", after: "") != .insert)
        }
    }
}
