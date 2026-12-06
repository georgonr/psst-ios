// PSST (L2-A): creating a channel = channel room + discussion room + the two linking state events.
import Foundation

/// Room creation on top of the Matrix SDK (implemented in the app).
@MainActor
public protocol PsstChannelCreator: AnyObject {
    var ownUserID: String { get }
    /// Creates the room and returns its ID.
    func createRoom(_ spec: PsstRoomCreationSpec) async -> String?
    func sendState(roomID: String, eventType: String, contentJSON: String) async -> Bool
}

public enum PsstChannelCreationError: Error, Equatable {
    case invalid([PsstChannelValidationError])
    case channelRoomFailed
    case discussionRoomFailed
    case linkingFailed
}

public struct PsstCreatedChannel: Equatable, Sendable {
    public var channelRoomID: String
    public var discussionRoomID: String
    public var link: String?
}

public enum PsstChannelCreationFlow {
    /// 1. channel room, 2. discussion room restricted to channel members, 3. `eu.macet.psst.channel` in the channel,
    /// 4. `eu.macet.psst.channel_discussion` in the discussion room, 5. remembered in the registry.
    @MainActor
    public static func create(_ request: PsstChannelCreationRequest, creator: PsstChannelCreator,
                              registry: PsstRoomsRegistry? = nil) async -> Result<PsstCreatedChannel, PsstChannelCreationError> {
        let errors = PsstChannelSpecs.validate(request)
        guard errors.isEmpty else { return .failure(.invalid(errors)) }

        guard let channelID = await creator.createRoom(PsstChannelSpecs.channelRoom(request)) else {
            return .failure(.channelRoomFailed)
        }
        guard let discussionID = await creator.createRoom(PsstChannelSpecs.discussionRoom(request, channelRoomID: channelID)) else {
            return .failure(.discussionRoomFailed)
        }
        let via = [request.serverName]
        let channelState = PsstChannelState(discussionRoomID: discussionID, via: via)
        let discussionState = PsstChannelDiscussionState(channelRoomID: channelID, via: via)
        let linked1 = await creator.sendState(roomID: channelID, eventType: PsstRoomsEventType.channel, contentJSON: channelState.json)
        let linked2 = await creator.sendState(roomID: discussionID, eventType: PsstRoomsEventType.channelDiscussion,
                                              contentJSON: discussionState.json)
        guard linked1, linked2 else { return .failure(.linkingFailed) }

        (registry ?? .shared).markChannel(channelID, state: channelState)
        (registry ?? .shared).markDiscussion(discussionID, channelRoomID: channelID)
        let alias = request.normalizedAlias.map { "#\($0):\(request.serverName)" }
        return .success(PsstCreatedChannel(channelRoomID: channelID, discussionRoomID: discussionID,
                                           link: PsstChannelSpecs.inviteLink(roomID: channelID, canonicalAlias: alias,
                                                                             serverName: request.serverName)))
    }
}

@MainActor
public final class PsstChannelCreateViewModel: ObservableObject {
    @Published public var name = "" {
        didSet {
            if !aliasEdited { aliasLocalPart = PsstChannelSpecs.suggestedAlias(for: name) }
        }
    }
    @Published public var topic = ""
    @Published public var access: PsstChannelAccess = .publicLink
    @Published public var aliasLocalPart = ""
    @Published public private(set) var isCreating = false
    @Published public var errorMessage: String?
    @Published public private(set) var created: PsstCreatedChannel?
    /// PSST (R-2701): creating a channel of this community (a private channel is restricted to the space).
    public var communitySpaceID: String?

    private var aliasEdited = false
    private weak var creator: PsstChannelCreator?
    private let ownUserID: String
    /// Called with the channel room ID after a successful creation.
    public var onCreated: ((PsstCreatedChannel) -> Void)?

    public init(creator: PsstChannelCreator?, ownUserID: String) {
        self.creator = creator
        self.ownUserID = ownUserID
    }

    public func aliasEditedByUser(_ value: String) {
        aliasEdited = true
        aliasLocalPart = value
    }

    public var request: PsstChannelCreationRequest {
        PsstChannelCreationRequest(name: name, topic: topic, access: access,
                                   aliasLocalPart: access == .publicLink ? aliasLocalPart : "",
                                   creatorUserID: ownUserID, communitySpaceID: communitySpaceID)
    }

    public var validationErrors: [PsstChannelValidationError] { PsstChannelSpecs.validate(request) }

    public var canCreate: Bool { !isCreating && validationErrors.isEmpty }

    /// The link shown before creating (by address, or a note that it is generated when there's no address).
    public var linkPreview: String {
        let request = request
        if let alias = request.normalizedAlias, PsstChannelSpecs.isValidAliasLocalPart(alias) {
            return PsstChannelSpecs.inviteLink(roomID: "!", canonicalAlias: "#\(alias):\(request.serverName)",
                                               serverName: request.serverName) ?? ""
        }
        return roomsTr("channel_create_link_by_id")
    }

    public func create() async {
        guard canCreate, let creator else { return }
        isCreating = true
        defer { isCreating = false }
        switch await PsstChannelCreationFlow.create(request, creator: creator) {
        case .success(let channel):
            created = channel
            onCreated?(channel)
        case .failure(let error):
            errorMessage = switch error {
            case .invalid: roomsTr("channel_create_invalid")
            case .channelRoomFailed: roomsTr("channel_create_failed_alias")
            case .discussionRoomFailed, .linkingFailed: roomsTr("channel_create_failed_link")
            }
        }
    }
}
