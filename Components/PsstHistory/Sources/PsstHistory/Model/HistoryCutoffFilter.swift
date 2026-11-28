// PSST (L2-E): what the timeline and the room list still show after a clear. Works on a neutral description of the
// timeline items so it is tested here; the app maps its RoomTimelineItemProtocol items onto `HistoryTimelineEntry`.
import Foundation

public enum HistoryTimelineEntry: Equatable, Sendable {
    /// A real event (message, state event, a collapsed group: its newest event). Local echoes have no event ID.
    case event(timestamp: Date, eventID: String?)
    /// A day divider: shown only while a visible event follows it before the next divider.
    case dayDivider
    /// The read marker: shown only when the next event after it is visible.
    case readMarker
    /// Anything else (pagination indicator, start of the room): always kept.
    case other
}

public enum HistoryCutoffFilter {
    /// Indices of the entries that stay visible (timeline order: oldest first).
    public static func visibleIndices(_ entries: [HistoryTimelineEntry], marker: HistoryClearedMarker?) -> [Int] {
        guard let marker else { return Array(entries.indices) }

        var eventVisible = [Bool](repeating: false, count: entries.count)
        for (index, entry) in entries.enumerated() {
            if case let .event(timestamp, eventID) = entry {
                eventVisible[index] = !marker.hides(date: timestamp, eventID: eventID)
            }
        }

        var result: [Int] = []
        for (index, entry) in entries.enumerated() {
            switch entry {
            case .event:
                if eventVisible[index] { result.append(index) }
            case .other:
                result.append(index)
            case .dayDivider:
                // Keep when a visible event follows before the next divider.
                var next = index + 1
                var keep = false
                while next < entries.count {
                    if case .dayDivider = entries[next] { break }
                    if eventVisible[next] { keep = true; break }
                    next += 1
                }
                if keep { result.append(index) }
            case .readMarker:
                var next = index + 1
                while next < entries.count {
                    if case .event = entries[next] { break }
                    next += 1
                }
                if next < entries.count, eventVisible[next] { result.append(index) }
            }
        }
        return result
    }

    /// Whether the loaded timeline already reaches the cutoff: some loaded event is hidden, so paginating further back
    /// would only load more hidden history.
    public static func reachesCutoff(_ entries: [HistoryTimelineEntry], marker: HistoryClearedMarker?) -> Bool {
        guard let marker else { return false }
        return entries.contains { entry in
            if case let .event(timestamp, eventID) = entry { return marker.hides(date: timestamp, eventID: eventID) }
            return false
        }
    }

    /// Whether the room list must not preview the latest event (it lies before the cutoff).
    public static func hidesPreview(lastMessageDate: Date?, marker: HistoryClearedMarker?) -> Bool {
        guard let marker, let lastMessageDate else { return false }
        return marker.hides(date: lastMessageDate, eventID: nil)
    }
}
