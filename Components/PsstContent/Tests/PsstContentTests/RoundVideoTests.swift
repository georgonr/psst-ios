// PSST (L2c): round video — marker, encode settings, crop transform, real encode and the recorder state machine.
import AVFoundation
import CoreGraphics
import Foundation
@testable import PsstContent
import SwiftUI
import Testing

@Suite struct RoundVideoFormatTests {
    @Test func markerRoundTrip() throws {
        let extra = try #require(try JSONSerialization.jsonObject(with: Data(PsstRoundVideo.extraContentJSON.utf8)) as? [String: Any])
        #expect(extra["eu.macet.psst.round_video"] as? Bool == true)
        var content: [String: Any] = ["msgtype": "m.video", "body": "psst-round-video.mp4", "info": ["w": 384, "h": 384]]
        #expect(!PsstRoundVideo.isRoundVideo(content: content))
        content.merge(extra) { _, new in new }
        #expect(PsstRoundVideo.isRoundVideo(content: content))
        let event = String(decoding: try JSONSerialization.data(withJSONObject: ["type": "m.room.message", "content": content]), as: UTF8.self)
        #expect(PsstRoundVideo.isRoundVideo(eventJSON: event))
        // MSC4546 from other clients
        #expect(PsstRoundVideo.isRoundVideo(eventJSON: #"{"content":{"msgtype":"m.video","info":{"circle":true}}}"#))
        #expect(!PsstRoundVideo.isRoundVideo(eventJSON: #"{"content":{"msgtype":"m.video","info":{"circle":false}}}"#))
        #expect(!PsstRoundVideo.isRoundVideo(eventJSON: nil))
    }

    @Test func encodeSettingsArePortable() throws {
        let video = PsstRoundVideo.videoOutputSettings
        #expect(video[AVVideoCodecKey] as? AVVideoCodecType == .h264)
        #expect(video[AVVideoWidthKey] as? Int == 384)
        #expect(video[AVVideoHeightKey] as? Int == 384)
        let compression = try #require(video[AVVideoCompressionPropertiesKey] as? [String: Any])
        #expect(compression[AVVideoProfileLevelKey] as? String == AVVideoProfileLevelH264MainAutoLevel)
        #expect(compression[AVVideoAverageBitRateKey] as? Int == 1_000_000)
        let audio = PsstRoundVideo.audioOutputSettings
        #expect(audio[AVFormatIDKey] as? AudioFormatID == kAudioFormatMPEG4AAC)
        #expect(audio[AVNumberOfChannelsKey] as? Int == 1)
        #expect(PsstRoundVideo.mimeType == "video/mp4")
        // 60 s at the configured bit rates stays well below a typical 50 MB upload limit
        #expect(PsstRoundVideo.estimatedMaxFileSize < 9_000_000)
        #expect(PsstRoundVideo.fits(fileSize: 8_000_000, maxUploadSize: 50_000_000))
        #expect(!PsstRoundVideo.fits(fileSize: 8_000_000, maxUploadSize: 5_000_000))
        #expect(PsstRoundVideo.fits(fileSize: 8_000_000, maxUploadSize: nil))
        #expect(PsstRoundVideo.maxDuration == 60)
    }

    @Test func filenameIsReadable() {
        let name = PsstRoundVideo.filename(date: Date(timeIntervalSince1970: 0))
        #expect(name.hasPrefix("psst-round-video-"))
        #expect(name.hasSuffix(".mp4"))
    }

    @Test func cropTransformCentresTheSquare() {
        func mapped(_ p: CGPoint, _ t: CGAffineTransform) -> CGPoint { p.applying(t) }
        // landscape 1920×1080: the centre 1080×1080 maps to 0…384
        let landscape = PsstRoundVideo.cropTransform(naturalSize: CGSize(width: 1920, height: 1080), preferredTransform: .identity, side: 384)
        let a = mapped(CGPoint(x: 420, y: 0), landscape), b = mapped(CGPoint(x: 1500, y: 1080), landscape)
        #expect(abs(a.x) < 0.001 && abs(a.y) < 0.001)
        #expect(abs(b.x - 384) < 0.001 && abs(b.y - 384) < 0.001)

        // portrait camera: natural 1920×1080 rotated by 90° (preferredTransform), display 1080×1920
        let rotate = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 1080, ty: 0)
        let portrait = PsstRoundVideo.cropTransform(naturalSize: CGSize(width: 1920, height: 1080), preferredTransform: rotate, side: 384)
        let rect = CGRect(x: 0, y: 0, width: 1920, height: 1080).applying(portrait)
        #expect(abs(rect.width - 384) < 0.001)              // short side → 384
        #expect(abs(rect.height - 384 * 1920 / 1080) < 0.01)
        #expect(abs(rect.midX - 192) < 0.01 && abs(rect.midY - 192) < 0.01) // centred

        // mirrored: left and right swap
        let mirrored = PsstRoundVideo.cropTransform(naturalSize: CGSize(width: 1920, height: 1080), preferredTransform: .identity, side: 384, mirrored: true)
        let m = mapped(CGPoint(x: 420, y: 0), mirrored)
        #expect(abs(m.x - 384) < 0.001)
    }
}

@Suite(.serialized) struct RoundVideoEncoderTests {
    @Test func encodesSquareH264AACWithThumbnail() async throws {
        let dir = MediaFixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let input = dir.appendingPathComponent("capture.mov")
        try await MediaFixtures.makeMovie(at: input, size: CGSize(width: 640, height: 360), duration: 2, withAudio: true)

        let file = try await PsstRoundVideoEncoder.encode(input: input, outputDirectory: dir.appendingPathComponent("out"), filename: "round.mp4")
        #expect(file.url.pathExtension == "mp4")
        #expect(file.side == 384)
        #expect(abs(file.duration - 2) < 0.3)
        #expect(file.fileSize > 0)
        #expect(file.thumbnailFileSize > 0)
        #expect(file.thumbnailSide == 384)

        let asset = AVURLAsset(url: file.url)
        let video = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let size = try await video.load(.naturalSize)
        #expect(size == CGSize(width: 384, height: 384))
        let videoFormat = try #require(try await video.load(.formatDescriptions).first)
        #expect(CMFormatDescriptionGetMediaSubType(videoFormat) == kCMVideoCodecType_H264)
        let audio = try #require(try await asset.loadTracks(withMediaType: .audio).first)
        let audioFormat = try #require(try await audio.load(.formatDescriptions).first)
        #expect(CMFormatDescriptionGetMediaSubType(audioFormat) == kAudioFormatMPEG4AAC)
    }

    @Test func cutsAtMaximumDurationAndWorksWithoutAudio() async throws {
        let dir = MediaFixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let input = dir.appendingPathComponent("long.mov")
        try await MediaFixtures.makeMovie(at: input, size: CGSize(width: 160, height: 240), duration: 63, fps: 2, withAudio: false)
        let file = try await PsstRoundVideoEncoder.encode(input: input, outputDirectory: dir, filename: "long.mp4")
        #expect(file.duration <= PsstRoundVideo.maxDuration + 0.1)
        #expect(file.duration > PsstRoundVideo.maxDuration - 1.5)
        #expect(try await AVURLAsset(url: file.url).loadTracks(withMediaType: .audio).isEmpty)
    }

    @Test func rejectsTooShortAndNonVideo() async throws {
        let dir = MediaFixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let audioOnly = dir.appendingPathComponent("a.m4a")
        try MediaFixtures.makeVoiceRecording(at: audioOnly, duration: 1)
        await #expect(throws: PsstRoundVideoEncoderError.noVideoTrack) {
            try await PsstRoundVideoEncoder.encode(input: audioOnly, outputDirectory: dir)
        }
        let short = dir.appendingPathComponent("short.mov")
        try await MediaFixtures.makeMovie(at: short, size: CGSize(width: 64, height: 64), duration: 0.3, withAudio: false)
        await #expect(throws: PsstRoundVideoEncoderError.tooShort) {
            try await PsstRoundVideoEncoder.encode(input: short, outputDirectory: dir)
        }
    }
}

@MainActor
final class FakeCamera: PsstRoundVideoCamera {
    var started = false
    var recordingURL: URL?
    var completion: (@MainActor (Result<URL, Error>) -> Void)?
    var maxDuration: TimeInterval = 0
    var startError: Error?

    func start() async throws {
        if let startError { throw startError }
        started = true
    }

    func stop() { started = false }

    func startRecording(to url: URL, maxDuration: TimeInterval, completion: @escaping @MainActor (Result<URL, Error>) -> Void) {
        recordingURL = url
        self.maxDuration = maxDuration
        self.completion = completion
    }

    func stopRecording() {
        guard let recordingURL else { return }
        FileManager.default.createFile(atPath: recordingURL.path, contents: Data([1, 2, 3]))
        completion?(.success(recordingURL))
    }

    var previewView: AnyView { AnyView(Color.gray) }
}

@Suite @MainActor struct RoundVideoRecorderModelTests {
    func makeModel(camera: FakeCamera?, dir: URL, encodeResult: Result<PsstRoundVideoFile, Error>) -> PsstRoundVideoRecorderModel {
        PsstRoundVideoRecorderModel(camera: camera, workDirectory: dir) { input, _ in
            #expect(FileManager.default.fileExists(atPath: input.path))
            return try encodeResult.get()
        }
    }

    func file(_ dir: URL) -> PsstRoundVideoFile {
        PsstRoundVideoFile(url: dir.appendingPathComponent("r.mp4"), thumbnailURL: dir.appendingPathComponent("r.jpg"),
                           duration: 3, fileSize: 10, side: 384, thumbnailSide: 384, thumbnailFileSize: 5)
    }

    func waitForPhaseChange(_ model: PsstRoundVideoRecorderModel) async {
        for _ in 0..<200 where model.phase == .processing { try? await Task.sleep(nanoseconds: 5_000_000) }
    }

    @Test func pressAndHoldRecordsEncodesAndPreviews() async {
        let dir = MediaFixtures.temporaryDirectory()
        let camera = FakeCamera()
        let model = makeModel(camera: camera, dir: dir, encodeResult: .success(file(dir)))
        #expect(model.phase == .starting)
        await model.start()
        #expect(model.phase == .ready)
        model.pressBegan()
        #expect(model.isRecording)
        #expect(camera.maxDuration == 60)
        model.tick(startedAt: Date().addingTimeInterval(-30))
        #expect(abs(model.progress - 0.5) < 0.01)
        model.tick(startedAt: Date().addingTimeInterval(-90))
        #expect(model.progress == 1) // clamped at the maximum
        model.pressEnded()
        #expect(model.phase == .processing)
        await waitForPhaseChange(model)
        #expect(model.phase == .preview(file(dir)))
        #expect(!FileManager.default.fileExists(atPath: camera.recordingURL!.path)) // raw capture removed
        #expect(model.takeFileForSending() == file(dir))
        #expect(!camera.started)
    }

    @Test func tooShortGoesBackToReadyAndRetakeWorks() async {
        let dir = MediaFixtures.temporaryDirectory()
        let camera = FakeCamera()
        let model = makeModel(camera: camera, dir: dir, encodeResult: .failure(PsstRoundVideoEncoderError.tooShort))
        await model.start()
        model.pressBegan()
        model.pressEnded()
        await waitForPhaseChange(model)
        #expect(model.phase == .ready)

        let ok = makeModel(camera: camera, dir: dir, encodeResult: .success(file(dir)))
        await ok.start()
        ok.pressBegan()
        ok.pressEnded()
        await waitForPhaseChange(ok)
        ok.retake()
        #expect(ok.phase == .ready)
        #expect(ok.takeFileForSending() == nil)
    }

    @Test func noCameraOrPermissionShowsPlaceholder() async {
        let dir = MediaFixtures.temporaryDirectory()
        let none = makeModel(camera: nil, dir: dir, encodeResult: .success(file(dir)))
        #expect(none.phase == .unavailable(.cameraUnavailable))
        none.pressBegan()
        #expect(!none.isRecording)

        let denied = FakeCamera()
        denied.startError = PsstRoundVideoRecorderError.permissionDenied
        let model = makeModel(camera: denied, dir: dir, encodeResult: .success(file(dir)))
        await model.start()
        #expect(model.phase == .unavailable(.permissionDenied))
    }
}
