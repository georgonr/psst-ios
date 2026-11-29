// PSST (L2c): trimming a recorded voice message before it is sent — range math, waveform and the audio cut.
import AVFoundation
import Foundation

/// Selected part of a recording, in seconds. Handles are clamped so at least `minLength` stays selected.
public struct PsstTrimRange: Equatable, Sendable {
    public static let minLength: TimeInterval = 1.0

    public let duration: TimeInterval
    public private(set) var start: TimeInterval
    public private(set) var end: TimeInterval

    public init(duration: TimeInterval, start: TimeInterval = 0, end: TimeInterval? = nil) {
        self.duration = max(0, duration)
        self.start = 0
        self.end = self.duration
        setStart(start)
        setEnd(end ?? self.duration)
    }

    /// The minimum selection; recordings shorter than `minLength` cannot be trimmed at all.
    public var effectiveMinLength: TimeInterval { min(Self.minLength, duration) }

    public var length: TimeInterval { end - start }
    public var startFraction: Double { duration > 0 ? start / duration : 0 }
    public var endFraction: Double { duration > 0 ? end / duration : 1 }
    /// Nothing to cut (within 50 ms at each end).
    public var isFullRange: Bool { start < 0.05 && duration - end < 0.05 }
    public var canTrim: Bool { duration > Self.minLength }

    public mutating func setStart(_ value: TimeInterval) {
        start = min(max(0, value), end - effectiveMinLength)
        start = max(0, start)
    }

    public mutating func setEnd(_ value: TimeInterval) {
        end = max(min(duration, value), start + effectiveMinLength)
        end = min(duration, end)
    }

    public mutating func setStart(fraction: Double) { setStart(fraction * duration) }
    public mutating func setEnd(fraction: Double) { setEnd(fraction * duration) }

    /// Frames of a file with `sampleRate` / `totalFrames` covered by the range.
    public func frameRange(sampleRate: Double, totalFrames: Int64) -> (start: Int64, count: Int64) {
        let first = min(totalFrames, max(0, Int64((start * sampleRate).rounded())))
        let last = min(totalFrames, max(first, Int64((end * sampleRate).rounded())))
        return (first, last - first)
    }

    /// Waveform samples of the selected part (waveform of `samples.count` buckets over the whole duration).
    public func slice(_ samples: [Float]) -> [Float] {
        guard !samples.isEmpty, duration > 0 else { return samples }
        let lower = min(samples.count - 1, max(0, Int((startFraction * Double(samples.count)).rounded(.down))))
        let upper = min(samples.count, max(lower + 1, Int((endFraction * Double(samples.count)).rounded(.up))))
        return Array(samples[lower..<upper])
    }
}

public enum PsstVoiceTrimError: Error, Equatable {
    case unreadable
    case emptyRange
}

public enum PsstAudioTrimmer {
    /// Writes the selected part of `input` to `output` in the same file format (AAC m4a for voice recordings).
    /// Returns the new duration in seconds.
    @discardableResult
    public static func trim(input: URL, output: URL, range: PsstTrimRange) throws -> TimeInterval {
        let source: AVAudioFile
        do { source = try AVAudioFile(forReading: input) } catch { throw PsstVoiceTrimError.unreadable }
        let format = source.processingFormat
        let (first, count) = range.frameRange(sampleRate: format.sampleRate, totalFrames: source.length)
        guard count > 0 else { throw PsstVoiceTrimError.emptyRange }

        try? FileManager.default.removeItem(at: output)
        var settings = source.fileFormat.settings
        settings.removeValue(forKey: AVChannelLayoutKey)
        let destination = try AVAudioFile(forWriting: output, settings: settings,
                                          commonFormat: format.commonFormat, interleaved: format.isInterleaved)
        source.framePosition = first
        let chunk: AVAudioFrameCount = 8192
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk) else { throw PsstVoiceTrimError.unreadable }
        var remaining = count
        while remaining > 0 {
            let frames = AVAudioFrameCount(min(Int64(chunk), remaining))
            try source.read(into: buffer, frameCount: frames)
            if buffer.frameLength == 0 { break }
            try destination.write(from: buffer)
            remaining -= Int64(buffer.frameLength)
        }
        return Double(count) / format.sampleRate
    }

    public static func duration(of url: URL) -> TimeInterval? {
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        return Double(file.length) / file.processingFormat.sampleRate
    }
}

public enum PsstWaveform {
    /// `count` loudness samples in 0…1 (RMS in dB, linearly mapped from -50 dB → 0 to 0 dB → 1, like Element X).
    public static func samples(url: URL, count: Int) throws -> [Float] {
        let file: AVAudioFile
        do { file = try AVAudioFile(forReading: url) } catch { throw PsstVoiceTrimError.unreadable }
        let format = file.processingFormat
        let total = file.length
        guard count > 0, total > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: format.sampleRate,
                                                                     channels: format.channelCount, interleaved: false) ?? format,
                                            frameCapacity: AVAudioFrameCount(total)) else { return [] }
        let floatFile = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        try floatFile.read(into: buffer)
        guard let channel = buffer.floatChannelData?[0] else { return [] }
        let frames = Int(buffer.frameLength)
        return (0..<count).map { bucket in
            let lower = frames * bucket / count
            let upper = max(lower + 1, frames * (bucket + 1) / count)
            var sum: Float = 0
            for i in lower..<min(upper, frames) { sum += channel[i] * channel[i] }
            let rms = sqrt(sum / Float(max(1, min(upper, frames) - lower)))
            let db = 20 * log10(max(rms, 1e-6))
            return max(0, min(1, (db + 50) / 50))
        }
    }
}
