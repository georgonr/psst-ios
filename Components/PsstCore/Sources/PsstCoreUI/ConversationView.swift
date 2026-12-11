// PSST (LORA-CORE): a LoRa conversation of the LoRa tab — a public / #hashtag channel (with a simple compose) or the
// messages of a radio that is not a psst contact.
import PsstCoreKit
import SwiftUI

struct PsstCoreConversationView: View {
    @ObservedObject var session: PsstCoreSession
    let conversation: PsstCoreConversation
    @State private var text = ""

    var body: some View {
        List {
            if isPublicChannel {
                Section {
                    Label(PsstCoreL10n.tr("public_warning"), systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
            }
            Section {
                let messages = session.messages(in: conversation)
                if messages.isEmpty {
                    Text(PsstCoreL10n.tr("none_yet")).foregroundStyle(.secondary)
                }
                ForEach(messages) { message in
                    PsstCoreMessageRow(message: message, senderName: message.isOutgoing ? PsstCoreL10n.tr("you")
                        : session.senderDisplayName(of: message))
                        .contextMenu {
                            if message.isOutgoing, message.status == .failed {
                                Button(PsstCoreL10n.tr("resend_failed", 1)) { session.resend(messageID: message.id) }
                            }
                        }
                }
            }
            if let secretHex {
                Section {
                    HStack {
                        TextField(PsstCoreL10n.tr("message_placeholder"), text: $text, axis: .vertical)
                        Button(PsstCoreL10n.tr("send")) {
                            if session.send(text: text, channelSecretHex: secretHex) { text = "" }
                        }
                        .disabled(!canSend)
                    }
                } footer: {
                    Text(byteText).foregroundStyle(isTooLong ? Color.red : Color.secondary)
                }
            }
        }
        .navigationTitle(Self.title(of: conversation, session: session))
    }

    private var secretHex: String? {
        if case .channel(let secretHex) = conversation, session.client.channels.contains(where: { $0.secretHex == secretHex }) {
            return secretHex
        }
        return nil
    }

    private var isPublicChannel: Bool {
        guard case .channel(let secretHex) = conversation,
              let slot = session.client.channels.first(where: { $0.secretHex == secretHex }) else { return false }
        return session.kind(of: slot) != .private
    }

    private var maxBytes: Int { PsstCoreRouting.maxChannelTextBytes(ownName: session.ownRadioName) }
    private var isTooLong: Bool { text.utf8.count > maxBytes }
    private var canSend: Bool { session.isReady && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isTooLong }

    private var byteText: String {
        PsstCoreRouting.tooLongMessage(text: text, maxBytes: maxBytes) ?? PsstCoreL10n.tr("bytes", text.utf8.count, maxBytes)
    }

    static func title(of conversation: PsstCoreConversation, session: PsstCoreSession) -> String {
        switch conversation {
        case .room(let roomID):
            return session.roomName(roomID: roomID) ?? roomID
        case .channel(let secretHex):
            if let slot = session.client.channels.first(where: { $0.secretHex == secretHex }) {
                return slot.name.isEmpty ? PsstCoreL10n.tr("channel_slot", slot.index) : slot.name
            }
            return secretHex.hasPrefix("slot-") ? PsstCoreL10n.tr("channels") : String(secretHex.prefix(8))
        case .contact(let prefixHex):
            let contact = session.client.contacts.first { $0.publicKeyHex.hasPrefix(prefixHex) }
            return contact?.name ?? session.messages(in: conversation).last?.senderName ?? prefixHex
        }
    }
}

struct PsstCoreMessageRow: View {
    let message: PsstCoreMessage
    let senderName: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(senderName).font(.caption.bold())
                Spacer()
                Text(message.date.formatted(date: .omitted, time: .shortened)).font(.caption).foregroundStyle(.secondary)
            }
            Text(message.text)
            if let details {
                Text(details).font(.caption2).foregroundStyle(message.status == .failed ? Color.red : Color.secondary)
            }
        }
    }

    private var details: String? {
        var parts: [String] = []
        if message.isOutgoing, let status = message.status.text { parts.append(status) }
        if !message.isOutgoing, let signal = PsstCoreDisplay.signal(rssi: message.rssi, snr: message.snr) { parts.append(signal) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
