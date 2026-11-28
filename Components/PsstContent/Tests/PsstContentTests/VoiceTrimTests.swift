// PSST (L2c): voice message trimming — range math, real AAC cut, waveform.
import AVFoundation
import Foundation
@testable import PsstContent
import Testing

@Suite struct TrimRangeTests {
    @Test func clampsHandles() {
        var range = PsstTrimRange(duration: 10)
        #expect(range.isFullRange)
        range.setStart(3)
        range.setEnd(7.5)
        #expect(range.start == 3 && range.end == 7.5 && range.length == 4.5)
        #expect(!range.isFullRange)
        range.setStart(7.2)   // would leave < 1 s
        #expect(range.start == 6.5)
        range.setEnd(-5)
        #expect(range.end == 7.5)  // at least start + 1 s
        range.setStart(-1)
        #expect(range.start == 0)
        range.setEnd(42)
        #expect(range.end == 10)
        range.setStart(fraction: 0.25)
        #expect(range.start == 2.5)
        #expect(range.startFraction == 0.25)
        range.setEnd(fraction: 0.5)
        #expect(range.endFraction == 0.5)
    }

    @Test func shortRecordingsCannotBeTrimmed() {
        let range = PsstTrimRange(duration: 0.6, start: 0.3)
        #expect(!range.canTrim)
        #expect(range.start == 0)
        #expect(range.end == 0.6)
        #expect(PsstTrimRange(duration: 0).length == 0)
    }

    @Test func frameRangeAndWaveformSlice() {
        let range = PsstTrimRange(duration: 10, start: 2, end: 5)
        let frames = range.frameRange(sampleRate: 48000, totalFrames: 480_000)
        #expect(frames.start == 96000 && frames.count == 144_000)
        #expect(PsstTrimRange(duration: 10, start: 9, end: 10).frameRange(sampleRate: 48000, totalFrames: 470_000).count == 470_000 - 432_000)
        let samples: [Float] = (0..<100).map(Float.init)
        let slice = range.slice(samples)
        #expect(slice.first == 20 && slice.last == 49 && slice.count == 30)
        #expect(PsstTrimRange(duration: 10).slice(samples).count == 100)
    }
}

@Suite struct AudioTrimmerTests {
    @Test func trimsAACRecordingAndUpdatesDurationAndWaveform() throws {
        let dir = MediaFixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let input = dir.appendingPathComponent("recording.m4a")
        // quiet 0–2 s, loud 2–4 s, quiet 4–6 s
        try MediaFixtures.makeVoiceRecording(at: input, duration: 6, loud: 2..<4)
        let original = try #require(PsstAudioTrimmer.duration(of: input))
        #expect(abs(original - 6) < 0.1)

        let before = try PsstWaveform.samples(url: input, count: 60)
        #expect(before.count == 60)
        #expect(before[30] > 0.8 && before[5] < 0.3) // loud middle, quiet start

        let output = dir.appendingPathComponent("trimmed.m4a")
        let range = PsstTrimRange(duration: original, start: 2, end: 4)
        let newDuration = try PsstAudioTrimmer.trim(input: input, output: output, range: range)
        #expect(abs(newDuration - 2) < 0.01)
        let measured = try #require(PsstAudioTrimmer.duration(of: output))
        #expect(abs(measured - 2) < 0.1)
        let format = try AVAudioFile(forReading: output).fileFormat
        #expect(format.settings[AVFormatIDKey] as? UInt32 == kAudioFormatMPEG4AAC)

        let after = try PsstWaveform.samples(url: output, count: 20)
        #expect(after[2..<18].allSatisfy { $0 > 0.8 }) // only the loud part is left
    }

    @Test func failsOnUnreadableInput() {
        let dir = MediaFixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let bogus = dir.appendingPathComponent("x.m4a")
        FileManager.default.createFile(atPath: bogus.path, contents: Data("nope".utf8))
        #expect(throws: PsstVoiceTrimError.unreadable) {
            try PsstAudioTrimmer.trim(input: bogus, output: dir.appendingPathComponent("y.m4a"), range: PsstTrimRange(duration: 5, start: 1))
        }
        #expect(PsstAudioTrimmer.duration(of: bogus) == nil)
    }
}

@Suite struct FormatTests {
    @Test func durations() {
        #expect(PsstContentFormat.duration(0) == "0:00")
        #expect(PsstContentFormat.duration(59.9) == "0:59")
        #expect(PsstContentFormat.duration(61) == "1:01")
        #expect(PsstContentFormat.preciseDuration(2.46) == "0:02.5")
        #expect(PsstContentFormat.preciseDuration(75.04) == "1:15.0")
    }
}
