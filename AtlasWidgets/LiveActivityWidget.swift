import ActivityKit
import SwiftUI
import WidgetKit

@main
struct AtlasWidgetsBundle: WidgetBundle {
    var body: some Widget {
        AtlasLiveActivity()
        AtlasTodayLiveActivity()
        TodayWidget()
        FocusWidget()
        if #available(iOS 18.0, *) { TalkControl() }
    }
}

struct AtlasLiveActivity: Widget {
    private let accent = Color(red: 0.788, green: 0.639, blue: 0.435)
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: AtlasActivityAttributes.self) { context in
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: context.state.status == "awaiting_answer" ? "questionmark.bubble.fill" : "waveform")
                    .font(.title2).foregroundStyle(accent)
                VStack(alignment: .leading, spacing: 5) {
                    Text("atlas · \(label(context.state.phase ?? context.state.status))").font(.caption.bold()).foregroundStyle(.secondary)
                    Text(context.state.title).font(.system(.headline, design: .serif)).lineLimit(2)
                    Text(context.state.summary).font(.caption).lineLimit(2)
                    if context.state.status == "queued", let date = scheduledDate(context.state.executeAt), date > Date() {
                        HStack { Text("Starts in"); Text(timerInterval: Date()...date, countsDown: true).monospacedDigit() }
                            .font(.caption).foregroundStyle(accent)
                    }
                    if context.state.status == "awaiting_answer" {
                        Label("Tap to answer by voice", systemImage: "mic.fill").font(.caption.bold()).foregroundStyle(accent)
                    }
                }
                Spacer(minLength: 0)
            }.padding(16).activityBackgroundTint(Color(red: 0.102, green: 0.098, blue: 0.086))
                .activitySystemActionForegroundColor(accent)
                .widgetURL(link(context.attributes.requestID))
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { Label("atlas", systemImage: "waveform").font(.headline).foregroundStyle(accent) }
                DynamicIslandExpandedRegion(.trailing) { Text(label(context.state.phase ?? context.state.status)).font(.caption).foregroundStyle(.secondary) }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(context.state.title).font(.system(.headline, design: .serif)).lineLimit(2)
                        Text(context.state.status == "awaiting_answer" ? "Tap to answer by voice" : context.state.summary)
                            .font(.caption).lineLimit(2).foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            } compactLeading: {
                Image(systemName: context.state.status == "awaiting_answer" ? "questionmark.bubble.fill" : "waveform").foregroundStyle(accent)
            } compactTrailing: {
                Image(systemName: context.state.status == "awaiting_answer" ? "mic.fill" : "ellipsis").foregroundStyle(accent)
            } minimal: {
                Image(systemName: "waveform").foregroundStyle(accent)
            }
            .widgetURL(link(context.attributes.requestID)).keylineTint(accent)
        }
    }
    private func scheduledDate(_ value: String?) -> Date? {
        guard let value else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions.insert(.withFractionalSeconds)
        return formatter.date(from: value) ?? ISO8601DateFormatter().date(from: value)
    }
    private func link(_ id: String) -> URL? { URL(string: "atlas://request/\(id)") }
    private func label(_ status: String) -> String {
        switch status {
        case "awaiting_answer": "Needs you"
        case "accepted": "Accepted"
        case "resolving": "Planning"
        case "scheduled": "Scheduled"
        case "executing": "Working"
        case "partial": "Partly completed"
        case "queued": "Pending"
        case "running": "Working"
        case "completed", "answered": "Done"
        case "cancelled": "Cancelled"
        default: "Needs attention"
        }
    }
}

/// The Today Live Activity: the to-dos due now and later today, a few at a time, each with a tick.
struct AtlasTodayLiveActivity: Widget {
    private let accent = Color(red: 0.788, green: 0.639, blue: 0.435)
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: AtlasTodayAttributes.self) { context in
            VStack(alignment: .leading, spacing: 6) {
                header(context.state)
                ForEach(context.state.shown) { entry in row(entry) }
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            .activityBackgroundTint(Color(red: 0.102, green: 0.098, blue: 0.086))
            .activitySystemActionForegroundColor(accent)
            .widgetURL(URL(string: "atlas://today"))
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { Label("today", systemImage: "checklist").font(.headline).foregroundStyle(accent) }
                DynamicIslandExpandedRegion(.trailing) { Text(position(context.state)).font(.caption).foregroundStyle(.secondary) }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(context.state.shown.prefix(3)) { entry in row(entry) }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            } compactLeading: {
                Image(systemName: "checklist").foregroundStyle(accent)
            } compactTrailing: {
                Text("\(context.state.dueCount > 0 ? context.state.dueCount : context.state.total)")
                    .monospacedDigit().foregroundStyle(context.state.dueCount > 0 ? accent : .secondary)
            } minimal: {
                Image(systemName: "checklist").foregroundStyle(accent)
            }
            .widgetURL(URL(string: "atlas://today")).keylineTint(accent)
        }
    }

    private func header(_ state: AtlasTodayAttributes.ContentState) -> some View {
        HStack {
            Text("atlas · today").font(.caption.bold()).foregroundStyle(.secondary)
            Spacer()
            if state.dueCount > 0 { Text("\(state.dueCount) due").font(.caption.bold()).foregroundStyle(accent) }
            if state.total > state.shown.count { Text(position(state)).font(.caption).foregroundStyle(.secondary) }
        }
    }

    private func row(_ entry: TodayEntry) -> some View {
        HStack(spacing: 10) {
            Button(intent: CompleteTodayIntent(itemID: entry.id)) {
                Image(systemName: "circle").font(.body).foregroundStyle(entry.due ? accent : .secondary)
            }.buttonStyle(.plain)
            Text(entry.title).font(.system(.subheadline, design: .serif)).lineLimit(1)
                .foregroundStyle(entry.due ? .primary : .secondary)
            if entry.must { Image(systemName: "exclamationmark").font(.caption.bold()).foregroundStyle(accent) }
            Spacer(minLength: 4)
            Text(when(entry)).font(.caption).monospacedDigit().foregroundStyle(entry.due ? accent : .secondary)
        }
    }

    /// "1–4 of 9": which of the list is showing.
    private func position(_ state: AtlasTodayAttributes.ContentState) -> String {
        guard state.total > state.shown.count else { return "\(state.total)" }
        let first = state.start + 1, last = (state.start + state.shown.count - 1) % state.total + 1
        return "\(first)–\(last) of \(state.total)"
    }

    private func when(_ entry: TodayEntry) -> String {
        if entry.at < Calendar.current.startOfDay(for: Date()) {
            return "since " + entry.at.formatted(.dateTime.weekday(.abbreviated))
        }
        return entry.at.formatted(date: .omitted, time: .shortened)
    }
}
