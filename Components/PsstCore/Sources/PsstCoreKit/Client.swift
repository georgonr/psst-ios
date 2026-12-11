// PSST (LORA-CORE): the companion protocol client (spec §1): one request in flight (queue), 5 s response timeout,
// pushes (≥ 0x80) at any time. After the link is up: APP_START → SELF_INFO, DEVICE_QUERY → DEVICE_INFO, the Slovak
// preset if needed (§2), SET_DEVICE_TIME, GET_BATT_AND_STORAGE, GET_CONTACTS, GET_CHANNEL 0…N until an error, then the
// messages are drained (SYNC_NEXT_MESSAGE until NO_MORE_MESSAGES), also on every PUSH_CODE_MSG_WAITING.
// Logging: lengths and codes only — never message text, keys, secrets or the PIN.
import Foundation
import os

public let psstCoreLog = Logger(subsystem: "eu.macet.psst", category: "PsstCore")

// MARK: - Scheduling

public final class PsstCoreCancellable: Sendable {
    private let onCancel: @Sendable () -> Void

    public init(_ onCancel: @escaping @Sendable () -> Void) {
        self.onCancel = onCancel
    }

    public func cancel() { onCancel() }
}

@MainActor
public protocol PsstCoreScheduling: AnyObject {
    func after(_ seconds: TimeInterval, _ action: @escaping @MainActor @Sendable () -> Void) -> PsstCoreCancellable
}

/// Timers on the main actor (Task.sleep).
@MainActor
public final class PsstCoreMainScheduler: PsstCoreScheduling {
    public init() {}

    public func after(_ seconds: TimeInterval, _ action: @escaping @MainActor @Sendable () -> Void) -> PsstCoreCancellable {
        let task = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
            guard !Task.isCancelled else { return }
            action()
        }
        return PsstCoreCancellable { task.cancel() }
    }
}

// MARK: - Client

public enum PsstCoreClientError: Error, Equatable, Sendable {
    case radio(code: UInt8?)
    case timeout
    case disconnected
}

public enum PsstCoreClientState: Equatable, Sendable {
    case disconnected
    case handshaking
    case ready
}

/// Discrete things the radio told the app.
public enum PsstCoreClientEvent: Equatable, Sendable {
    case ready
    case presetSet
    case contactMessage(PsstCoreContactMessage)
    case channelMessage(PsstCoreChannelMessage)
    case sendConfirmed(ack: UInt32)
    case contactsFull
}

@MainActor
public final class PsstCoreClient {
    public static let responseTimeout: TimeInterval = 5

    public private(set) var state: PsstCoreClientState = .disconnected
    public private(set) var selfInfo: PsstCoreSelfInfo?
    public private(set) var deviceInfo: PsstCoreDeviceInfo?
    public private(set) var batteryMillivolts: Int?
    public private(set) var contacts: [PsstCoreContact] = []
    public private(set) var channels: [PsstCoreChannelSlot] = []
    public private(set) var lastRSSI: Int?
    public private(set) var lastSNR: Double?
    /// When each contact was last heard (advert push or message), by pubkey hex.
    public private(set) var lastHeard: [String: Date] = [:]
    /// SNR of the last message from a contact, by pubkey prefix hex.
    public private(set) var lastSNRByPrefix: [String: Double] = [:]

    /// Any property above changed.
    public var onChange: (() -> Void)?
    public var onEvent: ((PsstCoreClientEvent) -> Void)?

    private let write: (Data) -> Void
    private let scheduler: PsstCoreScheduling
    private let now: () -> Date

    private struct Request {
        enum Kind { case selfInfo, deviceInfo, simple, battery, contacts, channel, sent, sync }
        let name: String
        let frame: Data
        let kind: Kind
        let completion: (Result<PsstCoreFrame, PsstCoreClientError>) -> Void
    }

    private var queue: [Request] = []
    private var inFlight: Request?
    private var timeout: PsstCoreCancellable?
    private var collectedContacts: [PsstCoreContact] = []
    private var isDraining = false
    private var drainAgain = false
    /// Bumped on every link change, so completions of an old link do nothing.
    private var generation = 0

    public init(write: @escaping (Data) -> Void, scheduler: PsstCoreScheduling, now: @escaping () -> Date = Date.init) {
        self.write = write
        self.scheduler = scheduler
        self.now = now
    }

    // MARK: Link

    /// The BLE link is up and notifications are on: start the handshake.
    public func linkUp() {
        generation += 1
        reset()
        state = .handshaking
        onChange?()
        handshake(generation: generation)
    }

    public func linkDown() {
        generation += 1
        reset()
        state = .disconnected
        onChange?()
    }

    private func reset() {
        timeout?.cancel()
        timeout = nil
        let pending = (inFlight.map { [$0] } ?? []) + queue
        inFlight = nil
        queue = []
        isDraining = false
        drainAgain = false
        collectedContacts = []
        for request in pending { request.completion(.failure(.disconnected)) }
    }

    // MARK: Handshake

    private func handshake(generation: Int) {
        enqueue("APP_START", PsstCoreCommands.appStart(), .selfInfo) { [weak self] result in
            guard let self, self.generation == generation else { return }
            if case .success(.selfInfo(let info)) = result { selfInfo = info; onChange?() }
            enqueue("DEVICE_QUERY", PsstCoreCommands.deviceQuery(), .deviceInfo) { [weak self] result in
                guard let self, self.generation == generation else { return }
                if case .success(.deviceInfo(let info)) = result { deviceInfo = info; onChange?() }
                applyPresetIfNeeded(generation: generation) { [weak self] in
                    self?.syncState(generation: generation)
                }
            }
        }
    }

    private func applyPresetIfNeeded(generation: Int, then next: @escaping () -> Void) {
        guard let info = selfInfo, !PsstCorePreset.matches(info) else { next(); return }
        psstCoreLog.info("Radio params differ from the Slovak preset, setting it")
        enqueue("SET_RADIO_PARAMS", PsstCorePreset.command(keepingRepeat: deviceInfo?.clientRepeat), .simple) { [weak self] result in
            guard let self, self.generation == generation else { return }
            if case .success(.ok) = result {
                selfInfo?.frequencyKHz = PsstCorePreset.frequencyKHz
                selfInfo?.bandwidthHz = PsstCorePreset.bandwidthHz
                selfInfo?.spreadingFactor = PsstCorePreset.spreadingFactor
                selfInfo?.codingRate = PsstCorePreset.codingRate
                onChange?()
                onEvent?(.presetSet)
            } else {
                psstCoreLog.error("Setting the Slovak preset failed")
            }
            next()
        }
    }

    private func syncState(generation: Int) {
        let seconds = UInt32(max(0, min(Double(UInt32.max), now().timeIntervalSince1970)))
        // The radio refuses a time older than its clock (ERR); that is fine.
        enqueue("SET_DEVICE_TIME", PsstCoreCommands.setDeviceTime(seconds), .simple) { _ in }
        refreshBattery()
        reloadContacts { [weak self] in
            guard let self, self.generation == generation else { return }
            reloadChannels { [weak self] in
                guard let self, self.generation == generation else { return }
                state = .ready
                onChange?()
                onEvent?(.ready)
                drainMessages()
            }
        }
    }

    // MARK: Requests

    public func refreshBattery() {
        enqueue("GET_BATT_AND_STORAGE", PsstCoreCommands.getBatteryAndStorage(), .battery) { [weak self] result in
            guard let self, case .success(.batteryAndStorage(let millivolts, _, _)) = result else { return }
            batteryMillivolts = Int(millivolts)
            onChange?()
        }
    }

    public func reloadContacts(then next: @escaping () -> Void = {}) {
        enqueue("GET_CONTACTS", PsstCoreCommands.getContacts(), .contacts) { [weak self] result in
            guard let self else { return }
            if case .success(.endOfContacts) = result {
                contacts = collectedContacts
                onChange?()
            }
            collectedContacts = []
            next()
        }
    }

    /// GET_CHANNEL 0, 1, … until the radio answers with an error (or the max from DEVICE_INFO is reached).
    public func reloadChannels(then next: @escaping () -> Void = {}) {
        let limit = min(deviceInfo?.maxChannels ?? 64, 64)
        var slots: [PsstCoreChannelSlot] = []
        func load(_ index: Int) {
            guard index < limit else { finish(); return }
            enqueue("GET_CHANNEL", PsstCoreCommands.getChannel(UInt8(index)), .channel) { result in
                if case .success(.channelInfo(let slot)) = result {
                    slots.append(slot)
                    load(index + 1)
                } else {
                    finish()
                }
            }
        }
        func finish() {
            channels = slots
            onChange?()
            next()
        }
        load(0)
    }

    public func setChannel(index: Int, name: String, secret: Data, completion: @escaping (Bool) -> Void) {
        guard (0...255).contains(index) else { completion(false); return }
        let frame = PsstCoreCommands.setChannel(index: UInt8(index), name: name, secret: secret)
        enqueue("SET_CHANNEL", frame, .simple) { [weak self] result in
            guard let self else { return }
            guard case .success(.ok) = result else { completion(false); return }
            let slot = PsstCoreChannelSlot(index: index, name: PsstCoreText.truncateUTF8(name, maxBytes: PsstCoreLimits.maxNameBytes),
                                           secret: secret.prefix(PsstCoreLimits.channelSecretBytes))
            if let existing = channels.firstIndex(where: { $0.index == index }) {
                channels[existing] = slot
            } else {
                channels.append(slot)
                channels.sort { $0.index < $1.index }
            }
            onChange?()
            completion(true)
        }
    }

    /// CMD_ADD_UPDATE_CONTACT for a psst contact (chat, flood route, last advert now).
    public func addContact(publicKey: Data, name: String, completion: @escaping (Bool) -> Void = { _ in }) {
        let lastAdvert = UInt32(max(0, min(Double(UInt32.max), now().timeIntervalSince1970)))
        let frame = PsstCoreCommands.addUpdateContact(publicKey: publicKey, name: name, lastAdvert: lastAdvert)
        enqueue("ADD_UPDATE_CONTACT", frame, .simple) { [weak self] result in
            guard let self else { return }
            guard case .success(.ok) = result else { completion(false); return }
            if !contacts.contains(where: { $0.publicKey == publicKey }) {
                contacts.append(PsstCoreContact(publicKey: publicKey,
                                                name: PsstCoreText.truncateUTF8(name, maxBytes: PsstCoreLimits.maxNameBytes),
                                                lastAdvert: lastAdvert))
                onChange?()
            }
            completion(true)
        }
    }

    public func sendText(_ text: String, to publicKey: Data, timestamp: UInt32, attempt: UInt8 = 0,
                         completion: @escaping (Result<PsstCoreSentInfo, PsstCoreClientError>) -> Void) {
        let frame = PsstCoreCommands.sendTextMessage(text: text, recipientPrefix: publicKey.prefix(PsstCoreLimits.pubKeyPrefixBytes),
                                                     timestamp: timestamp, attempt: attempt)
        enqueue("SEND_TXT_MSG", frame, .sent) { result in
            switch result {
            case .success(.sent(let info)): completion(.success(info))
            case .success(.error(let code)): completion(.failure(.radio(code: code)))
            case .success: completion(.failure(.radio(code: nil)))
            case .failure(let error): completion(.failure(error))
            }
        }
    }

    public func sendChannelText(_ text: String, channelIndex: Int, timestamp: UInt32,
                                completion: @escaping (Result<Void, PsstCoreClientError>) -> Void) {
        guard (0...255).contains(channelIndex) else { completion(.failure(.radio(code: PsstCoreErrorCode.notFound.rawValue))); return }
        let frame = PsstCoreCommands.sendChannelTextMessage(text: text, channelIndex: UInt8(channelIndex), timestamp: timestamp)
        enqueue("SEND_CHANNEL_TXT_MSG", frame, .simple) { result in
            switch result {
            case .success(.ok): completion(.success(()))
            case .success(.error(let code)): completion(.failure(.radio(code: code)))
            case .success: completion(.failure(.radio(code: nil)))
            case .failure(let error): completion(.failure(error))
            }
        }
    }

    /// SYNC_NEXT_MESSAGE until NO_MORE_MESSAGES.
    public func drainMessages() {
        guard state == .ready else { drainAgain = true; return }
        guard !isDraining else { drainAgain = true; return }
        isDraining = true
        drainAgain = false
        syncNext()
    }

    private func syncNext() {
        let generation = generation
        enqueue("SYNC_NEXT_MESSAGE", PsstCoreCommands.syncNextMessage(), .sync) { [weak self] result in
            guard let self, self.generation == generation else { return }
            switch result {
            case .success(.contactMessage(let message)):
                heard(prefix: message.senderPrefix, snr: message.snr)
                onEvent?(.contactMessage(message))
                syncNext()
            case .success(.channelMessage(let message)):
                onEvent?(.channelMessage(message))
                syncNext()
            case .success(.otherResponse):
                syncNext() // a channel datagram: not used by psst
            default:
                isDraining = false
                if drainAgain { drainMessages() }
            }
        }
    }

    // MARK: Queue

    private func enqueue(_ name: String, _ frame: Data, _ kind: Request.Kind,
                         completion: @escaping (Result<PsstCoreFrame, PsstCoreClientError>) -> Void) {
        guard state != .disconnected else { completion(.failure(.disconnected)); return }
        queue.append(Request(name: name, frame: frame, kind: kind, completion: completion))
        sendNext()
    }

    private func sendNext() {
        guard inFlight == nil, !queue.isEmpty else { return }
        let request = queue.removeFirst()
        inFlight = request
        psstCoreLog.debug("→ \(request.name, privacy: .public) (\(request.frame.count) B)")
        armTimeout()
        write(request.frame)
    }

    private func armTimeout() {
        timeout?.cancel()
        let generation = generation
        timeout = scheduler.after(Self.responseTimeout) { [weak self] in
            guard let self, self.generation == generation, let request = inFlight else { return }
            psstCoreLog.error("No response to \(request.name, privacy: .public) within 5 s")
            complete(.failure(.timeout))
        }
    }

    private func complete(_ result: Result<PsstCoreFrame, PsstCoreClientError>) {
        timeout?.cancel()
        timeout = nil
        guard let request = inFlight else { return }
        inFlight = nil
        request.completion(result)
        sendNext()
    }

    // MARK: Receiving

    public func receive(_ data: Data) {
        guard let frame = PsstCoreFrameDecoder.decode(data) else {
            psstCoreLog.error("Undecodable frame (\(data.count) B, code \(data.first ?? 0))")
            return
        }
        if frame.isPush {
            handlePush(frame)
        } else {
            handleResponse(frame)
        }
    }

    private func handleResponse(_ frame: PsstCoreFrame) {
        guard let request = inFlight else {
            psstCoreLog.debug("Response without a request")
            return
        }
        switch (request.kind, frame) {
        case (_, .error), (_, .disabled):
            complete(.success(frame == .disabled ? .error(code: nil) : frame))
        case (.selfInfo, .selfInfo), (.deviceInfo, .deviceInfo), (.simple, .ok), (.battery, .batteryAndStorage),
             (.channel, .channelInfo), (.sent, .sent),
             (.sync, .contactMessage), (.sync, .channelMessage), (.sync, .noMoreMessages), (.sync, .otherResponse):
            complete(.success(frame))
        case (.contacts, .contactsStart):
            collectedContacts = []
            armTimeout()
        case (.contacts, .contact(let contact)):
            collectedContacts.append(contact)
            armTimeout()
        case (.contacts, .endOfContacts):
            complete(.success(frame))
        default:
            psstCoreLog.debug("Unexpected response for \(request.name, privacy: .public)")
        }
    }

    private func handlePush(_ frame: PsstCoreFrame) {
        switch frame {
        case .pushMessageWaiting:
            drainMessages()
        case .pushSendConfirmed(let ack, _):
            onEvent?(.sendConfirmed(ack: ack))
        case .pushLogRxData(let snr, let rssi):
            lastSNR = snr
            lastRSSI = rssi
            onChange?()
        case .pushNewAdvert(let contact):
            if let index = contacts.firstIndex(where: { $0.publicKey == contact.publicKey }) {
                contacts[index] = contact
            } else {
                contacts.append(contact)
            }
            lastHeard[contact.publicKeyHex] = now()
            onChange?()
        case .pushAdvert(let publicKey), .pushPathUpdated(let publicKey):
            lastHeard[PsstCoreHex.encode(publicKey)] = now()
            onChange?()
        case .pushContactDeleted(let publicKey):
            contacts.removeAll { $0.publicKey == publicKey }
            onChange?()
        case .pushContactsFull:
            onEvent?(.contactsFull)
        default:
            break
        }
    }

    private func heard(prefix: Data, snr: Double?) {
        let prefixHex = PsstCoreHex.encode(prefix)
        if let contact = contacts.first(where: { $0.publicKey.prefix(PsstCoreLimits.pubKeyPrefixBytes) == prefix }) {
            lastHeard[contact.publicKeyHex] = now()
        }
        if let snr { lastSNRByPrefix[prefixHex] = snr }
        onChange?()
    }
}
