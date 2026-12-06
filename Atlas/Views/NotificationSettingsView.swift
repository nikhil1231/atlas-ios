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
                attentionSection
                quietSection
                snoozeSection
                remindersSection
                Section {
                    Button(testSent ? "Sent: arriving in 5 seconds" : "Send a test notification") {
                        testSent = true
                        Task { await alerts.sendTest(); try? await Task.sleep(for: .seconds(6)); testSent = false }
                    }.disabled(testSent)
                    LabeledContent("Scheduled on this phone", value: "\(alerts.scheduled)")
                    if alerts.outboxCount > 0 {
                        LabeledContent("Waiting to reach Atlas", value: "\(alerts.outboxCount)")
                    }
                }
            }
            serverSection
        }
        .navigationTitle("Notifications").navigationBarTitleDisplayMode(.inline)
        .task { await alerts.refreshAuthorization() }
    }

    private var permissionSection: some View {
        Section {
            Toggle("Notifications from Atlas", isOn: $alerts.prefs.enabled)
            if alerts.authorization == .notDetermined {
                Button("Allow notifications") { Task { await alerts.requestAuthorization() } }
            } else if alerts.authorization == .denied || alerts.authorization == .provisional {
                Button("Turn on in iOS Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                }.foregroundStyle(.orange)
            }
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

    /// One time of day for a to-do with only a date, and for the daily nudge about what's still not done.
    private var timeSection: some View {
        Section {
            DatePicker("Reminder time", selection: reminderTime, displayedComponents: .hourAndMinute)
            Toggle("Nudge daily until done", isOn: $alerts.prefs.nagEnabled)
        } footer: { Text("When a to-do with just a date alerts, and when anything overdue nudges again.") }
    }
    private var reminderTime: Binding<Date> {
        Binding(
            get: { NotificationPlanner.at(alerts.prefs.defaultReminderMinutes, on: Date(), .current) },
            set: { date in
                let c = Calendar.current.dateComponents([.hour, .minute], from: date)
                let minutes = (c.hour ?? 0) * 60 + (c.minute ?? 0)
                alerts.prefs.defaultReminderMinutes = minutes
                alerts.prefs.nagMinutes = minutes
            })
    }

    private var attentionSection: some View {
        Section {
            Toggle("Time Sensitive", isOn: $alerts.prefs.urgent)
            if alerts.prefs.urgent, alerts.timeSensitiveSetting == .disabled {
                Text("Off for Atlas in iOS Settings → Notifications.").font(.footnote).foregroundStyle(.orange)
            }
            Toggle("Today on the Lock Screen", isOn: $alerts.prefs.liveActivity)
            if alerts.prefs.liveActivity, let error = alerts.board.error {
                Text(error).font(.footnote).foregroundStyle(.orange)
            }
        } header: { Text("Getting your attention") }
    }

    private var quietSection: some View {
        Section {
            Toggle("Quiet hours", isOn: $alerts.prefs.quietEnabled)
            if alerts.prefs.quietEnabled {
                DatePicker("From", selection: minutes(\.quietStartMinutes), displayedComponents: .hourAndMinute)
                DatePicker("Until", selection: minutes(\.quietEndMinutes), displayedComponents: .hourAndMinute)
            }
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
        } header: { Text("Snooze buttons") }
    }

    private var remindersSection: some View {
        Section {
            Toggle("Reminders alerts first", isOn: $alerts.prefs.remindersFirst)
        } footer: { Text("A to-do whose reminder has an alarm alerts from Reminders, not twice.") }
    }

    private var serverSection: some View {
        Section {
            LabeledContent("Push from Atlas", value: model.pushRegistered ? "On" : "Off")
            if !model.pushRegistered {
                Button("Turn on") { Task { await model.enableNotifications(); await model.refresh() } }
                if model.pushStatus.hasPrefix("Push registration failed") {
                    Text(model.pushStatus).font(.footnote).foregroundStyle(.orange)
                }
            }
        } footer: { Text("Capture results, and a nudge that keeps Reminders in step.") }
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
