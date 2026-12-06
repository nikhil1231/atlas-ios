import ActivityKit
import Foundation
import UIKit

/// The "Today" Live Activity: keeps one on the Lock Screen and in the Dynamic Island while there are to-dos due now or
/// later today, and ends it when there are none (or it's turned off).
///
/// More than fit (`pageSize`) are shown a few at a time: each update, at most every `rotateEvery`, moves on to the
/// next few. Updates come with every read of Atlas: every 15 seconds while the app is open, and on a background refresh,
/// a silent push from Atlas or a notification button otherwise. iOS doesn't let a Live Activity change by itself, so
/// while the phone is locked it moves on only as often as those come.
///
/// iOS ends a Live Activity after 8 hours and only lets one start while the app is open: the next time it's opened,
/// a new one starts.
@MainActor
final class TodayActivity {
    static let pageSize = 4
    static let rotateEvery: TimeInterval = 10
    private var start = 0
    private var lastRotation = Date.distantPast
    private var lastState: AtlasTodayAttributes.ContentState?
    private var entries: [TodayEntry] = []
    private(set) var error: String?

    /// The page of `entries` starting at `start`, wrapping round to the beginning.
    static func page(_ entries: [TodayEntry], start: Int, size: Int = pageSize) -> [TodayEntry] {
        guard !entries.isEmpty else { return [] }
        return (0..<min(size, entries.count)).map { entries[(start + $0) % entries.count] }
    }

    /// Where the next page starts: moves on by a page when there's more than one, back to the top otherwise.
    static func nextStart(_ start: Int, count: Int, size: Int = pageSize) -> Int {
        count > size ? (start + size) % count : 0
    }

    func update(_ entries: [TodayEntry], enabled: Bool, now: Date = Date()) async {
        let running = Activity<AtlasTodayAttributes>.activities
        guard enabled, !entries.isEmpty else {
            self.entries = []
            lastState = nil
            start = 0
            for activity in running { await activity.end(nil, dismissalPolicy: .immediate) }
            return
        }
        if entries.map(\.id) != self.entries.map(\.id) {
            // A different list: keep going from the same place in it, unless that's past its end.
            if start >= entries.count { start = 0 }
        } else if now.timeIntervalSince(lastRotation) >= Self.rotateEvery, lastState != nil {
            start = Self.nextStart(start, count: entries.count)
            lastRotation = now
        }
        if lastRotation == .distantPast { lastRotation = now }
        self.entries = entries
        let state = AtlasTodayAttributes.ContentState(shown: Self.page(entries, start: start), start: start,
                                                      total: entries.count, dueCount: entries.filter(\.due).count)
        let content = ActivityContent(state: state, staleDate: nil)
        if let current = running.first {
            for extra in running.dropFirst() { await extra.end(nil, dismissalPolicy: .immediate) }
            lastState = state
            guard current.content.state != state else { return }
            await current.update(content)
            return
        }
        // Only an app in the foreground can start one.
        guard ActivityAuthorizationInfo().areActivitiesEnabled, UIApplication.shared.applicationState == .active else { return }
        do {
            _ = try Activity.request(attributes: AtlasTodayAttributes(), content: content, pushType: nil)
            lastState = state
            error = nil
        } catch {
            self.error = "The Today Live Activity couldn’t start: \(error.localizedDescription)"
        }
    }

    /// Takes a ticked to-do off at once (from the Live Activity's own tick button, or a notification's Done).
    func remove(_ itemID: String) async {
        if !entries.isEmpty {
            await update(entries.filter { $0.id != itemID }, enabled: true)
            return
        }
        // The app was woken just for this, so all it knows is what the Live Activity is showing.
        for activity in Activity<AtlasTodayAttributes>.activities {
            var state = activity.content.state
            guard let gone = state.shown.first(where: { $0.id == itemID }) else { continue }
            state.shown.removeAll { $0.id == itemID }
            state.total = max(0, state.total - 1)
            if gone.due { state.dueCount = max(0, state.dueCount - 1) }
            if state.total == 0 {
                await activity.end(nil, dismissalPolicy: .immediate)
            } else {
                await activity.update(ActivityContent(state: state, staleDate: nil))
            }
        }
    }

    func end() async {
        await update([], enabled: false)
    }
}
