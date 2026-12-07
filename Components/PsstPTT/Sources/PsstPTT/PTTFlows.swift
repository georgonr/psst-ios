// PSST (R-2701 F): turning the walkie-talkie on / off (admins, PL ≥ 50) and joining it, over a small backend protocol
// that the app implements with the Matrix SDK and raw client-server requests.
import Foundation

@MainActor
public protocol PsstPTTBackend: AnyObject {
    /// The content JSON of a state event (state key ""), or `nil` when the room has none or it can't be read.
    func readState(roomID: String, eventType: String) async -> String?
    func sendState(roomID: String, eventType: String, contentJSON: String) async -> Bool
    /// `POST /createRoom` with the exact body of ``PsstPTTSpecs/createRoomJSON(parentRoomID:)``; the new room ID.
    func createPTTRoom(parentRoomID: String) async -> String?
    func joinRoom(_ roomID: String, via: [String]) async -> Bool
    /// `PUT /pushrules/global/room/<room>` `{"actions":[]}`.
    func silenceRoom(_ roomID: String) async -> Bool
    func leaveRoom(_ roomID: String) async -> Bool
}

public enum PsstPTTError: Error, Equatable {
    case roomCreationFailed
    case stateNotSent
    case joinFailed
}

public enum PsstPTTFlows {
    /// Turns the walkie-talkie on: reuses the PTT room named by the parent state or remembered on this device, or creates
    /// one. Returns the PTT room ID.
    @MainActor
    public static func enable(parentRoomID: String, backend: PsstPTTBackend,
                              registry: PsstPTTRoomRegistry = .shared) async -> Result<String, PsstPTTError> {
        let current = PsstPTTParentState(json: await backend.readState(roomID: parentRoomID, eventType: PsstPTTEventType.parent))
        if current?.isEnabled == true, let roomID = current?.roomID {
            registry.markPTTRoom(roomID, parentRoomID: parentRoomID)
            return .success(roomID)
        }

        let roomID: String
        if let known = current?.roomID ?? registry.pttRoom(forParent: parentRoomID) {
            roomID = known
        } else if let created = await backend.createPTTRoom(parentRoomID: parentRoomID) {
            roomID = created
        } else {
            return .failure(.roomCreationFailed)
        }
        // Before the state goes out, so the room never shows up in a list here.
        registry.markPTTRoom(roomID, parentRoomID: parentRoomID)

        guard await backend.sendState(roomID: parentRoomID, eventType: PsstPTTEventType.parent,
                                      contentJSON: PsstPTTParentState.on(roomID: roomID).json) else {
            return .failure(.stateNotSent)
        }
        return .success(roomID)
    }

    /// Turns the walkie-talkie off; the PTT room stays (and is reused when it is turned on again).
    @MainActor
    public static func disable(parentRoomID: String, backend: PsstPTTBackend) async -> Bool {
        await backend.sendState(roomID: parentRoomID, eventType: PsstPTTEventType.parent, contentJSON: PsstPTTParentState.off.json)
    }

    /// One tap in the parent: join the PTT room (restricted to the parent's members) and keep it silent. `nil` on success.
    @MainActor
    public static func join(pttRoomID: String, parentRoomID: String, backend: PsstPTTBackend,
                            registry: PsstPTTRoomRegistry = .shared) async -> PsstPTTError? {
        registry.markPTTRoom(pttRoomID, parentRoomID: parentRoomID)
        let via = [PsstPTTSpecs.serverName(of: pttRoomID), PsstPTTSpecs.serverName(of: parentRoomID)]
            .compactMap { $0 }
            .reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        guard await backend.joinRoom(pttRoomID, via: via) else {
            return .joinFailed
        }
        // Best effort: without it floor events could notify, but the walkie-talkie still works.
        _ = await backend.silenceRoom(pttRoomID)
        return nil
    }
}
