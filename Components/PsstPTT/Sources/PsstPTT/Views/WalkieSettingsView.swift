// PSST (WALKIE-FIX 27.01.0): „Nastavenia vysielačky“ — the walkie-talkie's own settings (before, the link opened the
// room / profile details, whose „Vysielačka“ item led back to the walkie-talkie).
//   PsstPTTPreferences       sound signals, the push-to-talk system channel (locked phone), stored per device
//   PsstWalkieSettingsModel  what the screen shows; the app fills the admin part (walkie-talkie on / off)
//   PsstWalkieSettingsView   the screen (Form, light and dark like the rest of the app)
import SwiftUI

// MARK: - Preferences

public enum PsstPTTPreferences {
    public static let soundsKey = "psst.ptt.sounds"
    public static let systemChannelKey = "psst.ptt.systemChannel"

    /// The short tones at the start and the end of a transmission (and the busy tone). On by default.
    public static func soundsEnabled(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: soundsKey) as? Bool ?? true
    }

    public static func setSoundsEnabled(_ value: Bool, _ defaults: UserDefaults = .standard) {
        defaults.set(value, forKey: soundsKey)
    }

    /// The walkie-talkie on the lock screen and in the Dynamic Island (Apple's push-to-talk channel). On by default.
    public static func systemChannelEnabled(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: systemChannelKey) as? Bool ?? true
    }

    public static func setSystemChannelEnabled(_ value: Bool, _ defaults: UserDefaults = .standard) {
        defaults.set(value, forKey: systemChannelKey)
    }
}

// MARK: - Model

@MainActor
public final class PsstWalkieSettingsModel: ObservableObject {
    @Published public var roomName: String
    @Published public var soundsEnabled: Bool {
        didSet { PsstPTTPreferences.setSoundsEnabled(soundsEnabled, defaults) }
    }

    @Published public var systemChannelEnabled: Bool {
        didSet { PsstPTTPreferences.setSystemChannelEnabled(systemChannelEnabled, defaults) }
    }

    @Published public var usesNativeEngine: Bool {
        didSet { PsstPTTEngine.set(usesNativeEngine ? .native : .web, defaults) }
    }

    /// Whether the push-to-talk framework exists here (not on a Mac or in the simulator).
    @Published public var isSystemChannelAvailable: Bool
    /// The admin part (walkie-talkie on / off for the group), nil for members.
    @Published public var admin: PsstPTTSettingsModel?

    public var onDone: (() -> Void)?
    /// „Ďalšie nastavenia skupiny“ (admins of a group: name, members, permissions).
    public var onRoomDetails: (() -> Void)?

    private let defaults: UserDefaults

    public init(roomName: String, isSystemChannelAvailable: Bool, defaults: UserDefaults = .standard) {
        self.roomName = roomName
        self.defaults = defaults
        self.isSystemChannelAvailable = isSystemChannelAvailable
        soundsEnabled = PsstPTTPreferences.soundsEnabled(defaults)
        systemChannelEnabled = PsstPTTPreferences.systemChannelEnabled(defaults)
        usesNativeEngine = PsstPTTEngine.current(defaults) == .native
    }
}

// MARK: - View

public struct PsstWalkieSettingsView: View {
    @ObservedObject var model: PsstWalkieSettingsModel

    public init(model: PsstWalkieSettingsModel) {
        self.model = model
    }

    public var body: some View {
        Form {
            Section {
                Toggle(isOn: $model.soundsEnabled) {
                    Label(pttTr("walkie_settings_sounds"), systemImage: "speaker.wave.2")
                }
            } header: {
                Text(pttTr("walkie_settings_sound_section"))
            } footer: {
                Text(pttTr("walkie_settings_sounds_footer"))
            }

            Section {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(pttTr("walkie_settings_recording"))
                        Text(pttTr("walkie_settings_recording_on"))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: "waveform")
                }
            } header: {
                Text(pttTr("walkie_settings_chat_section"))
            } footer: {
                Text(pttTr("walkie_settings_recording_footer"))
            }

            Section {
                Toggle(isOn: $model.systemChannelEnabled) {
                    Label(pttTr("walkie_settings_lock_screen"), systemImage: "lock.iphone")
                }
                .disabled(!model.isSystemChannelAvailable)
            } header: {
                Text(pttTr("walkie_settings_locked_section"))
            } footer: {
                Text(pttTr(model.isSystemChannelAvailable ? "walkie_settings_lock_screen_footer" : "walkie_settings_lock_screen_unavailable"))
            }

            Section {
                Picker(selection: $model.usesNativeEngine) {
                    Text(pttTr("walkie_settings_engine_standard")).tag(false)
                    Text(pttTr("walkie_settings_engine_native")).tag(true)
                } label: {
                    Label(pttTr("walkie_settings_engine"), systemImage: "point.3.connected.trianglepath.dotted")
                }
            } header: {
                Text(pttTr("walkie_settings_connection_section"))
            } footer: {
                Text(pttTr("walkie_settings_engine_footer"))
            }

            if let admin = model.admin {
                PsstPTTSettingsSection(model: admin)
            }

            if let onRoomDetails = model.onRoomDetails {
                Section {
                    Button(pttTr("walkie_settings_room_details"), action: onRoomDetails)
                }
            }
        }
        .navigationTitle(pttTr("walkie_settings_link"))
        #if canImport(UIKit)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(pttTr("walkie_settings_done")) { model.onDone?() }
            }
        }
    }
}
