// PSST (L2c): simulator gallery — every new screen with mock data, no network, no camera.
import SwiftUI

public enum PsstContentGallery {
    @MainActor
    public static var screens: [(id: String, title: String, view: AnyView)] {
        [
            ("l2c-round-video-recorder", psstContentTr("psst_round_video_new"),
             AnyView(PsstRoundVideoRecorderScreen(model: PsstRoundVideoRecorderModel(camera: nil), onCancel: { }, onSend: { _ in }))),
            ("l2c-round-video-bubble", psstContentTr("psst_round_video"),
             AnyView(GalleryRoundVideoBubbles())),
            ("l2c-voice-trim", psstContentTr("psst_voice_trim_title"),
             AnyView(PsstVoiceTrimEditor(model: PsstVoiceTrimModel(samples: Mock.waveform, duration: 14.6, start: 1.8, end: 11.2),
                                         onCancel: { }, onTrim: { _ in }))),
            ("l2c-checklist-bubble", psstContentTr("psst_checklist"),
             AnyView(GalleryChecklistBubble())),
            ("l2c-checklist-composer", psstContentTr("psst_checklist_new"),
             AnyView(PsstChecklistComposerScreen(model: PsstChecklistComposerModel(title: Mock.checklistTitle,
                                                                                   items: Mock.composerItems,
                                                                                   allowOthersToAdd: true),
                                                 onCancel: { }, onCreate: { _ in })))
        ]
    }

    enum Mock {
        static let waveform: [Float] = (0..<120).map { i in
            let x = Double(i)
            return Float(0.15 + 0.75 * abs(sin(x / 5.0) * cos(x / 13.0)))
        }

        // Gallery content is user data (what people would type), shown in the language of the strings.
        static var checklistTitle: String { psstContentTr("psst_gallery_checklist_title") }
        static var composerItems: [String] {
            [psstContentTr("psst_gallery_item_1"), psstContentTr("psst_gallery_item_2"), ""]
        }

        static var checklistState: PsstChecklistState {
            let items = ["psst_gallery_item_1", "psst_gallery_item_2", "psst_gallery_item_3"].enumerated().map {
                PsstChecklist.Item(id: "i\($0.offset)", text: psstContentTr($0.element))
            }
            let checklist = PsstChecklist(id: "gallery", title: checklistTitle, items: items, allowOthersToAdd: true)
            let now = Date(timeIntervalSince1970: 1_764_331_200) // fixed for stable screenshots
            let reactions = [
                PsstReaction(key: PsstChecklist.tickKey(items[0].text),
                             senders: [.init(userID: "@jana:psst.pro", date: now.addingTimeInterval(-3600))]),
                PsstReaction(key: PsstChecklist.tickKey(items[2].text),
                             senders: [.init(userID: "@me:psst.pro", date: now.addingTimeInterval(-600)),
                                       .init(userID: "@jana:psst.pro", date: now.addingTimeInterval(-300))]),
                PsstReaction(key: PsstChecklist.addKey(psstContentTr("psst_gallery_item_4")),
                             senders: [.init(userID: "@peter:psst.pro", date: now.addingTimeInterval(-120))])
            ]
            return PsstChecklistAggregator.aggregate(checklist: checklist, authorID: "@me:psst.pro", reactions: reactions)
        }

        static func name(_ userID: String) -> String {
            String(userID.dropFirst().prefix { $0 != ":" }).capitalized
        }
    }
}

private struct GalleryChecklistBubble: View {
    @State private var state = PsstContentGallery.Mock.checklistState

    var body: some View {
        ScrollView {
            PsstChecklistBubble(state: state, ownUserID: "@me:psst.pro", displayName: PsstContentGallery.Mock.name) { _ in }
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 12).fill(Color.gray.opacity(0.15)))
                .padding()
        }
    }
}

private struct GalleryRoundVideoBubbles: View {
    var body: some View {
        VStack(spacing: 24) {
            HStack {
                PsstRoundVideoBubble(duration: 23, loadVideo: { nil }) { PsstRoundVideoPlaceholder() }
                Spacer()
            }
            HStack {
                Spacer()
                PsstRoundVideoBubble(duration: 59, diameter: 180, loadVideo: { nil }) { PsstRoundVideoPlaceholder() }
            }
        }
        .padding()
    }
}
