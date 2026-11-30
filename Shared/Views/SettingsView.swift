import SwiftUI

/// Account and read tracking. The tracking key is entered once and synced to your other devices through iCloud.
struct SettingsView: View {
    @Environment(MailStore.self) private var store
    @AppStorage("trackByDefault") private var trackByDefault = false
    @State private var key = ""
    @State private var host = ""

    var body: some View {
        Form {
            Section("Account") {
                if store.isSignedIn {
                    LabeledContent("Signed in as", value: store.account ?? "Google account")
                    Button("Sign Out", role: .destructive) { store.signOut() }
                } else {
                    Button("Sign in with Google") { Task { await store.signIn() } }
                    Text("You're seeing sample mail until you sign in.").font(.footnote).foregroundStyle(.secondary)
                }
            }
            Section("Inbox") {
                Toggle("Show starred at the top of the inbox", isOn: Bindable(store).starredOnTop)
            }
            Section {
                LabeledContent("Server") { TextField("Server", text: $host).multilineTextAlignment(.trailing).labelsHidden() }
                LabeledContent("Key") { SecureField("Paste the key", text: $key).multilineTextAlignment(.trailing).labelsHidden() }
                Toggle("Track new emails by default", isOn: $trackByDefault)
            } header: {
                Text("Read tracking")
            } footer: {
                Text("Turn Track on for an email and you'll see when it's delivered, opened and clicked. Apple Mail's pre-loading shows as Delivered, not Opened, and some company mail systems block it entirely, so treat Opened as \"very likely\". Clicks are certain.")
            }
        }
        .formStyle(.grouped)
        .onAppear { key = store.tracker.key; host = store.tracker.host }
        .onChange(of: key) { store.tracker.key = key }
        .onChange(of: host) { store.tracker.host = host.trimmingCharacters(in: .whitespaces) }
        #if os(macOS)
        .frame(width: 460, height: 440)
        #endif
    }
}
