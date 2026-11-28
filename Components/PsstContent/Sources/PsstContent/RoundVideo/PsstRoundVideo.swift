// PSST (L2c): round video messages — limits, encode settings and the event marker.
//
// A round video is a standard `m.video` (uploaded as an encrypted file with an encrypted thumbnail, exactly like a
// video from the gallery) whose `info` carries MSC4546 `circle: true` (Rust SDK `VideoInfo.circle`) and whose content
// additionally carries `"eu.macet.psst.round_video": true`. Clients that know neither just show a normal square video.
import AVFoundation
import CoreGraphics
import Foundation

public enum PsstRoundVideo {
    public static let markerKey = "eu.macet.psst.round_video"

    /// Same rule as the voice messages: the recording is stopped automatically at the maximum length.
    public static let maxDuration: TimeInterval = 60
    /// Shorter presses are treated as accidental and discarded (no empty messages).
    public static let minDuration: TimeInterval = 0.5

    /// Square output: 384×384 H.264 Main + AAC-LC mono in MP4 plays in every browser and on Android.
    public static let side = 384
    public static let frameRate: Int32 = 30
    public static let videoBitRate = 1_000_000
    public static let audioBitRate = 64000
    public static let audioSampleRate = 44100.0
    public static let audioChannels = 1
    public static let mimeType = "video/mp4"
    public static let thumbnailMimeType = "image/jpeg"

    /// Upper bound of the file size at the maximum length (+ ~5 % container overhead).
    public static var estimatedMaxFileSize: UInt {
        UInt(Double(videoBitRate + audioBitRate) * maxDuration / 8 * 1.05)
    }

    /// The same upload rule as every attachment (and voice message): the homeserver's `m.upload.size`.
    public static func fits(fileSize: UInt, maxUploadSize: UInt?) -> Bool {
        guard let maxUploadSize, maxUploadSize > 0 else { return true }
        return fileSize <= maxUploadSize
    }

    /// Extra top-level content merged into the m.video event (UploadParameters.extraContentJson).
    public static var extraContentJSON: String { "{\"\(markerKey)\":true}" }

    /// True when an event (whole event JSON or content only) is marked as a round video.
    public static func isRoundVideo(eventJSON: String?) -> Bool {
        guard let eventJSON, let data = eventJSON.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        let content = (object["content"] as? [String: Any]) ?? object
        return isRoundVideo(content: content)
    }

    public static func isRoundVideo(content: [String: Any]) -> Bool {
        if content[markerKey] as? Bool == true { return true }
        // MSC4546 (stable and unstable spellings), so round videos from other clients render round too.
        if let info = content["info"] as? [String: Any] {
            return info["circle"] as? Bool == true || info["org.matrix.msc4546.circle"] as? Bool == true
        }
        return false
    }

    /// File name = `body` of the m.video event, i.e. what other clients show as the file name.
    public static func filename(date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return "psst-round-video-\(formatter.string(from: date)).mp4"
    }

    // MARK: - Encode settings

    public static var videoOutputSettings: [String: Any] {
        [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: side,
            AVVideoHeightKey: side,
            AVVideoScalingModeKey: AVVideoScalingModeResizeAspectFill,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: videoBitRate,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264MainAutoLevel,
                AVVideoMaxKeyFrameIntervalKey: Int(frameRate) * 2,
                AVVideoAllowFrameReorderingKey: false
            ] as [String: Any]
        ]
    }

    public static var audioOutputSettings: [String: Any] {
        [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVNumberOfChannelsKey: audioChannels,
            AVSampleRateKey: audioSampleRate,
            AVEncoderBitRateKey: audioBitRate
        ]
    }

    /// Transform that maps the source track (natural size + preferred transform, e.g. a portrait camera recording)
    /// onto a centred square crop of `side`×`side`, optionally mirrored horizontally (front camera "selfie" view).
    public static func cropTransform(naturalSize: CGSize, preferredTransform: CGAffineTransform,
                                     side: CGFloat = CGFloat(PsstRoundVideo.side), mirrored: Bool = false) -> CGAffineTransform {
        let displayRect = CGRect(origin: .zero, size: naturalSize).applying(preferredTransform)
        let width = abs(displayRect.width), height = abs(displayRect.height)
        guard width > 0, height > 0 else { return .identity }
        let scale = side / min(width, height)
        var transform = preferredTransform
            .concatenating(CGAffineTransform(translationX: -displayRect.minX, y: -displayRect.minY))
            .concatenating(CGAffineTransform(scaleX: scale, y: scale))
            .concatenating(CGAffineTransform(translationX: -(width * scale - side) / 2, y: -(height * scale - side) / 2))
        if mirrored {
            transform = transform.concatenating(CGAffineTransform(scaleX: -1, y: 1)).concatenating(CGAffineTransform(translationX: side, y: 0))
        }
        return transform
    }
}
