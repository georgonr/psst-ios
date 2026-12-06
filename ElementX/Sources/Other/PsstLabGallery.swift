//
// Copyright 2026 psst
//
// SPDX-License-Identifier: AGPL-3.0-only
//

// PSST (L2): psst lab — gallery of the new screens with mock data (no account, no network), for simulator screenshots
// in CI (.github/workflows/ios-lab.yml in georgonr/psst):
//   -PsstGallery list   writes Documents/psst-gallery.json ([{id, title}]) and shows the list
//   -PsstGallery <id>   shows that one screen
// Only reacts to the launch argument; a normal start never sees it.

import Foundation
import PsstCommunities
import PsstContacts
import PsstContent
import PsstHistory
import PsstOrganize
import PsstRooms
import PsstTools
import SwiftUI

enum PsstLabGallery {
    /// The value after `-PsstGallery`, if the app was launched with it.
    static var requestedID: String? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-PsstGallery"), index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }

    @MainActor
    static var screens: [(id: String, title: String, view: AnyView)] {
        PsstRoomsGallery.screens + PsstOrganizeGallery.screens + PsstContentGallery.screens + PsstToolsGallery.screens
            + PsstHistoryGallery.screens
            + PsstContactsGallery.screens
            + PsstCommunitiesGallery.screens // PSST (R-2701)
    }

    @MainActor
    static func writeList() {
        let list = screens.map { ["id": $0.id, "title": $0.title] }
        guard let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first,
              let data = try? JSONSerialization.data(withJSONObject: list, options: [.prettyPrinted]) else {
            return
        }
        try? FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        try? data.write(to: documents.appendingPathComponent("psst-gallery.json"), options: .atomic)
        print("PSST gallery: \(list.count) screens written to \(documents.path)")
    }
}

struct PsstLabGalleryView: View {
    let requestedID: String

    var body: some View {
        if requestedID == "list" {
            NavigationStack {
                List(PsstLabGallery.screens, id: \.id) { screen in
                    NavigationLink(screen.title) { screen.view }
                }
                .navigationTitle("psst gallery")
            }
            .onAppear { PsstLabGallery.writeList() }
        } else if let screen = PsstLabGallery.screens.first(where: { $0.id == requestedID }) {
            screen.view
        } else {
            Text("Unknown gallery screen: \(requestedID)")
        }
    }
}
