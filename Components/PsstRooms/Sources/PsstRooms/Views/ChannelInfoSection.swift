// PSST (L2-A): channel section of the room details — members, psst.pro link, mute, discussion room.
import SwiftUI

@MainActor
public final class PsstChannelInfoModel: ObservableObject {
    @Published public var memberCount: Int
    @Published public var link: String?
    @Published public var isMuted: Bool
    @Published public var discussionRoomID: String?
    @Published public private(set) var isWorking = false
    @Published public var copied = false

    /// Mutes / unmutes the channel (and its discussion room). Returns whether it worked.
    public var setMuted: ((Bool) async -> Bool)?
    public var openDiscussion: ((String) -> Void)?
    public var copyToPasteboard: ((String) -> Void)?

    public init(memberCount: Int, link: String?, isMuted: Bool, discussionRoomID: String?) {
        self.memberCount = memberCount
        self.link = link
        self.isMuted = isMuted
        self.discussionRoomID = discussionRoomID
    }

    public func toggleMute() async {
        guard let setMuted else { return }
        isWorking = true
        defer { isWorking = false }
        let target = !isMuted
        if await setMuted(target) { isMuted = target }
    }

    /// PSST (R-2701 B2): "N odberateľov / N subscribers".
    public var subscribersLabel: String { roomsPlural("channel_subscribers", memberCount) }

    public func copyLink() {
        guard let link else { return }
        copyToPasteboard?(link)
        copied = true
    }
}

public struct PsstChannelInfoSection: View {
    @ObservedObject var model: PsstChannelInfoModel

    public init(model: PsstChannelInfoModel) {
        self.model = model
    }

    public var body: some View {
        Section {
            // PSST (R-2701 B2): "N odberateľov / N subscribers"
            Label(model.subscribersLabel, systemImage: "person.2")

            if let link = model.link {
                VStack(alignment: .leading, spacing: 4) {
                    Label(roomsTr("channel_info_link"), systemImage: "link")
                    Text(link)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                HStack {
                    Button(model.copied ? roomsTr("channel_info_copied") : roomsTr("channel_info_copy")) { model.copyLink() }
                    Spacer()
                    if let url = URL(string: link) {
                        ShareLink(item: url) { Label(roomsTr("channel_info_share"), systemImage: "square.and.arrow.up") }
                    }
                }
                .buttonStyle(.borderless)
            }

            Toggle(isOn: Binding(get: { model.isMuted }, set: { _ in Task { await model.toggleMute() } })) {
                Label(roomsTr("channel_info_mute"), systemImage: model.isMuted ? "bell.slash" : "bell")
            }
            .disabled(model.isWorking || model.setMuted == nil)

            if let discussion = model.discussionRoomID, let open = model.openDiscussion {
                Button {
                    open(discussion)
                } label: {
                    Label(roomsTr("channel_info_discussion"), systemImage: "bubble.left.and.bubble.right")
                }
            }
        } header: {
            Label(roomsTr("channel_info_header"), systemImage: "megaphone")
        } footer: {
            Text(roomsTr("channel_info_footer"))
        }
    }
}
