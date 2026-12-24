import AVFAudio
import Foundation
import Testing
import UIKit

/// The keyboard's gateway path: what the app shares with it, the audio it
/// writes and streams, and the session rules that keep the app out of its way.
/// The gateway calls are the app's own (`GatewayClient`, `StreamingAudioBridge`)
/// and tested there; the capture needs WebKit in a keyboard and is
/// device-tested.
@Suite(.serialized)
struct KeyboardDictationTests {
    // MARK: Session record

    @Test func keyboardRecordingGoesStraightFromIdleToRecording() throws {
        var record = SessionRecord()
        record.capturedInKeyboard = true
        try record.transition(to: .recording)
        try record.transition(to: .finalizing)
        try record.transition(to: .uploading)
        try record.transition(to: .readyToInsert)
        #expect(record.state == .readyToInsert)
    }

    @Test func olderRecordsDecodeWithoutTheKeyboardFlag() throws {
        let record = SessionRecord()
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(record)) as! [String: Any]
        json.removeValue(forKey: "capturedInKeyboard")
        let decoded = try JSONDecoder().decode(
            SessionRecord.self, from: JSONSerialization.data(withJSONObject: json)
        )
        #expect(decoded.capturedInKeyboard == nil)
    }

    @MainActor
    @Test func keyboardRecordingNeverShowsTheSwipeBackScreen() {
        var record = SessionRecord(state: .recording)
        record.startedInContainingApp = false
        record.processingLocation = .gateway
        #expect(KeyboardHandoffPresentation.make(record) != nil)
        record.capturedInKeyboard = true
        #expect(KeyboardHandoffPresentation.make(record) == nil)
    }

    // MARK: Failure and liveness

    /// Once the audio is at the gateway the record says `transcribing`, and an
    /// upload failure from there would be refused, leaving it stuck.
    @MainActor
    @Test func everyFailureIsOneTheRecordCanTake() throws {
        let failures: [SessionState] = [
            .uploadFailedRecoverable, .serverUnavailable, .transcriptionFailedPermanent,
        ]
        for current in [SessionState.finalizing, .uploading, .transcribing] {
            for wanted in failures {
                var record = SessionRecord()
                record.capturedInKeyboard = true
                try record.transition(to: .recording)
                try record.transition(to: .finalizing)
                if current != .finalizing { try record.transition(to: .uploading) }
                if current == .transcribing { try record.transition(to: .transcribing) }
                try record.transition(to: KeyboardDictation.failureState(wanted, from: current))
                #expect(record.state.isTerminal || record.canRetry)
            }
        }
    }

    @Test func aSessionWithoutAHeartbeatIsNotAlive() {
        let id = UUID()
        #expect(!KeyboardDictation.isAlive(id))
        KeyboardDictation.forgetHeartbeat(id)
        #expect(!KeyboardDictation.isAlive(id))
    }

    @MainActor
    @Test func discardingAKeyboardSessionDeletesItsRecording() throws {
        let id = UUID()
        let file = try KeyboardRecordingFile(sessionID: id, inputSampleRate: 16_000)
        file.close()
        #expect(FileManager.default.fileExists(atPath: file.url.path))
        var record = SessionRecord(sessionID: id)
        record.localAudioReference = file.url.lastPathComponent
        KeyboardDictation.discardAudio(of: record)
        #expect(FileManager.default.fileExists(atPath: file.url.path))
        record.capturedInKeyboard = true
        KeyboardDictation.discardAudio(of: record)
        #expect(!FileManager.default.fileExists(atPath: file.url.path))
    }

    @MainActor
    @Test func aClosedFileStillFeedsTheStreamButWritesNothing() throws {
        let file = try KeyboardRecordingFile(sessionID: UUID(), inputSampleRate: 16_000)
        defer { try? FileManager.default.removeItem(at: file.url) }
        let chunk = [Int16](repeating: 1_000, count: 1_600).withUnsafeBufferPointer { Data(buffer: $0) }
        file.append(int16: chunk)
        let written = file.frames
        file.close()
        #expect(file.append(int16: chunk) != nil)
        #expect(file.frames == written)
    }

    // MARK: Starting

    @MainActor
    private final class StubCapture: KeyboardCapturing {
        var onEvent: ((KeyboardMicrophoneCapture.Event) -> Void)?
        var isWarm = true
        var starts = 0
        var stops = 0
        func attach(to host: UIView) {}
        func start() { starts += 1 }
        func stop() { stops += 1 }
        func dispose() { onEvent = nil }
    }

    @MainActor
    private struct Starting {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let capture = StubCapture()
        let store: SharedStore
        let dictation: KeyboardDictation
        let engine = KeyboardDictation.Engine.appleSpeech(.init(language: "en") { _, _ in "" })

        init() {
            let capture = capture
            store = SharedStore(rootOverride: root)
            dictation = KeyboardDictation(store: store, makeCapture: { _ in capture })
        }

        func start(
            _ record: SessionRecord,
            started: @escaping (SessionRecord) -> Void = { _ in },
            fallback: @escaping () -> Void = {}
        ) {
            dictation.start(
                record, engine: engine, contextTerms: [], host: UIView(), started: started, fallback: fallback
            )
        }
    }

    @MainActor
    @Test func aSecondTapWhileTheMicrophoneOpensDoesNotStartOver() throws {
        let setup = Starting()
        let first = SessionRecord()
        var began: [UUID] = []
        setup.start(first) { began.append($0.sessionID) }
        setup.start(SessionRecord()) { began.append($0.sessionID) }

        #expect(setup.capture.starts == 1)
        #expect(setup.capture.stops == 0)
        #expect(setup.dictation.currentSessionID == first.sessionID)

        setup.capture.onEvent?(.started(sampleRate: 16_000))
        #expect(began == [first.sessionID])
        #expect(setup.dictation.startingRecord == nil)
        #expect(try setup.store.load(first.sessionID)?.state == .recording)
        setup.dictation.cancel(first.sessionID)
    }

    /// What the bar draws while there is no saved session to draw.
    @MainActor
    @Test func aStartingDictationIsShownAndNotSaved() throws {
        let setup = Starting()
        #expect(setup.dictation.startingRecord == nil)
        let record = SessionRecord()
        setup.start(record)
        let starting = try #require(setup.dictation.startingRecord)
        #expect(starting.sessionID == record.sessionID)
        #expect(starting.state == .launchingApp)
        #expect(starting.capturedInKeyboard == true)
        #expect(try setup.store.load(record.sessionID) == nil)
        #expect(setup.dictation.cancelStart())
    }

    /// Cancel leaves nothing behind, does not open vocaphone, and a microphone
    /// that answers late does not bring the dictation back.
    @MainActor
    @Test func cancelWorksWhileTheMicrophoneOpens() throws {
        let setup = Starting()
        let record = SessionRecord()
        var began = false
        var fellBack = false
        setup.start(record, started: { _ in began = true }, fallback: { fellBack = true })
        #expect(setup.dictation.cancelStart())
        #expect(setup.capture.stops == 1)
        #expect(!setup.dictation.isBusy)

        setup.capture.onEvent?(.started(sampleRate: 16_000))
        #expect(!began)
        #expect(!fellBack)
        #expect(try setup.store.load(record.sessionID) == nil)
        // Nothing to cancel now, and Dictate works again.
        #expect(!setup.dictation.cancelStart())
        setup.start(SessionRecord())
        #expect(setup.capture.starts == 2)
        #expect(setup.dictation.cancelStart())
    }

    // MARK: What the app shares with the keyboard

    @Test func streamingIsTriedOnlyWhenTheCurrentModelCanStream() {
        // Read from a health response taken for this dictation: a model swapped
        // on the gateway is followed at once, and an older gateway that says
        // nothing still negotiates on the socket.
        #expect(GatewayStreamingPolicy.attemptsStream(reported: true))
        #expect(!GatewayStreamingPolicy.attemptsStream(reported: false))
        #expect(GatewayStreamingPolicy.attemptsStream(reported: nil))
    }

    @Test func anotherGatewayForgetsWhatTheLastOneSaid() {
        defer { KeyboardGatewayAccess.clear() }
        let first = URL(string: "http://first.local:8765")!
        let second = URL(string: "http://second.local:8765")!
        KeyboardGatewayAccess.publish(baseURL: first, maximumDurationSeconds: 60)
        #expect(KeyboardGatewayAccess.reportedMaximumDurationSeconds == 60)
        KeyboardGatewayAccess.publish(baseURL: second, maximumDurationSeconds: nil)
        #expect(KeyboardGatewayAccess.baseURL == second)
        #expect(KeyboardGatewayAccess.reportedMaximumDurationSeconds == nil)
        KeyboardGatewayAccess.clear()
        #expect(KeyboardGatewayAccess.baseURL == nil)
    }

    // MARK: The recording file

    @MainActor
    @Test func writesMono16kHzWavFromAnyCaptureRate() throws {
        let id = UUID()
        let file = try KeyboardRecordingFile(sessionID: id, inputSampleRate: 48_000)
        defer { try? FileManager.default.removeItem(at: file.url) }
        // One second of a 440 Hz tone at 48 kHz, in WebKit-sized chunks.
        var samples = [Int16]()
        for index in 0..<48_000 {
            samples.append(Int16(sin(Double(index) * 2 * .pi * 440 / 48_000) * 16_000))
        }
        // The same audio comes back as the app's stream format: 16 kHz mono
        // Float32, ready for the gateway while the user is still speaking.
        var streamedBytes = 0
        for start in stride(from: 0, to: samples.count, by: 2_048) {
            let chunk = Array(samples[start..<min(start + 2_048, samples.count)])
            streamedBytes += file.append(int16: chunk.withUnsafeBufferPointer { Data(buffer: $0) })?.count ?? 0
        }
        #expect(streamedBytes.isMultiple(of: 4))
        #expect(abs(Double(streamedBytes / 4) - 16_000) < 800)
        #expect(file.peak > 0.4)
        #expect(abs(file.seconds - 1) < 0.05)
        #expect(file.url.lastPathComponent == "\(id.uuidString).wav")
        #expect(file.url.deletingLastPathComponent().lastPathComponent == "pending-audio")
        let written = try AVAudioFile(forReading: file.url)
        #expect(written.fileFormat.sampleRate == 16_000)
        #expect(written.fileFormat.channelCount == 1)
    }

    @Test func audioReferencesCannotLeaveTheDirectory() {
        #expect(KeyboardRecordingFile.url(for: "../escape.wav") == nil)
        #expect(KeyboardRecordingFile.url(for: "a.wav")?.lastPathComponent == "a.wav")
    }
}
