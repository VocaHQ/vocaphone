import AVFAudio
import Accelerate
import Foundation
import os

/// Single-producer, single-consumer float ring buffer with preallocated
/// storage. The audio render thread may only copy bytes and move a cursor: no
/// allocation, no file access, and no lock held longer than a word write.
final class PCMRingBuffer: @unchecked Sendable {
    private struct Cursor: Sendable {
        var written = 0
        var read = 0
    }

    private let storage: UnsafeMutablePointer<Float>
    private let capacity: Int
    private let cursor = OSAllocatedUnfairLock(initialState: Cursor())
    private let overflows = OSAllocatedUnfairLock(initialState: 0)

    init(capacity: Int) {
        self.capacity = max(capacity, 1)
        storage = .allocate(capacity: self.capacity)
        storage.initialize(repeating: 0, count: self.capacity)
    }

    deinit {
        storage.deinitialize(count: capacity)
        storage.deallocate()
    }

    var overflowCount: Int { overflows.withLock { $0 } }

    func reset() {
        cursor.withLock { $0 = Cursor() }
        overflows.withLock { $0 = 0 }
    }

    /// Called from the realtime render thread.
    @discardableResult
    func write(_ samples: UnsafePointer<Float>, count: Int) -> Bool {
        guard count > 0 else { return true }
        let (written, read) = cursor.withLock { ($0.written, $0.read) }
        guard written - read + count <= capacity else {
            overflows.withLock { $0 += 1 }
            return false
        }
        let offset = written % capacity
        let contiguous = min(count, capacity - offset)
        storage.advanced(by: offset).update(from: samples, count: contiguous)
        if contiguous < count {
            storage.update(from: samples.advanced(by: contiguous), count: count - contiguous)
        }
        cursor.withLock { $0.written = written + count }
        return true
    }

    /// Called from the consumer queue.
    func read(into destination: UnsafeMutablePointer<Float>, maximum: Int) -> Int {
        let (written, read) = cursor.withLock { ($0.written, $0.read) }
        let available = min(written - read, maximum)
        guard available > 0 else { return 0 }
        let offset = read % capacity
        let contiguous = min(available, capacity - offset)
        destination.update(from: storage.advanced(by: offset), count: contiguous)
        if contiguous < available {
            destination.advanced(by: contiguous)
                .update(from: storage, count: available - contiguous)
        }
        cursor.withLock { $0.read = read + available }
        return available
    }
}

/// Drains the ring buffer off the render thread, converts to the transcription
/// format, writes the file, and hands finished chunks to the streaming bridge.
/// Everything expensive lives here so the tap itself stays realtime-safe.
final class AudioCapturePipeline: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.vocahq.vocaphone.capture", qos: .userInitiated)
    /// Everything that depends on the microphone's sample rate. Touched only on
    /// `queue`, and replaced as a whole when the hardware changes.
    private var source: CaptureSource
    /// Overflows of the rings already replaced.
    private var retiredOverflows = 0

    private var timer: DispatchSourceTimer?
    private var file: AVAudioFile?
    private var carry: [Float] = []
    private let meter = OSAllocatedUnfairLock(initialState: Float(0))
    /// Sub-levels waiting to be collected, oldest first. See ``meterSlices``.
    private let meterHistory = OSAllocatedUnfairLock(initialState: [Float]())
    private let peak = OSAllocatedUnfairLock(initialState: Float(0))
    private let dropped = OSAllocatedUnfairLock(initialState: 0)
    private let writeFailed = OSAllocatedUnfairLock(initialState: false)
    private var emit: ((Data) -> Bool)?

    /// Chunks the transport refused to buffer. Any loss makes the stream
    /// untrustworthy, so the caller falls back to uploading the intact file.
    var droppedChunkCount: Int { dropped.withLock { $0 } }
    /// Writes the render thread had to refuse, over every ring this recording
    /// has used.
    var ringOverflowCount: Int { queue.sync { retiredOverflows + source.ring.overflowCount } }
    /// Whether writing the file failed — a full disk, most often. The file then
    /// holds only the recording up to that point, and is no stand-in for the
    /// whole of it.
    var fileWriteFailed: Bool { writeFailed.withLock { $0 } }
    var meterLevel: Float { meter.withLock { $0 } }

    /// How many levels one drain tick is split into.
    ///
    /// A tick is a quarter second of audio, and folding all of it into a single
    /// number threw away everything but the average: four levels a second, from
    /// which the meter then invented the fourteen bars a second it drew. The
    /// samples for the finer levels were already in the buffer — nobody had
    /// asked for them. Five slices is 50 ms each, or twenty real levels a
    /// second, which is roughly the rate at which speech changes loudness.
    static let meterSlices = 5

    /// Takes the levels produced since the last call and clears them, so a
    /// reader appends each slice of audio exactly once.
    func drainMeterLevels() -> [Float] {
        meterHistory.withLock { history in
            defer { history.removeAll(keepingCapacity: true) }
            return history
        }
    }
    /// The loudest sample of the whole recording, which is what separates a
    /// microphone another app silenced from one that simply heard a quiet room.
    var peakLevel: Float { peak.withLock { $0 } }

    init?(sourceSampleRate: Double, ring: PCMRingBuffer) {
        guard let source = CaptureSource(sampleRate: sourceSampleRate, ring: ring) else {
            return nil
        }
        self.source = source
    }

    /// Carries the same file and chunk stream on from a microphone that may run
    /// at another sample rate. What the old ring still holds is converted at
    /// the old rate first, so nothing is lost or read at the wrong speed.
    /// Returns false, changing nothing, when the new rate cannot be converted.
    func replaceSource(sampleRate: Double, ring: PCMRingBuffer) -> Bool {
        guard let replacement = CaptureSource(sampleRate: sampleRate, ring: ring) else {
            return false
        }
        queue.sync {
            drain()
            flushConverter()
            retiredOverflows += source.ring.overflowCount
            source = replacement
        }
        return true
    }

    /// The written file uses 16-bit samples while the processing format stays
    /// float; `AVAudioFile` narrows on write, halving the bytes on disk again.
    static func fileSettings() -> [String: Any] {
        [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: CaptureFormat.sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
        ]
    }

    func start(writingTo url: URL, emit: @escaping (Data) -> Bool) throws {
        let handle = try AVAudioFile(
            forWriting: url,
            settings: Self.fileSettings(),
            commonFormat: .pcmFormatFloat32,
            interleaved: false
        )
        queue.sync {
            self.file = handle
            self.emit = emit
            self.carry.removeAll(keepingCapacity: true)
            self.source.converter.reset()
        }
        dropped.withLock { $0 = 0 }
        writeFailed.withLock { $0 = false }
        meter.withLock { $0 = 0 }
        peak.withLock { $0 = 0 }

        let source = DispatchSource.makeTimerSource(queue: queue)
        // A 25 ms cadence against a two-second ring leaves ample margin even if
        // the queue is briefly starved.
        source.schedule(deadline: .now() + .milliseconds(25), repeating: .milliseconds(25))
        source.setEventHandler { [weak self] in self?.drain() }
        source.resume()
        timer = source
    }

    /// Drains whatever is still buffered, flushes a partial chunk, and closes
    /// the file so no tail of the recording is lost.
    func finish() {
        timer?.cancel()
        timer = nil
        queue.sync {
            self.drain()
            self.flushConverter()
            self.flushChunk(minimum: 1)
            self.file = nil
            self.emit = nil
        }
    }

    /// The resampler holds samples back until told that nothing follows: a
    /// millisecond from a 48 kHz microphone, but up to a tenth of a second
    /// from a 24 kHz Bluetooth one.
    private func flushConverter() {
        while source.convertTail() { deliver(source.outputBuffer) }
    }

    private func drain() {
        dispatchPrecondition(condition: .onQueue(queue))
        while true {
            let count = source.ring.read(into: source.scratch, maximum: source.scratchCapacity)
            guard count > 0 else { break }
            process(sampleCount: count)
            guard count == source.scratchCapacity else { break }
        }
    }

    private func process(sampleCount: Int) {
        recordMeterLevels(sampleCount: sampleCount)
        var loudest: Float = 0
        vDSP_maxmgv(source.scratch, 1, &loudest, vDSP_Length(sampleCount))
        peak.withLock { [loudest] in $0 = max($0, loudest) }

        guard source.convert(sampleCount: sampleCount) else { return }
        deliver(source.outputBuffer)
    }

    private func deliver(_ outputBuffer: AVAudioPCMBuffer) {
        if let file {
            do {
                try file.write(from: outputBuffer)
            } catch {
                // Stop writing rather than carry on past the hole: a file that
                // is the recording's first part is honest about what it is,
                // where one with a stretch missing from the middle is not.
                writeFailed.withLock { $0 = true }
                self.file = nil
            }
        }

        guard let converted = outputBuffer.floatChannelData?[0] else { return }
        carry.append(
            contentsOf: UnsafeBufferPointer(start: converted, count: Int(outputBuffer.frameLength))
        )
        flushChunk(minimum: CaptureFormat.chunkSampleCount)
    }

    private func flushChunk(minimum: Int) {
        guard let emit else {
            carry.removeAll(keepingCapacity: true)
            return
        }
        while carry.count >= minimum, !carry.isEmpty {
            let size = min(CaptureFormat.chunkSampleCount, carry.count)
            let slice = carry[0..<size]
            let data = slice.withUnsafeBufferPointer { pointer in
                Data(buffer: pointer)
            }
            carry.removeFirst(size)
            if !emit(data) {
                dropped.withLock { $0 += 1 }
            }
        }
    }

    /// Splits this tick into ``meterSlices`` levels rather than one.
    private func recordMeterLevels(sampleCount: Int) {
        let scratch = source.scratch
        let sliceLength = sampleCount / Self.meterSlices
        guard sliceLength > 0 else {
            let level = Self.normalizedLevel(scratch, count: sampleCount)
            meter.withLock { $0 = level }
            appendMeterLevels([level])
            return
        }
        var levels: [Float] = []
        levels.reserveCapacity(Self.meterSlices)
        for slice in 0..<Self.meterSlices {
            // The last slice takes the remainder, so no sample is dropped.
            let start = slice * sliceLength
            let length = slice == Self.meterSlices - 1 ? sampleCount - start : sliceLength
            levels.append(Self.normalizedLevel(scratch + start, count: length))
        }
        if let last = levels.last { meter.withLock { $0 = last } }
        appendMeterLevels(levels)
    }

    /// The reader collects several times a second; the cap is only there so a
    /// reader that stopped collecting cannot grow this without bound.
    private func appendMeterLevels(_ levels: [Float]) {
        meterHistory.withLock { history in
            history.append(contentsOf: levels)
            if history.count > 60 {
                history.removeFirst(history.count - 60)
            }
        }
    }

    private static func normalizedLevel(_ samples: UnsafePointer<Float>, count: Int) -> Float {
        var rms: Float = 0
        vDSP_rmsqv(samples, 1, &rms, vDSP_Length(count))
        let decibels = 20 * log10(max(rms, 0.000_001))
        return max(0, min(1, pow(10, decibels / 40)))
    }
}

/// One microphone's ring and the converter built for its sample rate.
private final class CaptureSource {
    let ring: PCMRingBuffer
    let converter: AVAudioConverter
    let outputBuffer: AVAudioPCMBuffer
    /// One drain tick of samples as the microphone delivered them.
    let scratch: UnsafeMutablePointer<Float>
    let scratchCapacity: Int
    private let inputBuffer: AVAudioPCMBuffer

    init?(sampleRate: Double, ring: PCMRingBuffer) {
        guard sampleRate > 0, let source = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: 1,
            interleaved: false
        ),
            let target = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: CaptureFormat.sampleRate,
                channels: 1,
                interleaved: false
            ),
            let converter = AVAudioConverter(from: source, to: target)
        else { return nil }
        // The default is medium quality, whose filter lets a tone just above
        // 8 kHz alias back into the band at a fifth of its level — energy the
        // recognizer then hears as part of the speech. Max rejects it by
        // another 30 dB, for well under a millisecond of work per second of
        // audio. The Mastering algorithm rejects more still, but at thirty
        // times the CPU on the capture queue and with 36 ms held back in its
        // filter.
        converter.sampleRateConverterQuality = AVAudioQuality.max.rawValue

        // One drain tick's worth of audio, sized once so the hot path never
        // allocates a buffer.
        let inputCapacity = AVAudioFrameCount(sampleRate * 0.25)
        let outputCapacity = AVAudioFrameCount(
            Double(inputCapacity) * CaptureFormat.sampleRate / sampleRate
        ) + 1_024
        guard let input = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: inputCapacity),
              let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: outputCapacity)
        else { return nil }

        self.ring = ring
        self.converter = converter
        inputBuffer = input
        outputBuffer = output
        scratchCapacity = Int(inputCapacity)
        scratch = .allocate(capacity: scratchCapacity)
        scratch.initialize(repeating: 0, count: scratchCapacity)
    }

    deinit {
        scratch.deinitialize(count: scratchCapacity)
        scratch.deallocate()
    }

    /// Converts what `scratch` holds into `outputBuffer`; false when that
    /// yields no audio.
    func convert(sampleCount: Int) -> Bool {
        guard let channel = inputBuffer.floatChannelData?[0] else { return false }
        channel.update(from: scratch, count: sampleCount)
        inputBuffer.frameLength = AVAudioFrameCount(sampleCount)
        return convert(inputBuffer, whenEmpty: .noDataNow)
    }

    /// Takes the samples the converter was still holding. It converts nothing
    /// after this.
    func convertTail() -> Bool {
        convert(nil, whenEmpty: .endOfStream)
    }

    private func convert(
        _ input: AVAudioPCMBuffer?,
        whenEmpty: AVAudioConverterInputStatus
    ) -> Bool {
        // The converter calls the block on this thread, before `convert`
        // returns, but its type is `@Sendable`, and Xcode 26 rejects a plain
        // captured variable there.
        nonisolated(unsafe) var remaining = input
        var conversionError: NSError?
        let status = converter.convert(to: outputBuffer, error: &conversionError) { _, outStatus in
            let next = remaining
            remaining = nil
            outStatus.pointee = next == nil ? whenEmpty : .haveData
            return next
        }
        return status != .error && outputBuffer.frameLength > 0
    }
}

/// What one recording left behind, given to the session that made it when it
/// stops. Not kept on the recorder: the next recording, or a Cancel of one that
/// never opened the microphone, would answer for this one.
struct CaptureOutcome: Equatable, Sendable {
    let file: URL
    /// Chunks the gateway stream never got. Any at all, and only the file is
    /// whole.
    let droppedStreamChunks: Int
    /// Whether the on-device queue refused a chunk.
    let droppedLocalChunks: Bool
    /// The loudest sample. Zero means iOS handed this app silence, not that the
    /// user said nothing quietly.
    let peakLevel: Float
    /// The file could not be written in full, and holds only the first part.
    /// The streamed copies are unaffected.
    let fileIncomplete: Bool

    init(file: URL, pipeline: AudioCapturePipeline, droppedLocalChunks: Bool) {
        self.file = file
        droppedStreamChunks = pipeline.droppedChunkCount + pipeline.ringOverflowCount
        self.droppedLocalChunks = droppedLocalChunks
        peakLevel = pipeline.peakLevel
        fileIncomplete = pipeline.fileWriteFailed
    }
}
