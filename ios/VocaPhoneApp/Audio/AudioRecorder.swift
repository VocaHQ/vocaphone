import AVFAudio
import Foundation
import os

enum AudioSessionLifecycleEvent: Equatable, Sendable {
    case interruptionBegan
    case interruptionEnded(shouldResume: Bool)
    case mediaServicesReset
    case inputUnavailable
}

@MainActor
final class AudioRecorder: NSObject {
    private var engine: AVAudioEngine?
    private var captureFormat: AVAudioFormat?
    private var ring: PCMRingBuffer?
    private var tap: CaptureTap?
    private var pipeline: AudioCapturePipeline?
    private var chunkContinuation: AsyncStream<Data>.Continuation?
    private var localChunkContinuation: AsyncStream<Data>.Continuation?
    private var outputURL: URL?
    private var meterTimer: Timer?
    private var limitTimer: Timer?
    nonisolated(unsafe) private var lifecycleObservers: [any NSObjectProtocol] = []
    nonisolated(unsafe) private var engineObserver: (any NSObjectProtocol)?
    /// Names the current engine, so a notification from one already replaced
    /// can be told apart after it has crossed to the main actor.
    private var engineGeneration = 0
    private let restarter = EngineRestarter()
    var onMeter: (([Float]) -> Void)?
    var onMaximumDuration: (() -> Void)?
    var onInputRouteChanged: ((String?) -> Void)?
    var onAudioSessionLifecycleEvent: ((AudioSessionLifecycleEvent) -> Void)?
    var microphonePreference: MicrophonePreference = .default

    /// Chunks of float32 PCM at the transcription sample rate, in order. Backed
    /// by a bounded buffer: if the transport cannot keep up the stream is
    /// abandoned rather than growing without limit, and the intact file on disk
    /// becomes the fallback.
    private(set) var pcmChunks: AsyncStream<Data>?
    /// A separate, lossless-enough queue for on-device Sherpa. Unlike the
    /// gateway queue, it is sized for the complete recording so model loading
    /// or a slower first decode cannot discard the beginning of the transcript.
    private(set) var localPcmChunks: AsyncStream<Data>?
    private(set) var lastDroppedChunkCount = 0
    /// Every chunk of the longest recording anyone can choose, and a minute
    /// more. Chunks only pile up here while the reader is behind — a model
    /// still loading, a slow first decode — so this is a ceiling, not an
    /// allocation: about 42 MB if the reader never caught up at all.
    static let localChunkCapacity = Int(
        (MaximumRecordingLength.longest.seconds + 60) * CaptureFormat.sampleRate
            / Double(CaptureFormat.chunkSampleCount)
    )
    /// Whether the on-device queue refused a chunk. Its capacity is past the
    /// longest recording length, so this should never fire — but the failure
    /// it guards is silent: a refused chunk is seconds missing from the end of
    /// the transcript with nothing in the text to show for it. The finish path
    /// decodes the complete file when it does.
    private let localChunksDropped = OSAllocatedUnfairLock(initialState: false)
    var didDropLocalChunks: Bool { localChunksDropped.withLock { $0 } }
    /// The loudest sample of the recording that just finished. Zero means iOS
    /// handed this app silence, not that the user said nothing quietly.
    private(set) var lastPeakLevel: Float = 0
    /// Whether the recording that just finished could not be written in full,
    /// leaving a file that holds only its first part. The streamed copies are
    /// unaffected.
    private(set) var lastFileIncomplete = false

    override init() {
        super.init()
        // With the engine stopped nothing else keeps a background app running,
        // and one suspended here would never restart it.
        let assertion = BackgroundAssertion(name: "restart-microphone")
        restarter.onPendingChanged = { pending in
            if pending { assertion.begin() } else { assertion.end() }
        }
        let center = NotificationCenter.default
        let session = AVAudioSession.sharedInstance()
        lifecycleObservers.append(center.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: session,
            queue: .main
        ) { [weak self] notification in
            let rawReason = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            MainActor.assumeIsolated {
                self?.handleRouteChange(rawReason: rawReason)
            }
        })
        lifecycleObservers.append(center.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: session,
            queue: .main
        ) { [weak self] notification in
            let rawType = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let rawOptions = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt
            MainActor.assumeIsolated {
                self?.handleInterruption(rawType: rawType, rawOptions: rawOptions)
            }
        })
        lifecycleObservers.append(center.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification,
            object: session,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.restarter.cancel()
                self?.onAudioSessionLifecycleEvent?(.mediaServicesReset)
            }
        })
    }

    deinit {
        for observer in lifecycleObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        if let engineObserver { NotificationCenter.default.removeObserver(engineObserver) }
    }

    var isRecording: Bool { outputURL != nil && pipeline != nil }
    /// True through a restart too: standby is coming back by itself, and the
    /// window must not be torn down in the gap.
    var isStandbyActive: Bool {
        (engine?.isRunning == true || restarter.isPending) && !isRecording
    }
    var currentInputName: String? {
        guard engine?.isRunning == true else { return nil }
        return AVAudioSession.sharedInstance().currentRoute.inputs.first?.portName
    }
    var recordPermission: AVAudioApplication.recordPermission {
        AVAudioApplication.shared.recordPermission
    }
    /// The rate the gateway is told about, which is the converted rate rather
    /// than whatever the hardware happened to offer.
    var transcriptionSampleRate: Double { CaptureFormat.sampleRate }

    func requestPermission(
        _ completion: @escaping @MainActor @Sendable (Bool) -> Void
    ) {
        // `@Sendable` so the block does not inherit this class's main-actor
        // isolation: the system may answer on another queue, and Swift 6
        // traps an isolated closure that runs off its actor.
        AVAudioApplication.requestRecordPermission { @Sendable granted in
            Task { @MainActor in completion(granted) }
        }
    }

    /// Attempts at a microphone another app is in the middle of releasing.
    private static let startAttempts = 3
    /// Long enough for a call teardown or a broadcast handoff to complete.
    private static let startRetryMilliseconds = 150

    /// Warms the same graph `start` will capture from. Recording feedback can
    /// therefore play before the tap starts without paying a second setup cost.
    ///
    /// Another app letting go of the microphone — a call ending, a screen
    /// recording stopping — is not instantaneous, and iOS reports that gap as an
    /// ordinary activation failure. Retrying across it turns a dictation that
    /// would have been lost into one that starts a moment late.
    ///
    /// A restart already under way has more attempts than this, so it is
    /// waited for (about two seconds at most) rather than replaced.
    ///
    /// - Parameter checkWanted: throws once the dictation was withdrawn, asked
    ///   after every wait so that one never opens the microphone or fails.
    func prepareForRecording(checkWanted: () throws -> Void) async throws {
        await restarter.settled()
        var lastError: (any Error)?
        for attempt in 0..<Self.startAttempts {
            if attempt > 0 {
                try? await Task.sleep(for: .milliseconds(Self.startRetryMilliseconds))
            }
            try checkWanted()
            do {
                try ensureEngineRunning()
                return
            } catch {
                lastError = error
            }
        }
        try checkWanted()
        throw Self.startFailure(lastError)
    }

    /// The same activation failure means different things to the user depending
    /// on who else holds the input, so it is read once here rather than shown
    /// raw as an unexplained Core Audio message.
    private static func startFailure(_ error: (any Error)?) -> any Error {
        guard let error else { return RecordingError.inputUnavailable }
        if error is RecordingError { return error }
        guard let code = AVAudioSession.ErrorCode(rawValue: (error as NSError).code) else {
            return error
        }
        switch code {
        case .isBusy, .cannotStartRecording, .cannotInterruptOthers,
             .siriIsRecording, .insufficientPriority, .resourceNotAvailable:
            return RecordingError.microphoneBusy
        default:
            return error
        }
    }

    /// Starts writing from the already-running microphone engine. When Quick
    /// Dictation is armed, this does not stop or rebuild the audio graph.
    func start(
        sessionID: UUID,
        directory: URL,
        includeLocalModelChunks: Bool = false,
        maximumDuration: TimeInterval = MaximumRecordingLength.default.seconds
    ) throws -> URL {
        guard !isRecording else { throw RecordingError.alreadyRecording }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let output = directory
            .appendingPathComponent(sessionID.uuidString.lowercased())
            .appendingPathExtension("wav")

        try ensureEngineRunning()
        guard let captureFormat, let ring, let tap else {
            throw RecordingError.inputUnavailable
        }
        guard let pipeline = AudioCapturePipeline(
            sourceSampleRate: captureFormat.sampleRate,
            ring: ring
        ) else {
            throw RecordingError.inputUnavailable
        }

        var continuation: AsyncStream<Data>.Continuation?
        // Roughly five seconds of audio in flight. Past that the link is not
        // going to recover within the recording, so dropping and falling back
        // beats holding megabytes of PCM in memory.
        let stream = AsyncStream<Data>(bufferingPolicy: .bufferingNewest(48)) {
            continuation = $0
        }
        guard let continuation else { throw RecordingError.inputUnavailable }

        var localContinuation: AsyncStream<Data>.Continuation?
        let localStream: AsyncStream<Data>?
        if includeLocalModelChunks {
            localStream = AsyncStream<Data>(bufferingPolicy: .bufferingOldest(Self.localChunkCapacity)) {
                localContinuation = $0
            }
        } else {
            localStream = nil
        }

        ring.reset()
        // Captured rather than reached through `self`: the emit closure runs on
        // the capture queue and this type is main-actor isolated.
        let localDropped = localChunksDropped
        localDropped.withLock { $0 = false }
        try pipeline.start(writingTo: output) { data in
            let gatewayAccepted = switch continuation.yield(data) {
            case .enqueued: true
            default: false
            }
            if let localContinuation {
                switch localContinuation.yield(data) {
                case .enqueued: break
                default: localDropped.withLock { $0 = true }
                }
            }
            return gatewayAccepted
        }

        self.pipeline = pipeline
        chunkContinuation = continuation
        pcmChunks = stream
        localChunkContinuation = localContinuation
        localPcmChunks = localStream
        lastDroppedChunkCount = 0
        lastFileIncomplete = false
        outputURL = output
        tap.isCapturing = true

        meterTimer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) {
            [weak self] _ in
            MainActor.assumeIsolated { self?.sampleMeter() }
        }
        limitTimer = Timer.scheduledTimer(
            withTimeInterval: maximumDuration,
            repeats: false
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.onMaximumDuration?() }
        }
        return output
    }

    /// Finishes the file while optionally leaving the exact same audio engine
    /// running. Keeping one graph alive avoids the background suspension race
    /// that otherwise forces the user back into the containing app after every
    /// transcript.
    func stopSession(keepAudioSessionActive: Bool = false) -> URL? {
        let finishedOutput = outputURL
        teardownCapture()
        if !keepAudioSessionActive {
            stopEngine(deactivateAudioSession: true)
        }
        return finishedOutput
    }

    func cancelSession(keepAudioSessionActive: Bool = false) {
        let canceledOutput = outputURL
        teardownCapture()
        if let canceledOutput {
            try? FileManager.default.removeItem(at: canceledOutput)
        }
        if !keepAudioSessionActive {
            stopEngine(deactivateAudioSession: true)
        }
    }

    /// Keeps the containing app eligible for background audio execution while
    /// discarding every captured buffer. No standby audio reaches the ring.
    func startStandby() throws {
        // A restart left over from the recording that just finished brings the
        // engine back for standby, with more patience than one attempt here.
        guard !isRecording, !restarter.isPending else { return }
        try ensureEngineRunning()
    }

    /// Standby's regular check. An engine that iOS stopped is restarted here if
    /// its notification has not been handled yet, instead of ending the window.
    func keepStandbyRunning() -> Bool {
        if !isRecording, let engine, !engine.isRunning { scheduleRestart() }
        return isStandbyActive
    }

    func stopStandby(deactivateAudioSession: Bool = true) {
        guard !isRecording else { return }
        stopEngine(deactivateAudioSession: deactivateAudioSession)
    }

    func stopAll() {
        if isRecording {
            cancelSession(keepAudioSessionActive: true)
        }
        stopEngine(deactivateAudioSession: true)
    }

    private func teardownCapture() {
        tap?.isCapturing = false
        // Drains what the ring still holds and closes the file before the
        // caller uploads it.
        pipeline?.finish()
        lastDroppedChunkCount = (pipeline?.droppedChunkCount ?? 0)
            + (pipeline?.ringOverflowCount ?? 0)
        lastPeakLevel = pipeline?.peakLevel ?? 0
        lastFileIncomplete = pipeline?.fileWriteFailed ?? false
        chunkContinuation?.finish()
        chunkContinuation = nil
        pcmChunks = nil
        localChunkContinuation?.finish()
        localChunkContinuation = nil
        localPcmChunks = nil
        pipeline = nil
        outputURL = nil
        stopTimers()
    }

    private func ensureEngineRunning() throws {
        if engine?.isRunning == true {
            let currentInput = AVAudioSession.sharedInstance().currentRoute.inputs.first
            if microphonePreference != .iPhone || currentInput?.portType == .builtInMic {
                restarter.openedOnPurpose()
                return
            }
            // An external route can override the preference while Quick Dictation
            // is standing by. Rebuild the graph before recording so the selected
            // built-in input and its hardware format are both applied.
        }
        stopEngine(deactivateAudioSession: false)
        do {
            try startEngine()
            restarter.openedOnPurpose()
        } catch {
            deactivateAudioSession()
            throw error
        }
    }

    /// Opens the microphone for the current preference. Leaves the audio
    /// session active when it fails: a restart retries from the background,
    /// where a session given up may not be granted again.
    private func startEngine() throws {
        let audioSession = AVAudioSession.sharedInstance()
        // playAndRecord otherwise defaults media output to the receiver. Make
        // the built-in speaker the default without forcing a port override, so
        // connected headphones and Bluetooth routes can still be selected.
        var categoryOptions: AVAudioSession.CategoryOptions = [
            .mixWithOthers,
            .defaultToSpeaker,
        ]
        if microphonePreference == .iPhone {
            // The iPhone's own microphone, and Bluetooth for output only (A2DP):
            // a car or headphones keep playing music instead of switching to
            // their hands-free microphone, which pauses it and stalls the start.
            categoryOptions.insert(.allowBluetoothA2DP)
        } else {
#if compiler(>=6.2)
        categoryOptions.insert(.allowBluetoothHFP)
        // HFP is the telephone profile: a narrowband signal the on-device
        // models hear as a worse recording than the iPhone's own microphone.
        // AirPods that support it record full-bandwidth audio with this option
        // instead; anything else falls back to HFP as before. It is only
        // valid with the default mode, which is the one this session uses.
        if #available(iOS 26.0, *) {
            categoryOptions.insert(.bluetoothHighQualityRecording)
        }
#else
        categoryOptions.insert(.allowBluetooth)
#endif
        }
        try audioSession.setCategory(
            .playAndRecord,
            mode: .default,
            options: categoryOptions
        )
        // iOS mutes system sounds and haptics for the whole device while a
        // session is using audio input, so the Taptic Engine cannot buzz into
        // the microphone. It defaults to off, and Quick Dictation holds the
        // input open for ten minutes at a time — which silently killed keyboard
        // haptics everywhere, in Apple's keyboards as much as this one, for the
        // whole standby window.
        //
        // A dictation app that keeps the microphone warm has to ask for them
        // back. Failing is not worth abandoning the recording over: the cost is
        // the feedback, not the audio.
        try? audioSession.setAllowHapticsAndSystemSoundsDuringRecording(true)
        try audioSession.setActive(true)
        try selectPreferredInput(in: audioSession)

        let newEngine = AVAudioEngine()
        let input = newEngine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw RecordingError.inputUnavailable
        }
        // While a route is still changing it can have no input, or a format
        // that is already out of date. A tap in the wrong format raises an
        // exception Swift cannot catch, so this attempt is given up instead.
        if restarter.isPending {
            guard !audioSession.currentRoute.inputs.isEmpty,
                  input.inputFormat(forBus: 0).sampleRate == format.sampleRate
            else { throw RecordingError.inputUnavailable }
        }
        // Two seconds of headroom between the render thread and the drain tick.
        let buffer = PCMRingBuffer(capacity: Int(format.sampleRate * 2))
        let captureTap = CaptureTap(ring: buffer)
        // Mid-recording, the ring keeps what is said while the pipeline is
        // still being moved over to it.
        captureTap.isCapturing = isRecording
        input.installTap(onBus: 0, bufferSize: 4_096, format: format) {
            @Sendable buffer, _ in
            captureTap.consume(buffer)
        }
        newEngine.prepare()
        do {
            try newEngine.start()
            engine = newEngine
            captureFormat = format
            ring = buffer
            tap = captureTap
            observeConfigurationChanges(of: newEngine)
            publishCurrentInput()
        } catch {
            input.removeTap(onBus: 0)
            throw error
        }
    }

    /// iOS stops the engine and posts this when the input or output hardware
    /// changes sample rate or channel count: AirPods or a car connecting or
    /// leaving. It arrives on an internal queue on which the engine must not
    /// be torn down, so the handler only hops to the main actor.
    private func observeConfigurationChanges(of engine: AVAudioEngine) {
        engineGeneration += 1
        let generation = engineGeneration
        engineObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: nil
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.engineConfigurationChanged(generation: generation)
            }
        }
    }

    private func engineConfigurationChanged(generation: Int) {
        // An engine still running was not stopped by this change, or was
        // started again since.
        guard generation == engineGeneration, let engine, !engine.isRunning else { return }
        scheduleRestart()
    }

    private func scheduleRestart() {
        restarter.engineStopped(
            restart: { [weak self] in try self?.restartEngine() },
            gaveUp: { [weak self] in
                guard let self else { return }
                self.discardEngine()
                self.publishCurrentInput()
                self.onAudioSessionLifecycleEvent?(.inputUnavailable)
            }
        )
    }

    /// Replaces the engine without ending the recording it was feeding.
    private func restartEngine() throws {
        discardEngine()
        try startEngine()
        if let pipeline {
            guard let captureFormat, let ring,
                  pipeline.replaceSource(sampleRate: captureFormat.sampleRate, ring: ring)
            else { throw RecordingError.inputUnavailable }
        }
        DiagnosticLog.record(.audioEngineRestarted)
    }

    private func discardEngine() {
        if let engineObserver { NotificationCenter.default.removeObserver(engineObserver) }
        engineObserver = nil
        guard let engine else { return }
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        self.engine = nil
        captureFormat = nil
        tap = nil
        ring = nil
    }

    private func stopEngine(deactivateAudioSession: Bool) {
        restarter.cancel()
        discardEngine()
        if deactivateAudioSession {
            self.deactivateAudioSession()
        }
        publishCurrentInput()
    }

    private func sampleMeter() {
        guard let pipeline else { return }
        // Every level since the last tick, so the meter's motion comes from the
        // microphone rather than from interpolation between samples.
        let levels = pipeline.drainMeterLevels()
        guard !levels.isEmpty else { return }
        onMeter?(levels)
    }

    private func stopTimers() {
        meterTimer?.invalidate()
        limitTimer?.invalidate()
        meterTimer = nil
        limitTimer = nil
    }

    private func deactivateAudioSession() {
        try? AVAudioSession.sharedInstance().setActive(
            false,
            options: .notifyOthersOnDeactivation
        )
    }

    private func selectPreferredInput(in audioSession: AVAudioSession) throws {
        switch microphonePreference {
        case .automatic:
            try audioSession.setPreferredInput(nil)
        case .iPhone:
            guard let builtInMicrophone = audioSession.availableInputs?.first(where: {
                $0.portType == .builtInMic
            }) else {
                throw RecordingError.iPhoneMicrophoneUnavailable
            }
            try audioSession.setPreferredInput(builtInMicrophone)
        }
    }

    private func publishCurrentInput() {
        onInputRouteChanged?(currentInputName)
    }

    private func handleRouteChange(rawReason: UInt?) {
        publishCurrentInput()
        guard let rawReason,
              AVAudioSession.RouteChangeReason(rawValue: rawReason) == .oldDeviceUnavailable,
              AVAudioSession.sharedInstance().currentRoute.inputs.isEmpty
        else { return }
        // A restart has no engine between its attempts, and reports the input
        // lost itself if it gives up.
        if engine == nil, !restarter.isPending {
            onAudioSessionLifecycleEvent?(.inputUnavailable)
        } else {
            // The route can be empty for a moment while the iPhone's own
            // microphone takes over; only a failed restart is a lost input.
            scheduleRestart()
        }
    }

    private func handleInterruption(rawType: UInt?, rawOptions: UInt?) {
        guard let rawType,
              let type = AVAudioSession.InterruptionType(rawValue: rawType)
        else { return }
        switch type {
        case .began:
            restarter.interruptionBegan { onAudioSessionLifecycleEvent?(.interruptionBegan) }
        case .ended:
            restarter.interruptionEnded()
            let shouldResume = AVAudioSession.InterruptionOptions(rawValue: rawOptions ?? 0)
                .contains(.shouldResume)
            onAudioSessionLifecycleEvent?(.interruptionEnded(shouldResume: shouldResume))
        @unknown default:
            restarter.interruptionBegan { onAudioSessionLifecycleEvent?(.interruptionBegan) }
        }
    }
}

/// Everything the CoreAudio render thread is allowed to touch. The callback
/// copies samples into a preallocated ring and returns: no allocation, no file
/// access, no task creation, and no lock held longer than a word write.
private final class CaptureTap: @unchecked Sendable {
    private let ring: PCMRingBuffer
    private let capturing = OSAllocatedUnfairLock(initialState: false)

    init(ring: PCMRingBuffer) {
        self.ring = ring
    }

    var isCapturing: Bool {
        get { capturing.withLock { $0 } }
        set { capturing.withLock { $0 = newValue } }
    }

    func consume(_ buffer: AVAudioPCMBuffer) {
        guard capturing.withLock({ $0 }),
              let channel = buffer.floatChannelData?[0],
              buffer.frameLength > 0
        else { return }
        ring.write(channel, count: Int(buffer.frameLength))
    }
}

enum RecordingError: LocalizedError {
    case alreadyRecording
    case inputUnavailable
    case iPhoneMicrophoneUnavailable
    case microphoneBusy

    var errorDescription: String? {
        switch self {
        case .alreadyRecording:
            "Another recording is already active."
        case .inputUnavailable:
            "The microphone input is unavailable."
        case .iPhoneMicrophoneUnavailable:
            "The iPhone microphone is not currently available."
        case .microphoneBusy:
            "Another app or a call is using the microphone. "
                + "Stop that recording, or wait for the call to end, and try again."
        }
    }
}
