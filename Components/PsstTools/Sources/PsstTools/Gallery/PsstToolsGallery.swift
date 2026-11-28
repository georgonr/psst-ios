// PSST (L2-D): simulator gallery — every new screen with mock data, no network.
import SwiftUI

public enum PsstToolsGallery {
    @MainActor
    public static var screens: [(id: String, title: String, view: AnyView)] {
        [
            ("tools-schedule-device", "Schedule sheet (encrypted chat, on this phone)",
             AnyView(ScheduleMessageSheet(roomName: "Mama", mode: .device, initialBody: "Všetko najlepšie k meninám! 🎉",
                                          initialDate: MockData.date(daysAhead: 1, hour: 8), initialRepeat: .never,
                                          onSave: { _, _, _ in nil }, onCancel: {}))),
            ("tools-schedule-server", "Schedule sheet (unencrypted chat, psst server)",
             AnyView(ScheduleMessageSheet(roomName: "Oznamy bytovky", mode: .server, initialBody: "Pripomienka: odvoz odpadu zajtra ráno.",
                                          initialDate: MockData.date(daysAhead: 6, hour: 19), initialRepeat: .weekly,
                                          onSave: { _, _, _ in nil }, onCancel: {}))),
            ("tools-scheduled-list", "Scheduled messages", AnyView(ScheduledMessagesList(engine: MockData.engine(), onClose: {}))),
            ("tools-gif-picker", "GIF picker (mock)", AnyView(GifPickerView(model: MockData.gifModel(), onSend: { _, _ in }, onCancel: {}))),
            ("tools-search", "Search", AnyView(PsstSearchView(model: PsstSearchModel(index: MockData.searchIndex(), query: "cakam"),
                                                              onOpen: { _, _ in }, onClose: {}))),
            ("tools-search-filters", "Search with filters (photos in one chat)",
             AnyView(PsstSearchView(model: MockData.filteredSearchModel(), onOpen: { _, _ in }, onClose: {})))
        ]
    }
}

enum MockData {
    static func date(daysAhead: Int, hour: Int) -> Date {
        let calendar = Calendar.current
        let day = calendar.date(byAdding: .day, value: daysAhead, to: calendar.startOfDay(for: Date())) ?? Date()
        return calendar.date(bySettingHour: hour, minute: 0, second: 0, of: day) ?? day
    }

    @MainActor
    static func engine() -> ScheduledMessagesEngine {
        let store = ScheduledMessageStore(url: nil)
        let account = "@ja:psst.pro"
        var birthday = ScheduledMessage(accountID: account, roomID: "!mama:psst.pro", roomName: "Mama",
                                        body: "Všetko najlepšie k meninám! 🎉", anchor: date(daysAhead: 1, hour: 8),
                                        repeatRule: .never, mode: .device)
        birthday.createdAt = Date()
        let pills = ScheduledMessage(accountID: account, roomID: "!babka:psst.pro", roomName: "Babka",
                                     body: "Nezabudni na lieky 💊", anchor: date(daysAhead: 0, hour: 20),
                                     repeatRule: .daily, mode: .device)
        var bins = ScheduledMessage(accountID: account, roomID: "!bytovka:psst.pro", roomName: "Oznamy bytovky",
                                    body: "Pripomienka: odvoz odpadu zajtra ráno.", anchor: date(daysAhead: 2, hour: 19),
                                    repeatRule: .weekly, mode: .server)
        bins.serverDelays = (0..<10).map { ServerDelay(delayID: "syd_\($0)", index: $0, date: date(daysAhead: 2 + 7 * $0, hour: 19)) }
        bins.nextServerIndex = 10
        var rent = ScheduledMessage(accountID: account, roomID: "!byt:psst.pro", roomName: "Prenájom",
                                    body: "Nájom za tento mesiac je odoslaný.", anchor: date(daysAhead: 3, hour: 9),
                                    repeatRule: .monthly, mode: .device)
        rent.problem = .sendFailed
        for message in [birthday, pills, bins, rent] { store.upsert(message) }
        return ScheduledMessagesEngine(accountID: account, store: store, delayedEvents: nil, sendNow: { _, _ in true })
    }

    struct GifProvider: GifProviding {
        func search(_ query: String) async throws -> [GifItem] {
            let names = ["Mačka tancuje", "Ohňostroj", "Vlna", "Dúha", "Kolotoč", "Hviezdy", "Dážď", "Slnko", "Bubliny"]
            return names.enumerated().map { index, name in
                let url = URL(string: CommonsGifAPI.mediaPrefix() + "mock/\(index).gif")!
                return GifItem(id: index, title: "File:\(name).gif", mediaURL: url, thumbnailURL: url, width: 220, height: 220,
                               size: 120_000, artist: index.isMultiple(of: 2) ? "Jana Nováková" : nil,
                               license: index.isMultiple(of: 3) ? "Public domain" : "CC BY-SA 4.0")
            }
        }

        func data(for url: URL) async throws -> Data {
            let seed = Double(Int(url.deletingPathExtension().lastPathComponent) ?? 0)
            let colors = (0..<6).map { step in
                CGColor(red: 0.2 + 0.1 * ((seed + Double(step)).truncatingRemainder(dividingBy: 7)),
                        green: 0.3 + 0.08 * seed.truncatingRemainder(dividingBy: 8), blue: 0.8 - 0.05 * Double(step), alpha: 1)
            }
            return GifAnimation.makeGIF(width: 120, height: 120, colors: colors) ?? Data()
        }
    }

    @MainActor
    static func gifModel() -> GifPickerModel {
        let model = GifPickerModel(provider: GifProvider(), initialQuery: "mačka")
        return model
    }

    static func messages() -> [IndexedMessage] {
        let now = Date()
        func message(_ id: Int, _ room: (String, String), _ sender: (String, String), _ minutesAgo: Double,
                     _ kind: IndexedMessageKind, _ body: String) -> IndexedMessage {
            IndexedMessage(eventID: "$e\(id)", roomID: room.0, roomName: room.1, senderID: sender.0, senderName: sender.1,
                           timestamp: now.addingTimeInterval(-minutesAgo * 60), kind: kind, body: body)
        }
        let rodina = ("!rodina:psst.pro", "Rodina"), praca = ("!praca:psst.pro", "Práca"), lubo = ("!lubo:psst.pro", "Ľuboš")
        let mama = ("@mama:psst.pro", "Mama"), lubos = ("@lubos:psst.pro", "Ľuboš Kováč"), ja = ("@ja:psst.pro", "Ja"), sefka = ("@zuzana:psst.pro", "Zuzana")
        return [
            message(1, rodina, mama, 12, .text, "Čakám ťa pred domom o piatej, nezabudni kľúče."),
            message(2, lubo, lubos, 40, .text, "Čakám na teba v kaviarni Ďatelinka, máš ešte čas?"),
            message(3, praca, sefka, 90, .text, "Prezentácia je tu: https://docs.psst.pro/prezentacia — pozrite si ju do piatku."),
            message(4, rodina, ja, 200, .image, "výlet-tatry.jpg"),
            message(5, rodina, mama, 260, .image, "Ďalšia fotka z chaty"),
            message(6, praca, sefka, 1_000, .file, "rozpočet-2027.xlsx"),
            message(7, lubo, ja, 1_440, .text, "Už nečakám, idem domov."),
            message(8, praca, ja, 3_000, .text, "Odkaz na stretnutie: www.psst.pro/stretnutie"),
            message(9, rodina, lubos, 5_000, .video, "Ohňostroj nad Dunajom")
        ]
    }

    static func searchIndex() -> MessageSearchIndex? {
        let index = try? MessageSearchIndex(url: nil)
        index?.upsert(messages())
        return index
    }

    @MainActor
    static func filteredSearchModel() -> PsstSearchModel {
        let model = PsstSearchModel(index: searchIndex(), roomID: "!rodina:psst.pro")
        model.setCategory(.photos)
        return model
    }
}
