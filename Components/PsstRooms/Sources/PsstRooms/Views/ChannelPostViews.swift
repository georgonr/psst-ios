// PSST (L2-A): what psst lab shows in a channel — the bar above the timeline, the footer under each post and the
// comments sheet.
import SwiftUI

/// Under each post of a channel: comment count, latest comment and reactions (from the discussion room).
public struct PsstChannelPostFooterView: View {
    let summary: PsstChannelPostSummary
    let onTap: () -> Void

    public init(summary: PsstChannelPostSummary, onTap: @escaping () -> Void) {
        self.summary = summary
        self.onTap = onTap
    }

    public var body: some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 4) {
                if !summary.reactions.isEmpty {
                    HStack(spacing: 4) {
                        ForEach(summary.reactions.prefix(6)) { reaction in
                            PsstReactionChip(reaction: reaction)
                        }
                    }
                }
                HStack(spacing: 6) {
                    Image(systemName: "bubble.left")
                    Text(summary.commentsLabel)
                        .fontWeight(.medium)
                    if let sender = summary.latestCommentSender, let body = summary.latestCommentBody {
                        Text(verbatim: "· \(sender): \(body)")
                            .lineLimit(1)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .font(.footnote)
                .foregroundStyle(Color.accentColor)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.secondary.opacity(0.1)))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(roomsTr("channel_comments_a11y", summary.commentsLabel))
    }
}

/// Looks up the feed of the channel by room ID (used inside the timeline cells).
public struct PsstChannelPostFooterHost: View {
    @ObservedObject private var runtime = PsstRoomsRuntime.shared
    let roomID: String
    let post: PsstChannelPost

    public init(roomID: String, post: PsstChannelPost) {
        self.roomID = roomID
        self.post = post
    }

    public var body: some View {
        if let feed = runtime.feed(for: roomID), feed.hasDiscussion {
            FeedFooter(feed: feed, post: post)
        }
    }

    private struct FeedFooter: View {
        @ObservedObject var feed: PsstChannelFeed
        let post: PsstChannelPost

        var body: some View {
            PsstChannelPostFooterView(summary: feed.summary(for: post.eventID)) {
                feed.openComments(for: post)
            }
            .padding(5)
        }
    }
}

struct PsstReactionChip: View {
    let reaction: PsstReactionCount

    var body: some View {
        HStack(spacing: 3) {
            Text(verbatim: reaction.key)
            Text(verbatim: "\(reaction.count)")
                .font(.caption.monospacedDigit())
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(Capsule().fill(reaction.includesMe ? Color.accentColor.opacity(0.25) : Color.secondary.opacity(0.15)))
        .overlay(Capsule().stroke(reaction.includesMe ? Color.accentColor : .clear, lineWidth: 1))
    }
}

/// Above the channel timeline: what this room is, member count, the discussion room.
public struct PsstChannelBanner: View {
    @ObservedObject var feed: PsstChannelFeed
    let canPost: Bool

    public init(feed: PsstChannelFeed, canPost: Bool) {
        self.feed = feed
        self.canPost = canPost
    }

    public var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "megaphone.fill")
                .foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 1) {
                Text(roomsTr("channel_banner_title"))
                    .font(.footnote.weight(.semibold))
                Text(canPost ? roomsTr("channel_banner_admin", feed.subscribersLabel) : roomsTr("channel_banner_member", feed.subscribersLabel))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if let discussion = feed.discussionRoomID, let open = feed.openDiscussionRoom {
                Button(roomsTr("channel_banner_discussion")) { open(discussion) }
                    .font(.footnote.weight(.medium))
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.bar)
    }
}

/// The comments sheet of one post.
public struct PsstChannelCommentsView: View {
    @ObservedObject var model: PsstChannelCommentsViewModel
    let onClose: () -> Void

    public init(model: PsstChannelCommentsViewModel, onClose: @escaping () -> Void) {
        self.model = model
        self.onClose = onClose
    }

    public var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                List {
                    Section {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(model.post.senderName).font(.subheadline.weight(.semibold))
                                Spacer()
                                Text(model.post.timestamp, style: .time).font(.caption).foregroundStyle(.secondary)
                            }
                            Text(model.post.body)
                                .font(.body)
                                .textSelection(.enabled)
                        }
                        .padding(.vertical, 4)
                        reactionBar
                    }

                    Section {
                        if model.isLoading, model.comments.isEmpty {
                            HStack { Spacer(); ProgressView(); Spacer() }
                        } else if model.comments.isEmpty {
                            Text(roomsTr("channel_comments_empty"))
                                .foregroundStyle(.secondary)
                        }
                        ForEach(model.comments) { comment in
                            CommentRow(comment: comment)
                        }
                    } header: {
                        Text(roomsTr("channel_comments_title"))
                    } footer: {
                        Text(roomsTr("channel_comments_footer"))
                    }
                }
                composer
            }
            .navigationTitle(roomsTr("channel_comments_title"))
            .psstInlineTitle()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(roomsTr("action_done"), action: onClose)
                }
            }
            .alert(roomsTr("channel_comments_title"),
                   isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } }),
                   actions: { Button(roomsTr("action_ok")) { model.errorMessage = nil } },
                   message: { Text(model.errorMessage ?? "") })
            .task { await model.start() }
            .onDisappear { model.stop() }
        }
    }

    private var reactionBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(model.reactions) { reaction in
                    Button { Task { await model.toggleReaction(reaction.key) } } label: { PsstReactionChip(reaction: reaction) }
                        .buttonStyle(.plain)
                }
                ForEach(PsstChannelCommentsViewModel.quickReactions.filter { key in !model.reactions.contains { $0.key == key } }, id: \.self) { key in
                    Button { Task { await model.toggleReaction(key) } } label: {
                        Text(verbatim: key)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .opacity(0.6)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(roomsTr("channel_react_a11y", key))
                }
            }
        }
    }

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField(roomsTr("channel_comment_placeholder"), text: $model.draft, axis: .vertical)
                .lineLimit(1...5)
                .textFieldStyle(.roundedBorder)
            Button {
                Task { await model.send() }
            } label: {
                if model.isSending {
                    ProgressView()
                } else {
                    Image(systemName: "arrow.up.circle.fill").font(.title2)
                }
            }
            .disabled(!model.canSend)
            .accessibilityLabel(roomsTr("channel_comment_send"))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private struct CommentRow: View {
        let comment: PsstChannelComment

        var body: some View {
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(comment.senderName)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(comment.isOwn ? Color.accentColor : .primary)
                    Spacer()
                    if comment.isPending {
                        Image(systemName: "clock").font(.caption2).foregroundStyle(.secondary)
                    }
                    Text(comment.timestamp, style: .time).font(.caption2).foregroundStyle(.secondary)
                }
                Text(comment.body)
                    .textSelection(.enabled)
            }
            .padding(.vertical, 2)
        }
    }
}

/// Presents the comments sheet of the feed's opened post. Put it in a `.background` of the room screen so that the
/// room screen's identity doesn't change when the feed appears.
public struct PsstChannelCommentsHost: View {
    @ObservedObject var feed: PsstChannelFeed

    public init(feed: PsstChannelFeed) {
        self.feed = feed
    }

    public var body: some View {
        Color.clear
            .sheet(item: $feed.openedPost) { post in
                PsstChannelCommentsSheet(post: post, feed: feed)
            }
    }
}

/// Keeps the comments view model alive while the sheet is shown.
struct PsstChannelCommentsSheet: View {
    @StateObject private var model: PsstChannelCommentsViewModel
    let feed: PsstChannelFeed

    init(post: PsstChannelPost, feed: PsstChannelFeed) {
        _model = StateObject(wrappedValue: PsstChannelCommentsViewModel(post: post, feed: feed))
        self.feed = feed
    }

    var body: some View {
        PsstChannelCommentsView(model: model) { feed.openedPost = nil }
    }
}

/// Above the timeline of a discussion room: which channel it belongs to.
public struct PsstDiscussionBanner: View {
    let channelRoomID: String
    let openChannel: ((String) -> Void)?

    public init(channelRoomID: String, openChannel: ((String) -> Void)?) {
        self.channelRoomID = channelRoomID
        self.openChannel = openChannel
    }

    public var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "bubble.left.and.bubble.right.fill")
                .foregroundStyle(Color.accentColor)
            Text(roomsTr("discussion_banner"))
                .font(.footnote)
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
            if let openChannel {
                Button(roomsTr("discussion_banner_open")) { openChannel(channelRoomID) }
                    .font(.footnote.weight(.medium))
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.bar)
    }
}

/// Everything psst lab shows above a room timeline (channel banner, discussion banner, topic tabs).
public struct PsstRoomTopBar: View {
    let feed: PsstChannelFeed?
    let canPostInChannel: Bool
    let discussionOfChannel: String?
    let topics: PsstTopicsViewModel?
    let openRoom: ((String) -> Void)?

    public init(feed: PsstChannelFeed?, canPostInChannel: Bool, discussionOfChannel: String?, topics: PsstTopicsViewModel?,
                openRoom: ((String) -> Void)?) {
        self.feed = feed
        self.canPostInChannel = canPostInChannel
        self.discussionOfChannel = discussionOfChannel
        self.topics = topics
        self.openRoom = openRoom
    }

    public var body: some View {
        VStack(spacing: 0) {
            if let feed {
                PsstChannelBanner(feed: feed, canPost: canPostInChannel)
            } else if let discussionOfChannel {
                PsstDiscussionBanner(channelRoomID: discussionOfChannel, openChannel: openRoom)
            }
            if let topics {
                TopicsIfEnabled(model: topics)
            }
        }
    }

    private struct TopicsIfEnabled: View {
        @ObservedObject var model: PsstTopicsViewModel

        var body: some View {
            if model.isEnabled {
                PsstTopicsBar(model: model)
            }
        }
    }
}
