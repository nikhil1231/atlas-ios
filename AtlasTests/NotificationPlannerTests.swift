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
                      entries: [CalendarEntry]? = nil, people: [PlatformItem]? = nil, limit: Int = 60) -> NotificationPlan {
        NotificationPlanner.plan(items: items, calendarEntries: entries, people: people, prefs: prefs, now: now, limit: limit, calendar: cal)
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
        XCTAssertEqual(find(p, "atlas.todo.a")?.timeSensitive, false)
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

    func testWhenRemindersAlsoAlertsItOwnsTheExactAlert() {
        var prefs = NotificationPrefs(); prefs.mirrorAlarms = true
        let p = plan([todo("a", remind: "2026-12-04T10:00:00Z"), todo("b", due: "2026-12-05")], prefs: prefs)
        XCTAssertNil(find(p, "atlas.todo.a"))
        XCTAssertNotNil(find(p, "atlas.nag.a.1"))
        XCTAssertNotNil(find(p, "atlas.todo.b"))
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
        XCTAssertFalse(prefs.mirrorAlarms)
        let a = find(plan([todo("a", remind: "2026-12-04T10:00:00Z")]), "atlas.todo.a")!
        let b = find(plan([todo("a", remind: "2026-12-04T11:00:00Z")]), "atlas.todo.a")!
        XCTAssertNotEqual(a.signature, b.signature)
        XCTAssertEqual(a.signature, find(plan([todo("a", remind: "2026-12-04T10:00:00Z")]), "atlas.todo.a")!.signature)
    }
}
