import Foundation

/// The WAV files vocaphone records, as a killed process leaves them.
///
/// `AVAudioFile` writes the samples as they come but the sizes only when it
/// closes. Killed before that, the header says the file holds no audio, and
/// everything that reads it (`AVAudioFile` included, which reports a length of
/// zero) believes the header.
enum RecordingWAV {
    private struct Layout {
        var dataSizeOffset: UInt64
        var declaredBytes: UInt64
        /// What follows the `data` header, whole samples only.
        var availableBytes: UInt64
        var fileBytes: UInt64
        var bytesPerSecond: UInt64

        /// Never closed, or cut short.
        var isUnfinished: Bool {
            (declaredBytes == 0 && availableBytes > 0) || declaredBytes > availableBytes + 1
        }

        var audioBytes: UInt64 { isUnfinished ? availableBytes : declaredBytes }
    }

    /// How much audio the file really holds; nil when it is not a WAV this
    /// can read.
    static func seconds(at url: URL) -> Double? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let layout = layout(of: handle) else { return nil }
        return Double(layout.audioBytes) / Double(layout.bytesPerSecond)
    }

    /// Whether there is anything to transcribe. A file that cannot be parsed
    /// but is not empty counts: better a Retry that fails than audio let go.
    static func hasAudio(at url: URL) -> Bool {
        if let seconds = seconds(at: url) { return seconds > 0 }
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int
        return (size ?? 0) > 0
    }

    /// Writes the sizes a killed process did not. The samples are not touched,
    /// and nor is a file that was closed properly. True when it was repaired.
    @discardableResult
    static func repairIfUnfinished(at url: URL) -> Bool {
        guard let handle = try? FileHandle(forUpdating: url) else { return false }
        defer { try? handle.close() }
        guard let layout = layout(of: handle), layout.isUnfinished,
              layout.fileBytes - 8 <= UInt64(UInt32.max)
        else { return false }
        do {
            try handle.seek(toOffset: 4)
            try handle.write(contentsOf: littleEndian(UInt32(layout.fileBytes - 8)))
            try handle.seek(toOffset: layout.dataSizeOffset)
            try handle.write(contentsOf: littleEndian(UInt32(layout.availableBytes)))
            return true
        } catch {
            return false
        }
    }

    private static func layout(of handle: FileHandle) -> Layout? {
        guard let size = try? handle.seekToEnd(), size >= 12,
              let riff = read(handle, at: 0, count: 12),
              riff.prefix(4) == Data("RIFF".utf8), riff.suffix(4) == Data("WAVE".utf8)
        else { return nil }
        var offset: UInt64 = 12
        var bytesPerSecond: UInt64 = 0
        var bytesPerFrame: UInt64 = 0
        while offset + 8 <= size, let header = read(handle, at: offset, count: 8) {
            let length = integer(header, at: 4, bytes: 4)
            switch header.prefix(4) {
            case Data("fmt ".utf8):
                guard let format = read(handle, at: offset + 8, count: 16) else { return nil }
                bytesPerSecond = integer(format, at: 8, bytes: 4)
                bytesPerFrame = integer(format, at: 12, bytes: 2)
            case Data("data".utf8):
                guard bytesPerSecond > 0, bytesPerFrame > 0 else { return nil }
                let available = size - offset - 8
                return Layout(
                    dataSizeOffset: offset + 4,
                    declaredBytes: length,
                    availableBytes: available - available % bytesPerFrame,
                    fileBytes: size,
                    bytesPerSecond: bytesPerSecond
                )
            default:
                break
            }
            // Chunks are padded to an even length.
            offset += 8 + length + length % 2
        }
        return nil
    }

    private static func read(_ handle: FileHandle, at offset: UInt64, count: Int) -> Data? {
        guard (try? handle.seek(toOffset: offset)) != nil,
              let data = try? handle.read(upToCount: count), data.count == count
        else { return nil }
        return data
    }

    private static func integer(_ data: Data, at offset: Int, bytes: Int) -> UInt64 {
        data.dropFirst(offset).prefix(bytes).reversed().reduce(0) { $0 << 8 | UInt64($1) }
    }

    private static func littleEndian(_ value: UInt32) -> Data {
        withUnsafeBytes(of: value.littleEndian) { Data($0) }
    }
}
