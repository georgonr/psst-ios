// PSST (L2-F): simulator gallery — every new screen with mock data, no network. The app shows these behind a debug
// launch argument and CI screenshots each one.
import SwiftUI

public enum PsstContactsGallery {
    @MainActor
    public static var screens: [(id: String, title: String, view: AnyView)] {
        [
            ("contacts.profile-nickname", "Profile with custom name", AnyView(Form {
                PsstNicknameSection(model: ContactsMockData.model(userID: ContactsMockData.jan, original: "Jan Novak"))
            })),
            ("contacts.profile-empty", "Profile without custom name", AnyView(Form {
                PsstNicknameSection(model: ContactsMockData.model(userID: ContactsMockData.eva, original: "Eva Mala"))
            })),
            ("contacts.profile-waiting-keys", "Profile, keys not here yet", AnyView(Form {
                PsstNicknameSection(model: ContactsMockData.model(userID: ContactsMockData.jan, original: "Jan Novak", status: .waitingForKeys))
            })),
            ("contacts.editor", "Edit name", AnyView(EditorPreview())),
            ("contacts.room-list", "Chats with custom names", AnyView(RoomListPreview()))
        ]
    }
}

@MainActor
enum ContactsMockData {
    static let jan = "@jan.novak:psst.pro"
    static let eva = "@eva:psst.pro"
    static let team = "@peter:psst.pro"

    static let store: PsstNicknameStore = {
        let store = PsstNicknameStore(directory: nil)
        var map = PsstNicknameMap()
        map.set("Janko", for: jan, at: 1_764_000_000_000)
        store.replace(with: PsstNicknameLocalCopy(map: map))
        return store
    }()

    static func model(userID: String, original: String?, status: PsstNicknameSyncStatus = .synced) -> PsstNicknameProfileModel {
        PsstNicknameProfileModel(userID: userID, originalName: original, store: store, initialStatus: status) { _ in }
    }
}

private struct EditorPreview: View {
    @StateObject private var model: PsstNicknameProfileModel = {
        let model = ContactsMockData.model(userID: ContactsMockData.jan, original: "Jan Novak")
        model.draft = "Janko"
        return model
    }()

    var body: some View {
        PsstNicknameEditorView(model: model)
    }
}

/// How DMs and sender names look with a custom name (resolved by the same rules the app's hooks use).
private struct RoomListPreview: View {
    private struct Row: Identifiable {
        let id: String
        let isDM: Bool
        let heroes: [String]
        let computed: String
        let last: String
    }

    private let rows = [
        Row(id: "!dm-jan:psst.pro", isDM: true, heroes: [ContactsMockData.jan], computed: "Jan Novak", last: "Jan Novak"),
        Row(id: "!dm-eva:psst.pro", isDM: true, heroes: [ContactsMockData.eva], computed: "Eva Mala", last: "Eva Mala"),
        Row(id: "!team:psst.pro", isDM: false, heroes: [ContactsMockData.jan, ContactsMockData.team], computed: "Team", last: "Jan Novak")
    ]

    var body: some View {
        NavigationStack {
            List(rows) { row in
                let map = ContactsMockData.store.map
                let name = PsstNameResolver.roomName(isDM: row.isDM, rawName: row.isDM ? nil : row.computed,
                                                     heroIDs: row.heroes, computedName: row.computed, nicknames: map) ?? row.computed
                let sender = PsstNameResolver.personName(userID: row.heroes[0], displayName: row.last, nicknames: map)
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).font(.headline)
                    Text(verbatim: "\(sender): …").font(.subheadline).foregroundStyle(.secondary)
                }
            }
            .navigationTitle(contactsTr("contacts_gallery_chats"))
        }
    }
}
