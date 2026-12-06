import Foundation
import UIKit
import UserNotifications

/// The app's own notifications: scheduled on the phone from Atlas's items (so they fire with the app closed and the
/// server unreachable), kept in step whenever the data changes, with Done / Snooze / Open buttons that call Atlas.
@MainActor
final class LocalNotifications: ObservableObject {
    enum Action {
        static let done = "atlas.done"
        static let open = "atlas.open"
        static let snoozePrefix = "atlas.snooze."
    }
    static let todoCategory = "atlas.todo"
    static let plainCategory = "atlas.plain"
    static let prefix = "atlas."
    static let prefsKey = "notificationPrefs"
    static let outboxKey = "notificationOutbox"

    @Published var prefs: NotificationPrefs {
        didSet {
            guard prefs != oldValue else { return }
            if let data = try? JSONEncoder().encode(prefs) { UserDefaults.standard.set(data, forKey: Self.prefsKey) }
            registerCategories()
            Task { await reschedule() }
        }
    }
    /// The to-dos whose Apple Reminders copy alerts by itself (Atlas item IDs), from the last Reminders sync.
    /// With "Reminders first" on, the app doesn't alert for these as well.
    var reminderAlerts: Set<String> {
        didSet {
            guard reminderAlerts != oldValue else { return }
            UserDefaults.standard.set(Array(reminderAlerts).sorted(), forKey: Self.reminderAlertsKey)
            Task { await reschedule() }
        }
    }
    static let reminderAlertsKey = "remindersAlertingItems"
    /// The Today Live Activity, kept in step with the same reads as the notifications.
    let board = TodayActivity()
    @Published private(set) var authorization: UNAuthorizationStatus = .notDetermined
    /// Whether iOS lets Atlas's Time Sensitive alerts through (Settings → Notifications → Atlas → Time Sensitive).
    @Published private(set) var timeSensitiveSetting: UNNotificationSetting = .notSupported
    @Published private(set) var scheduled = 0
    private let center = UNUserNotificationCenter.current()
    private var inputs: (items: [PlatformItem]?, calendar: [CalendarEntry]?, people: [PlatformItem]?)?
    private var rescheduling = false
    private var rescheduleAgain = false

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.prefsKey),
           let saved = try? JSONDecoder().decode(NotificationPrefs.self, from: data) {
            prefs = saved
        } else {
            prefs = NotificationPrefs()
        }
        reminderAlerts = Set(UserDefaults.standard.stringArray(forKey: Self.reminderAlertsKey) ?? [])
        registerCategories()
    }

    var allowed: Bool { [.authorized, .provisional, .ephemeral].contains(authorization) }
    /// Whether the app sends its own daily nudge, so the server's morning summary would double it.
    var ownsDailyNudge: Bool { prefs.enabled && prefs.nagEnabled && prefs.todos && allowed }

    var authorizationText: String {
        switch authorization {
        case .notDetermined: return "Not asked yet"
        case .denied: return "Off in iOS Settings"
        case .authorized: return "Allowed"
        case .provisional: return "Delivered quietly"
        case .ephemeral: return "Allowed (temporarily)"
        @unknown default: return "Unknown"
        }
    }

    func refreshAuthorization() async {
        let settings = await center.notificationSettings()
        authorization = settings.authorizationStatus
        timeSensitiveSetting = settings.timeSensitiveSetting
    }

    /// Asks iOS for permission the first time; false if it's refused or was before.
    @discardableResult
    func requestAuthorization() async -> Bool {
        _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
        await refreshAuthorization()
        if allowed { UIApplication.shared.registerForRemoteNotifications() }
        await reschedule()
        return allowed
    }

    // MARK: scheduling

    /// Called whenever Atlas's data has been read. `nil` means that source didn't load: its notifications are left as they are.
    func update(items: [PlatformItem]?, calendar: [CalendarEntry]?, people: [PlatformItem]?) {
        inputs = (items ?? inputs?.items, calendar ?? inputs?.calendar, people ?? inputs?.people)
        Task { await reschedule() }
    }

    func clearAll() async {
        inputs = nil
        let ids = await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix(Self.prefix) }
        center.removePendingNotificationRequests(withIdentifiers: ids)
        scheduled = 0
        await board.end()
    }

    /// Coalesces: a reschedule asked for while one runs runs once more afterwards.
    func reschedule() async {
        if rescheduling { rescheduleAgain = true; return }
        rescheduling = true
        defer { rescheduling = false }
        repeat {
            rescheduleAgain = false
            await apply()
            await updateBoard()
        } while rescheduleAgain
    }

    private func updateBoard() async {
        if !prefs.liveActivity { await board.end(); return }
        guard let items = inputs?.items else { return }
        await board.update(NotificationPlanner.todayBoard(items: items, prefs: prefs, now: Date()), enabled: true)
    }

    private func apply() async {
        await refreshAuthorization()
        let pending = await center.pendingNotificationRequests().filter { $0.identifier.hasPrefix(Self.prefix) }
        guard allowed, prefs.enabled else {
            center.removePendingNotificationRequests(withIdentifiers: pending.map(\.identifier).filter { Self.kind(of: $0) != nil })
            scheduled = 0
            return
        }
        guard let inputs else { return }
        // Pending ones we're not planning (their data didn't load) still count against iOS's 64.
        let first = NotificationPlanner.plan(items: inputs.items, calendarEntries: inputs.calendar, people: inputs.people,
                                             prefs: prefs, now: Date(), reminderAlerts: reminderAlerts)
        let kept = pending.filter { request in Self.kind(of: request.identifier).map { !first.manages.contains($0) } ?? true }
        let plan = NotificationPlanner.plan(items: inputs.items, calendarEntries: inputs.calendar, people: inputs.people,
                                            prefs: prefs, now: Date(), limit: NotificationPlanner.limit - kept.count,
                                            reminderAlerts: reminderAlerts)
        let wanted = Set(plan.notifications.map(\.id))
        let stale = pending.filter { Self.kind(of: $0.identifier).map { plan.manages.contains($0) } == true && !wanted.contains($0.identifier) }
        center.removePendingNotificationRequests(withIdentifiers: stale.map(\.identifier))
        let existing = Dictionary(pending.map { ($0.identifier, $0.content.userInfo["sig"] as? String) }, uniquingKeysWith: { a, _ in a })
        for item in plan.notifications where existing[item.id] != item.signature {
            try? await center.add(request(for: item))
        }
        scheduled = kept.count + plan.notifications.count
    }

    static func kind(of identifier: String) -> PlannedNotification.Kind? {
        if identifier.hasPrefix("atlas.todo.") { return .todo }
        if identifier.hasPrefix("atlas.nag.") { return .nag }
        if identifier.hasPrefix("atlas.event.") { return .event }
        if identifier == "atlas.people" { return .people }
        return nil
    }

    private func request(for item: PlannedNotification) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = item.title
        content.body = item.body
        content.sound = item.silent ? nil : .default
        // Each to-do (and event) in its own stack, so one doesn't hide behind the others.
        content.threadIdentifier = item.itemID.map { "atlas-item-\($0)" } ?? item.id
        content.relevanceScore = item.timeSensitive ? 1 : 0.5
        content.categoryIdentifier = item.itemID != nil ? Self.todoCategory : Self.plainCategory
        content.interruptionLevel = item.silent ? .passive : (item.timeSensitive ? .timeSensitive : .active)
        var info: [String: Any] = ["sig": item.signature, "kind": item.kind.rawValue]
        if let itemID = item.itemID { info["item_id"] = itemID }
        content.userInfo = info
        let calendar = Calendar.current
        let components = item.daily ? calendar.dateComponents([.hour, .minute], from: item.fire)
            : calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: item.fire)
        let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: item.daily)
        return UNNotificationRequest(identifier: item.id, content: content, trigger: trigger)
    }

    func registerCategories() {
        let done = UNNotificationAction(identifier: Action.done, title: "Done", options: [])
        let snoozes = prefs.snoozePresets.prefix(3).map {
            UNNotificationAction(identifier: Action.snoozePrefix + $0.rawValue, title: "Snooze: \($0.title)", options: [])
        }
        let open = UNNotificationAction(identifier: Action.open, title: "Open", options: [.foreground])
        center.setNotificationCategories([
            UNNotificationCategory(identifier: Self.todoCategory, actions: [done] + snoozes + [open], intentIdentifiers: [], options: []),
            UNNotificationCategory(identifier: Self.plainCategory, actions: [open], intentIdentifiers: [], options: [])
        ])
    }

    /// A notification a few seconds from now, to check they arrive (and look right).
    func sendTest() async {
        if authorization == .notDetermined { await requestAuthorization() }
        let content = UNMutableNotificationContent()
        content.title = "Atlas notifications are on"
        content.body = "This is how a to-do will look. Lock the phone to see the buttons."
        content.sound = .default
        content.categoryIdentifier = Self.todoCategory
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 5, repeats: false)
        try? await center.add(UNNotificationRequest(identifier: "atlas.test", content: content, trigger: trigger))
    }

    // MARK: buttons on a notification

    /// Done or Snooze from a notification: takes it off the lock screen at once, then tells Atlas. A change that can't
    /// reach Atlas (no signal) is kept and sent later, with the same ID so it can't apply twice.
    func perform(actionID: String, itemID: String, title: String, api: AtlasAPI?) async {
        var fields: [String: Any] = ["item_id": itemID]
        var snoozeDate: Date?
        if actionID == Action.done {
            fields["status"] = "done"
        } else if actionID.hasPrefix(Action.snoozePrefix), let preset = SnoozePreset(rawValue: String(actionID.dropFirst(Action.snoozePrefix.count))) {
            let until = preset.date(from: Date(), defaultMinutes: prefs.defaultReminderMinutes)
            snoozeDate = until
            fields["snoozed_until"] = ISO8601DateFormatter().string(from: until)
        } else { return }
        await removeNotifications(forItem: itemID)
        if fields["status"] != nil { await board.remove(itemID) }
        if let snoozeDate {
            // Right away, even offline; the next read of Atlas replaces it with the planned one.
            let content = UNMutableNotificationContent()
            content.title = title; content.body = "Snoozed"; content.sound = .default
            content.categoryIdentifier = Self.todoCategory
            content.threadIdentifier = "atlas-item-\(itemID)"
            if prefs.urgent { content.interruptionLevel = .timeSensitive }
            content.userInfo = ["item_id": itemID, "kind": "todo", "sig": "snooze"]
            let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: snoozeDate)
            try? await center.add(UNNotificationRequest(identifier: "atlas.todo.\(itemID)", content: content,
                                                        trigger: UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)))
        }
        let entry = OutboxEntry(id: UUID().uuidString, fieldsJSON: Self.json(fields), attempts: 0)
        var outbox = Self.loadOutbox()
        outbox.append(entry)
        Self.saveOutbox(outbox)
        if let api { await flushOutbox(api: api) }
    }

    private func removeNotifications(forItem itemID: String) async {
        let pending = await center.pendingNotificationRequests().filter { $0.content.userInfo["item_id"] as? String == itemID }
        center.removePendingNotificationRequests(withIdentifiers: pending.map(\.identifier))
        let delivered = await center.deliveredNotifications().filter { $0.request.content.userInfo["item_id"] as? String == itemID }
        center.removeDeliveredNotifications(withIdentifiers: delivered.map(\.request.identifier))
    }

    struct OutboxEntry: Codable, Equatable {
        let id: String
        let fieldsJSON: String
        var attempts: Int
    }
    static let maxAttempts = 8

    static func json(_ object: [String: Any]) -> String {
        (try? JSONSerialization.data(withJSONObject: object, options: .sortedKeys)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }
    static func loadOutbox() -> [OutboxEntry] {
        guard let data = UserDefaults.standard.data(forKey: outboxKey) else { return [] }
        return (try? JSONDecoder().decode([OutboxEntry].self, from: data)) ?? []
    }
    static func saveOutbox(_ entries: [OutboxEntry]) {
        UserDefaults.standard.set(try? JSONEncoder().encode(entries), forKey: outboxKey)
    }
    var outboxCount: Int { Self.loadOutbox().count }

    /// Sends the Done / Snooze changes made from notifications that haven't reached Atlas yet. True if any went through.
    @discardableResult
    func flushOutbox(api: AtlasAPI) async -> Bool {
        guard api.credentials.isConfigured else { return false }
        var sent = false
        for entry in Self.loadOutbox() {
            guard let data = entry.fieldsJSON.data(using: .utf8),
                  let fields = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let id = UUID(uuidString: entry.id) else { drop(entry.id); continue }
            do {
                _ = try await api.operation(handler: "items.update", input: fields, id: id)
                drop(entry.id)
                sent = true
            } catch {
                var kept = Self.loadOutbox()
                if let index = kept.firstIndex(where: { $0.id == entry.id }) {
                    kept[index].attempts += 1
                    if kept[index].attempts >= Self.maxAttempts { kept.remove(at: index) }
                    Self.saveOutbox(kept)
                }
            }
        }
        return sent
    }

    private func drop(_ id: String) {
        Self.saveOutbox(Self.loadOutbox().filter { $0.id != id })
    }
}
