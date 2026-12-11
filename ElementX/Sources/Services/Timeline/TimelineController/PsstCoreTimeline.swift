//
// Copyright 2026 psst
//
// SPDX-License-Identifier: AGPL-3.0-only
//

// PSST (LORA-CORE): LoRa in the room timeline (spec §3–§5).
//
// - Cards and channel shares (m.notice with eu.macet.psst.meshcore_card / _channel) seen in the room go to the LoRa
//   session, which applies the acceptance rules (encrypted room, sender, newest wins). The factory already turned
//   them into one compact system line.
// - LoRa messages of the room (stored on this phone, never posted to Matrix) are interleaved with the Matrix items by
//   time, as text bubbles with "📡 LoRa · <status>" in the timestamp row. Only messages newer than the oldest loaded
//   Matrix event are shown until the start of the room is reached (older ones appear when paginating back).
// - In a room with a LoRa link every Matrix message gets "🌐 Internet" in its timestamp row; no labels elsewhere.
// Only the live timeline (not a focused / pinned / media timeline).
//

import Foundation
import PsstCoreKit
import PsstCoreUI

@MainActor
enum PsstCoreTimeline {
    static func observe(_ itemProxies: [TimelineItemProxy], roomID: String, ownUserID: String, isEncrypted: Bool) {
        for itemProxy in itemProxies {
            guard case .event(let eventProxy) = itemProxy,
                  case .msgLike(let messageLikeContent) = eventProxy.content,
                  case .message(let messageContent) = messageLikeContent.kind,
                  case .notice = messageContent.msgType,
                  PsstCoreTimelineEvent.mayBePsstCore(body: messageContent.body),
                  let event = PsstCoreTimelineEvent.parse(eventJSON: eventProxy.debugInfo.originalJSON) else {
                continue
            }
            let milliseconds = max(0, eventProxy.timestamp.timeIntervalSince1970 * 1000)
            let context = PsstCoreEventContext(roomID: roomID, isRoomEncrypted: isEncrypted, senderID: eventProxy.sender.id,
                                               ownUserID: ownUserID, timestamp: UInt64(milliseconds))
            PsstCore.session.handle(event, context: context)
        }
    }

    static func merge(_ matrixItems: [RoomTimelineItemProtocol], roomID: String, ownUserID: String,
                      isStartOfRoomLoaded: Bool) -> [RoomTimelineItemProtocol] {
        let session = PsstCore.session
        guard session.userID == ownUserID else { return matrixItems }
        let isLinked = session.hasLink(roomID: roomID)
        let messages = session.messages(roomID: roomID).sorted { $0.date < $1.date }
        guard isLinked || !messages.isEmpty else { return matrixItems }

        let items: [RoomTimelineItemProtocol] = isLinked ? matrixItems.map { labelledAsInternet($0) } : matrixItems
        let oldestLoaded = items.compactMap { timestamp(of: $0) }.first
        var pending = messages[...]
        if !isStartOfRoomLoaded {
            guard let oldestLoaded else { return items } // nothing loaded yet: wait for the first page
            pending = pending.drop { $0.date < oldestLoaded }
        }

        var merged: [RoomTimelineItemProtocol] = []
        merged.reserveCapacity(items.count + pending.count)
        for item in items {
            if let date = timestamp(of: item) {
                while let next = pending.first, next.date < date {
                    merged.append(timelineItem(for: next, ownUserID: ownUserID))
                    pending = pending.dropFirst()
                }
            }
            merged.append(item)
        }
        merged.append(contentsOf: pending.map { timelineItem(for: $0, ownUserID: ownUserID) })
        return merged
    }

    // MARK: - Private

    private nonisolated static func timestamp(of item: RoomTimelineItemProtocol) -> Date? {
        if let eventItem = item as? EventBasedTimelineItemProtocol { return eventItem.timestamp }
        if let separator = item as? SeparatorRoomTimelineItem { return separator.timestamp }
        return nil
    }

    private static func timelineItem(for message: PsstCoreMessage, ownUserID: String) -> RoomTimelineItemProtocol {
        let sender = if message.isOutgoing {
            TimelineItemSender(id: ownUserID)
        } else {
            TimelineItemSender(id: message.senderUserID ?? "@psst-lora:" + message.senderName,
                               displayName: PsstCore.session.senderDisplayName(of: message))
        }
        var properties = RoomTimelineItemProperties()
        properties.psstTransportLabel = PsstCoreDisplay.timelineLabel(for: message)
        return TextRoomTimelineItem(id: .virtual(uniqueID: .init("psst-lora-" + message.id)),
                                    timestamp: message.date,
                                    isOutgoing: message.isOutgoing,
                                    isEditable: false,
                                    canBeRepliedTo: false,
                                    shouldBoost: false,
                                    sender: sender,
                                    content: .init(body: message.text),
                                    properties: properties)
    }

    /// "🌐 Internet" on the Matrix messages of a room with a LoRa link.
    private nonisolated static func labelledAsInternet(_ item: RoomTimelineItemProtocol) -> RoomTimelineItemProtocol {
        let label = PsstCoreDisplay.internetLabel
        switch item {
        case var message as TextRoomTimelineItem:
            message.properties.psstTransportLabel = label
            return message
        case var message as NoticeRoomTimelineItem:
            message.properties.psstTransportLabel = label
            return message
        case var message as EmoteRoomTimelineItem:
            message.properties.psstTransportLabel = label
            return message
        case var message as ImageRoomTimelineItem:
            message.properties.psstTransportLabel = label
            return message
        case var message as VideoRoomTimelineItem:
            message.properties.psstTransportLabel = label
            return message
        case var message as FileRoomTimelineItem:
            message.properties.psstTransportLabel = label
            return message
        case var message as AudioRoomTimelineItem:
            message.properties.psstTransportLabel = label
            return message
        case var message as VoiceMessageRoomTimelineItem:
            message.properties.psstTransportLabel = label
            return message
        case var message as LocationRoomTimelineItem:
            message.properties.psstTransportLabel = label
            return message
        case var message as GalleryRoomTimelineItem:
            message.properties.psstTransportLabel = label
            return message
        default:
            return item
        }
    }
}
