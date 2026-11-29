//
// PSST (L2c): psst lab — app-side glue of the PsstContent package (round video messages, checklists).
// Everything with logic lives in Components/PsstContent (tested with `swift test`); this file only connects it to the
// timeline items and to TimelineProxy's senders.
//

import MatrixRustSDK
import PsstContent
import SwiftUI
import UIKit

// MARK: - Timeline items (called from the nonisolated RoomTimelineItemFactory)

nonisolated enum PsstContentGlue {
    /// File names of round videos sent by psst lab (`body` of the m.video), a fallback marker next to MSC4546 `circle`.
    static let roundVideoFilenamePrefix = "psst-round-video-"

    /// Turns a text item into a checklist item when its event carries `eu.macet.psst.checklist`. The tick / add
    /// reactions it consumes are removed from the normal reaction strip.
    static func applyChecklist(to item: inout TextRoomTimelineItem, body: String, eventJSON: () -> String?) {
        guard PsstChecklist.bodyMayBeChecklist(body),
              let checklist = PsstChecklist.decode(eventJSON: eventJSON()) else {
            return
        }
        let reactions = item.properties.reactions.map { reaction in
            PsstReaction(key: reaction.key,
                         senders: reaction.senders.map { PsstReaction.Sender(userID: $0.id, date: $0.timestamp) })
        }
        let state = PsstChecklistAggregator.aggregate(checklist: checklist, authorID: item.sender.id, reactions: reactions)
        item.psstChecklist = state
        item.properties.reactions.removeAll { state.consumedReactionKeys.contains($0.key) }
    }

    static func isRoundVideo(_ content: VideoMessageContent) -> Bool {
        content.info?.circle == true || content.filename.hasPrefix(roundVideoFilenamePrefix)
    }
}

// MARK: - Presenting the package screens

@MainActor
enum PsstContentPresenter {
    private final class HostBox {
        weak var controller: UIViewController?
        func dismiss() { controller?.dismiss(animated: true) }
    }

    /// Presents on top of whatever is on screen (works from any tab, also over sheets).
    @discardableResult
    private static func present(_ view: some View, fullScreen: Bool) -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        guard var top = scene?.keyWindow?.rootViewController else {
            MXLog.error("PSST lab: no window to present on")
            return nil
        }
        while let presented = top.presentedViewController, !presented.isBeingDismissed {
            top = presented
        }
        let host = UIHostingController(rootView: view)
        host.modalPresentationStyle = fullScreen ? .fullScreen : .pageSheet
        top.present(host, animated: true)
        return host
    }

    // MARK: Checklist

    static func presentChecklistComposer(timeline: TimelineProxyProtocol, onError: @escaping (String) -> Void) {
        let box = HostBox()
        let screen = PsstChecklistComposerScreen(model: PsstChecklistComposerModel()) {
            box.dismiss()
        } onCreate: { checklist in
            box.dismiss()
            Task { await sendChecklist(checklist, timeline: timeline, onError: onError) }
        }
        box.controller = present(screen, fullScreen: false)
    }

    static func sendChecklist(_ checklist: PsstChecklist, timeline: TimelineProxyProtocol, onError: (String) -> Void) async {
        guard let timeline = timeline as? TimelineProxy else {
            onError(psstContentTr("psst_checklist_send_failed"))
            return
        }
        let content: RoomMessageEventContentWithoutRelation
        do {
            content = try messageEventContentNew(msgtype: .text(content: TextMessageContent(body: checklist.body,
                                                                                            formatted: FormattedBody(format: .html, body: checklist.formattedBody))))
        } catch {
            MXLog.error("PSST lab: failed building the checklist content: \(error)")
            onError(psstContentTr("psst_checklist_send_failed"))
            return
        }
        if case .failure = await timeline.psstSendMessage(content, extraContentJSON: checklist.extraContentJSON) {
            onError(psstContentTr("psst_checklist_send_failed"))
        }
    }

    // MARK: Round video

    static func presentRoundVideoRecorder(timeline: TimelineProxyProtocol, clientProxy: ClientProxyProtocol, onError: @escaping (String) -> Void) {
        let box = HostBox()
        let model = PsstRoundVideoRecorderModel(camera: PsstFrontCamera.makeIfAvailable())
        let screen = PsstRoundVideoRecorderScreen(model: model) {
            box.dismiss()
        } onSend: { file in
            box.dismiss()
            Task {
                let maxUploadSize = try? await clientProxy.maxMediaUploadSize.get()
                await sendRoundVideo(file, timeline: timeline, maxUploadSize: maxUploadSize, onError: onError)
            }
        }
        box.controller = present(screen, fullScreen: true)
    }

    static func sendRoundVideo(_ file: PsstRoundVideoFile, timeline: TimelineProxyProtocol, maxUploadSize: UInt?, onError: (String) -> Void) async {
        defer {
            try? FileManager.default.removeItem(at: file.url)
            try? FileManager.default.removeItem(at: file.thumbnailURL)
        }
        guard PsstRoundVideo.fits(fileSize: file.fileSize, maxUploadSize: maxUploadSize) else {
            onError(psstContentTr("psst_round_video_too_large"))
            return
        }
        guard let timeline = timeline as? TimelineProxy else {
            onError(psstContentTr("psst_round_video_send_failed"))
            return
        }
        let thumbnailInfo = ThumbnailInfo(height: UInt64(file.thumbnailSide),
                                          width: UInt64(file.thumbnailSide),
                                          mimetype: PsstRoundVideo.thumbnailMimeType,
                                          size: UInt64(file.thumbnailFileSize))
        let videoInfo = VideoInfo(duration: file.duration,
                                  height: UInt64(file.side),
                                  width: UInt64(file.side),
                                  mimetype: PsstRoundVideo.mimeType,
                                  size: UInt64(file.fileSize),
                                  thumbnailInfo: thumbnailInfo,
                                  thumbnailSource: nil,
                                  blurhash: nil,
                                  circle: true)
        if case .failure = await timeline.psstSendVideo(url: file.url,
                                                        thumbnailURL: file.thumbnailURL,
                                                        videoInfo: videoInfo,
                                                        extraContentJSON: PsstRoundVideo.extraContentJSON) {
            onError(psstContentTr("psst_round_video_send_failed"))
        }
    }
}

// MARK: - Timeline views

/// Checklist bubble content for TextRoomTimelineView.
struct PsstChecklistTimelineContent: View {
    @Environment(\.timelineContext) private var context
    let timelineItem: TextRoomTimelineItem
    let state: PsstChecklistState

    var body: some View {
        PsstChecklistBubble(state: state,
                            ownUserID: context?.viewState.ownUserID ?? "",
                            displayName: { userID in
                                context?.viewState.members[userID]?.displayName ?? userID
                            },
                            onToggleReaction: { key in
                                context?.send(viewAction: .toggleReaction(key: key, itemID: timelineItem.id))
                            })
    }
}

/// Round video bubble content for VideoRoomTimelineView: inline playback in a circle, the file is loaded (and
/// decrypted) through the media provider like for the media viewer.
struct PsstRoundVideoTimelineContent<Thumbnail: View>: View {
    @Environment(\.timelineContext) private var context
    let timelineItem: VideoRoomTimelineItem
    @ViewBuilder let thumbnail: () -> Thumbnail

    var body: some View {
        PsstRoundVideoBubble(duration: timelineItem.content.videoInfo.duration,
                             loadVideo: { await loadVideo() },
                             thumbnail: thumbnail)
    }

    private func loadVideo() async -> URL? {
        guard let mediaProvider = context?.mediaProvider else { return nil }
        let filename = timelineItem.content.filename.hasSuffix(".mp4") ? timelineItem.content.filename : "round-video.mp4"
        switch await mediaProvider.loadFileFromSource(timelineItem.content.videoInfo.source, filename: filename) {
        case .success(let handle):
            PsstRoundVideoFileHandles.keep(handle, for: timelineItem.id.uniqueID.value)
            return handle.url
        case .failure(let error):
            MXLog.error("PSST lab: failed loading the round video: \(error)")
            return nil
        }
    }
}

/// The SDK deletes a loaded media file when its handle is released, so the handles of the last played round videos
/// are kept while they may still be playing.
@MainActor
private enum PsstRoundVideoFileHandles {
    private static var handles: [(id: String, handle: MediaFileHandleProxy)] = []

    static func keep(_ handle: MediaFileHandleProxy, for id: String) {
        handles.removeAll { $0.id == id }
        handles.append((id, handle))
        if handles.count > 8 { handles.removeFirst(handles.count - 8) }
    }
}
