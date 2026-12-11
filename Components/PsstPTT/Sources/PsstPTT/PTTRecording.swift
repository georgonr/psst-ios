// PSST (R-2701-IOS D): every transmission of the local user is saved as a voice message in the walkie-talkie's chat.
//
// The page records the very microphone track it sends (MediaRecorder on the same MediaStreamTrack — no second
// capture, nothing touches the audio session the PushToTalk framework owns) and hands the file to the app, which
// converts it like the app's own voice messages (Ogg Opus, waveform, duration) and sends it into the parent room
// through the timeline's voice message path: end-to-end encrypted like any message there, with the normal message
// notification for the others. Only into an encrypted room (otherwise nothing is recorded).
//
// The marker: the file name starts with `psst-walkie-` (every client shows the event as a normal voice message;
// psst iOS shows a walkie-talkie icon), and the content carries `"eu.macet.psst.walkie_recording": {"version": 1}`
// for future clients (unknown keys are ignored by everyone else).
//
// PSST (R-2701-IOS2 B): with the native engine there is no page: the app records the transmission itself
// (AVAudioRecorder, AAC, while this device transmits and the PushToTalk framework has activated the audio session) and
// feeds the same conversion. Every transmission is kept, and its duration comes from the decoded samples.
import Foundation
import PsstRooms

public enum PsstWalkieRecording {
    public static let filenamePrefix = "psst-walkie-"
    public static let extraContentKey = "eu.macet.psst.walkie_recording"
    /// The sample rate of the converted audio (one Opus accepts; the app's voice messages use it too).
    public static let sampleRate: Double = 48000

    public static var extraContentJSON: String {
        PsstJSON.string([extraContentKey: ["version": 1]])
    }

    /// What VoiceOver says for the walkie-talkie icon of such a voice message.
    public static var accessibilityLabel: String {
        pttTr("walkie_recording_label")
    }

    public static func isWalkieRecording(filename: String) -> Bool {
        filename.hasPrefix(filenamePrefix)
    }

    /// PSST (R-2701-IOS2 B): every transmission is kept, however short — only one with no audio at all is not sent.
    public static func shouldSend(duration: TimeInterval) -> Bool {
        duration > 0
    }

    /// `psst-walkie-20261208-101530-7` (UTC time of the transmission and its seq), without an extension.
    public static func baseName(date: Date, seq: Int) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return "\(filenamePrefix)\(formatter.string(from: date))-\(seq)"
    }

    /// The voice message waveform: `count` values in 0…1 from the mono samples, the RMS of each slice on a 50 dB scale
    /// (0 = −50 dBFS or quieter, 1 = full scale) — the scale the app's own voice messages use.
    public static func waveform(samples: [Float], count: Int = 100) -> [Float] {
        guard count > 0 else { return [] }
        guard !samples.isEmpty else { return Array(repeating: 0, count: count) }
        var result: [Float] = []
        result.reserveCapacity(count)
        for index in 0..<count {
            let start = samples.count * index / count
            let end = max(start + 1, samples.count * (index + 1) / count)
            let slice = samples[start..<min(end, samples.count)]
            let meanSquare = slice.reduce(Float(0)) { $0 + $1 * $1 } / Float(slice.count)
            let rms = meanSquare.squareRoot()
            let decibels = rms > 0 ? 20 * log10(rms) : -160
            result.append(min(1, max(0, (decibels + 50) / 50)))
        }
        return result
    }

    /// Decodes the base64 file the page posts.
    public struct PageFile: Equatable, Sendable {
        public var id: Int
        public var mimeType: String?
        public var duration: TimeInterval
        public var data: Data?
        public var error: String?

        public init?(json: String) {
            guard let data = json.data(using: .utf8),
                  let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let id = (object["id"] as? NSNumber)?.intValue else {
                return nil
            }
            self.id = id
            mimeType = object["mime"] as? String
            duration = (object["duration"] as? NSNumber)?.doubleValue ?? 0
            self.data = (object["data"] as? String).flatMap { Data(base64Encoded: $0) }
            error = object["error"] as? String ?? (object["data"] != nil && self.data == nil ? "bad base64" : nil)
        }

        /// The extension AVFoundation needs to open the file.
        public var fileExtension: String {
            guard let mimeType = mimeType?.lowercased() else { return "m4a" }
            if mimeType.contains("webm") { return "webm" }
            if mimeType.contains("aac") && !mimeType.contains("mp4") { return "aac" }
            return "m4a"
        }
    }
}

/// PSST (R-2701-IOS A): when the app may route the walkie-talkie to the loudspeaker. Only from the earpiece (the
/// default of a play-and-record session on an iPhone): headphones, Bluetooth and CarPlay are left alone.
public enum PsstPTTAudioRoute {
    public static let receiverPort = "Receiver"

    public static func shouldUseSpeaker(outputPortTypes: [String]) -> Bool {
        !outputPortTypes.isEmpty && outputPortTypes.allSatisfy { $0 == receiverPort }
    }
}
