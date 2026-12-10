import SwiftUI
import UniformTypeIdentifiers

/// Settings, laid out like Dew's: a sidebar of pages on the Mac, a list of the same pages on iPhone. Grouped by who
/// a setting belongs to: Account (your Google account and read tracking, the same on every device), then how this
/// device's Dew Mail behaves (Inbox, Writing, Notifications, Appearance, Privacy, Downloads, Shortcuts).
struct SettingsView: View {
    @AppStorage("settingsTab") private var selection = "account"

    struct Page: Identifiable {
        let id: String
        let title: String
        let symbol: String
    }

    static let pages = [
        Page(id: "account", title: "Account", symbol: "person.crop.circle"),
        Page(id: "inbox", title: "Inbox", symbol: "tray"),
        Page(id: "writing", title: "Writing", symbol: "square.and.pencil"),
        Page(id: "notifications", title: "Notifications", symbol: "bell"),
        Page(id: "appearance", title: "Appearance", symbol: "paintbrush"),
        Page(id: "privacy", title: "Privacy", symbol: "hand.raised"),
        Page(id: "downloads", title: "Downloads", symbol: "arrow.down.circle"),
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
            // A stack, so a page can open another (Account › an account).
            NavigationStack {
                Self.page(selection).navigationTitle(Self.pages.first { $0.id == selection }?.title ?? "Account")
            }
            .id(selection)
        }
        .frame(width: 740, height: 580)
        #else
        List {
            Section {
                NavigationLink { Self.page("account").navigationTitle("Account") } label: {
                    Label("Account", systemImage: "person.crop.circle")
                }
            } footer: {
                Text("Your mail accounts (with their signatures) and read tracking: the same on all your devices.")
            }
            Section {
                ForEach(Self.pages.filter { $0.id != "account" && $0.id != "shortcuts" }) { page in
                    NavigationLink {
                        Self.page(page.id).navigationTitle(page.title)
                    } label: {
                        Label(page.title, systemImage: page.symbol)
                    }
                }
            } footer: {
                Text("How Dew Mail works on this iPhone.")
            }
        }
        #endif
    }

    @ViewBuilder static func page(_ id: String) -> some View {
        switch id {
        case "inbox": InboxSettings()
        case "writing": WritingSettings()
        case "notifications": NotificationSettings()
        case "appearance": AppearanceSettings()
        case "downloads": DownloadSettings()
        case "privacy": PrivacySettings()
        case "shortcuts": ShortcutsSettings()
        default: AccountSettings()
        }
    }
}

/// "Dew Mail 1.0 (Build 31)": which version this is, at the foot of Account.
private struct VersionNote: View {
    var body: some View {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "?"
        let build = info["CFBundleVersion"] as? String ?? "?"
        Text("Dew Mail \(version) (Build \(build))")
            .font(.footnote).foregroundStyle(.tertiary)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .center)
    }
}

/// A last line on per-device pages, so it's clear these aren't account-wide.
private struct ThisDeviceNote: View {
    var body: some View {
        #if os(macOS)
        Text("These settings are for Dew Mail on this Mac.").font(.footnote).foregroundStyle(.tertiary)
        #else
        Text("These settings are for Dew Mail on this iPhone.").font(.footnote).foregroundStyle(.tertiary)
        #endif
    }
}

/// Your Google account, its addresses, and read tracking: all account-wide (Gmail and iCloud keep them in step).
private struct AccountSettings: View {
    @Environment(MailStore.self) private var store
    @State private var key = ""
    @State private var host = ""
    @State private var showingCode = false
    @State private var addingAccount = false

    var body: some View {
        Form {
            AccountsSection(adding: $addingAccount)
            Section {
                LabeledContent("Server") { TextField("Server", text: $host).multilineTextAlignment(.trailing).labelsHidden() }
                LabeledContent("Key") { SecureField("Paste the key", text: $key).multilineTextAlignment(.trailing).labelsHidden() }
            } header: {
                Text("Read tracking")
            } footer: {
                Text("The server that records opens and clicks. Entered once; your other devices get it through iCloud.")
                    .font(.footnote).foregroundStyle(.secondary)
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
                Text("Point your iPhone's Camera at the code and tap the link: it copies the tracking server and key, and this Mac's inbox, reading and privacy choices. It includes your tracking key, so only show it to your own phone.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            #endif
            #if os(macOS)
            Section { UpdateSettingsRow() } footer: { VersionNote() }
            #else
            Section { } footer: { VersionNote() }
            #endif
        }
        .formStyle(.grouped)
        .accountSheets(adding: $addingAccount, store: store)
        .onAppear { key = store.tracker.key; host = store.tracker.host }
        .onChange(of: key) { store.tracker.key = key }
        .onChange(of: host) { store.tracker.host = host.trimmingCharacters(in: .whitespaces) }
    }
}

private struct InboxSettings: View {
    @Environment(MailStore.self) private var store

    var body: some View {
        Form {
            Section {
                Toggle("Starred at the top", isOn: Bindable(store).starredOnTop)
                Toggle("Sent emails in the inbox", isOn: Bindable(store).sentInInbox)
                Toggle("Draft and scheduled markers", isOn: Bindable(store).showDraftsInList)
                Toggle("Filters on search results", isOn: Bindable(store).showUnreadFilter)
            } header: {
                Text("The list")
            } footer: {
                Text("With sent emails in the inbox, a conversation where you sent the last email stays in view, with its read status, until you archive it or they reply.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section {
                Picker("Order", selection: Bindable(store).newestFirst) {
                    Text("Oldest first").tag(false)
                    Text("Newest first").tag(true)
                }
                Toggle("Mark as read when archiving", isOn: Bindable(store).markReadOnArchive)
                Toggle("Open the next email after archiving or deleting", isOn: Bindable(store).opensNextAfterAction)
            } header: {
                Text("Conversations")
            } footer: {
                #if os(macOS)
                Text("Off: archiving or deleting the open email closes it and goes back to the inbox. On: the next one opens in its place.")
                    .font(.footnote).foregroundStyle(.secondary)
                #else
                Text("With the email beside the list (iPhone Duo opened out). Off: archiving or deleting it goes back to the inbox. On: the next one opens in its place.")
                    .font(.footnote).foregroundStyle(.secondary)
                #endif
            }
            Section {
                let list = store.senders.list
                if list.isEmpty {
                    Text("No one. Mute or block a sender from an email's reply menu, or by right-clicking a conversation (long press on iPhone).")
                        .font(.callout).foregroundStyle(.secondary)
                }
                ForEach(list, id: \.address) { item in
                    HStack {
                        Image(systemName: item.rule == .block ? "hand.raised.fill" : "bell.slash.fill")
                            .foregroundStyle(item.rule == .block ? Color.red : Color.secondary).frame(width: 20)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(item.address).lineLimit(1).truncationMode(.middle)
                            Text(item.rule == .block ? "Blocked" : "Muted").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(item.rule == .block ? "Unblock" : "Unmute") {
                            store.setRule(nil, for: Person(name: "", email: item.address))
                        }
                    }
                }
            } header: {
                Text("Blocked and muted")
            } footer: {
                Text("Blocked: their emails go straight to the Bin. Muted: their emails still arrive, without a notification, and don't count on the badge. The same on all your devices, Windows too (kept on your Dew server, so it works with any email provider).")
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
                Text("Two fingers sideways on the trackpad over an email; let go once the colour shows.")
                    .font(.footnote).foregroundStyle(.secondary)
                #else
                Text("Swipe an email sideways; let go once the colour shows.")
                    .font(.footnote).foregroundStyle(.secondary)
                #endif
            }
            Section { } footer: { ThisDeviceNote() }
        }
        .formStyle(.grouped)
    }
}

private struct WritingSettings: View {
    @Environment(MailStore.self) private var store
    @AppStorage("trackByDefault") private var trackByDefault = false

    var body: some View {
        Form {
            Section {
                Toggle("Track new emails", isOn: $trackByDefault)
                Picker("Undo send, archive and delete", selection: Bindable(store).undoSeconds) {
                    Text("Off").tag(0)
                    ForEach([5, 10, 20, 30], id: \.self) { Text("\($0) seconds").tag($0) }
                }
            } footer: {
                Text("Track starts on for each new email (you can turn it off as you write). Undo: Gmail isn't told about a send, archive or delete until the time's up.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section { } footer: {
                Text("Signatures are with each account now: Settings › Account, then choose the account.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

private struct NotificationSettings: View {
    @Environment(MailStore.self) private var store
    @State private var buttons = MailStore.NotificationButton.chosen

    var body: some View {
        Form {
            Section {
                Toggle("New emails", isOn: Bindable(store).notifyNewMail)
                #if os(iOS)
                if store.notifyNewMail {
                    Toggle("Straight away", isOn: Binding(get: { store.instantMail }, set: { on in Task { await store.setInstantMail(on) } }))
                }
                #endif
            } footer: {
                #if os(iOS)
                Text("Opens and clicks on tracked emails notify you if Notify me was on when you sent them. Straight away: your tracking server watches each account and alerts this iPhone as mail arrives, even when it's locked. For Google accounts, Google asks you to let it see emails' headers only (who from, the subject); for iCloud and other mailboxes it signs in with the app password, kept encrypted, and reads only the start of each new email for the alert.")
                    .font(.footnote).foregroundStyle(.secondary)
                #else
                Text("Opens and clicks on tracked emails notify you if Notify me was on when you sent them.")
                    .font(.footnote).foregroundStyle(.secondary)
                #endif
            }
            Section {
                ForEach(MailStore.NotificationButton.allCases) { button in
                    Toggle(isOn: Binding(get: { buttons.contains(button) }, set: { on in
                        if on { buttons.append(button) } else { buttons.removeAll { $0 == button } }
                        MailStore.NotificationButton.chosen = buttons
                    })) {
                        Label(button.title, systemImage: button.symbol)
                    }
                }
            } header: {
                Text("Alert buttons")
            } footer: {
                #if os(iOS)
                Text("What's offered when you press and hold a new-mail alert (or swipe it left and tap Options).")
                    .font(.footnote).foregroundStyle(.secondary)
                #else
                Text("What's offered under Options on a new-mail alert.").font(.footnote).foregroundStyle(.secondary)
                #endif
            }
            Section {
                Picker("App icon number", selection: Bindable(store).badgeCount) {
                    ForEach(MailStore.BadgeCount.allCases) { Text($0.title).tag($0) }
                }
            } footer: {
                Text("New emails only counts unread ones that arrived since you last had Dew Mail open.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section { } footer: { ThisDeviceNote() }
        }
        .formStyle(.grouped)
    }
}

private struct AppearanceSettings: View {
    @Environment(MailStore.self) private var store
    @State private var icon = AppIconChoice.current
    @State private var look = AppearanceChoice.current

    var body: some View {
        Form {
            Section {
                Picker("Appearance", selection: $look) {
                    ForEach(AppearanceChoice.allCases) { Text($0.title).tag($0) }
                }
                .onChange(of: look) { AppearanceChoice.current = look; look.apply() }
                Picker("Text size", selection: Bindable(TextScale.shared).choice) {
                    ForEach(TextScale.Choice.allCases) { Text($0.title).tag($0) }
                }
            } footer: {
                #if os(iOS)
                Text("On top of your iPhone's Text Size (Settings › Display & Brightness).").font(.footnote).foregroundStyle(.secondary)
                #endif
            }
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

/// Your signatures (synced through iCloud), as sections of the Writing page.
/// One account's signatures: which goes on new emails from it, editing, new ones, and importing Gmail's.
struct SignaturesSections: View {
    @Environment(MailStore.self) private var store
    @State private var editing: Signature?
    /// The account's addresses (lower case), its main address, and whether it's the main account.
    let addresses: Set<String>
    let isMain: Bool
    let accountEmail: String
    var canImport = false

    private var mine: [Signature] { store.signatures.signatures(for: addresses, isMain: isMain) }
    private var defaultID: Signature.ID? {
        isMain ? store.signatures.defaultID : store.signatures.defaultID(forAccount: accountEmail)
    }
    private func makeDefault(_ id: Signature.ID?) {
        if isMain { store.signatures.makeDefault(id) } else { store.signatures.makeDefault(id, forAccount: accountEmail) }
    }
    /// A new one belongs to this account (the main account's stay unmarked, as before).
    private var newEmail: String? { isMain ? nil : accountEmail }

    var body: some View {
        Group {
            Section {
                if mine.isEmpty {
                    Text("No signatures yet.").foregroundStyle(.secondary)
                }
                ForEach(mine) { signature in
                    let isDefault = defaultID == signature.id
                    HStack(spacing: 10) {
                        Button { makeDefault(isDefault ? nil : signature.id) } label: {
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
            } header: {
                Text("Signatures")
            } footer: {
                Text("The ticked one goes on new emails from this account (an address's own Gmail signature on emails from it). Pick another as you write. Synced through iCloud, so they're the same on all your devices.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section {
                Menu("New Signature") {
                    Button("Text") {
                        var signature = Signature.plain("Signature \(mine.count + 1)", text: "")
                        signature.email = newEmail
                        editing = signature
                    }
                    Button("HTML") { editing = Signature(name: "Signature \(mine.count + 1)", html: Self.starterHTML, email: newEmail) }
                }
                .menuStyle(.button)
                .buttonStyle(.borderless)
                .fixedSize()
                if canImport {
                    Button("Import from Gmail") { Task { await store.importGmailSignature() } }
                }
            }
        }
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
                    .font(.dm(size: 13))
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
                    .font(.dm(size: 11, design: .monospaced))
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
