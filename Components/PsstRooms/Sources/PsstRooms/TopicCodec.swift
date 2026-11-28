// PSST (L2-A): topics (Témy) — a group with `eu.macet.psst.topics` {"enabled":true} shows its topics as tabs.
//
// A topic is a thread: its root is an m.room.message (m.text) with the readable body "📌 <title>" and
// `eu.macet.psst.topic` {"title","closed"}. Renaming and closing by the topic's author are standard m.replace edits of
// the root (body "🔒 <title>" when closed). Admins (who may send state) can close any topic: its root event ID is
// listed in `closed` of the `eu.macet.psst.topics` state (IDs only, no titles). Replies are ordinary thread replies,
// so every Matrix client shows a topic as a thread with a readable first message.
import Foundation

public struct PsstTopicsState: Equatable, Sendable {
    public var enabled: Bool
    /// Topics closed by an admin (root event IDs).
    public var closed: [String]

    public init(enabled: Bool, closed: [String] = []) {
        self.enabled = enabled
        self.closed = closed
    }

    public init(content: [String: Any]) {
        enabled = PsstJSON.bool(content["enabled"]) ?? false
        closed = ((content["closed"] as? [Any]) ?? []).compactMap { $0 as? String }.filter { $0.hasPrefix("$") }
    }

    public init(json: String?) {
        self.init(content: PsstJSON.object(json) ?? [:])
    }

    public var content: [String: Any] {
        var content: [String: Any] = ["enabled": enabled]
        if !closed.isEmpty { content["closed"] = closed }
        return content
    }

    public var json: String { PsstJSON.string(content) }

    public func settingClosed(_ isClosed: Bool, rootEventID: String) -> PsstTopicsState {
        var copy = self
        copy.closed.removeAll { $0 == rootEventID }
        if isClosed { copy.closed.append(rootEventID) }
        return copy
    }
}

public struct PsstTopic: Identifiable, Hashable, Codable, Sendable {
    public var id: String { rootEventID }
    public var rootEventID: String
    public var title: String
    /// Closed by its author (edit of the root).
    public var closedByAuthor: Bool
    /// Closed by an admin (`closed` list of the topics state).
    public var closedByAdmin: Bool
    public var senderID: String
    public var createdAt: Date
    public var replyCount: Int
    public var lastActivity: Date

    public init(rootEventID: String, title: String, closedByAuthor: Bool = false, closedByAdmin: Bool = false,
                senderID: String, createdAt: Date, replyCount: Int = 0, lastActivity: Date? = nil) {
        self.rootEventID = rootEventID
        self.title = title
        self.closedByAuthor = closedByAuthor
        self.closedByAdmin = closedByAdmin
        self.senderID = senderID
        self.createdAt = createdAt
        self.replyCount = replyCount
        self.lastActivity = lastActivity ?? createdAt
    }

    public var isClosed: Bool { closedByAuthor || closedByAdmin }
}

public enum PsstTopicCodec {
    public static let openPrefix = "📌 "
    public static let closedPrefix = "🔒 "
    public static let maxTitleLength = 80

    public static func normalizedTitle(_ title: String) -> String {
        let singleLine = title.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return String(singleLine.prefix(maxTitleLength))
    }

    public static func body(title: String, closed: Bool) -> String {
        (closed ? closedPrefix : openPrefix) + title
    }

    static func topicObject(title: String, closed: Bool) -> [String: Any] {
        ["title": title, "closed": closed]
    }

    /// The root message of a new topic.
    public static func rootContent(title: String) -> [String: Any] {
        let title = normalizedTitle(title)
        return ["msgtype": "m.text",
                "body": body(title: title, closed: false),
                PsstRoomsEventType.topicKey: topicObject(title: title, closed: false)]
    }

    /// An m.replace edit of the root: rename and/or close / reopen.
    public static func editContent(rootEventID: String, title: String, closed: Bool) -> [String: Any] {
        let title = normalizedTitle(title)
        let newContent: [String: Any] = ["msgtype": "m.text",
                                         "body": body(title: title, closed: closed),
                                         PsstRoomsEventType.topicKey: topicObject(title: title, closed: closed)]
        return ["msgtype": "m.text",
                "body": "* " + body(title: title, closed: closed),
                "m.new_content": newContent,
                "m.relates_to": ["rel_type": "m.replace", "event_id": rootEventID]]
    }

    /// Title and closed flag of a root message: from its latest edit if there is one, else from the original.
    /// Returns nil when the message is not a topic root.
    public static func parse(originalEventJSON: String?, latestEditEventJSON: String?) -> (title: String, closed: Bool)? {
        guard let original = PsstJSON.content(ofEvent: originalEventJSON),
              let base = topicFields(original) else { return nil }
        if let edit = PsstJSON.content(ofEvent: latestEditEventJSON),
           let newContent = edit["m.new_content"] as? [String: Any],
           let edited = topicFields(newContent) {
            return edited
        }
        return base
    }

    static func topicFields(_ content: [String: Any]) -> (title: String, closed: Bool)? {
        guard let topic = content[PsstRoomsEventType.topicKey] as? [String: Any],
              let title = topic["title"] as? String else { return nil }
        let normalized = normalizedTitle(title)
        guard !normalized.isEmpty else { return nil }
        return (normalized, PsstJSON.bool(topic["closed"]) ?? false)
    }
}

/// A topic root seen in the room timeline (the app feeds these).
public struct PsstTopicObservation: Hashable, Sendable {
    public var rootEventID: String
    public var senderID: String
    public var timestamp: Date
    public var title: String
    public var closed: Bool
    public var replyCount: Int
    public var latestReplyAt: Date?

    public init(rootEventID: String, senderID: String, timestamp: Date, title: String, closed: Bool,
                replyCount: Int = 0, latestReplyAt: Date? = nil) {
        self.rootEventID = rootEventID
        self.senderID = senderID
        self.timestamp = timestamp
        self.title = title
        self.closed = closed
        self.replyCount = replyCount
        self.latestReplyAt = latestReplyAt
    }

    /// From a timeline item: original event JSON, latest edit JSON and the thread summary.
    public static func parse(rootEventID: String, senderID: String, timestamp: Date, originalEventJSON: String?,
                             latestEditEventJSON: String?, replyCount: Int, latestReplyAt: Date?) -> PsstTopicObservation? {
        guard let fields = PsstTopicCodec.parse(originalEventJSON: originalEventJSON, latestEditEventJSON: latestEditEventJSON) else {
            return nil
        }
        return PsstTopicObservation(rootEventID: rootEventID, senderID: senderID, timestamp: timestamp, title: fields.title,
                                    closed: fields.closed, replyCount: replyCount, latestReplyAt: latestReplyAt)
    }
}

public enum PsstTopicMerge {
    /// Merges what the timeline shows now into the topics known before (cache): a topic stays a tab even after its
    /// root scrolled out of the loaded timeline; newer observations win; admin-closed comes from the state.
    public static func merge(known: [PsstTopic], observed: [PsstTopicObservation], state: PsstTopicsState) -> [PsstTopic] {
        var byID: [String: PsstTopic] = [:]
        for topic in known { byID[topic.rootEventID] = topic }
        for observation in observed {
            var topic = byID[observation.rootEventID] ?? PsstTopic(rootEventID: observation.rootEventID, title: observation.title,
                                                                    senderID: observation.senderID, createdAt: observation.timestamp)
            topic.title = observation.title
            topic.closedByAuthor = observation.closed
            topic.senderID = observation.senderID
            topic.createdAt = observation.timestamp
            topic.replyCount = max(observation.replyCount, 0)
            topic.lastActivity = max(observation.latestReplyAt ?? observation.timestamp, observation.timestamp)
            byID[observation.rootEventID] = topic
        }
        let closed = Set(state.closed)
        return byID.values.map { topic in
            var topic = topic
            topic.closedByAdmin = closed.contains(topic.rootEventID)
            return topic
        }
        .sorted(by: tabOrder)
    }

    /// Open topics first, most recently active first; closed topics at the end.
    public static func tabOrder(_ lhs: PsstTopic, _ rhs: PsstTopic) -> Bool {
        if lhs.isClosed != rhs.isClosed { return !lhs.isClosed }
        if lhs.lastActivity != rhs.lastActivity { return lhs.lastActivity > rhs.lastActivity }
        return lhs.rootEventID < rhs.rootEventID
    }
}
