import Foundation
@testable import PsstTools
import Testing

let bratislava: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Europe/Bratislava")!
    return calendar
}()

func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 9, _ min: Int = 0, calendar: Calendar = bratislava) -> Date {
    calendar.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
}

func wallClock(_ date: Date, calendar: Calendar = bratislava) -> DateComponents {
    calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
}

@Suite struct ScheduleMathTests {
    @Test func dailyKeepsLocalTimeAcrossSpringForward() {
        let anchor = date(2026, 3, 27, 9) // DST starts Sunday 29 March 2026 in Europe
        let all = (0..<5).compactMap { ScheduleMath.occurrence($0, anchor: anchor, repeat: .daily, calendar: bratislava) }
        #expect(all.map { wallClock($0).hour } == [9, 9, 9, 9, 9])
        #expect(all.map { wallClock($0).day } == [27, 28, 29, 30, 31])
        // 28 → 29 March is only 23 hours
        #expect(all[2].timeIntervalSince(all[1]) == 23 * 3600)
    }

    @Test func dailyKeepsLocalTimeAcrossFallBack() {
        let anchor = date(2026, 10, 24, 21, 30)
        let next = ScheduleMath.occurrence(1, anchor: anchor, repeat: .daily, calendar: bratislava)!
        #expect(wallClock(next).hour == 21 && wallClock(next).minute == 30 && wallClock(next).day == 25)
        #expect(next.timeIntervalSince(anchor) == 25 * 3600)
    }

    @Test func weeklyAcrossDST() {
        let anchor = date(2026, 3, 22, 7, 15)
        let next = ScheduleMath.occurrence(1, anchor: anchor, repeat: .weekly, calendar: bratislava)!
        #expect(wallClock(next) == DateComponents(year: 2026, month: 3, day: 29, hour: 7, minute: 15))
    }

    @Test func monthlyClampsToMonthEndWithoutDrift() {
        let anchor = date(2027, 1, 31, 8)
        let days = (0..<5).compactMap { ScheduleMath.occurrence($0, anchor: anchor, repeat: .monthly, calendar: bratislava) }.map { wallClock($0) }
        #expect(days.map(\.month) == [1, 2, 3, 4, 5])
        #expect(days.map(\.day) == [31, 28, 31, 30, 31])
        #expect(days.allSatisfy { $0.hour == 8 })
    }

    @Test func monthlyLeapYear() {
        let anchor = date(2028, 1, 30, 12)
        #expect(wallClock(ScheduleMath.occurrence(1, anchor: anchor, repeat: .monthly, calendar: bratislava)!).day == 29)
        let leapDay = date(2028, 2, 29, 12)
        let yearLater = ScheduleMath.occurrence(12, anchor: leapDay, repeat: .monthly, calendar: bratislava)!
        #expect(wallClock(yearLater).month == 2 && wallClock(yearLater).day == 28)
    }

    @Test func oneOffHasOnlyTheAnchor() {
        let anchor = date(2026, 12, 24, 18)
        #expect(ScheduleMath.occurrence(0, anchor: anchor, repeat: .never, calendar: bratislava) == anchor)
        #expect(ScheduleMath.occurrence(1, anchor: anchor, repeat: .never, calendar: bratislava) == nil)
        #expect(ScheduleMath.next(after: anchor, anchor: anchor, repeat: .never, calendar: bratislava) == nil)
        #expect(ScheduleMath.next(after: anchor.addingTimeInterval(-1), anchor: anchor, repeat: .never, calendar: bratislava)?.index == 0)
    }

    @Test func nextAfterFindsTheFirstFutureOccurrence() {
        let anchor = date(2026, 1, 1, 9)
        let now = date(2026, 6, 15, 10)
        let next = ScheduleMath.next(after: now, anchor: anchor, repeat: .daily, calendar: bratislava)!
        #expect(wallClock(next.date) == DateComponents(year: 2026, month: 6, day: 16, hour: 9, minute: 0))
        #expect(ScheduleMath.occurrence(next.index, anchor: anchor, repeat: .daily, calendar: bratislava) == next.date)
        let monthly = ScheduleMath.next(after: date(2026, 3, 31, 9), anchor: date(2026, 1, 31, 9), repeat: .monthly, calendar: bratislava)!
        #expect(wallClock(monthly.date).month == 4 && wallClock(monthly.date).day == 30 && monthly.index == 3)
    }

    @Test func occurrencesRespectLimitAndHorizon() {
        let anchor = date(2026, 1, 5, 9)
        let list = ScheduleMath.occurrences(fromIndex: 2, limit: 10, notAfter: date(2026, 2, 10, 0), anchor: anchor, repeat: .weekly, calendar: bratislava)
        #expect(list.map(\.index) == [2, 3, 4, 5])
        #expect(ScheduleMath.occurrences(fromIndex: 0, limit: 3, notAfter: .distantFuture, anchor: anchor, repeat: .daily, calendar: bratislava).count == 3)
    }

    @Test func modeNeverUsesTheServerForEncryptedOrUnknownRooms() {
        #expect(ScheduleModeResolver.mode(encryption: .encrypted, serverSupportsDelayedEvents: true) == .device)
        #expect(ScheduleModeResolver.mode(encryption: .unknown, serverSupportsDelayedEvents: true) == .device)
        #expect(ScheduleModeResolver.mode(encryption: .notEncrypted, serverSupportsDelayedEvents: false) == .device)
        #expect(ScheduleModeResolver.mode(encryption: .notEncrypted, serverSupportsDelayedEvents: true) == .server)
    }

    @Test func defaultDateIsTheNextFullHourAtLeastTenMinutesAhead() {
        let now = date(2026, 5, 5, 9, 55)
        let proposed = ScheduleMessageSheet.defaultDate(now: now, calendar: bratislava)
        #expect(wallClock(proposed).hour == 11 && wallClock(proposed).minute == 0)
    }
}

@Suite struct ScheduledMessageStoreTests {
    func tempURL() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("psst-tools-tests-\(UUID().uuidString)/scheduled.json")
    }

    @Test func roundTripAndDue() throws {
        let url = tempURL()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let store = ScheduledMessageStore(url: url)
        let past = ScheduledMessage(accountID: "@a:psst.pro", roomID: "!r:psst.pro", roomName: "R", body: "ahoj",
                                    anchor: Date(timeIntervalSinceNow: -60), repeatRule: .never, mode: .device)
        let future = ScheduledMessage(accountID: "@a:psst.pro", roomID: "!r:psst.pro", roomName: "R", body: "neskôr",
                                      anchor: Date(timeIntervalSince1970: 1_900_000_000), repeatRule: .daily, mode: .device, createdAt: Date(timeIntervalSince1970: 1_800_000_000))
        var server = ScheduledMessage(accountID: "@b:psst.pro", roomID: "!s:psst.pro", roomName: "S", body: "server",
                                      anchor: Date(timeIntervalSinceNow: -60), repeatRule: .never, mode: .server)
        server.serverDelays = [ServerDelay(delayID: "d1", index: 0, date: Date(timeIntervalSinceNow: -60))]
        #expect(store.upsert(past) && store.upsert(future) && store.upsert(server))

        let reopened = ScheduledMessageStore(url: url)
        #expect(reopened.all().count == 3)
        #expect(reopened.all(accountID: "@a:psst.pro").count == 2)
        #expect(reopened.message(id: future.id) == future)
        #expect(reopened.due(at: Date(), calendar: .current).map(\.id) == [past.id]) // server mode is never "due" locally
        reopened.remove(id: past.id)
        #expect(ScheduledMessageStore(url: url).all().count == 2)
        #expect(reopened.messages(roomID: "!r:psst.pro", accountID: "@a:psst.pro").map(\.body) == ["neskôr"])
    }

    @Test func unreadableFileIsNeverOverwritten() throws {
        let url = tempURL()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: url)
        let store = ScheduledMessageStore(url: url)
        #expect(store.isUnavailable)
        let message = ScheduledMessage(accountID: "@a:psst.pro", roomID: "!r", roomName: "R", body: "x", anchor: Date(), repeatRule: .never, mode: .device)
        #expect(!store.upsert(message))
        #expect(try Data(contentsOf: url) == Data("not json".utf8))
    }

    @Test func fileIsExcludedFromBackups() throws {
        let url = tempURL()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let store = ScheduledMessageStore(url: url)
        store.upsert(ScheduledMessage(accountID: "@a", roomID: "!r", roomName: "R", body: "x", anchor: Date(), repeatRule: .never, mode: .device))
        #expect(try url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
    }
}
