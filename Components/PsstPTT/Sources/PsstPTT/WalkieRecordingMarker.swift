// PSST (R-2701-IOS2): which voice messages are walkie-talkie recordings (also received ones), and the duration a voice
// message shows before its file is loaded (never „0:00“).
import Foundation
import PsstRooms

public extension PsstWalkieRecording {
    /// Whether an own or received voice / audio message is a walkie-talkie recording. The SDK's timeline item doesn't
    /// carry unknown content keys, so the file name (or the body, which a caption-less media event sets to the file
    /// name) decides; the `eu.macet.psst.walkie_recording` content key is checked when the event JSON is at hand.
    static func isRecording(filename: String?, body: String?, eventJSON: String? = nil) -> Bool {
        if let filename, hasMarkerName(filename) { return true }
        if let body, hasMarkerName(body) { return true }
        if let eventJSON { return hasMarkerKey(eventJSON: eventJSON) }
        return false
    }

    /// The `eu.macet.psst.walkie_recording` key in the event's `content` (or at the top of a bare content JSON).
    static func hasMarkerKey(eventJSON: String) -> Bool {
        guard eventJSON.contains(extraContentKey), let object = PsstJSON.object(eventJSON) else { return false }
        if let content = object["content"] as? [String: Any], content[extraContentKey] != nil { return true }
        return object[extraContentKey] != nil
    }

    /// The `psst-walkie-` prefix, also behind a path and in any case.
    static func hasMarkerName(_ name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let lastComponent = trimmed.split(separator: "/").last.map(String.init) ?? trimmed
        return lastComponent.lowercased().hasPrefix(filenamePrefix)
    }

    /// The duration a voice message shows before it is loaded: `org.matrix.msc1767.audio` (the SDK sends it only
    /// together with a waveform), else `info.duration`; 0 when neither has a positive finite value (shown as „–:––“
    /// until the player has loaded the file and knows the real length).
    static func displayDuration(unstableAudio: TimeInterval?, info: TimeInterval?) -> TimeInterval {
        for candidate in [unstableAudio, info] {
            if let candidate, candidate.isFinite, candidate > 0 { return candidate }
        }
        return 0
    }

    /// Whether a duration is worth showing.
    static func isKnownDuration(_ duration: TimeInterval) -> Bool {
        duration.isFinite && duration > 0
    }
}
