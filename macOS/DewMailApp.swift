import SwiftUI

@main
struct DewMailApp: App {
    @State private var store = MailStore()

    var body: some Scene {
        Window("Dew Mail", id: "main") {
            MailWindow().environment(store)
                .frame(minWidth: 720, minHeight: 520)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1100, height: 780)
        .commands { MailCommands(store: store) }

        Settings { SettingsView().environment(store) }
    }
}

/// One column, like Newton: a slim top bar (window buttons, the mailbox tabs centred, actions on the right) and the
/// inbox, where conversations open underneath their row.
struct MailWindow: View {
    @Environment(MailStore.self) private var store

    var body: some View {
        @Bindable var store = store
        VStack(spacing: 0) {
            ZStack {
                MailboxTabs()
                HStack(spacing: 4) {
                    Spacer()
                    Button { Task { await store.refresh() } } label: { Image(systemName: "arrow.clockwise").frame(width: 28, height: 28) }
                        .help("Refresh (⇧⌘R)")
                    Button { store.markAllRead() } label: { Image(systemName: "checkmark.circle").frame(width: 28, height: 28) }
                        .help("Mark all as read")
                    SettingsLink { Image(systemName: "gearshape").frame(width: 28, height: 28) }.help("Settings (⌘,)")
                    ComposeButton().padding(.leading, 4)
                }
                .buttonStyle(.plain)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
            }
            .padding(.leading, 80)   // clear of the window buttons
            .padding(.trailing, 14)
            .frame(height: 46)
            InboxView()
        }
        .background(Theme.background)
        .ignoresSafeArea(edges: .top)
        .sheet(isPresented: $store.isComposing) { ComposeView() }
        .alert("Couldn't reach Gmail", isPresented: Binding(get: { store.error != nil && !store.isLoading }, set: { if !$0 { store.error = nil } })) {
            Button("OK") { store.error = nil }
        } message: { Text(store.error ?? "") }
    }
}

/// Keys: J/K next/previous (opening each underneath), E archive, S star, R reply, C compose, Esc closes.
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
            Button("Close Conversation") { store.selectedID = nil }.keyboardShortcut(.escape, modifiers: [])
        }
    }
}
