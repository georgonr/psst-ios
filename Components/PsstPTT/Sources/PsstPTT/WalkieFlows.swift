// PSST (R-2701-UX A0.3): „Vytvoriť“ = two steps from one action — (1) createRoom with the marker, (2) the R-2701 F enable
// flow (hidden PTT room restricted to the new room, then eu.macet.psst.ptt on it). When step 2 fails the room stays with
// the marker only and the setup is finished when the room is opened (``PsstWalkieFlows/finishSetupIfNeeded``).
import Foundation

@MainActor
public protocol PsstWalkieBackend: AnyObject {
    var ownUserID: String { get }
    /// `POST /createRoom` with this exact body; the new room ID once the room is known locally (synced).
    func createRoom(bodyJSON: String) async -> String?
    /// Adds the room to the `m.direct` account data of `userID` (the way the platform does it for DMs).
    func markDirect(roomID: String, userID: String) async -> Bool
    /// State event with a state key (`m.space.child` in the space).
    func sendState(roomID: String, eventType: String, stateKey: String, contentJSON: String) async -> Bool
    /// The 1:1 candidates of the reuse rule (joined and invited rooms with their members).
    func directCandidates(with userID: String) async -> [PsstWalkieList.DirectCandidate]
}

public enum PsstWalkieCreateError: Error, Equatable {
    case roomCreationFailed
    /// The room of an existing group / channel couldn't get a walkie-talkie.
    case enableFailed(PsstPTTError)
}

public struct PsstWalkieCreateResult: Equatable, Sendable {
    /// The walkie-talkie room (the parent of the PTT room).
    public var roomID: String
    /// Step 2 succeeded (else the setup is finished when the room is opened).
    public var isEnabled: Bool
    /// An existing 1:1 walkie-talkie was reused.
    public var isReused: Bool

    public init(roomID: String, isEnabled: Bool, isReused: Bool = false) {
        self.roomID = roomID
        self.isEnabled = isEnabled
        self.isReused = isReused
    }
}

public enum PsstWalkieFlows {
    @MainActor
    public static func create(_ request: PsstWalkieCreateRequest, backend: PsstWalkieBackend, pttBackend: PsstPTTBackend,
                              registry: PsstPTTRoomRegistry = .shared) async -> Result<PsstWalkieCreateResult, PsstWalkieCreateError> {
        switch request {
        case .existingRoom(let roomID):
            switch await PsstPTTFlows.enable(parentRoomID: roomID, backend: pttBackend, registry: registry) {
            case .success:
                return .success(PsstWalkieCreateResult(roomID: roomID, isEnabled: true))
            case .failure(let error):
                return .failure(.enableFailed(error))
            }

        case .direct(let userID):
            if let existing = PsstWalkieList.reusableDirectRoom(with: userID, ownUserID: backend.ownUserID,
                                                                candidates: await backend.directCandidates(with: userID)) {
                let isEnabled = await finishSetupIfNeeded(roomID: existing, backend: pttBackend, registry: registry)
                return .success(PsstWalkieCreateResult(roomID: existing, isEnabled: isEnabled, isReused: true))
            }
            guard let body = request.createRoomJSON, let roomID = await backend.createRoom(bodyJSON: body) else {
                return .failure(.roomCreationFailed)
            }
            _ = await backend.markDirect(roomID: roomID, userID: userID)
            return .success(await enable(roomID: roomID, pttBackend: pttBackend, registry: registry))

        case .group:
            guard let body = request.createRoomJSON, let roomID = await backend.createRoom(bodyJSON: body) else {
                return .failure(.roomCreationFailed)
            }
            return .success(await enable(roomID: roomID, pttBackend: pttBackend, registry: registry))

        case .communityRoom(_, let spaceID):
            guard let body = request.createRoomJSON, let roomID = await backend.createRoom(bodyJSON: body) else {
                return .failure(.roomCreationFailed)
            }
            // Best effort like R-2701 "new group in community": the room works without it, it just isn't listed in the space.
            _ = await backend.sendState(roomID: spaceID, eventType: "m.space.child", stateKey: roomID,
                                        contentJSON: PsstWalkieSpecs.spaceChildJSON(via: PsstWalkieSpecs.via(spaceID: spaceID)))
            return .success(await enable(roomID: roomID, pttBackend: pttBackend, registry: registry))
        }
    }

    /// Step 2. Its failure is not an error of the creation: the room exists and the setup is finished later.
    @MainActor
    static func enable(roomID: String, pttBackend: PsstPTTBackend, registry: PsstPTTRoomRegistry) async -> PsstWalkieCreateResult {
        if case .success = await PsstPTTFlows.enable(parentRoomID: roomID, backend: pttBackend, registry: registry) {
            return PsstWalkieCreateResult(roomID: roomID, isEnabled: true)
        }
        return PsstWalkieCreateResult(roomID: roomID, isEnabled: false)
    }

    /// A room with the marker but without `eu.macet.psst.ptt`: run step 2 again. Returns whether the walkie-talkie is on
    /// afterwards. The caller checks the permission (creator / PL ≥ 50).
    @MainActor
    public static func finishSetupIfNeeded(roomID: String, backend: PsstPTTBackend,
                                           registry: PsstPTTRoomRegistry = .shared) async -> Bool {
        let parent = PsstPTTParentState(json: await backend.readState(roomID: roomID, eventType: PsstPTTEventType.parent))
        if parent?.activeRoomID != nil { return true }
        // Turned off on purpose by an admin: not "unfinished".
        if parent != nil { return false }
        guard PsstWalkieMarker(json: await backend.readState(roomID: roomID, eventType: PsstPTTEventType.walkie)) != nil else {
            return false
        }
        if case .success = await PsstPTTFlows.enable(parentRoomID: roomID, backend: backend, registry: registry) {
            return true
        }
        return false
    }
}
