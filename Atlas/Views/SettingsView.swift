import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            Form {
                if !model.credentials.isConfigured { connectionSection }
                RemindersSection(sync: model.reminders)
                Section { NotificationsRow(alerts: model.alerts) }
                Section {
                    Label("“Hey Siri, tell Atlas…” files a thought without opening the app.", systemImage: "text.bubble")
                    Label("“What’s on today in Atlas” reads out your day.", systemImage: "sun.max")
                    Label("Set the Action Button or a Control Center control to Talk to Atlas.", systemImage: "waveform")
                    Label("Add the Today and Focus widgets to your Home or Lock Screen; tick to-dos off from there.", systemImage: "square.grid.2x2")
                    Label("Share any page or text to Atlas from the share sheet.", systemImage: "square.and.arrow.up")
                } header: { Text("Around the phone") }
                    .font(.subheadline)
                if model.credentials.isConfigured { connectionSection }
                if let error = model.error { Section { Text(error).foregroundStyle(.orange) } }
            }
            .navigationTitle("Settings").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }

    private var connectionSection: some View {
        Section {
            NavigationLink {
                ConnectionSettingsView()
            } label: {
                LabeledContent("Atlas account", value: model.credentials.isConfigured ? (AppConfiguration.backendURL.host ?? "Connected") : "Not connected")
            }
        }
    }
}

/// The server and its tokens: set once, so kept off the main Settings page.
struct ConnectionSettingsView: View {
    @EnvironmentObject private var model: AppModel
    @State private var draft = Credentials()
    @State private var saving = false
    var body: some View {
        Form {
            Section {
                LabeledContent("Backend", value: AppConfiguration.backendURL.host ?? "")
                SecureField("Atlas bearer token", text: $draft.token)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
            } header: { Text("Hosted Atlas") } footer: { Text("Stored in this phone’s Keychain, shared only with Atlas’s widgets and share sheet.") }
            Section {
                SecureField("Cloudflare client ID", text: $draft.accessID)
                SecureField("Cloudflare client secret", text: $draft.accessSecret)
            } header: { Text("Cloudflare Access") } footer: { Text("Both, if the server is behind a Cloudflare service token.") }
                .textInputAutocapitalization(.never).autocorrectionDisabled()
        }
        .navigationTitle("Atlas account").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(saving ? "Saving…" : "Save") {
                    saving = true
                    Task { await model.save(draft); saving = false }
                }.disabled(saving || draft == model.credentials || draft.accessID.isEmpty != draft.accessSecret.isEmpty)
            }
        }
        .onAppear { draft = model.credentials }
    }
}

struct RemindersSection: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var sync: ReminderSync
    var body: some View {
        Section {
            Toggle("Sync with Apple Reminders", isOn: $sync.enabled)
            if sync.enabled {
                if !sync.authorized {
                    Button("Allow access to Reminders") { Task { await sync.requestAccess() } }
                } else {
                    Picker("List", selection: $sync.listID) {
                        Text("Choose…").tag(String?.none)
                        ForEach(sync.lists, id: \.calendarIdentifier) { Text($0.title).tag(Optional($0.calendarIdentifier)) }
                    }
                    if !sync.lists.contains(where: { $0.title == "Atlas" }) {
                        Button("Create an “Atlas” list") { sync.createList() }
                    }
                    HStack {
                        Button("Sync now") { Task { await sync.sync(api: model.api, force: true) } }
                        Spacer()
                        if let last = sync.lastSync {
                            Text("\(last, style: .relative) ago").font(.subheadline).foregroundStyle(Theme.secondary)
                        }
                    }
                }
                if let problem = sync.problem {
                    Text(problem).font(.footnote).foregroundStyle(.orange)
                }
            }
        } header: { Text("Reminders") }
        .onChange(of: sync.enabled) { _, on in
            if on { Task { await sync.requestAccess(); await sync.sync(api: model.api, force: true) } }
        }
        .onChange(of: sync.listID) { _, _ in Task { await sync.sync(api: model.api, force: true) } }
    }
}
