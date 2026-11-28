// PSST (L2c): synthetic media for the tests (no fixtures in the repo).
import AVFoundation
import CoreVideo
import Foundation

enum MediaFixtures {
    static func temporaryDirectory() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("psst-content-tests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// AAC m4a with a sine tone: `loudFrom..<loudTo` seconds at full level, the rest at -40 dB.
    static func makeVoiceRecording(at url: URL, duration: TimeInterval, sampleRate: Double = 48000,
                                   loud: Range<Double> = 0..<1000) throws {
        let settings: [String: Any] = [AVFormatIDKey: Int(kAudioFormatMPEG4AAC), AVSampleRateKey: sampleRate,
                                       AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 128_000]
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let format = file.processingFormat
        let total = AVAudioFrameCount(duration * sampleRate)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: total)!
        buffer.frameLength = total
        let channel = buffer.floatChannelData![0]
        for i in 0..<Int(total) {
            let t = Double(i) / sampleRate
            let amplitude: Double = loud.contains(t) ? 0.8 : 0.008
            channel[i] = Float(amplitude * sin(2 * .pi * 440 * t))
        }
        try file.write(from: buffer)
    }

    /// H.264 .mov of `size` with moving colour frames at `fps`, optionally with an AAC tone muxed in.
    static func makeMovie(at url: URL, size: CGSize, duration: TimeInterval, fps: Int32 = 10, withAudio: Bool) async throws {
        let videoOnly = withAudio ? url.deletingLastPathComponent().appendingPathComponent("video-only-\(UUID().uuidString).mov") : url
        try await writeFrames(to: videoOnly, size: size, duration: duration, fps: fps)
        guard withAudio else { return }

        let audioURL = url.deletingLastPathComponent().appendingPathComponent("tone-\(UUID().uuidString).m4a")
        try makeVoiceRecording(at: audioURL, duration: duration, sampleRate: 44100)
        let composition = AVMutableComposition()
        let videoAsset = AVURLAsset(url: videoOnly), audioAsset = AVURLAsset(url: audioURL)
        let videoTrack = try await videoAsset.loadTracks(withMediaType: .video)[0]
        let audioTrack = try await audioAsset.loadTracks(withMediaType: .audio)[0]
        let range = CMTimeRange(start: .zero, duration: try await videoAsset.load(.duration))
        try composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)!
            .insertTimeRange(range, of: videoTrack, at: .zero)
        try composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)!
            .insertTimeRange(CMTimeRange(start: .zero, duration: min(range.duration, try await audioAsset.load(.duration))), of: audioTrack, at: .zero)
        let export = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough)!
        export.outputURL = url
        export.outputFileType = .mov
        await export.export()
        if export.status != .completed { throw export.error ?? CocoaError(.fileWriteUnknown) }
    }

    private static func writeFrames(to url: URL, size: CGSize, duration: TimeInterval, fps: Int32) async throws {
        try? FileManager.default.removeItem(at: url)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264,
                                                                         AVVideoWidthKey: Int(size.width), AVVideoHeightKey: Int(size.height)])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: Int(size.width), kCVPixelBufferHeightKey as String: Int(size.height)
        ])
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        let frames = Int(duration * Double(fps))
        for frame in 0..<frames {
            while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 1_000_000) }
            var pixelBuffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &pixelBuffer)
            let buffer = pixelBuffer!
            CVPixelBufferLockBaseAddress(buffer, [])
            let base = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
            let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
            for y in 0..<Int(size.height) {
                for x in 0..<Int(size.width) {
                    let p = base + y * bytesPerRow + x * 4
                    p[0] = UInt8((x + frame * 7) % 256); p[1] = UInt8(y % 256); p[2] = UInt8((frame * 20) % 256); p[3] = 255
                }
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: fps))
        }
        input.markAsFinished()
        await writer.finishWriting()
        if writer.status != .completed { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    }
}
