import SwiftUI

/// Account and read tracking. The tracking key is entered once and synced to your other devices through iCloud.
struct SettingsView: View {
    @Environment(MailStore.self) private var store
    @AppStorage("trackByDefault") private var trackByDefault = false
    @State private var key = ""
    @State private var host = ""
    @State private var editing: Signature?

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
            Section {
                Toggle("Show starred at the top of the inbox", isOn: Bindable(store).starredOnTop)
                Toggle("Show sent emails in the inbox", isOn: Bindable(store).sentInInbox)
            } header: {
                Text("Inbox")
            } footer: {
                Text("With sent emails in the inbox, a conversation where you sent the last email stays in view with its tracking until you archive it or they reply. Turn it off to keep Inbox and Sent separate.")
            }
            Section {
                ForEach(store.signatures.all) { signature in
                    HStack {
                        Button {
                            store.signatures.makeDefault(store.signatures.defaultID == signature.id ? nil : signature.id)
                        } label: {
                            Image(systemName: store.signatures.defaultID == signature.id ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(store.signatures.defaultID == signature.id ? Color.accentColor : Color.secondary)
                        }
                        .buttonStyle(.borderless)
                        .help("Use by default")
                        Text(signature.name)
                        if signature.fromGmail { Text("from Gmail").font(.caption).foregroundStyle(.secondary) }
                        Spacer()
                        Button("Edit") { editing = signature }.buttonStyle(.borderless)
                        Button(role: .destructive) { store.signatures.delete(signature.id) } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless)
                    }
                }
                HStack {
                    Button("Add Signature") { editing = .plain("Signature \(store.signatures.all.count + 1)", text: "") }
                    Spacer()
                    if store.isSignedIn { Button("Import from Gmail") { Task { await store.importGmailSignature() } } }
                }
                .buttonStyle(.borderless)
            } header: {
                Text("Signatures")
            } footer: {
                Text("The ticked one is added to new emails; pick another (or none) as you write. Synced to your other devices through iCloud.")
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
        .frame(width: 480, height: 620)
        #endif
        .sheet(item: $editing) { SignatureEditor(signature: $0) }
    }
}

/// Writing or changing a signature. Ones you write are plain text; Gmail's keeps its formatting, with its HTML
/// editable for small changes.
struct SignatureEditor: View {
    @Environment(MailStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State var signature: Signature
    @State private var text = ""
    @State private var html = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            TextField("Name", text: $signature.name).textFieldStyle(.roundedBorder)
            if signature.text != nil {
                TextEditor(text: $text)
                    .font(.system(size: 13))
                    .scrollContentBackground(.hidden)
                    .padding(8)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 8))
            } else {
                Text("Preview").font(.caption).foregroundStyle(.secondary)
                ScrollView { HTMLMessage(html: html).padding(10) }
                    .frame(minHeight: 90)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 8))
                Text("HTML").font(.caption).foregroundStyle(.secondary)
                TextEditor(text: $html)
                    .font(.system(size: 11, design: .monospaced))
                    .scrollContentBackground(.hidden)
                    .padding(8)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 8))
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    if signature.text != nil {
                        signature.text = text
                        signature.html = Signature.html(from: text)
                    } else {
                        signature.html = html
                    }
                    store.signatures.save(signature)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(signature.name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(18)
        .background(Theme.background)
        #if os(macOS)
        .frame(width: 480, height: 380)
        #endif
        .onAppear { text = signature.text ?? ""; html = signature.html }
    }
}
