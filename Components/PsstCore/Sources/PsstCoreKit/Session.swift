// PSST (LORA-CORE): the LoRa session of the app — one radio (remembered, reconnected), the client, the account's
// local state, the Matrix side through PsstCoreMatrixBridge (cards §3, messages §4, channels §5, composer rules §6).
// The app has no `bluetooth-central` background mode: LoRa works while the app runs (foreground, or background while
// iOS keeps the process alive — no wake-ups by the radio).
import Combine
import Foundation
import Network

/// A room as the session needs it.
public struct PsstCoreRoomInfo: Equatable, Sendable {
    public var roomID: String
    public var name: String
    public var isEncrypted: Bool
    /// A direct room (isDirect / DM) with exactly one other joined member.
    public var isOneToOneDM: Bool

    public init(roomID: String, name: String, isEncrypted: Bool, isOneToOneDM: Bool) {
        self.roomID = roomID
        self.name = name
        self.isEncrypted = isEncrypted
        self.isOneToOneDM = isOneToOneDM
    }
}

/// What the session needs from the Matrix account (implemented by the app over the Rust SDK).
@MainActor
public protocol PsstCoreMatrixBridge: AnyObject {
    var userID: String { get }
    /// Joined DMs (one other member), most recent first, at most `limit`.
    func cardRooms(limit: Int) async -> [PsstCoreRoomInfo]
    func roomInfo(roomID: String) async -> PsstCoreRoomInfo?
    /// Sends an `m.room.message` with this content through the SDK (encrypted in encrypted rooms).
    func sendMessage(contentJSON: String, roomID: String) async -> Bool
    func displayName(userID: String) -> String?
    func roomName(roomID: String) -> String?
}

@MainActor
public final class PsstCoreSession: ObservableObject {
    /// Posted on the main thread when LoRa messages or room links change (the timeline rebuilds).
    public static let didChangeNotification = Notification.Name("PsstCoreSessionDidChange")

    static let deviceIDKey = "psstcore.device.id"
    static let deviceNameKey = "psstcore.device.name"
    static let maxCardRoomsPerRun = 30

    @Published public private(set) var linkState: PsstCoreLinkState = .disconnected
    @Published public private(set) var bluetoothState: PsstCoreBluetoothState = .unknown
    @Published public private(set) var devices: [PsstCoreDiscoveredDevice] = []
    @Published public private(set) var isScanning = false
    @Published public private(set) var isOnline = true
    /// Bumped on every change (client or account state); views observe the session.
    @Published public private(set) var revision = 0
    /// One-line info in the LoRa tab ("Nastavený slovenský preset …", "no free slot").
    @Published public var notice: String?
    @Published public var isMigrationNoticePending: Bool

    public private(set) var state = PsstCoreAccountState()
    public private(set) var userID: String?
    public let client: PsstCoreClient

    /// Set by the UI layer: a received LoRa message (local notification while the app is in the background).
    public var onIncomingMessage: ((PsstCoreMessage, _ title: String) -> Void)?

    private let transport: PsstCoreTransport
    private let scheduler: PsstCoreScheduling
    private let defaults: UserDefaults
    private let storeRoot: URL?
    private let now: () -> Date
    private weak var bridge: PsstCoreMatrixBridge?
    private var store: PsstCoreStore?
    private var userDisconnected = false
    private var reconnectDelay: TimeInterval = 2
    private var reconnectTimer: PsstCoreCancellable?
    private var deliveryTimers: [String: PsstCoreCancellable] = [:]
    private var cardRoomsInProgress = Set<String>()
    private var isSendingCards = false
    private var pathMonitor: NWPathMonitor?
    private var batteryTimer: PsstCoreCancellable?

    public init(transport: PsstCoreTransport, scheduler: PsstCoreScheduling? = nil, defaults: UserDefaults = .standard,
                storeRoot: URL? = nil, now: @escaping () -> Date = Date.init) {
        let scheduler = scheduler ?? PsstCoreMainScheduler()
        self.transport = transport
        self.scheduler = scheduler
        self.defaults = defaults
        self.storeRoot = storeRoot
        self.now = now
        isMigrationNoticePending = defaults.bool(forKey: PsstCoreMigration.pendingKey)
        client = PsstCoreClient(write: { [weak transport] frame in transport?.send(frame) }, scheduler: scheduler, now: now)
        client.onChange = { [weak self] in self?.revision &+= 1 }
        client.onEvent = { [weak self] event in self?.handle(event) }
        transport.onFrame = { [weak self] frame in self?.client.receive(frame) }
        transport.onLinkState = { [weak self] state in self?.linkStateChanged(state) }
        transport.onBluetoothState = { [weak self] state in self?.bluetoothStateChanged(state) }
        transport.onDiscovered = { [weak self] devices in self?.devices = PsstCoreScanList.visible(devices) }
        if let id = rememberedDeviceID { transport.targetID = id }
    }

    // MARK: - Start, account

    /// Once at app start: the migration from Meshtastic, the network monitor, the connection to the remembered radio.
    public func start(applicationSupport: URL? = nil) {
        let support = applicationSupport ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        isMigrationNoticePending = PsstCoreMigration.run(applicationSupport: support, defaults: defaults)
        startNetworkMonitor()
        connectIfRemembered()
    }

    /// The signed-in account (called whenever the home screen of an account appears; cheap when unchanged).
    public func configure(bridge: PsstCoreMatrixBridge) {
        self.bridge = bridge
        guard bridge.userID != userID else { return }
        userID = bridge.userID
        let store = PsstCoreStore(directory: PsstCoreStore.accountDirectory(userID: bridge.userID, base: storeRoot))
        self.store = store
        state = store.load()
        failUnfinishedMessages()
        changed()
        if client.state == .ready { radioReady() }
    }

    /// Logout: everything LoRa of the account is deleted.
    public func accountRemoved(userID removedID: String) {
        PsstCoreStore(directory: PsstCoreStore.accountDirectory(userID: removedID, base: storeRoot)).remove()
        guard removedID == userID else { return }
        userID = nil
        store = nil
        bridge = nil
        state = PsstCoreAccountState()
        changed()
    }

    public func dismissMigrationNotice() {
        defaults.set(false, forKey: PsstCoreMigration.pendingKey)
        isMigrationNoticePending = false
    }

    // MARK: - Device

    public var rememberedDeviceID: UUID? {
        defaults.string(forKey: Self.deviceIDKey).flatMap(UUID.init(uuidString:))
    }

    public var rememberedDeviceName: String? { defaults.string(forKey: Self.deviceNameKey) }

    public var isReady: Bool { client.state == .ready }

    public func startScan() {
        isScanning = true
        transport.startScan()
    }

    public func stopScan() {
        isScanning = false
        transport.stopScan()
    }

    public func connect(_ device: PsstCoreDiscoveredDevice) {
        stopScan()
        transport.disconnect()
        defaults.set(device.id.uuidString, forKey: Self.deviceIDKey)
        defaults.set(device.displayName, forKey: Self.deviceNameKey)
        transport.targetID = device.id
        userDisconnected = false
        reconnectDelay = 2
        transport.connect()
    }

    /// Connects to the remembered radio unless the user disconnected it ("Odpojiť") in this run of the app.
    public func connectIfRemembered() {
        guard rememberedDeviceID != nil, !userDisconnected, linkState == .disconnected else { return }
        transport.targetID = rememberedDeviceID
        transport.connect()
    }

    /// "Odpojiť": until the next start of the app or a tap on the device.
    public func disconnect() {
        userDisconnected = true
        reconnectTimer?.cancel()
        transport.disconnect()
    }

    public func reconnect() {
        userDisconnected = false
        reconnectDelay = 2
        connectIfRemembered()
    }

    /// "Zabudnúť zariadenie".
    public func forgetDevice() {
        disconnect()
        defaults.removeObject(forKey: Self.deviceIDKey)
        defaults.removeObject(forKey: Self.deviceNameKey)
        transport.targetID = nil
        userDisconnected = false
        changed()
    }

    private func linkStateChanged(_ newState: PsstCoreLinkState) {
        let wasConnected = linkState == .connected
        linkState = newState
        switch newState {
        case .connected:
            reconnectDelay = 2
            reconnectTimer?.cancel()
            client.linkUp()
        case .disconnected:
            if wasConnected || client.state != .disconnected { client.linkDown() }
            batteryTimer?.cancel()
            scheduleReconnect()
        case .connecting:
            break
        }
        revision &+= 1
    }

    private func bluetoothStateChanged(_ newState: PsstCoreBluetoothState) {
        bluetoothState = newState
        if newState == .poweredOn { connectIfRemembered() }
    }

    /// A lost link reconnects with a backoff of 2 s → 30 s.
    private func scheduleReconnect() {
        guard rememberedDeviceID != nil, !userDisconnected, bluetoothState != .poweredOff else { return }
        reconnectTimer?.cancel()
        let delay = reconnectDelay
        reconnectDelay = min(30, reconnectDelay * 2)
        reconnectTimer = scheduler.after(delay) { [weak self] in self?.connectIfRemembered() }
    }

    // MARK: - Radio events

    private func handle(_ event: PsstCoreClientEvent) {
        switch event {
        case .ready:
            radioReady()
        case .presetSet:
            notice = PsstCoreL10n.tr("preset_set")
        case .contactMessage(let message):
            received(message)
        case .channelMessage(let message):
            received(message)
        case .sendConfirmed(let ack):
            delivered(ack: ack)
        case .contactsFull:
            psstCoreLog.error("The radio's contact table is full")
        }
    }

    /// After the handshake: psst contacts and linked channels onto the radio, cards into DMs, battery every 5 min.
    private func radioReady() {
        guard client.state == .ready else { return }
        for contact in state.contacts.values.sorted(by: { $0.cardTimestamp > $1.cardTimestamp }) {
            ensureOnRadio(contact)
        }
        for link in state.channelLinks.values.sorted(by: { $0.timestamp < $1.timestamp }) {
            ensureOnRadio(link)
        }
        scheduleBatteryRefresh()
        Task { await sendCardsIfNeeded() }
        changed()
    }

    private func scheduleBatteryRefresh() {
        batteryTimer?.cancel()
        batteryTimer = scheduler.after(300) { [weak self] in
            guard let self, client.state == .ready else { return }
            client.refreshBattery()
            scheduleBatteryRefresh()
        }
    }

    private func ensureOnRadio(_ contact: PsstCoreLinkedContact) {
        guard client.state == .ready, !client.contacts.contains(where: { $0.publicKey == contact.publicKey }) else { return }
        client.addContact(publicKey: contact.publicKey, name: contact.name)
    }

    private func ensureOnRadio(_ link: PsstCoreChannelLink) {
        guard client.state == .ready else { return }
        switch PsstCoreChannels.slot(for: link.secret, in: client.channels) {
        case .some((_, true)):
            break
        case .some((let index, false)):
            client.setChannel(index: index, name: link.name, secret: link.secret) { [weak self] ok in
                if !ok { self?.notice = PsstCoreL10n.tr("no_slot") }
            }
        case .none:
            notice = PsstCoreL10n.tr("no_slot")
        }
    }

    // MARK: - Cards (§3)

    /// Sends the card with the current pubkey into DMs that don't have it yet (max 30 per run, most recent first).
    public func sendCardsIfNeeded() async {
        guard !isSendingCards, client.state == .ready, let bridge else { return }
        isSendingCards = true
        defer { isSendingCards = false }
        let rooms = await bridge.cardRooms(limit: Self.maxCardRoomsPerRun)
        for room in rooms.prefix(Self.maxCardRoomsPerRun) {
            await sendCardIfNeeded(room)
        }
    }

    /// A room was opened: its card, if it is an encrypted DM without the current one.
    public func roomOpened(roomID: String) async {
        guard client.state == .ready, let bridge, let room = await bridge.roomInfo(roomID: roomID) else { return }
        await sendCardIfNeeded(room)
    }

    private func sendCardIfNeeded(_ room: PsstCoreRoomInfo) async {
        guard room.isEncrypted, room.isOneToOneDM, let bridge, let info = client.selfInfo,
              state.cardsSent[room.roomID] != info.publicKeyHex, !cardRoomsInProgress.contains(room.roomID) else { return }
        cardRoomsInProgress.insert(room.roomID)
        defer { cardRoomsInProgress.remove(room.roomID) }
        let card = PsstCoreCard(publicKeyHex: info.publicKeyHex, name: info.name, userID: bridge.userID)
        let userID = bridge.userID
        guard await bridge.sendMessage(contentJSON: PsstCoreJSON.string(card.content), roomID: room.roomID),
              self.userID == userID else { return }
        state.cardsSent[room.roomID] = info.publicKeyHex
        save()
    }

    /// A card or channel event seen in a timeline (any account; ignored unless it is the configured one).
    public func handle(_ event: PsstCoreTimelineEvent, context: PsstCoreEventContext) {
        guard context.ownUserID == userID else { return }
        switch event {
        case .card(let card):
            guard PsstCoreAcceptance.acceptsCard(card, context: context, existing: state.contacts[card.userID]) else { return }
            let contact = PsstCoreLinkedContact(userID: card.userID, publicKeyHex: card.publicKeyHex,
                                                name: PsstCoreText.truncateUTF8(card.name, maxBytes: PsstCoreLimits.maxNameBytes),
                                                roomID: context.roomID, cardTimestamp: context.timestamp)
            state.contacts[card.userID] = contact
            save()
            changed()
            ensureOnRadio(contact)
        case .channel(let channel):
            guard PsstCoreAcceptance.acceptsChannel(channel, context: context, existing: state.channelLinks[context.roomID]) else { return }
            let link = PsstCoreChannelLink(roomID: context.roomID, name: channel.name, secretHex: channel.secretHex,
                                           timestamp: context.timestamp, isCreatedByMe: false)
            state.channelLinks[context.roomID] = link
            save()
            changed()
            ensureOnRadio(link)
        }
    }

    // MARK: - Channels (§5)

    public var hasFreeSlot: Bool { client.channels.contains(where: \.isEmpty) }

    /// "Vytvoriť súkromný LoRa kanál": a random secret into the first free slot, linked to the room, shared into it.
    public func createPrivateChannel(roomID: String, roomName: String) async -> Bool {
        guard client.state == .ready, let bridge, let secret = PsstCoreChannels.randomSecret() else { return false }
        guard let room = await bridge.roomInfo(roomID: roomID), room.isEncrypted else { return false }
        guard let slot = PsstCoreChannels.slot(for: secret, in: client.channels) else {
            notice = PsstCoreL10n.tr("no_slot")
            return false
        }
        let name = PsstCoreChannels.privateName(roomName: roomName)
        let ok = await withCheckedContinuation { continuation in
            client.setChannel(index: slot.index, name: name, secret: secret) { continuation.resume(returning: $0) }
        }
        guard ok else { return false }
        let share = PsstCoreChannelShare(name: name, secretHex: PsstCoreHex.encode(secret))
        state.channelLinks[roomID] = PsstCoreChannelLink(roomID: roomID, name: name, secretHex: share.secretHex,
                                                         timestamp: UInt64(now().timeIntervalSince1970 * 1000), isCreatedByMe: true)
        save()
        changed()
        return await bridge.sendMessage(contentJSON: PsstCoreJSON.string(share.content), roomID: roomID)
    }

    public func joinPublicChannel() {
        add(name: PsstCoreChannels.publicName, secret: PsstCoreChannels.publicSecret)
    }

    /// "#name" (lowercase); false for an invalid name.
    @discardableResult
    public func joinHashtagChannel(_ input: String) -> Bool {
        guard let name = PsstCoreChannels.hashtagName(input) else { return false }
        add(name: name, secret: PsstCoreChannels.hashtagSecret(name))
        return true
    }

    private func add(name: String, secret: Data) {
        guard client.state == .ready else { return }
        switch PsstCoreChannels.slot(for: secret, in: client.channels) {
        case .some((_, true)):
            break
        case .some((let index, false)):
            client.setChannel(index: index, name: name, secret: secret) { _ in }
        case .none:
            notice = PsstCoreL10n.tr("no_slot")
        }
    }

    /// "Odstrániť kanál": the slot is emptied; a room linked to that channel loses the link.
    public func removeChannel(slotIndex: Int) {
        guard let slot = client.channels.first(where: { $0.index == slotIndex }) else { return }
        client.setChannel(index: slotIndex, name: "", secret: Data(count: PsstCoreLimits.channelSecretBytes)) { [weak self] ok in
            guard let self, ok else { return }
            let rooms = state.channelLinks.filter { $0.value.secretHex == slot.secretHex }.map(\.key)
            guard !rooms.isEmpty else { return }
            for room in rooms { state.channelLinks[room] = nil }
            save()
            changed()
        }
    }

    public func kind(of slot: PsstCoreChannelSlot) -> PsstCoreChannelKind {
        PsstCoreChannels.kind(name: slot.name, secret: slot.secret)
    }

    /// The psst room linked to a slot, if any.
    public func linkedRoomID(of slot: PsstCoreChannelSlot) -> String? {
        state.channelLink(secretHex: slot.secretHex)?.roomID
    }

    // MARK: - Rooms (§4, §6)

    public func link(roomID: String) -> PsstCoreRoomLink? {
        PsstCoreRouting.link(roomID: roomID, state: state, slots: client.channels)
    }

    public func hasLink(roomID: String) -> Bool { link(roomID: roomID) != nil }

    public func messages(roomID: String) -> [PsstCoreMessage] { state.messages(in: .room(roomID)) }

    public func messages(in conversation: PsstCoreConversation) -> [PsstCoreMessage] { state.messages(in: conversation) }

    public func isLoRaOnly(roomID: String) -> Bool { state.loraOnlyRooms.contains(roomID) }

    public func setLoRaOnly(_ isOn: Bool, roomID: String) {
        if isOn { state.loraOnlyRooms.insert(roomID) } else { state.loraOnlyRooms.remove(roomID) }
        save()
        changed()
    }

    public var ownRadioName: String { client.selfInfo?.name ?? "" }

    /// Bytes a LoRa text in this room may have (nil without a link).
    public func maxTextBytes(roomID: String) -> Int? {
        link(roomID: roomID)?.maxTextBytes(ownName: ownRadioName)
    }

    public func sendDecision(text: String, roomID: String) -> PsstCoreSendDecision {
        PsstCoreComposerRules.decision(text: text, link: link(roomID: roomID), isLoRaOnly: isLoRaOnly(roomID: roomID),
                                       isOnline: isOnline, isRadioReady: client.state == .ready, ownName: ownRadioName)
    }

    /// The offline offer (§6): offline, radio ready, the room has a link (and not already "Len LoRa").
    public func showsOfflineOffer(roomID: String) -> Bool {
        !isOnline && client.state == .ready && link(roomID: roomID) != nil && !isLoRaOnly(roomID: roomID)
    }

    public func failedMessages(roomID: String) -> [PsstCoreMessage] {
        messages(roomID: roomID).filter { $0.isOutgoing && $0.status == .failed }
    }

    // MARK: - Sending

    /// Sends a text over LoRa in a room with a link. Returns false when it can't go out at all.
    @discardableResult
    public func send(text: String, roomID: String) -> Bool {
        guard client.state == .ready, let link = link(roomID: roomID) else { return false }
        switch link {
        case .direct(let contact):
            return sendDirect(text, conversation: .room(roomID), publicKeyHex: contact.publicKeyHex)
        case .channel(let channel, let slotIndex):
            guard slotIndex != nil else { return false }
            return sendChannel(text, conversation: .room(roomID), secretHex: channel.secretHex)
        }
    }

    /// Compose of the LoRa tab for a public / #hashtag channel.
    @discardableResult
    public func send(text: String, channelSecretHex: String) -> Bool {
        sendChannel(text, conversation: .channel(secretHex: channelSecretHex), secretHex: channelSecretHex)
    }

    /// Sends a failed own message again (same timestamp, next attempt).
    public func resend(messageID: String) {
        guard client.state == .ready, let message = state.messages.last(where: { $0.id == messageID }),
              message.isOutgoing, message.status == .failed, let route = message.route else { return }
        let attempt = min(message.attempt + 1, 3)
        state.update(messageID: messageID) { $0.status = .sending; $0.attempt = attempt }
        changed()
        switch route {
        case .direct(let publicKeyHex):
            transmitDirect(messageID: messageID, text: message.text, publicKeyHex: publicKeyHex,
                           timestamp: message.radioTimestamp, attempt: attempt)
        case .channel(let secretHex):
            transmitChannel(messageID: messageID, text: message.text, secretHex: secretHex, timestamp: message.radioTimestamp)
        }
    }

    public func resendFailed(roomID: String) {
        for message in failedMessages(roomID: roomID) { resend(messageID: message.id) }
    }

    private func sendDirect(_ text: String, conversation: PsstCoreConversation, publicKeyHex: String) -> Bool {
        guard text.utf8.count <= PsstCoreLimits.maxTextBytes, !text.isEmpty else { return false }
        let message = outgoing(text, conversation: conversation, route: .direct(publicKeyHex: publicKeyHex))
        transmitDirect(messageID: message.id, text: text, publicKeyHex: publicKeyHex, timestamp: message.radioTimestamp, attempt: 0)
        return true
    }

    private func sendChannel(_ text: String, conversation: PsstCoreConversation, secretHex: String) -> Bool {
        guard client.state == .ready, !text.isEmpty,
              text.utf8.count <= PsstCoreRouting.maxChannelTextBytes(ownName: ownRadioName) else { return false }
        let message = outgoing(text, conversation: conversation, route: .channel(secretHex: secretHex))
        transmitChannel(messageID: message.id, text: text, secretHex: secretHex, timestamp: message.radioTimestamp)
        return true
    }

    private func outgoing(_ text: String, conversation: PsstCoreConversation, route: PsstCoreMessageRoute) -> PsstCoreMessage {
        let date = now()
        let message = PsstCoreMessage(conversation: conversation, isOutgoing: true, senderName: ownRadioName, senderUserID: userID,
                                      text: text, date: date, status: .sending, route: route,
                                      radioTimestamp: UInt32(max(0, min(Double(UInt32.max), date.timeIntervalSince1970))))
        state.append(message)
        save()
        changed()
        return message
    }

    private func transmitDirect(messageID: String, text: String, publicKeyHex: String, timestamp: UInt32, attempt: UInt8) {
        guard let key = PsstCoreHex.decode(publicKeyHex) else { setStatus(.failed, messageID: messageID); return }
        client.sendText(text, to: key, timestamp: timestamp, attempt: attempt) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let info):
                state.update(messageID: messageID) { $0.status = .sent; $0.expectedAck = info.expectedAck }
                save()
                changed()
                // No PUSH_CODE_SEND_CONFIRMED within the radio's suggested timeout (at least 10 s) → not delivered.
                let seconds = max(10, Double(info.suggestedTimeoutMs) / 1000)
                deliveryTimers[messageID]?.cancel()
                deliveryTimers[messageID] = scheduler.after(seconds) { [weak self] in
                    guard let self else { return }
                    deliveryTimers[messageID] = nil
                    if state.messages.last(where: { $0.id == messageID })?.status == .sent { setStatus(.failed, messageID: messageID) }
                }
            case .failure:
                setStatus(.failed, messageID: messageID)
            }
        }
    }

    private func transmitChannel(messageID: String, text: String, secretHex: String, timestamp: UInt32) {
        guard let slot = client.channels.first(where: { !$0.isEmpty && $0.secretHex == secretHex }) else {
            setStatus(.failed, messageID: messageID)
            return
        }
        client.sendChannelText(text, channelIndex: slot.index, timestamp: timestamp) { [weak self] result in
            if case .success = result {
                self?.setStatus(.sent, messageID: messageID)
            } else {
                self?.setStatus(.failed, messageID: messageID)
            }
        }
    }

    private func setStatus(_ status: PsstCoreMessageStatus, messageID: String) {
        state.update(messageID: messageID) { $0.status = status }
        save()
        changed()
    }

    private func delivered(ack: UInt32) {
        guard let message = state.messages.last(where: { $0.isOutgoing && $0.expectedAck == ack && $0.status != .delivered }) else { return }
        deliveryTimers[message.id]?.cancel()
        deliveryTimers[message.id] = nil
        setStatus(.delivered, messageID: message.id)
    }

    /// Messages still on the way when the app was quit can't be confirmed any more.
    private func failUnfinishedMessages() {
        var didChange = false
        for message in state.messages where message.isOutgoing {
            let unfinished = message.status == .sending || (message.status == .sent && message.expectedAck != nil)
            if unfinished {
                state.update(messageID: message.id) { $0.status = .failed }
                didChange = true
            }
        }
        if didChange { save() }
    }

    // MARK: - Receiving

    private func received(_ message: PsstCoreContactMessage) {
        guard message.textType == 0 || message.textType == 2 else { return } // plain / signed plain; not CLI data
        let destination = PsstCoreRouting.destination(directFrom: message.senderPrefix, state: state, radioContacts: client.contacts)
        store(text: message.text, destination: destination, senderTimestamp: message.senderTimestamp, snr: message.snr)
    }

    private func received(_ message: PsstCoreChannelMessage) {
        guard message.textType == 0 else { return }
        let routed = PsstCoreRouting.destination(channelIndex: message.channelIndex, text: message.text, slots: client.channels, state: state)
        store(text: routed.text, destination: routed.destination, senderTimestamp: message.senderTimestamp, snr: message.snr)
    }

    private func store(text: String, destination: PsstCoreDestination, senderTimestamp: UInt32, snr: Double?) {
        let message = PsstCoreMessage(conversation: destination.conversation, isOutgoing: false, senderName: destination.senderName,
                                      senderUserID: destination.senderUserID, text: text,
                                      date: Self.receivedDate(senderTimestamp: senderTimestamp, now: now()), status: .received,
                                      snr: snr ?? client.lastSNR, rssi: client.lastRSSI, radioTimestamp: senderTimestamp)
        guard userID != nil else { return } // no account yet: the radio keeps nothing either, so drop (rare)
        state.append(message)
        save()
        changed()
        onIncomingMessage?(message, notificationTitle(for: message))
    }

    /// The sender's clock when plausible (radio messages may wait in the radio's queue), else the receive time.
    static func receivedDate(senderTimestamp: UInt32, now: Date) -> Date {
        let sent = Date(timeIntervalSince1970: TimeInterval(senderTimestamp))
        guard sent <= now.addingTimeInterval(300), sent >= now.addingTimeInterval(-7 * 24 * 3600) else { return now }
        return min(sent, now)
    }

    /// "📡 LoRa: <sender>".
    public func notificationTitle(for message: PsstCoreMessage) -> String {
        PsstCoreL10n.tr("notification_title", senderDisplayName(of: message))
    }

    public func senderDisplayName(of message: PsstCoreMessage) -> String {
        if let userID = message.senderUserID, let name = bridge?.displayName(userID: userID), !name.isEmpty { return name }
        return message.senderName
    }

    public func displayName(userID: String) -> String? { bridge?.displayName(userID: userID) }

    public func roomName(roomID: String) -> String? { bridge?.roomName(roomID: roomID) }

    // MARK: - Network (§6)

    private func startNetworkMonitor() {
        guard pathMonitor == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            Task { @MainActor [weak self] in self?.setOnline(online) }
        }
        monitor.start(queue: DispatchQueue(label: "eu.macet.psst.psstcore.network", qos: .utility))
        pathMonitor = monitor
    }

    /// Tests and previews.
    public func setOnline(_ online: Bool) {
        guard online != isOnline else { return }
        isOnline = online
        changed()
    }

    // MARK: - Persistence

    private func save() { store?.save(state) }

    private func changed() {
        revision &+= 1
        NotificationCenter.default.post(name: Self.didChangeNotification, object: nil)
    }
}
