import SwiftUI

@main
struct DewMailApp: App {
    @State private var store = MailStore()

    var body: some Scene {
        Window("Dew Mail", id: "main") {
            MailWindow().environment(store)
                .frame(minWidth: 900, minHeight: 560)
        }
        .defaultSize(width: 1240, height: 780)
        .commands { MailCommands(store: store) }

        Settings { SettingsView().environment(store) }
    }
}

/// Newton's three columns: mailboxes, the list (Starred on top), and the conversation.
struct MailWindow: View {
    @Environment(MailStore.self) private var store

    var body: some View {
        @Bindable var store = store
        NavigationSplitView {
            List(selection: Binding(get: { store.mailbox }, set: { if let box = $0 { store.mailbox = box; store.selectedID = nil } })) {
                ForEach(Mailbox.allCases) { box in
                    Label(box.title, systemImage: box.symbol)
                        .badge(box == .inbox ? store.unreadCount : 0)
                        .tag(box)
                }
            }
            .navigationSplitViewColumnWidth(min: 170, ideal: 190, max: 240)
            .safeAreaInset(edge: .bottom) { AccountFooter() }
            .toolbar {
                ToolbarItem {
                    Button { store.compose() } label: { Label("New Email", systemImage: "square.and.pencil") }
                        .help("New Email (⌘N)")
                }
            }
        } content: {
            ThreadList()
                .navigationSplitViewColumnWidth(min: 300, ideal: 360, max: 480)
        } detail: {
            if let thread = store.selected {
                ThreadView(thread: thread)
            } else {
                ContentUnavailableView("No email selected", systemImage: "envelope", description: Text("Pick a conversation, or press J and K to move through them."))
            }
        }
        .sheet(isPresented: $store.isComposing) { NavigationStack { ComposeView() } }
        .alert("Couldn't reach Gmail", isPresented: Binding(get: { store.error != nil }, set: { if !$0 { store.error = nil } })) {
            Button("OK") { store.error = nil }
        } message: { Text(store.error ?? "") }
    }
}

/// Bottom of the sidebar: who you're signed in as, or a Sign in button (sample mail until then).
struct AccountFooter: View {
    @Environment(MailStore.self) private var store

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if store.isSignedIn {
                HStack(spacing: 6) {
                    if store.isLoading { ProgressView().controlSize(.mini) }
                    Text(store.account ?? "").font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
            } else {
                Text("Sample mail").font(.system(size: 11)).foregroundStyle(.secondary)
                Button("Sign in with Google") { Task { await store.signIn() } }.controlSize(.small)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Orvia-style keys: J/K next/previous, E archive, S star, R reply, ⌘N new.
struct MailCommands: Commands {
    let store: MailStore

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Email") { store.compose() }.keyboardShortcut("n")
        }
        CommandGroup(after: .toolbar) {
            Button("Refresh") { Task { await store.refresh() } }.keyboardShortcut("r", modifiers: [.command, .shift])
        }
        CommandMenu("Message") {
            Button("Next") { store.move(1) }.keyboardShortcut("j", modifiers: [])
            Button("Previous") { store.move(-1) }.keyboardShortcut("k", modifiers: [])
            Divider()
            Button("Reply") { if let thread = store.selected { store.compose(replyingTo: thread) } }.keyboardShortcut("r", modifiers: [])
            Button("Archive") { if let id = store.selectedID { store.archive(id) } }.keyboardShortcut("e", modifiers: [])
            Button("Star") { if let id = store.selectedID { store.toggleStar(id) } }.keyboardShortcut("s", modifiers: [])
            Button("Mark as Unread") { if let id = store.selectedID { store.markUnread(id) } }.keyboardShortcut("u", modifiers: [.shift, .command])
        }
    }
}
