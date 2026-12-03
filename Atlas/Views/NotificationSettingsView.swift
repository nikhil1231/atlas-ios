import SwiftUI

/// What Atlas notifies you about, and when. The alerts are scheduled on this phone, so they fire with the app closed.
struct NotificationSettingsView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var alerts: LocalNotifications
    @State private var testSent = false

    var body: some View {
        Form {
            permissionSection
            if alerts.prefs.enabled {
                kindsSection
                timeSection
                nagSection
                quietSection
                snoozeSection
                remindersSection
                Section {
                    Button(testSent ? "Sent: it arrives in 5 seconds" : "Send a test notification") {
                        testSent = true
                        Task { await alerts.sendTest(); try? await Task.sleep(for: .seconds(6)); testSent = false }
                    }.disabled(testSent)
                    LabeledContent("Scheduled on this phone", value: "\(alerts.scheduled)")
                    if alerts.outboxCount > 0 {
                        LabeledContent("Waiting to reach Atlas", value: "\(alerts.outboxCount)")
                    }
                } footer: { Text("iOS keeps at most 64 pending notifications; Atlas schedules the soonest and tops up whenever it reads your list, including in the background.") }
            }
            serverSection
        }
        .navigationTitle("Notifications").navigationBarTitleDisplayMode(.inline)
        .task { await alerts.refreshAuthorization() }
    }

    private var permissionSection: some View {
        Section {
            Toggle("Notifications from Atlas", isOn: $alerts.prefs.enabled)
            LabeledContent("iOS permission", value: alerts.authorizationText)
            if alerts.authorization == .notDetermined {
                Button("Allow notifications") { Task { await alerts.requestAuthorization() } }
            }
            if alerts.authorization == .denied || alerts.authorization == .provisional {
                Text("Turn on Allow Notifications for Atlas in iOS Settings for alerts to appear.")
                    .font(.footnote).foregroundStyle(.orange)
            }
            Button("Open iOS Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            }
        } header: { Text("Permission") } footer: {
            Text("To-dos with a reminder time or a deadline, calendar events and people to catch up with are scheduled on this phone, so they alert even with Atlas closed or offline.")
        }
    }

    private var kindsSection: some View {
        Section("What notifies") {
            Toggle("To-dos", isOn: $alerts.prefs.todos)
            Toggle("Calendar events", isOn: $alerts.prefs.events)
            if alerts.prefs.events {
                Picker("Before an event", selection: $alerts.prefs.eventLeadMinutes) {
                    ForEach([0, 5, 10, 15, 30, 60], id: \.self) { Text($0 == 0 ? "At the start" : "\($0) min before").tag($0) }
                }
            }
            Toggle("People to catch up with", isOn: $alerts.prefs.people)
        }
    }

    private var timeSection: some View {
        Section {
            DatePicker("Default reminder time", selection: minutes(\.defaultReminderMinutes), displayedComponents: .hourAndMinute)
        } footer: { Text("A to-do with a deadline but no time alerts at this time that day. Snoozing to “Tomorrow” uses it too.") }
    }

    private var nagSection: some View {
        Section {
            Toggle("Remind me daily", isOn: $alerts.prefs.nagEnabled)
            if alerts.prefs.nagEnabled {
                DatePicker("Time", selection: minutes(\.nagMinutes), displayedComponents: .hourAndMinute)
            }
        } header: { Text("Daily nudge") } footer: {
            Text("A to-do that’s due or overdue and not done alerts again every day at this time until you tick it off or snooze it. People catch-ups arrive then too.")
        }
    }

    private var quietSection: some View {
        Section {
            Toggle("Quiet hours", isOn: $alerts.prefs.quietEnabled)
            if alerts.prefs.quietEnabled {
                DatePicker("From", selection: minutes(\.quietStartMinutes), displayedComponents: .hourAndMinute)
                DatePicker("Until", selection: minutes(\.quietEndMinutes), displayedComponents: .hourAndMinute)
            }
        } footer: {
            Text("To-do, daily and catch-up alerts due in quiet hours wait until they end. Event alerts still arrive, silently.")
        }
    }

    private var snoozeSection: some View {
        Section {
            ForEach(SnoozePreset.allCases) { preset in
                Toggle(preset.title, isOn: Binding(
                    get: { alerts.prefs.snoozePresets.contains(preset) },
                    set: { on in
                        var list = alerts.prefs.snoozePresets.filter { $0 != preset }
                        if on { list.append(preset) }
                        alerts.prefs.snoozePresets = SnoozePreset.allCases.filter { list.contains($0) }
                    }))
            }
        } header: { Text("Snooze buttons") } footer: {
            Text("The first three you pick show as buttons next to Done when you press and hold a to-do’s notification.")
        }
    }

    private var remindersSection: some View {
        Section {
            Toggle("Reminders app also alerts", isOn: $alerts.prefs.mirrorAlarms)
        } header: { Text("Apple Reminders") } footer: {
            Text("Off: Atlas’s notifications are the only alerts and your Reminders list is a quiet mirror (alarms Atlas finds on it are removed). On: both alert, so a to-do with a reminder time rings twice.")
        }
    }

    private var serverSection: some View {
        Section {
            Text(model.pushStatus).font(.subheadline)
            Button("Enable push notifications") { Task { await model.enableNotifications() } }
        } header: { Text("Push from Atlas") } footer: {
            Text("Atlas’s server sends capture results and, when Apple push is configured on it, a silent nudge that wakes the app to sync Reminders. The alerts above don’t depend on it.")
        }
    }

    /// A time of day stored as minutes since midnight, edited as a date.
    private func minutes(_ key: WritableKeyPath<NotificationPrefs, Int>) -> Binding<Date> {
        Binding(
            get: { NotificationPlanner.at(alerts.prefs[keyPath: key], on: Date(), .current) },
            set: { date in
                let c = Calendar.current.dateComponents([.hour, .minute], from: date)
                alerts.prefs[keyPath: key] = (c.hour ?? 0) * 60 + (c.minute ?? 0)
            })
    }
}

/// The row in Settings that opens it, showing whether notifications are on.
struct NotificationsRow: View {
    @ObservedObject var alerts: LocalNotifications
    var body: some View {
        NavigationLink {
            NotificationSettingsView(alerts: alerts)
        } label: {
            LabeledContent("Notifications", value: alerts.prefs.enabled ? alerts.authorizationText : "Off")
        }
        .task { await alerts.refreshAuthorization() }
    }
}
