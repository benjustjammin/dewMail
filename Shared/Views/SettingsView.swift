import SwiftUI
import UniformTypeIdentifiers

/// Settings, laid out like Dew's: a sidebar of sections on the Mac (General, Signatures, Privacy, Read Tracking,
/// Shortcuts), a list of the same pages on iPhone.
struct SettingsView: View {
    @AppStorage("settingsTab") private var selection = "general"

    struct Page: Identifiable {
        let id: String
        let title: String
        let symbol: String
    }

    static let pages = [
        Page(id: "general", title: "General", symbol: "gearshape"),
        Page(id: "appearance", title: "Appearance", symbol: "paintbrush"),
        Page(id: "signatures", title: "Signatures", symbol: "signature"),
        Page(id: "downloads", title: "Downloads", symbol: "arrow.down.circle"),
        Page(id: "privacy", title: "Privacy", symbol: "hand.raised"),
        Page(id: "tracking", title: "Tracking", symbol: "drop"),
        Page(id: "shortcuts", title: "Shortcuts", symbol: "keyboard"),
    ]

    var body: some View {
        #if os(macOS)
        NavigationSplitView {
            List(Self.pages, selection: Binding(get: { Optional(selection) }, set: { if let value = $0 { selection = value } })) { page in
                Label {
                    Text(page.title)
                } icon: {
                    Image(systemName: page.symbol).foregroundStyle(selection == page.id ? Color.white : Color.secondary)
                }
                .tag(page.id)
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(196)
            .toolbar(removing: .sidebarToggle)
        } detail: {
            Self.page(selection).navigationTitle(Self.pages.first { $0.id == selection }?.title ?? "General")
        }
        .frame(width: 740, height: 560)
        #else
        List {
            ForEach(Self.pages.filter { $0.id != "shortcuts" }) { page in
                NavigationLink {
                    Self.page(page.id).navigationTitle(page.title)
                } label: {
                    Label(page.title, systemImage: page.symbol)
                }
            }
        }
        #endif
    }

    @ViewBuilder static func page(_ id: String) -> some View {
        switch id {
        case "appearance": AppearanceSettings()
        case "signatures": SignaturesSettings()
        case "downloads": DownloadSettings()
        case "privacy": PrivacySettings()
        case "tracking": TrackingSettings()
        case "shortcuts": ShortcutsSettings()
        default: GeneralSettings()
        }
    }
}

private struct GeneralSettings: View {
    @Environment(MailStore.self) private var store

    var body: some View {
        Form {
            Section {
                if store.isSignedIn {
                    LabeledContent("Signed in as", value: store.account ?? "Google account")
                    Button("Sign Out", role: .destructive) { store.signOut() }
                } else {
                    Button("Sign in with Google") { Task { await store.signIn() } }
                }
            } header: {
                Text("Account")
            } footer: {
                if !store.isSignedIn { Text("You're seeing sample mail until you sign in.").font(.footnote).foregroundStyle(.secondary) }
            }
            if store.aliases.count > 1 {
                Section {
                    ForEach(store.aliases) { alias in
                        LabeledContent(alias.name.isEmpty ? alias.email : alias.name) {
                            HStack(spacing: 6) {
                                Text(alias.email).foregroundStyle(.secondary)
                                if alias.isDefault { Text("Default").font(.caption).foregroundStyle(.secondary) }
                            }
                        }
                    }
                } header: {
                    Text("Addresses")
                } footer: {
                    Text("From Gmail's \"Send mail as\" settings. Replies go from the address the email was sent to, and you can choose any of them as you write.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            Section {
                Toggle("Notify me of new emails", isOn: Bindable(store).notifyNewMail)
                Picker("App icon number", selection: Bindable(store).badgeCount) {
                    ForEach(MailStore.BadgeCount.allCases) { Text($0.title).tag($0) }
                }
                Toggle("Show drafts in the inbox", isOn: Bindable(store).showDraftsInList)
                Toggle("Show starred at the top", isOn: Bindable(store).starredOnTop)
                Toggle("Show sent emails in the inbox", isOn: Bindable(store).sentInInbox)
                Toggle("Mark as read when archiving", isOn: Bindable(store).markReadOnArchive)
            } header: {
                Text("Inbox")
            } footer: {
                Text("With sent emails in the inbox, a conversation where you sent the last email stays in view with its read status until you archive it or they reply. Turn it off to keep Inbox and Sent separate.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section {
                Picker("Swipe left", selection: Bindable(store).swipeLeft) {
                    ForEach(SwipeAction.allCases) { Text($0.title).tag($0) }
                }
                Picker("Swipe right", selection: Bindable(store).swipeRight) {
                    ForEach(SwipeAction.allCases) { Text($0.title).tag($0) }
                }
            } header: {
                Text("Swipes")
            } footer: {
                #if os(macOS)
                Text("Swipe an email sideways with two fingers on the trackpad; let go once the colour shows to do it.")
                    .font(.footnote).foregroundStyle(.secondary)
                #else
                Text("Swipe an email sideways; let go once the colour shows to do it.")
                    .font(.footnote).foregroundStyle(.secondary)
                #endif
            }
            Section {
                Picker("Undo send and delete", selection: Bindable(store).undoSeconds) {
                    Text("Off").tag(0)
                    ForEach([5, 10, 20, 30], id: \.self) { Text("\($0) seconds").tag($0) }
                }
            } header: {
                Text("Sending")
            } footer: {
                Text("Sending and deleting happen on screen straight away, but Gmail isn't told until this time is up, so you can undo. Quitting (or leaving the app on iPhone) does them at once.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section {
                Picker("Conversation order", selection: Bindable(store).newestFirst) {
                    Text("Oldest first").tag(false)
                    Text("Newest first").tag(true)
                }
            } header: {
                Text("Reading")
            } footer: {
                Text("The order of the emails in a conversation. The newest is always open; the others fold to a line.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

private struct AppearanceSettings: View {
    @Environment(MailStore.self) private var store
    @State private var icon = AppIconChoice.current

    var body: some View {
        Form {
            #if os(iOS)
            Section {
                ForEach(Mailbox.allCases.filter { $0 != .inbox }) { box in
                    Toggle(isOn: Binding(get: { !store.hiddenMailboxes.contains(box) },
                                         set: { show in if show { store.hiddenMailboxes.remove(box) } else { store.hiddenMailboxes.insert(box) } })) {
                        Label(box.title, systemImage: box.symbol)
                    }
                }
            } header: {
                Text("Bottom bar")
            } footer: {
                Text("Which mailboxes are in the bar at the bottom of the inbox. Inbox is always there.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            #endif
            Section {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 72), spacing: 14)], spacing: 12) {
                    ForEach(AppIconChoice.allCases) { choice in
                        AppIconTile(choice: choice, isSelected: icon == choice) {
                            icon = choice
                            choice.apply()
                        }
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
            } header: {
                Text("App icon")
            } footer: {
                #if os(macOS)
                Text("Shown in the Dock, whether Dew Mail is open or not. Finder and Launchpad show the classic icon.")
                    .font(.footnote).foregroundStyle(.secondary)
                #endif
            }
        }
        .formStyle(.grouped)
    }
}

private struct SignaturesSettings: View {
    @Environment(MailStore.self) private var store
    @State private var editing: Signature?

    var body: some View {
        Form {
            Section {
                if store.signatures.all.isEmpty {
                    Text("No signatures yet.").foregroundStyle(.secondary)
                }
                ForEach(store.signatures.all) { signature in
                    let isDefault = store.signatures.defaultID == signature.id
                    HStack(spacing: 10) {
                        Button { store.signatures.makeDefault(isDefault ? nil : signature.id) } label: {
                            Image(systemName: isDefault ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(isDefault ? Color.accentColor : Color.secondary)
                        }
                        .buttonStyle(.borderless)
                        .help(isDefault ? "The default" : "Make the default")
                        VStack(alignment: .leading, spacing: 1) {
                            Text(signature.name)
                            Text(signature.fromGmail ? "From Gmail" + (signature.email.map { " · \($0)" } ?? "") : signature.text == nil ? "HTML" : "Text")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Edit") { editing = signature }.buttonStyle(.borderless)
                        Button(role: .destructive) { store.signatures.delete(signature.id) } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless)
                    }
                }
            } footer: {
                Text("The ticked one goes on new emails, and an address's own Gmail signature on emails from that address. Pick another, or none, as you write. Synced to your other devices through iCloud.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section {
                Menu("New Signature") {
                    Button("Text") { editing = .plain("Signature \(store.signatures.all.count + 1)", text: "") }
                    Button("HTML") { editing = Signature(name: "Signature \(store.signatures.all.count + 1)", html: Self.starterHTML) }
                }
                .menuStyle(.button)
                .buttonStyle(.borderless)
                .fixedSize()
                if store.isSignedIn {
                    Button("Import from Gmail") { Task { await store.importGmailSignature() } }
                }
            }
        }
        .formStyle(.grouped)
        .sheet(item: $editing) { SignatureEditor(signature: $0) }
    }

    static let starterHTML = """
    <div style="font-family:-apple-system,Helvetica,Arial,sans-serif;font-size:13px;color:#333">
      <b>Your Name</b><br>
      <span style="color:#777">Job title · Company</span><br>
      <a href="https://example.com" style="color:#2a6fe8;text-decoration:none">example.com</a>
    </div>
    """
}

private struct DownloadSettings: View {
    @Environment(MailStore.self) private var store
    @State private var picking = false

    var body: some View {
        Form {
            Section {
                LabeledContent("Save attachments to") {
                    HStack(spacing: 6) {
                        Image(systemName: "folder.fill").foregroundStyle(.secondary)
                        Text(store.downloads.name)
                    }
                }
                Button("Choose Folder…") { choose() }
                if !store.downloads.isStandard {
                    #if os(macOS)
                    Button("Use Downloads") { store.downloads.reset() }
                    #else
                    Button("Use Dew Mail's Folder in Files") { store.downloads.reset() }
                    #endif
                }
            } footer: {
                #if os(macOS)
                Text("Where the download arrow on an attachment saves it. Right-click an attachment for Save As… to put one somewhere else.")
                    .font(.footnote).foregroundStyle(.secondary)
                #else
                Text("Where the download arrow on an attachment saves it. Dew Mail's folder is in the Files app under On My iPhone › Dew Mail; you can choose an iCloud Drive folder instead.")
                    .font(.footnote).foregroundStyle(.secondary)
                #endif
            }
        }
        .formStyle(.grouped)
        .fileImporter(isPresented: $picking, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result { store.downloads.choose(url) }
        }
    }

    private func choose() {
        #if os(macOS)
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Use Folder"
        panel.directoryURL = store.downloads.folder
        if panel.runModal() == .OK, let url = panel.url { store.downloads.choose(url) }
        #else
        picking = true
        #endif
    }
}

private struct PrivacySettings: View {
    @Environment(MailStore.self) private var store

    var body: some View {
        Form {
            Section {
                Toggle("Load images in emails", isOn: Bindable(store).loadImages)
            } footer: {
                Text("Off: pictures wait until you choose Load images on an email. Either way, nothing in an email can run code.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section {
                Toggle("Block email trackers", isOn: Bindable(store).blockTrackers)
            } footer: {
                Text("Takes out the invisible images senders (newsletters, sales tools, other read-receipt apps) use to see when and where you opened their email. Ordinary pictures and logos stay. Each email says how many were blocked.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

private struct TrackingSettings: View {
    @Environment(MailStore.self) private var store
    @AppStorage("trackByDefault") private var trackByDefault = false
    @State private var showingCode = false
    @State private var key = ""
    @State private var host = ""

    var body: some View {
        Form {
            Section {
                Toggle("Track new emails by default", isOn: $trackByDefault)
            } footer: {
                Text("Turn Track on for an email and you'll see when it's delivered, opened and clicked: hover or tap the drop for every open. Apple Mail's pre-loading shows as Delivered, not Opened, and some company mail systems block it, so treat Opened as \"very likely\". Clicks are certain.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section {
                LabeledContent("Server") { TextField("Server", text: $host).multilineTextAlignment(.trailing).labelsHidden() }
                LabeledContent("Key") { SecureField("Paste the key", text: $key).multilineTextAlignment(.trailing).labelsHidden() }
            } header: {
                Text("Tracking server")
            } footer: {
                Text("Entered once and synced to your other devices through iCloud.").font(.footnote).foregroundStyle(.secondary)
            }
            #if os(macOS)
            Section {
                if showingCode {
                    HStack {
                        Spacer()
                        SetupQRCode(url: SetupLink(store: store).url)
                            .frame(width: 190, height: 190)
                            .padding(10)
                            .background(.white, in: RoundedRectangle(cornerRadius: 10))
                        Spacer()
                    }
                    Button("Hide QR Code") { showingCode = false }
                } else {
                    Button("Show QR Code") { showingCode = true }
                }
            } header: {
                Text("Set up your iPhone")
            } footer: {
                Text("Point your iPhone's Camera at the code and tap the Dew Mail link: it copies the tracking server and key, and your inbox, reading and privacy choices. The code includes your tracking key, so only show it to your own phone. Sign in to Gmail on the iPhone itself.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            #endif
        }
        .formStyle(.grouped)
        .onAppear { key = store.tracker.key; host = store.tracker.host }
        .onChange(of: key) { store.tracker.key = key }
        .onChange(of: host) { store.tracker.host = host.trimmingCharacters(in: .whitespaces) }
    }
}

private struct ShortcutsSettings: View {
    @Environment(MailStore.self) private var store
    private let groups = ShortcutsList.groups

    var body: some View {
        Form {
            Section {
                Toggle("Show shortcut keys on buttons", isOn: Bindable(store).showKeyHints)
            } footer: {
                Text("The little keys on Reply, Archive, Compose and the rest. They're all listed under the keyboard button too.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(groups, id: \.0) { group in
                Section(group.0) {
                    ForEach(group.1, id: \.0) { item in
                        LabeledContent(item.0) { Text(item.1).font(.system(.body, design: .rounded)).foregroundStyle(.secondary) }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}

/// Writing or changing a signature: plain text, or HTML with a live preview.
struct SignatureEditor: View {
    @Environment(MailStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State var signature: Signature
    @State private var text = ""
    @State private var html = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("Name", text: $signature.name).textFieldStyle(.roundedBorder)
            if signature.text != nil {
                TextEditor(text: $text)
                    .font(.system(size: 13))
                    .scrollContentBackground(.hidden)
                    .padding(8)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 8))
            } else {
                Text("Preview").font(.caption).foregroundStyle(.secondary)
                ScrollView { HTMLMessage(html: html, allowRemote: true).padding(10) }
                    .frame(minHeight: 100, maxHeight: 160)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 8))
                Text("HTML").font(.caption).foregroundStyle(.secondary)
                TextEditor(text: $html)
                    .font(.system(size: 11, design: .monospaced))
                    .autocorrectionDisabled()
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
        .frame(width: 520, height: signature.text == nil ? 480 : 340)
        #endif
        .onAppear { text = signature.text ?? ""; html = signature.html }
    }
}
