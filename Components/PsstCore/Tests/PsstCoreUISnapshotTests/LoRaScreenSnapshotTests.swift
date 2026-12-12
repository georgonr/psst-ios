// PSST (LORA-UI): renders the LoRa screens (light and dark) to PNG files for review — no reference comparison.
// Run on the iOS simulator (see the PR / commit notes for the xcodebuild command); writes to $PSST_SNAPSHOT_DIR
// (TEST_RUNNER_PSST_SNAPSHOT_DIR from xcodebuild), otherwise NSTemporaryDirectory()/lora-ui.
#if os(iOS)
import PsstCoreKit
import PsstCoreUI
import SnapshotTesting
import SwiftUI
import UIKit
import XCTest

@MainActor
final class LoRaScreenSnapshotTests: XCTestCase {
    nonisolated override class func setUp() {
        super.setUp()
        // Slovak screens (also pass -testLanguage sk -testRegion SK to xcodebuild).
        UserDefaults.standard.set(["sk"], forKey: "AppleLanguages")
    }

    // MARK: States

    static let device = "SK Geo Blue"

    static var contacts: [PsstCoreConversationRowState] {
        [
            PsstCoreConversationRowState(id: "c1", title: "Marek Kováč", icon: .person, subtitle: "Marek Kováč: Som pri chate, signál nie je.",
                                         detail: "priamo · psst: Marek", time: "14:32", unread: 2, target: .room("!a")),
            PsstCoreConversationRowState(id: "c2", title: "Zuzana", icon: .person, subtitle: "Vy: Dorazím o 20 minút.",
                                         detail: "Skoky: 2", time: "12:05", target: .room("!b")),
            PsstCoreConversationRowState(id: "c3", title: "Horská služba Tatry", icon: .person, subtitle: "Horská služba Tatry: Počasie sa zhorší po 16:00.",
                                         detail: "neznáma trasa", time: "9. dec", unread: 1, target: .conversation(.contact(prefixHex: "a1b2c3d4e5f6"))),
            PsstCoreConversationRowState(id: "c4", title: "Peter", icon: .person, detail: "priamo · SNR 7,25 dB",
                                         time: "8. dec", target: .conversation(.contact(prefixHex: "0102030405ff")))
        ]
    }

    static var channels: [PsstCoreConversationRowState] {
        [
            PsstCoreConversationRowState(id: "k1", title: "Rodina", icon: .privateChannel, subtitle: "Mama: Večera o siedmej.",
                                         detail: "Rozhovor: Rodina", time: "15:10", unread: 3, badge: PsstCoreDisplay.badge(.private),
                                         target: .room("!r"), channelSlot: 1),
            PsstCoreConversationRowState(id: "k2", title: "Public", icon: .publicChannel, subtitle: "Ján: Test z Bratislavy",
                                         time: "13:47", badge: PsstCoreDisplay.badge(.public), isPublic: true,
                                         target: .conversation(.channel(secretHex: PsstCoreChannels.publicSecretHex)), channelSlot: 0),
            PsstCoreConversationRowState(id: "k3", title: "#tatry", icon: .hashtagChannel, subtitle: "Ivan: Na Rysoch fúka.",
                                         time: "10. dec", unread: 5, badge: PsstCoreDisplay.badge(.hashtag), isPublic: true,
                                         target: .conversation(.channel(secretHex: "00")), channelSlot: 2)
        ]
    }

    static var connectedChip: PsstCoreDeviceChipState { PsstCoreDeviceChipState(deviceName: device, phase: .connected) }

    // MARK: Screens

    func test01NoDevice() throws {
        let state = PsstCoreLoRaHomeState(chip: PsstCoreDeviceChipState(deviceName: nil, phase: .noDevice))
        try render("01-bez-zariadenia") { HomeScreen(state: state, tab: .contacts) }
    }

    func test02Pairing() throws {
        let state = PsstCoreDeviceScreenState(deviceName: Self.device, phase: .pairing, statusText: PsstCoreL10n.tr("connecting"))
        try render("02-parovanie") { Pushed(title: PsstCoreL10n.tr("lora_device")) { PsstCoreDeviceScreenContent(state: state) } }
    }

    func test03Connected() throws {
        let state = PsstCoreDeviceScreenState(deviceName: Self.device, phase: .connected, statusText: PsstCoreL10n.tr("connected"),
                                              battery: PsstCoreDisplay.battery(millivolts: 4020),
                                              signal: PsstCoreDisplay.signal(rssi: -87, snr: 6.5, decimalSeparator: ","),
                                              radio: PsstCorePreset.describe(frequencyKHz: 869_618, bandwidthHz: 62_500, spreadingFactor: 7,
                                                                             codingRate: 5, decimalSeparator: ","),
                                              firmware: "v1.19.0-psst (12 Dec 2026)")
        try render("03-pripojene") { Pushed(title: PsstCoreL10n.tr("lora_device")) { PsstCoreDeviceScreenContent(state: state) } }
    }

    func test04Contacts() throws {
        let state = PsstCoreLoRaHomeState(chip: Self.connectedChip, contacts: Self.contacts, channels: Self.channels, isReady: true)
        try render("04-kontakty") { HomeScreen(state: state, tab: .contacts) }
    }

    func test05Channels() throws {
        let state = PsstCoreLoRaHomeState(chip: Self.connectedChip, contacts: Self.contacts, channels: Self.channels, isReady: true)
        try render("05-kanaly") { HomeScreen(state: state, tab: .channels) }
    }

    func test06Add() throws {
        let state = PsstCoreAddState(isReady: true, hasPublicChannel: false, hasFreeSlot: true, ownPublicKeyHex: nil)
        try render("06-pridat") { Pushed(title: PsstCoreL10n.tr("add")) { PsstCoreAddContent(state: state) } }
    }

    // MARK: Rendering

    private func render<Content: View>(_ name: String, @ViewBuilder _ content: () -> Content) throws {
        let directory = Self.outputDirectory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for (style, suffix) in [(UIUserInterfaceStyle.light, "svetly"), (.dark, "tmavy")] {
            let controller = UIHostingController(rootView: content()
                .environment(\.locale, Locale(identifier: "sk_SK")))
            let config = ViewImageConfig(safeArea: UIEdgeInsets(top: 59, left: 0, bottom: 34, right: 0),
                                         size: CGSize(width: 393, height: 852),
                                         traits: UITraitCollection(displayScale: 3))
            let strategy = Snapshotting<UIViewController, UIImage>.image(on: config,
                                                                          traits: UITraitCollection(userInterfaceStyle: style))
            let image = try snapshot(controller, with: strategy)
            let data = try XCTUnwrap(image.pngData(), "\(name)-\(suffix): no PNG")
            XCTAssertGreaterThan(image.size.width, 0, "\(name)-\(suffix): empty image")
            XCTAssertGreaterThan(image.size.height, 0, "\(name)-\(suffix): empty image")
            XCTAssertGreaterThan(data.count, 1000, "\(name)-\(suffix): empty image")
            try data.write(to: directory.appendingPathComponent("\(name)-\(suffix).png"))
        }
    }

    private func snapshot(_ controller: UIViewController, with strategy: Snapshotting<UIViewController, UIImage>) throws -> UIImage {
        let done = expectation(description: "snapshot")
        var result: UIImage?
        strategy.snapshot(controller).run { image in
            result = image
            done.fulfill()
        }
        wait(for: [done], timeout: 30)
        return try XCTUnwrap(result, "rendering failed")
    }

    static var outputDirectory: URL {
        if let path = ProcessInfo.processInfo.environment["PSST_SNAPSHOT_DIR"], !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true).appendingPathComponent("lora-ui", isDirectory: true)
    }
}

/// The main screen as PsstCoreTabView shows it (title, „+“), with injected state.
private struct HomeScreen: View {
    let state: PsstCoreLoRaHomeState
    @State var tab: PsstCoreHomeTab

    var body: some View {
        NavigationStack {
            PsstCoreLoRaHomeContent(state: state, tab: $tab)
                .navigationTitle(PsstCoreL10n.tr("title"))
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        Button {} label: { Image(systemName: "plus") }
                    }
                }
        }
    }
}

/// A screen pushed on the LoRa stack (back button + title).
private struct Pushed<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        NavigationStack(path: Binding.constant(["screen"] as [String])) {
            Color.clear
                .navigationTitle(PsstCoreL10n.tr("title"))
                .navigationDestination(for: String.self) { _ in
                    content()
                        .navigationTitle(title)
                        .navigationBarTitleDisplayMode(.inline)
                }
        }
    }
}
#endif
