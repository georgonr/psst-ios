// PSST (L2c): square crop + re-encode of a camera recording into the round-video MP4, plus its JPEG thumbnail.
import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

public struct PsstRoundVideoFile: Hashable, Sendable {
    public let url: URL
    public let thumbnailURL: URL
    public let duration: TimeInterval
    public let fileSize: UInt
    public let side: Int
    public let thumbnailSide: Int
    public let thumbnailFileSize: UInt

    public init(url: URL, thumbnailURL: URL, duration: TimeInterval, fileSize: UInt, side: Int, thumbnailSide: Int, thumbnailFileSize: UInt) {
        self.url = url
        self.thumbnailURL = thumbnailURL
        self.duration = duration
        self.fileSize = fileSize
        self.side = side
        self.thumbnailSide = thumbnailSide
        self.thumbnailFileSize = thumbnailFileSize
    }
}

public enum PsstRoundVideoEncoderError: Error, Equatable {
    case noVideoTrack
    case tooShort
    case readerFailed(String)
    case writerFailed(String)
    case thumbnailFailed
}

public enum PsstRoundVideoEncoder {
    /// Encodes `input` (any AVFoundation-readable movie) into `<outputDirectory>/<filename>` + a JPEG thumbnail.
    /// Longer inputs are cut at `PsstRoundVideo.maxDuration`.
    public static func encode(input: URL, outputDirectory: URL, filename: String = PsstRoundVideo.filename(),
                              mirrored: Bool = false) async throws -> PsstRoundVideoFile {
        let asset = AVURLAsset(url: input)
        guard let videoTrack = try await asset.loadTracks(withMediaType: .video).first else { throw PsstRoundVideoEncoderError.noVideoTrack }
        let audioTrack = try await asset.loadTracks(withMediaType: .audio).first
        let assetDuration = try await asset.load(.duration).seconds
        let duration = min(assetDuration, PsstRoundVideo.maxDuration)
        guard duration >= PsstRoundVideo.minDuration else { throw PsstRoundVideoEncoderError.tooShort }
        let (naturalSize, preferredTransform) = try await videoTrack.load(.naturalSize, .preferredTransform)

        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        let outputURL = outputDirectory.appendingPathComponent(filename)
        try? FileManager.default.removeItem(at: outputURL)

        let side = PsstRoundVideo.side
        let timeRange = CMTimeRange(start: .zero, duration: CMTime(seconds: duration, preferredTimescale: 600))

        // Reader
        let reader = try AVAssetReader(asset: asset)
        reader.timeRange = timeRange
        let composition = AVMutableVideoComposition()
        composition.renderSize = CGSize(width: side, height: side)
        composition.frameDuration = CMTime(value: 1, timescale: PsstRoundVideo.frameRate)
        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = timeRange
        let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: videoTrack)
        layer.setTransform(PsstRoundVideo.cropTransform(naturalSize: naturalSize, preferredTransform: preferredTransform,
                                                        side: CGFloat(side), mirrored: mirrored), at: .zero)
        instruction.layerInstructions = [layer]
        composition.instructions = [instruction]

        let videoOutput = AVAssetReaderVideoCompositionOutput(videoTracks: [videoTrack],
                                                              videoSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange])
        videoOutput.videoComposition = composition
        videoOutput.alwaysCopiesSampleData = false
        reader.add(videoOutput)

        // Writer
        let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: PsstRoundVideo.videoOutputSettings)
        videoInput.expectsMediaDataInRealTime = false
        writer.add(videoInput)

        // Audio only when both ends accept it (an output that is never drained would stall the reader).
        var audioOutput: AVAssetReaderTrackOutput?
        var audioInput: AVAssetWriterInput?
        if let audioTrack {
            let output = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM])
            output.alwaysCopiesSampleData = false
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: PsstRoundVideo.audioOutputSettings)
            input.expectsMediaDataInRealTime = false
            if reader.canAdd(output), writer.canAdd(input) {
                reader.add(output)
                writer.add(input)
                audioOutput = output
                audioInput = input
            }
        }

        guard reader.startReading() else { throw PsstRoundVideoEncoderError.readerFailed(reader.error?.localizedDescription ?? "start") }
        guard writer.startWriting() else { throw PsstRoundVideoEncoderError.writerFailed(writer.error?.localizedDescription ?? "start") }
        writer.startSession(atSourceTime: .zero)

        await withTaskGroup(of: Void.self) { group in
            group.addTask { await pump(output: videoOutput, input: videoInput, label: "video") }
            if let audioOutput, let audioInput {
                group.addTask { await pump(output: audioOutput, input: audioInput, label: "audio") }
            }
        }

        if reader.status == .failed {
            writer.cancelWriting()
            throw PsstRoundVideoEncoderError.readerFailed(reader.error?.localizedDescription ?? "read")
        }
        await writer.finishWriting()
        guard writer.status == .completed else {
            throw PsstRoundVideoEncoderError.writerFailed(writer.error?.localizedDescription ?? "finish")
        }

        let thumbnailURL = outputURL.deletingPathExtension().appendingPathExtension("jpg")
        let thumbnailSide = try await writeThumbnail(of: outputURL, to: thumbnailURL)
        let encodedDuration = try await AVURLAsset(url: outputURL).load(.duration).seconds
        return PsstRoundVideoFile(url: outputURL,
                                  thumbnailURL: thumbnailURL,
                                  duration: encodedDuration.isFinite ? encodedDuration : duration,
                                  fileSize: fileSize(outputURL),
                                  side: side,
                                  thumbnailSide: thumbnailSide,
                                  thumbnailFileSize: fileSize(thumbnailURL))
    }

    /// Writes the first frame as JPEG; returns its side in pixels.
    @discardableResult
    public static func writeThumbnail(of videoURL: URL, to url: URL) async throws -> Int {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: videoURL))
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 2)
        let image: CGImage
        do {
            image = try await generator.image(at: .zero).image
        } catch {
            throw PsstRoundVideoEncoderError.thumbnailFailed
        }
        try? FileManager.default.removeItem(at: url)
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw PsstRoundVideoEncoderError.thumbnailFailed
        }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw PsstRoundVideoEncoderError.thumbnailFailed }
        return image.width
    }

    static func fileSize(_ url: URL) -> UInt {
        ((try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? NSNumber)?.uintValue ?? 0
    }

    private static func pump(output: AVAssetReaderOutput, input: AVAssetWriterInput, label: String) async {
        let queue = DispatchQueue(label: "psst.round-video.\(label)")
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            var finished = false
            input.requestMediaDataWhenReady(on: queue) {
                guard !finished else { return }
                while input.isReadyForMoreMediaData {
                    if let buffer = output.copyNextSampleBuffer() {
                        if !input.append(buffer) {
                            finished = true
                            input.markAsFinished()
                            continuation.resume()
                            return
                        }
                    } else {
                        finished = true
                        input.markAsFinished()
                        continuation.resume()
                        return
                    }
                }
            }
        }
    }
}
