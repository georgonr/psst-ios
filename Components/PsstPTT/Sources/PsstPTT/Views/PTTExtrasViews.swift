// PSST (R-2701-IOS A, B): the small „neoverené zariadenie“ notice with its device list („Overiť“ / „Odhlásiť“), and
// the hidden „Diagnostika“ of a connected walkie-talkie (refreshed every second by the app, copyable as text).
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

// MARK: - Unverified own devices

@MainActor
public final class PsstPTTUnsignedDevicesModel: ObservableObject, Identifiable {
    /// The own devices, unverified first (``PsstPTTOwnDevices/merge``).
    @Published public var devices: [PsstPTTOwnDevice] = []
    @Published public var isLoading = false
    @Published public var errorText: String?

    public var onSignOut: ((PsstPTTOwnDevice) -> Void)?
    public var onReload: (() -> Void)?
    public var onClose: (() -> Void)?

    public init() { }

    /// The devices that block encrypted messages (never this device).
    public var unverified: [PsstPTTOwnDevice] {
        devices.filter { $0.trust == .unverified && !$0.isCurrent }
    }

    public var others: [PsstPTTOwnDevice] {
        devices.filter { !($0.trust == .unverified && !$0.isCurrent) }
    }
}

/// The notice: one line, tappable.
public struct PsstPTTUnsignedNotice: View {
    let action: () -> Void

    public init(action: @escaping () -> Void) {
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.shield")
                    .foregroundStyle(.orange)
                    .accessibilityHidden(true)
                Text(pttTr("ptt_unsigned_notice"))
                    .font(.footnote)
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.orange.opacity(0.12)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint(pttTr("ptt_unsigned_title"))
    }
}

public struct PsstPTTUnsignedDevicesView: View {
    @ObservedObject var model: PsstPTTUnsignedDevicesModel
    @State private var verifying: PsstPTTOwnDevice?

    public init(model: PsstPTTUnsignedDevicesModel) {
        self.model = model
    }

    public var body: some View {
        NavigationStack {
            List {
                Section {
                    if model.isLoading, model.devices.isEmpty {
                        ProgressView()
                    } else if model.unverified.isEmpty {
                        Text(pttTr("ptt_unsigned_none")).foregroundStyle(.secondary)
                    }
                    ForEach(model.unverified) { device in
                        deviceRow(device, actions: true)
                    }
                } header: {
                    Text(pttTr("ptt_unsigned_header"))
                } footer: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(pttTr("ptt_unsigned_footer"))
                        if let errorText = model.errorText {
                            Text(errorText).foregroundStyle(.red)
                        }
                    }
                }
                if !model.others.isEmpty {
                    Section(pttTr("ptt_unsigned_other_devices")) {
                        ForEach(model.others) { device in
                            deviceRow(device, actions: false)
                        }
                    }
                }
            }
            .navigationTitle(pttTr("ptt_unsigned_title"))
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(pttTr("ptt_done")) { model.onClose?() }
                }
            }
            .refreshable { model.onReload?() }
            .alert(pttTr("ptt_verify_title", verifying?.displayName ?? ""),
                   isPresented: Binding(get: { verifying != nil }, set: { if !$0 { verifying = nil } }),
                   presenting: verifying) { _ in
                Button("OK") { verifying = nil }
            } message: { device in
                Text(pttTr("ptt_verify_steps", device.displayName))
            }
        }
    }

    private func deviceRow(_ device: PsstPTTOwnDevice, actions: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(device.displayName)
                    .font(.body.weight(.semibold))
                Spacer()
                Text(trustText(device))
                    .font(.caption)
                    .foregroundStyle(device.trust == .unverified && !device.isCurrent ? Color.orange : .secondary)
            }
            Text(pttTr("ptt_device_id", device.id))
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            if let lastSeen = device.lastSeen {
                Text(pttTr("ptt_device_last_seen", lastSeen.formatted(date: .abbreviated, time: .shortened)))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if actions {
                HStack(spacing: 12) {
                    Button(pttTr("ptt_device_verify")) { verifying = device }
                        .buttonStyle(.bordered)
                    Button(pttTr("ptt_device_sign_out"), role: .destructive) { model.onSignOut?(device) }
                        .buttonStyle(.bordered)
                }
                .padding(.top, 2)
            }
        }
        .padding(.vertical, 2)
    }

    private func trustText(_ device: PsstPTTOwnDevice) -> String {
        if device.isCurrent { return pttTr("ptt_device_this") }
        switch device.trust {
        case .verified: return pttTr("ptt_device_verified")
        case .unverified: return pttTr("ptt_device_unverified")
        case .noEncryption: return pttTr("ptt_device_no_encryption")
        case .unknown: return pttTr("ptt_device_unknown")
        }
    }
}

// MARK: - Diagnostics

@MainActor
public final class PsstPTTDiagnosticsModel: ObservableObject, Identifiable {
    @Published public var report: PsstPTTDiagnosticsReport?
    @Published public var copied = false
    /// PSST (R-2701-IOS2 B): the hidden fallback — the old web layer instead of the native engine, from the next connect.
    @Published public var usesWebEngine = false

    public var onClose: (() -> Void)?
    public var onEngineChanged: ((Bool) -> Void)?

    public init() { }

    public func copy() {
        guard let text = report?.text else { return }
        #if canImport(UIKit)
        UIPasteboard.general.string = text
        #endif
        copied = true
    }
}

public struct PsstPTTDiagnosticsView: View {
    @ObservedObject var model: PsstPTTDiagnosticsModel

    public init(model: PsstPTTDiagnosticsModel) {
        self.model = model
    }

    public var body: some View {
        NavigationStack {
            List {
                Section {
                    Toggle(pttTr("ptt_engine_web_fallback"), isOn: Binding(get: { model.usesWebEngine },
                                                                          set: { isOn in
                                                                              model.usesWebEngine = isOn
                                                                              model.onEngineChanged?(isOn)
                                                                          }))
                } footer: {
                    Text(pttTr("ptt_engine_web_fallback_footer"))
                }
                if let report = model.report {
                    ForEach(report.sections) { section in
                        Section(section.title) {
                            ForEach(section.rows) { row in
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(row.label)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    Text(row.value)
                                        .font(.footnote.monospaced())
                                        .textSelection(.enabled)
                                }
                            }
                        }
                    }
                } else {
                    ProgressView()
                }
            }
            .navigationTitle(pttTr("ptt_diagnostics"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(model.copied ? pttTr("ptt_diagnostics_copied") : pttTr("ptt_diagnostics_copy")) { model.copy() }
                        .disabled(model.report == nil)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(pttTr("ptt_done")) { model.onClose?() }
                }
            }
        }
    }
}
