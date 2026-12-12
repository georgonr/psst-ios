// PSST (R-2701 F): the „Vysielačka“ bar above the timeline of a group / channel whose walkie-talkie is on.
import SwiftUI

public enum PsstPTTConnection: Equatable, Sendable {
    case disconnected
    case connecting
    case connected
    case failed
}

/// What the bar shows and the actions it calls; filled by the app.
@MainActor
public final class PsstPTTBarModel: ObservableObject {
    @Published public var connection: PsstPTTConnection = .disconnected
    @Published public var floor: PsstPTTFloorStatus = .idle
    /// The display name of the user in ``floor`` `.speaking` (custom contact name first).
    @Published public var speakerName: String?
    /// Users connected to the walkie-talkie (active RTC memberships), the own one included.
    @Published public var connectedCount = 0
    /// PSST (R-2701-UX QA, Q4): a take that could not be sent (an alert until dismissed).
    @Published public var sendFailure: PsstPTTSendFailure?
    /// PSST (R-2701-IOS B): the own account has unverified devices (a small notice; the walkie-talkie works).
    @Published public var hasUnsignedDevices = false

    public var onConnect: (() -> Void)?
    public var onShowUnsignedDevices: (() -> Void)?
    public var onDisconnect: (() -> Void)?
    public var onPressBegan: (() -> Void)?
    public var onPressEnded: (() -> Void)?
    public var onDismissSendFailure: (() -> Void)?

    public init() { }

    public var statusText: String {
        switch connection {
        case .disconnected:
            return connectedCount > 0 ? pttPlural("ptt_connected_count", connectedCount) : ""
        case .connecting:
            return pttTr("ptt_connecting")
        case .failed:
            return pttTr("ptt_failed")
        case .connected:
            switch floor {
            case .transmitting:
                return pttTr("ptt_transmitting")
            case .speaking:
                return pttTr("ptt_speaking", speakerName ?? pttTr("ptt_unknown_speaker"))
            case .idle:
                return pttTr("ptt_connected")
            }
        }
    }
}

public struct PsstPTTBar: View {
    @ObservedObject var model: PsstPTTBarModel
    @State private var isPressing = false

    public init(model: PsstPTTBarModel) {
        self.model = model
    }

    public var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: "antenna.radiowaves.left.and.right")
                    .foregroundStyle(iconColor)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(pttTr("ptt_title"))
                        .font(.subheadline.weight(.semibold))
                    if !model.statusText.isEmpty {
                        Text(model.statusText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                switch model.connection {
                case .disconnected, .failed:
                    Button(pttTr(model.connection == .failed ? "ptt_retry" : "ptt_connect")) { model.onConnect?() }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                case .connecting:
                    ProgressView()
                case .connected:
                    Button(pttTr("ptt_disconnect"), role: .destructive) { model.onDisconnect?() }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
            }
            if model.connection == .connected {
                talkButton
                if model.hasUnsignedDevices {
                    PsstPTTUnsignedNotice { model.onShowUnsignedDevices?() }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.bar)
        .accessibilityElement(children: .contain)
        .psstPTTSendFailureAlert(model.sendFailure) { model.onDismissSendFailure?() }
    }

    private var talkButton: some View {
        Text(model.floor == .transmitting ? pttTr("ptt_transmitting") : pttTr("ptt_hold_to_talk"))
            .font(.body.weight(.semibold))
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(Capsule().fill(talkColor))
            .contentShape(Capsule())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    guard !isPressing else { return }
                    isPressing = true
                    model.onPressBegan?()
                }
                .onEnded { _ in
                    guard isPressing else { return }
                    isPressing = false
                    model.onPressEnded?()
                })
            .accessibilityLabel(pttTr("ptt_hold_to_talk"))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { // VoiceOver: a double tap toggles talking
                if isPressing {
                    isPressing = false
                    model.onPressEnded?()
                } else {
                    isPressing = true
                    model.onPressBegan?()
                }
            }
    }

    private var iconColor: Color {
        switch (model.connection, model.floor) {
        case (.connected, .transmitting): .red
        case (.connected, .speaking): .green
        case (.connected, _): .accentColor
        default: .secondary
        }
    }

    private var talkColor: Color {
        switch model.floor {
        case .transmitting: .red
        case .speaking: .gray
        case .idle: .accentColor
        }
    }
}

// MARK: - Room details

/// The admin toggle in the room details of a group / channel.
@MainActor
public final class PsstPTTSettingsModel: ObservableObject {
    @Published public var isEnabled: Bool
    @Published public private(set) var isWorking = false
    @Published public var errorText: String?

    /// Turns the walkie-talkie on (`true`) or off; returns whether it worked.
    public var setEnabled: ((Bool) async -> Bool)?

    public init(isEnabled: Bool) {
        self.isEnabled = isEnabled
    }

    public func toggle(to value: Bool) async {
        guard !isWorking, value != isEnabled, let setEnabled else { return }
        isWorking = true
        isEnabled = value
        let succeeded = await setEnabled(value)
        if !succeeded {
            isEnabled = !value
            errorText = pttTr(value ? "ptt_settings_enable_failed" : "ptt_settings_disable_failed")
        }
        isWorking = false
    }
}

public struct PsstPTTSettingsSection: View {
    @ObservedObject var model: PsstPTTSettingsModel

    public init(model: PsstPTTSettingsModel) {
        self.model = model
    }

    public var body: some View {
        Section {
            Toggle(isOn: Binding(get: { model.isEnabled }, set: { value in Task { await model.toggle(to: value) } })) {
                Label(pttTr("ptt_settings_toggle"), systemImage: "antenna.radiowaves.left.and.right")
            }
            .disabled(model.isWorking)
        } header: {
            // PSST (R-2701-UX A5): in the voice / call section of the room settings, not under security.
            Text(pttTr("ptt_settings_section"))
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text(pttTr("ptt_settings_footer"))
                if let errorText = model.errorText {
                    Text(errorText).foregroundStyle(.red)
                }
            }
        }
    }
}

extension View {
    /// PSST (R-2701-UX QA, Q4): a take that could not be sent is never silent.
    func psstPTTSendFailureAlert(_ failure: PsstPTTSendFailure?, onDismiss: @escaping () -> Void) -> some View {
        alert(pttTr("ptt_title"),
              isPresented: Binding(get: { failure != nil }, set: { if !$0 { onDismiss() } }),
              presenting: failure) { _ in
            Button("OK") { onDismiss() }
        } message: { failure in
            Text(failure.message)
        }
    }
}
