import XCTest
@testable import Atlas

/// The planner is pure: Atlas's items in, the local notifications to schedule out. Times are in UTC, "now" is Thu 3 Dec 2026 12:00.
final class NotificationPlannerTests: XCTestCase {
    private let cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()
    private let now = ISO8601DateFormatter().date(from: "2026-12-03T12:00:00Z")!

    private func date(_ iso: String) -> Date { ISO8601DateFormatter().date(from: iso)! }
    private func todo(_ id: String, remind: String? = nil, due: String? = nil, status: String = "active", must: Bool? = nil) -> PlatformItem {
        PlatformItem(id: id, title: "Task \(id)", type: "todo", status: status, dueDate: due, remindAt: remind, must: must)
    }
    private func plan(_ items: [PlatformItem]?, prefs: NotificationPrefs = NotificationPrefs(),
                      entries: [CalendarEntry]? = nil, people: [PlatformItem]? = nil, limit: Int = 60,
                      reminderAlerts: Set<String> = []) -> NotificationPlan {
        NotificationPlanner.plan(items: items, calendarEntries: entries, people: people, prefs: prefs, now: now, limit: limit,
                                 reminderAlerts: reminderAlerts, calendar: cal)
    }
    private func ids(_ plan: NotificationPlan) -> [String] { plan.notifications.map(\.id) }
    private func find(_ plan: NotificationPlan, _ id: String) -> PlannedNotification? { plan.notifications.first { $0.id == id } }

    func testReminderTimeAlertsThenNagsEachFollowingMorning() {
        let p = plan([todo("a", remind: "2026-12-03T15:30:00Z")])
        XCTAssertEqual(find(p, "atlas.todo.a")?.fire, date("2026-12-03T15:30:00Z"))
        XCTAssertEqual(find(p, "atlas.todo.a")?.timeSensitive, true)
        XCTAssertEqual(find(p, "atlas.nag.a.1")?.fire, date("2026-12-04T09:00:00Z"))
        XCTAssertEqual(find(p, "atlas.nag.a.3")?.fire, date("2026-12-06T09:00:00Z"))
        XCTAssertNil(find(p, "atlas.nag.a"))
    }

    func testDateOnlyDeadlineUsesTheDefaultTime() {
        var prefs = NotificationPrefs(); prefs.defaultReminderMinutes = 8 * 60 + 30
        let p = plan([todo("a", due: "2026-12-05")], prefs: prefs)
        XCTAssertEqual(find(p, "atlas.todo.a")?.fire, date("2026-12-05T08:30:00Z"))
        XCTAssertEqual(find(p, "atlas.todo.a")?.body, "Due today")
        XCTAssertEqual(find(p, "atlas.todo.a")?.timeSensitive, true)  // Time Sensitive is on by default
        prefs.urgent = false
        XCTAssertEqual(find(plan([todo("a", due: "2026-12-05")], prefs: prefs), "atlas.todo.a")?.timeSensitive, false)
        XCTAssertEqual(find(plan([todo("a", due: "2026-12-05", must: true)], prefs: prefs), "atlas.todo.a")?.timeSensitive, true)
    }

    func testOverdueOnAnEarlierDayRepeatsDailyAtTheNagTime() {
        let p = plan([todo("a", due: "2026-12-01")])
        XCTAssertNil(find(p, "atlas.todo.a"))
        let nag = find(p, "atlas.nag.a")
        XCTAssertEqual(nag?.daily, true)
        XCTAssertEqual(nag?.fire, date("2026-12-04T09:00:00Z"))  // today's 9:00 has passed
        var later = NotificationPrefs(); later.nagMinutes = 18 * 60
        XCTAssertEqual(find(plan([todo("a", due: "2026-12-01")], prefs: later), "atlas.nag.a")?.fire, date("2026-12-03T18:00:00Z"))
    }

    func testDueEarlierTodayStartsNaggingTomorrowNotAgainToday() {
        var prefs = NotificationPrefs(); prefs.nagMinutes = 18 * 60
        let p = plan([todo("a", remind: "2026-12-03T08:00:00Z")], prefs: prefs)
        XCTAssertNil(find(p, "atlas.nag.a"))
        XCTAssertEqual(find(p, "atlas.nag.a.1")?.fire, date("2026-12-04T18:00:00Z"))
        XCTAssertNil(find(p, "atlas.todo.a"))
    }

    func testDoneDroppedAndNonTodosAreLeftOut() {
        let items = [todo("done", remind: "2026-12-04T10:00:00Z", status: "done"),
                     PlatformItem(id: "g", title: "Goal", type: "goal", remindAt: "2026-12-04T10:00:00Z"),
                     todo("nodate")]
        XCTAssertEqual(plan(items).notifications, [])
    }

    func testSnoozedToDoAlertsWhenTheSnoozeEnds() {
        var item = todo("a", due: "2026-12-01")
        item.snoozedUntil = "2026-12-04T10:00:00Z"
        let p = plan([item])
        XCTAssertEqual(find(p, "atlas.todo.a")?.fire, date("2026-12-04T10:00:00Z"))
        XCTAssertNil(find(p, "atlas.nag.a"))
        XCTAssertEqual(find(p, "atlas.nag.a.1")?.fire, date("2026-12-05T09:00:00Z"))
        item.snoozedUntil = "2026-12-06"  // a bare date means that morning
        XCTAssertEqual(find(plan([item]), "atlas.todo.a")?.fire, date("2026-12-06T09:00:00Z"))
        item.snoozedUntil = "2026-12-03T11:00:00Z"  // already over
        XCTAssertNotNil(find(plan([item]), "atlas.nag.a"))
    }

    func testDailyNudgeCanBeSwitchedOff() {
        var prefs = NotificationPrefs(); prefs.nagEnabled = false
        XCTAssertEqual(ids(plan([todo("a", remind: "2026-12-03T15:30:00Z"), todo("b", due: "2026-12-01")], prefs: prefs)), ["atlas.todo.a"])
    }

    func testTheSoonestWinTheRoomUnderTheLimit() {
        var prefs = NotificationPrefs(); prefs.nagEnabled = false
        let items = (0..<100).map { todo("t\($0)", remind: "2026-12-04T\(String(format: "%02d", $0 % 24)):\(String(format: "%02d", $0 / 24 * 10)):00Z") }
        let all = plan(items, prefs: prefs)
        XCTAssertEqual(all.notifications.count, NotificationPlanner.limit)
        XCTAssertEqual(all.notifications.map(\.fire), all.notifications.map(\.fire).sorted())
        let few = plan(items, prefs: prefs, limit: 5)
        XCTAssertEqual(few.notifications.count, 5)
        XCTAssertEqual(few.notifications.first?.fire, date("2026-12-04T00:00:00Z"))
        XCTAssertLessThanOrEqual(few.notifications.last!.fire, all.notifications[5].fire)
    }

    func testQuietHoursHoldAlertsUntilTheyEnd() {
        var prefs = NotificationPrefs(); prefs.quietEnabled = true  // 22:00 to 07:00
        prefs.nagEnabled = false
        XCTAssertEqual(find(plan([todo("a", remind: "2026-12-04T02:00:00Z")], prefs: prefs), "atlas.todo.a")?.fire, date("2026-12-04T07:00:00Z"))
        XCTAssertEqual(find(plan([todo("a", remind: "2026-12-03T23:00:00Z")], prefs: prefs), "atlas.todo.a")?.fire, date("2026-12-04T07:00:00Z"))
        XCTAssertEqual(find(plan([todo("a", remind: "2026-12-03T21:59:00Z")], prefs: prefs), "atlas.todo.a")?.fire, date("2026-12-03T21:59:00Z"))
        prefs.nagEnabled = true; prefs.nagMinutes = 23 * 60
        XCTAssertEqual(find(plan([todo("a", due: "2026-12-01")], prefs: prefs), "atlas.nag.a")?.fire, date("2026-12-04T07:00:00Z"))
    }

    func testKindsAndTheMasterSwitch() {
        var prefs = NotificationPrefs(); prefs.todos = false
        let off = plan([todo("a", remind: "2026-12-04T10:00:00Z")], prefs: prefs)
        XCTAssertEqual(off.notifications, [])
        XCTAssertTrue(off.manages.contains(.todo) && off.manages.contains(.nag))  // so existing ones are removed
        var master = NotificationPrefs(); master.enabled = false
        let none = plan([todo("a", remind: "2026-12-04T10:00:00Z")], prefs: master)
        XCTAssertEqual(none.notifications, [])
        XCTAssertEqual(none.manages, [.todo, .nag, .event, .people])
        // Data that didn't load leaves its notifications alone.
        XCTAssertEqual(plan(nil).manages, [])
    }

    func testRemindersGoesFirstForTheToDosItAlertsFor() {
        let items = [todo("a", remind: "2026-12-04T10:00:00Z"), todo("b", remind: "2026-12-04T11:00:00Z")]
        // a's reminder has an alarm: Reminders alerts, the app only nags. b's has none: the app alerts.
        let p = plan(items, reminderAlerts: ["a"])
        XCTAssertNil(find(p, "atlas.todo.a"))
        XCTAssertNotNil(find(p, "atlas.nag.a.1"))
        XCTAssertNotNil(find(p, "atlas.todo.b"))
        var both = NotificationPrefs(); both.remindersFirst = false
        XCTAssertNotNil(find(plan(items, prefs: both, reminderAlerts: ["a"]), "atlas.todo.a"))
    }

    func testEventsAreTimeSensitiveUnlessInQuietHours() {
        let entries = [CalendarEntry(id: "e1", summary: "Coffee", start: .init(date: nil, dateTime: "2026-12-03T14:00:00Z")),
                       CalendarEntry(id: "e4", summary: "Flight", start: .init(date: nil, dateTime: "2026-12-04T06:30:00Z"))]
        var prefs = NotificationPrefs(); prefs.quietEnabled = true
        let p = plan([], prefs: prefs, entries: entries)
        XCTAssertEqual(find(p, "atlas.event.e1")?.timeSensitive, true)
        XCTAssertEqual(find(p, "atlas.event.e4")?.timeSensitive, false)
    }

    func testTodayBoardListsWhatsDueFirstThenTheRestOfToday() {
        var snoozedLater = todo("s", remind: "2026-12-03T08:00:00Z"); snoozedLater.snoozedUntil = "2026-12-03T17:00:00Z"
        var snoozedTomorrow = todo("t", remind: "2026-12-03T08:00:00Z"); snoozedTomorrow.snoozedUntil = "2026-12-04"
        let items = [todo("later", remind: "2026-12-03T15:00:00Z"),
                     todo("old", due: "2026-12-01"),
                     todo("must", remind: "2026-12-03T11:00:00Z", must: true),
                     todo("morning", due: "2026-12-03"),
                     todo("tomorrow", remind: "2026-12-04T09:00:00Z"),
                     todo("done", remind: "2026-12-03T10:00:00Z", status: "done"),
                     PlatformItem(id: "note", title: "Note", type: "note", status: "active", dueDate: "2026-12-03"),
                     snoozedLater, snoozedTomorrow]
        let board = NotificationPlanner.todayBoard(items: items, prefs: NotificationPrefs(), now: now, calendar: cal)
        XCTAssertEqual(board.map(\.id), ["must", "old", "morning", "later", "s"])
        XCTAssertEqual(board.map(\.due), [true, true, true, false, false])
        XCTAssertEqual(board.first { $0.id == "s" }?.at, date("2026-12-03T17:00:00Z"))
    }

    @MainActor
    func testTodayActivityPagesWrapRoundTheList() {
        let entries = (0..<6).map { TodayEntry(id: "\($0)", title: "T\($0)", at: now, due: true, must: false) }
        XCTAssertEqual(TodayActivity.page(entries, start: 0).map(\.id), ["0", "1", "2", "3"])
        XCTAssertEqual(TodayActivity.nextStart(0, count: 6), 4)
        XCTAssertEqual(TodayActivity.page(entries, start: 4).map(\.id), ["4", "5", "0", "1"])
        XCTAssertEqual(TodayActivity.nextStart(4, count: 6), 2)
        XCTAssertEqual(TodayActivity.page(Array(entries.prefix(3)), start: 0).map(\.id), ["0", "1", "2"])
        XCTAssertEqual(TodayActivity.nextStart(0, count: 3), 0)
        XCTAssertEqual(TodayActivity.page([], start: 2), [])
    }

    @MainActor
    func testRemindersThatAlertAreMatchedToAtlasItemsByTheirLink() {
        XCTAssertEqual(ReminderSync.itemID(fromLink: "https://atlas.nikhil.ing/i/abc123"), "abc123")
        XCTAssertNil(ReminderSync.itemID(fromLink: "https://example.com/other"))
        XCTAssertNil(ReminderSync.itemID(fromLink: nil))
        let alerting = ReminderSync.alerting([("https://atlas.nikhil.ing/i/bins", true), ("https://atlas.nikhil.ing/i/quiet", false),
                                              (nil, true)])
        XCTAssertEqual(alerting, ["bins"])
    }

    func testEventsAlertBeforeTheyStartAndSkipAllDayAndPast() {
        let entries = [CalendarEntry(id: "e1", summary: "Coffee", start: .init(date: nil, dateTime: "2026-12-03T14:00:00Z")),
                       CalendarEntry(id: "e2", summary: "Holiday", start: .init(date: "2026-12-05", dateTime: nil)),
                       CalendarEntry(id: "e3", summary: "Earlier", start: .init(date: nil, dateTime: "2026-12-03T09:00:00Z")),
                       CalendarEntry(id: "e4", summary: "Flight", start: .init(date: nil, dateTime: "2026-12-04T06:30:00Z"))]
        var prefs = NotificationPrefs(); prefs.quietEnabled = true
        let p = plan([], prefs: prefs, entries: entries)
        XCTAssertEqual(ids(p), ["atlas.event.e1", "atlas.event.e4"])
        XCTAssertEqual(find(p, "atlas.event.e1")?.fire, date("2026-12-03T13:45:00Z"))
        XCTAssertEqual(find(p, "atlas.event.e1")?.silent, false)
        XCTAssertEqual(find(p, "atlas.event.e4")?.silent, true)  // inside quiet hours: arrives, silently
        prefs.eventLeadMinutes = 0
        XCTAssertEqual(find(plan([], prefs: prefs, entries: entries), "atlas.event.e1")?.fire, date("2026-12-03T14:00:00Z"))
    }

    func testPeopleCatchUpsAreOneDigestAtTheNagTime() {
        var a = PlatformItem(id: "p1", title: "Sam", type: "person"); a.overdueDays = 5
        var b = PlatformItem(id: "p2", title: "Alex", type: "person"); b.overdueDays = 9
        var c = PlatformItem(id: "p3", title: "Fine", type: "person"); c.overdueDays = -2
        let p = plan([], people: [a, b, c])
        XCTAssertEqual(ids(p), ["atlas.people"])
        XCTAssertEqual(find(p, "atlas.people")?.body, "Alex, Sam")
        XCTAssertEqual(find(p, "atlas.people")?.fire, date("2026-12-04T09:00:00Z"))
        XCTAssertEqual(plan([], people: [c]).notifications, [])
    }

    func testSnoozePresets() {
        XCTAssertEqual(SnoozePreset.oneHour.date(from: now, defaultMinutes: 540, calendar: cal), date("2026-12-03T13:00:00Z"))
        XCTAssertEqual(SnoozePreset.tonight.date(from: now, defaultMinutes: 540, calendar: cal), date("2026-12-03T20:00:00Z"))
        let late = date("2026-12-03T19:50:00Z")
        XCTAssertEqual(SnoozePreset.tonight.date(from: late, defaultMinutes: 540, calendar: cal), date("2026-12-03T20:50:00Z"))
        XCTAssertEqual(SnoozePreset.tomorrow.date(from: now, defaultMinutes: 540, calendar: cal), date("2026-12-04T09:00:00Z"))
        XCTAssertEqual(SnoozePreset.nextWeek.date(from: now, defaultMinutes: 600, calendar: cal), date("2026-12-10T10:00:00Z"))
    }

    func testPrefsSurviveOlderSavedJSONAndSignaturesTrackChanges() throws {
        let prefs = try JSONDecoder().decode(NotificationPrefs.self, from: Data(#"{"nagMinutes": 600}"#.utf8))
        XCTAssertEqual(prefs.nagMinutes, 600)
        XCTAssertEqual(prefs.snoozePresets, [.oneHour, .tonight, .tomorrow])
        XCTAssertTrue(prefs.remindersFirst && prefs.urgent && prefs.liveActivity)
        // The old setting's "off" stripped alarms from Reminders; it doesn't carry over.
        let old = try JSONDecoder().decode(NotificationPrefs.self, from: Data(#"{"mirrorAlarms": false}"#.utf8))
        XCTAssertTrue(old.remindersFirst)
        let a = find(plan([todo("a", remind: "2026-12-04T10:00:00Z")]), "atlas.todo.a")!
        let b = find(plan([todo("a", remind: "2026-12-04T11:00:00Z")]), "atlas.todo.a")!
        XCTAssertNotEqual(a.signature, b.signature)
        XCTAssertEqual(a.signature, find(plan([todo("a", remind: "2026-12-04T10:00:00Z")]), "atlas.todo.a")!.signature)
    }
}
