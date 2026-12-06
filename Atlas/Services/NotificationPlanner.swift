import Foundation

/// Where "Snooze" buttons on a notification move a to-do to.
enum SnoozePreset: String, Codable, CaseIterable, Identifiable {
    case oneHour, threeHours, tonight, tomorrow, nextWeek
    var id: String { rawValue }
    var title: String {
        switch self {
        case .oneHour: return "1 hour"
        case .threeHours: return "3 hours"
        case .tonight: return "Tonight"
        case .tomorrow: return "Tomorrow"
        case .nextWeek: return "Next week"
        }
    }
    static let tonightMinutes = 20 * 60

    func date(from now: Date, defaultMinutes: Int, calendar: Calendar = .current) -> Date {
        switch self {
        case .oneHour: return now.addingTimeInterval(3600)
        case .threeHours: return now.addingTimeInterval(3 * 3600)
        case .tonight:
            let evening = NotificationPlanner.at(Self.tonightMinutes, on: now, calendar)
            return evening > now.addingTimeInterval(15 * 60) ? evening : now.addingTimeInterval(3600)
        case .tomorrow:
            return NotificationPlanner.at(defaultMinutes, on: calendar.date(byAdding: .day, value: 1, to: now) ?? now, calendar)
        case .nextWeek:
            return NotificationPlanner.at(defaultMinutes, on: calendar.date(byAdding: .day, value: 7, to: now) ?? now, calendar)
        }
    }
}

/// What the app may notify about, and when. Stored on the phone, as JSON in UserDefaults.
struct NotificationPrefs: Codable, Equatable {
    var enabled = true
    var todos = true
    var events = true
    var people = true
    var nagEnabled = true
    var nagMinutes = 9 * 60
    var defaultReminderMinutes = 9 * 60
    var quietEnabled = false
    var quietStartMinutes = 22 * 60
    var quietEndMinutes = 7 * 60
    var eventLeadMinutes = 15
    var snoozePresets: [SnoozePreset] = [.oneHour, .tonight, .tomorrow]
    /// Apple Reminders alerts first: a to-do whose reminder in the synced list has an alarm alerts from Reminders only,
    /// and the app keeps its nags and the alerts Reminders won't make. Off: the app alerts for every to-do, and the
    /// reminders it adds have no alarm. Either way, alarms already on the list are left alone.
    var remindersFirst = true
    /// Time Sensitive: to-do, nag and event alerts break through Focus and stay up top on the Lock Screen for an hour.
    var urgent = true
    /// A Live Activity on the Lock Screen and in the Dynamic Island listing the to-dos due now and later today.
    var liveActivity = true

    init() {}
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = NotificationPrefs()
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? d.enabled
        todos = try c.decodeIfPresent(Bool.self, forKey: .todos) ?? d.todos
        events = try c.decodeIfPresent(Bool.self, forKey: .events) ?? d.events
        people = try c.decodeIfPresent(Bool.self, forKey: .people) ?? d.people
        nagEnabled = try c.decodeIfPresent(Bool.self, forKey: .nagEnabled) ?? d.nagEnabled
        nagMinutes = try c.decodeIfPresent(Int.self, forKey: .nagMinutes) ?? d.nagMinutes
        defaultReminderMinutes = try c.decodeIfPresent(Int.self, forKey: .defaultReminderMinutes) ?? d.defaultReminderMinutes
        quietEnabled = try c.decodeIfPresent(Bool.self, forKey: .quietEnabled) ?? d.quietEnabled
        quietStartMinutes = try c.decodeIfPresent(Int.self, forKey: .quietStartMinutes) ?? d.quietStartMinutes
        quietEndMinutes = try c.decodeIfPresent(Int.self, forKey: .quietEndMinutes) ?? d.quietEndMinutes
        eventLeadMinutes = try c.decodeIfPresent(Int.self, forKey: .eventLeadMinutes) ?? d.eventLeadMinutes
        snoozePresets = try c.decodeIfPresent([SnoozePreset].self, forKey: .snoozePresets) ?? d.snoozePresets
        // The old mirrorAlarms setting is left behind on purpose: its "off" removed alarms from the Reminders list.
        remindersFirst = try c.decodeIfPresent(Bool.self, forKey: .remindersFirst) ?? d.remindersFirst
        urgent = try c.decodeIfPresent(Bool.self, forKey: .urgent) ?? d.urgent
        liveActivity = try c.decodeIfPresent(Bool.self, forKey: .liveActivity) ?? d.liveActivity
    }
}

struct PlannedNotification: Equatable {
    enum Kind: String { case todo, nag, event, people }
    var id: String
    var kind: Kind
    var title: String
    var body: String
    /// The first (or only) time it fires. A daily one repeats at this time of day.
    var fire: Date
    var daily = false
    var itemID: String?
    var timeSensitive = false
    var silent = false

    var signature: String {
        "\(id)|\(title)|\(body)|\(Int(fire.timeIntervalSince1970))|\(daily)|\(timeSensitive)|\(silent)"
    }
}

struct NotificationPlan: Equatable {
    var notifications: [PlannedNotification]
    /// The kinds this plan is the truth for: pending notifications of the others are left alone (their data wasn't loaded).
    var manages: Set<PlannedNotification.Kind>
}

/// Turns Atlas's items into the local notifications to schedule. Pure, so it can be tested without iOS.
enum NotificationPlanner {
    /// iOS keeps at most 64 pending local notifications; leave a little room.
    static let limit = 60
    /// How many days ahead a not-yet-due to-do gets "still not done" nags (once it's overdue, one repeating nag replaces them).
    static let futureNagDays = 3

    /// `reminderAlerts`: the to-dos whose Apple Reminders copy has an alarm of its own (by Atlas item ID).
    static func plan(items: [PlatformItem]?, calendarEntries: [CalendarEntry]?, people: [PlatformItem]?,
                     prefs: NotificationPrefs, now: Date, limit: Int = NotificationPlanner.limit,
                     reminderAlerts: Set<String> = [], calendar: Calendar = .current) -> NotificationPlan {
        var out: [PlannedNotification] = []
        var manages: Set<PlannedNotification.Kind> = []
        let off = !prefs.enabled
        if items != nil || off || !prefs.todos { manages.formUnion([.todo, .nag]) }
        if calendarEntries != nil || off || !prefs.events { manages.insert(.event) }
        if people != nil || off || !prefs.people { manages.insert(.people) }
        guard prefs.enabled else { return NotificationPlan(notifications: [], manages: manages) }

        if prefs.todos, let items {
            for item in items where item.type == "todo" && item.isActive {
                out += todo(item, prefs: prefs, now: now, reminderAlerts: reminderAlerts, calendar: calendar)
            }
        }
        if prefs.events, let calendarEntries {
            out += events(calendarEntries, prefs: prefs, now: now, calendar: calendar)
        }
        if prefs.people, let people, let digest = peopleDigest(people, prefs: prefs, now: now, calendar: calendar) {
            out.append(digest)
        }
        var seen = Set<String>()
        out = out.filter { seen.insert($0.id).inserted }
        out.sort { ($0.fire, $0.id) < ($1.fire, $1.id) }  // the soonest win the room
        return NotificationPlan(notifications: Array(out.prefix(max(0, limit))), manages: manages)
    }

    // MARK: to-dos

    static func todo(_ item: PlatformItem, prefs: NotificationPrefs, now: Date, reminderAlerts: Set<String> = [],
                     calendar: Calendar) -> [PlannedNotification] {
        guard let base = fireDate(item, prefs: prefs, calendar: calendar) else { return [] }
        var fire = base.0
        var timed = base.1
        if let end = snoozeEnd(item, prefs: prefs, calendar: calendar), end > now, end > fire { fire = end; timed = true }
        var out: [PlannedNotification] = []
        let title = item.title
        let alertFire = deferred(fire, prefs: prefs, calendar: calendar)
        let nagMinutes = deferredMinutes(prefs.nagMinutes, prefs: prefs)
        let must = item.must == true
        if fire > now {
            // Reminders goes first: when its copy of this to-do will alert, the app doesn't alert as well.
            if !(prefs.remindersFirst && reminderAlerts.contains(item.id)) {
                out.append(PlannedNotification(id: "atlas.todo.\(item.id)", kind: .todo, title: title,
                                               body: timed ? "Reminder" : "Due today", fire: alertFire, itemID: item.id,
                                               timeSensitive: prefs.urgent || timed || must))
            }
            if prefs.nagEnabled { out += futureNags(item, after: fire, nagMinutes: nagMinutes, now: now, prefs: prefs, calendar: calendar) }
        } else if prefs.nagEnabled {
            if calendar.startOfDay(for: fire) < calendar.startOfDay(for: now) {
                out.append(PlannedNotification(id: "atlas.nag.\(item.id)", kind: .nag, title: title,
                                               body: "Not done yet · \(overdueText(fire, calendar: calendar))",
                                               fire: nextOccurrence(of: nagMinutes, after: now, calendar: calendar),
                                               daily: true, itemID: item.id, timeSensitive: prefs.urgent || must))
            } else {
                out += futureNags(item, after: fire, nagMinutes: nagMinutes, now: now, prefs: prefs, calendar: calendar)
            }
        }
        return out
    }

    private static func futureNags(_ item: PlatformItem, after fire: Date, nagMinutes: Int, now: Date,
                                   prefs: NotificationPrefs, calendar: Calendar) -> [PlannedNotification] {
        (1...futureNagDays).compactMap { k in
            guard let day = calendar.date(byAdding: .day, value: k, to: fire) else { return nil }
            let when = at(nagMinutes, on: day, calendar)
            guard when > now else { return nil }
            return PlannedNotification(id: "atlas.nag.\(item.id).\(k)", kind: .nag, title: item.title,
                                       body: "Still not done", fire: when, itemID: item.id,
                                       timeSensitive: prefs.urgent || item.must == true)
        }
    }

    /// When a to-do's own alert goes off: its reminder time, else its deadline day at the default time.
    static func fireDate(_ item: PlatformItem, prefs: NotificationPrefs, calendar: Calendar) -> (Date, Bool)? {
        if let remind = item.remindAt.flatMap(parseISODate) { return (remind, true) }
        if let due = item.dueDate.flatMap({ dayStart($0, calendar) }) { return (at(prefs.defaultReminderMinutes, on: due, calendar), false) }
        return nil
    }

    /// A snooze to a date means that morning (at the default time); to a time, exactly then.
    static func snoozeEnd(_ item: PlatformItem, prefs: NotificationPrefs, calendar: Calendar) -> Date? {
        guard let value = item.snoozedUntil, !value.isEmpty else { return nil }
        if value.count == 10 { return dayStart(value, calendar).map { at(prefs.defaultReminderMinutes, on: $0, calendar) } }
        return parseISODate(value)
    }

    static func overdueText(_ since: Date, calendar: Calendar) -> String {
        "due " + since.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
    }

    // MARK: events and people

    static func events(_ entries: [CalendarEntry], prefs: NotificationPrefs, now: Date, calendar: Calendar) -> [PlannedNotification] {
        entries.compactMap { entry in
            guard let start = entry.start.dateTime.flatMap(parseISODate) else { return nil }  // all-day: no alert
            let fire = start.addingTimeInterval(-TimeInterval(prefs.eventLeadMinutes * 60))
            guard fire > now else { return nil }
            let quiet = inQuiet(minutesOfDay(fire, calendar), prefs: prefs)
            let lead = prefs.eventLeadMinutes
            return PlannedNotification(id: "atlas.event.\(entry.id)", kind: .event, title: entry.summary ?? "Event",
                                       body: (lead > 0 ? "In \(lead) min · " : "Now · ") + start.formatted(date: .omitted, time: .shortened),
                                       fire: fire, timeSensitive: prefs.urgent && !quiet, silent: quiet)
        }
    }

    static func peopleDigest(_ people: [PlatformItem], prefs: NotificationPrefs, now: Date, calendar: Calendar) -> PlannedNotification? {
        let late = people.filter { ($0.overdueDays ?? 0) > 0 }.sorted { ($0.overdueDays ?? 0) > ($1.overdueDays ?? 0) }
        guard !late.isEmpty else { return nil }
        let names = late.prefix(3).map(\.title).joined(separator: ", ") + (late.count > 3 ? " +\(late.count - 3)" : "")
        let minutes = deferredMinutes(prefs.nagMinutes, prefs: prefs)
        return PlannedNotification(id: "atlas.people", kind: .people, title: "Time to catch up", body: names,
                                   fire: nextOccurrence(of: minutes, after: now, calendar: calendar))
    }

    // MARK: the Live Activity's list

    /// The to-dos for the Lock Screen list: due now or overdue first (must-dos, then the longest waiting), then the rest
    /// of today by time. A to-do snoozed past today, or with no time or date, isn't on it.
    static func todayBoard(items: [PlatformItem], prefs: NotificationPrefs, now: Date,
                           calendar: Calendar = .current) -> [TodayEntry] {
        guard let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) else { return [] }
        let entries: [TodayEntry] = items.compactMap { item in
            guard item.type == "todo", item.isActive, let base = fireDate(item, prefs: prefs, calendar: calendar) else { return nil }
            var at = base.0
            if let end = snoozeEnd(item, prefs: prefs, calendar: calendar), end > now, end > at { at = end }
            guard at < tomorrow else { return nil }
            return TodayEntry(id: item.id, title: String(item.title.prefix(80)), at: at, due: at <= now, must: item.must == true)
        }
        return entries.sorted { a, b in
            if a.due != b.due { return a.due }
            if a.due, a.must != b.must { return a.must }
            return (a.at, a.id) < (b.at, b.id)
        }
    }

    // MARK: time helpers

    static func at(_ minutes: Int, on day: Date, _ calendar: Calendar) -> Date {
        calendar.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: day) ?? day
    }

    static func dayStart(_ value: String, _ calendar: Calendar) -> Date? {
        let parts = value.prefix(10).split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    static func minutesOfDay(_ date: Date, _ calendar: Calendar) -> Int {
        let c = calendar.dateComponents([.hour, .minute], from: date)
        return (c.hour ?? 0) * 60 + (c.minute ?? 0)
    }

    static func nextOccurrence(of minutes: Int, after now: Date, calendar: Calendar) -> Date {
        let today = at(minutes, on: now, calendar)
        if today > now { return today }
        return at(minutes, on: calendar.date(byAdding: .day, value: 1, to: now) ?? now, calendar)
    }

    static func inQuiet(_ minutes: Int, prefs: NotificationPrefs) -> Bool {
        guard prefs.quietEnabled else { return false }
        let start = prefs.quietStartMinutes, end = prefs.quietEndMinutes
        if start == end { return false }
        return start > end ? (minutes >= start || minutes < end) : (minutes >= start && minutes < end)
    }

    /// A time of day moved out of quiet hours (to when they end).
    static func deferredMinutes(_ minutes: Int, prefs: NotificationPrefs) -> Int {
        inQuiet(minutes, prefs: prefs) ? prefs.quietEndMinutes : minutes
    }

    /// A moment moved out of quiet hours: to when they end, the next morning if they started before midnight.
    static func deferred(_ date: Date, prefs: NotificationPrefs, calendar: Calendar) -> Date {
        let minutes = minutesOfDay(date, calendar)
        guard inQuiet(minutes, prefs: prefs) else { return date }
        let nextDay = prefs.quietStartMinutes > prefs.quietEndMinutes && minutes >= prefs.quietStartMinutes
        let day = nextDay ? (calendar.date(byAdding: .day, value: 1, to: date) ?? date) : date
        return at(prefs.quietEndMinutes, on: day, calendar)
    }
}
