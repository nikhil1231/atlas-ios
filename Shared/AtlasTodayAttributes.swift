import ActivityKit
import AppIntents
import Foundation
import WidgetKit

/// One to-do on the Lock Screen list.
struct TodayEntry: Codable, Hashable, Identifiable {
    var id: String
    var title: String
    /// When it alerts (or alerted): its reminder time, else its deadline at the default time, or its snooze's end.
    var at: Date
    /// Due now or overdue, rather than later today.
    var due: Bool
    var must: Bool
}

/// The "Today" Live Activity: the to-dos due now and later today, a few at a time. When there are more than fit, each
/// update moves on to the next few, so every one comes round instead of being folded away in a notification stack.
struct AtlasTodayAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        /// The few showing now, in list order.
        var shown: [TodayEntry]
        /// Where `shown` starts in the whole list (0-based), and how long the whole list is.
        var start: Int
        var total: Int
        /// How many of the whole list are due now or overdue.
        var dueCount: Int
    }
}

/// Set by the app at launch: takes a ticked to-do off the Live Activity. ActivityKit's update calls belong to the app,
/// and this file is also built into the extensions.
@MainActor
enum TodayActivityHook {
    static var handler: ((String) async -> Void)?
    static func remove(_ itemID: String) async { await handler?(itemID) }
}

/// The tick on a Live Activity row. A LiveActivityIntent runs in the app's process (woken in the background), so it
/// can take the row off the Live Activity straight away as well as telling Atlas.
struct CompleteTodayIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Tick off a to-do"
    static let description = IntentDescription("Marks a to-do done in Atlas.")
    static let isDiscoverable = false

    @Parameter(title: "To-do ID") var itemID: String

    init() {}
    init(itemID: String) { self.itemID = itemID }

    func perform() async throws -> some IntentResult {
        let result = try await AtlasClient.load().operation("items.update", input: ["item_id": itemID, "status": "done"])
        guard result.status == "completed" else { throw APIError(message: result.summary) }
        SnapshotStore.markDone(itemID)
        WidgetCenter.shared.reloadAllTimelines()
        await TodayActivityHook.remove(itemID)
        // The app re-reads Atlas next time it runs, which also re-plans its notifications and the full list.
        return .result()
    }
}
