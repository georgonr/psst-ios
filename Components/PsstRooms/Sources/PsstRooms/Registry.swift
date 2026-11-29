// PSST (L2-A): what psst lab knows about rooms on this device — which rooms are channels, discussion rooms or groups
// with topics, and the topics seen in them. The room list's sliding sync doesn't request the custom psst state types,
// so the kind of a room is learned when the room is created / opened (state read) and remembered here (UserDefaults;
// only room IDs, flags and topic titles of rooms this account is in — the same data the SDK store already holds).
import Combine
import Foundation

public enum PsstRoomKind: String, Codable, CaseIterable, Sendable {
    case channel
    case discussion
    case topics
}

@MainActor
public final class PsstRoomsRegistry: ObservableObject {
    public static let shared = PsstRoomsRegistry(defaults: .standard)

    struct Stored: Codable, Equatable {
        var kinds: [String: PsstRoomKind] = [:]
        var channelStates: [String: StoredChannel] = [:]
        var discussionToChannel: [String: String] = [:]
        var topics: [String: [PsstTopic]] = [:]
    }

    struct StoredChannel: Codable, Equatable {
        var discussionRoomID: String?
        var via: [String]
    }

    @Published private(set) var stored: Stored
    private let defaults: UserDefaults
    private let key = "psstRoomsRegistry.v1"

    public init(defaults: UserDefaults) {
        self.defaults = defaults
        if let data = defaults.data(forKey: key), let decoded = try? JSONDecoder().decode(Stored.self, from: data) {
            stored = decoded
        } else {
            stored = Stored()
        }
    }

    public func kind(of roomID: String) -> PsstRoomKind? { stored.kinds[roomID] }

    public func channelState(_ roomID: String) -> PsstChannelState? {
        stored.channelStates[roomID].map { PsstChannelState(discussionRoomID: $0.discussionRoomID, via: $0.via) }
    }

    public func channel(forDiscussion roomID: String) -> String? { stored.discussionToChannel[roomID] }

    public func topics(in roomID: String) -> [PsstTopic] { stored.topics[roomID] ?? [] }

    public func markChannel(_ roomID: String, state: PsstChannelState) {
        mutate {
            $0.kinds[roomID] = .channel
            $0.channelStates[roomID] = StoredChannel(discussionRoomID: state.discussionRoomID, via: state.via)
        }
    }

    public func markDiscussion(_ roomID: String, channelRoomID: String) {
        mutate {
            $0.kinds[roomID] = .discussion
            $0.discussionToChannel[roomID] = channelRoomID
        }
    }

    public func setTopicsEnabled(_ enabled: Bool, in roomID: String) {
        mutate {
            if enabled {
                if $0.kinds[roomID] == nil { $0.kinds[roomID] = .topics }
            } else if $0.kinds[roomID] == .topics {
                $0.kinds[roomID] = nil
            }
        }
    }

    /// Forgets that a room is a channel / discussion (its state was removed).
    public func clearKind(_ roomID: String) {
        mutate {
            $0.kinds[roomID] = nil
            $0.channelStates[roomID] = nil
            $0.discussionToChannel[roomID] = nil
        }
    }

    public func storeTopics(_ topics: [PsstTopic], in roomID: String) {
        mutate { $0.topics[roomID] = topics }
    }

    private func mutate(_ change: (inout Stored) -> Void) {
        var copy = stored
        change(&copy)
        guard copy != stored else { return }
        stored = copy
        if let data = try? JSONEncoder().encode(copy) {
            defaults.set(data, forKey: key)
        }
    }
}
