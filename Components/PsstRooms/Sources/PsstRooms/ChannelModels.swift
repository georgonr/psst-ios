// PSST (L2-A): channel posts, anchors, comments and the per-post summary shown under each post.
import Foundation

/// A post in the channel room (any message-like event an admin sent).
public struct PsstChannelPost: Identifiable, Hashable, Sendable {
    public var id: String { eventID }
    public var eventID: String
    public var senderName: String
    public var body: String
    public var timestamp: Date

    public init(eventID: String, senderName: String, body: String, timestamp: Date) {
        self.eventID = eventID
        self.senderName = senderName
        self.body = body
        self.timestamp = timestamp
    }
}

public struct PsstReactionCount: Hashable, Sendable, Identifiable {
    public var id: String { key }
    public var key: String
    public var count: Int
    public var includesMe: Bool

    public init(key: String, count: Int, includesMe: Bool) {
        self.key = key
        self.count = count
        self.includesMe = includesMe
    }
}

/// An anchor message in the discussion room as seen in its timeline.
public struct PsstChannelAnchor: Hashable, Sendable {
    public var eventID: String
    public var post: PsstChannelPostRef
    public var timestamp: Date
    public var replyCount: Int
    public var reactions: [PsstReactionCount]
    public var latestCommentSender: String?
    public var latestCommentBody: String?

    public init(eventID: String, post: PsstChannelPostRef, timestamp: Date, replyCount: Int = 0,
                reactions: [PsstReactionCount] = [], latestCommentSender: String? = nil, latestCommentBody: String? = nil) {
        self.eventID = eventID
        self.post = post
        self.timestamp = timestamp
        self.replyCount = replyCount
        self.reactions = reactions
        self.latestCommentSender = latestCommentSender
        self.latestCommentBody = latestCommentBody
    }

    /// Reads an anchor from a discussion room message content (the timeline item's original JSON).
    public static func parse(eventID: String, eventJSON: String?, timestamp: Date, replyCount: Int = 0,
                             reactions: [PsstReactionCount] = []) -> PsstChannelAnchor? {
        guard let content = PsstJSON.content(ofEvent: eventJSON), let ref = PsstChannelPostRef(messageContent: content) else { return nil }
        return PsstChannelAnchor(eventID: eventID, post: ref, timestamp: timestamp, replyCount: replyCount, reactions: reactions)
    }
}

/// What psst lab shows under a channel post.
public struct PsstChannelPostSummary: Equatable, Sendable {
    /// The anchor that comments go to (nil until someone comments or reacts).
    public var anchorEventID: String?
    public var commentCount: Int
    public var reactions: [PsstReactionCount]
    public var latestCommentSender: String?
    public var latestCommentBody: String?

    public static let empty = PsstChannelPostSummary(anchorEventID: nil, commentCount: 0, reactions: [])

    public init(anchorEventID: String?, commentCount: Int, reactions: [PsstReactionCount],
                latestCommentSender: String? = nil, latestCommentBody: String? = nil) {
        self.anchorEventID = anchorEventID
        self.commentCount = commentCount
        self.reactions = reactions
        self.latestCommentSender = latestCommentSender
        self.latestCommentBody = latestCommentBody
    }

    /// "Komentovať" for none, then "1 komentár", "2 komentáre", "5 komentárov" (PSST R-2701 B4).
    public var commentsLabel: String {
        commentCount == 0 ? roomsTr("channel_comments_none") : roomsPlural("channel_comments", commentCount)
    }
}

public enum PsstChannelMerge {
    /// One summary per channel post. When two people created an anchor for the same post at the same time, the
    /// earliest anchor (then the smaller event ID) wins: comments and reactions are read from it and new ones go to it.
    public static func summaries(anchors: [PsstChannelAnchor], channelRoomID: String) -> [String: PsstChannelPostSummary] {
        var canonical: [String: PsstChannelAnchor] = [:]
        for anchor in anchors where anchor.post.roomID == channelRoomID {
            if let existing = canonical[anchor.post.eventID] {
                if (anchor.timestamp, anchor.eventID) < (existing.timestamp, existing.eventID) {
                    canonical[anchor.post.eventID] = anchor
                }
            } else {
                canonical[anchor.post.eventID] = anchor
            }
        }
        return canonical.mapValues { anchor in
            PsstChannelPostSummary(anchorEventID: anchor.eventID,
                                   commentCount: anchor.replyCount,
                                   reactions: sortedReactions(anchor.reactions),
                                   latestCommentSender: anchor.latestCommentSender,
                                   latestCommentBody: anchor.latestCommentBody)
        }
    }

    public static func sortedReactions(_ reactions: [PsstReactionCount]) -> [PsstReactionCount] {
        reactions.filter { $0.count > 0 }.sorted { ($0.count, $1.key) > ($1.count, $0.key) }
    }
}

/// A comment (thread reply to the anchor) in the comments sheet.
public struct PsstChannelComment: Identifiable, Hashable, Sendable {
    public var id: String
    public var senderID: String
    public var senderName: String
    public var body: String
    public var timestamp: Date
    public var isOwn: Bool
    /// Still being sent (local echo).
    public var isPending: Bool

    public init(id: String, senderID: String, senderName: String, body: String, timestamp: Date, isOwn: Bool, isPending: Bool = false) {
        self.id = id
        self.senderID = senderID
        self.senderName = senderName
        self.body = body
        self.timestamp = timestamp
        self.isOwn = isOwn
        self.isPending = isPending
    }
}

/// The comment thread of one anchor, as delivered by the app (thread timeline of the discussion room).
public struct PsstChannelThread: Equatable, Sendable {
    public var comments: [PsstChannelComment]
    /// Reactions on the anchor (= on the post).
    public var reactions: [PsstReactionCount]

    public init(comments: [PsstChannelComment], reactions: [PsstReactionCount]) {
        self.comments = comments
        self.reactions = reactions
    }
}
