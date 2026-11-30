import SwiftUI

@main
struct DewMailApp: App {
    @State private var store = MailStore()

    var body: some Scene {
        Window("Dew Mail", id: "main") {
            MailWindow().environment(store)
                .frame(minWidth: 760, minHeight: 560)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1320, height: 820)
        .commands { MailCommands(store: store) }

        Settings { SettingsView().environment(store) }
    }
}

/// The overview (Orvia-style), with the open conversation beside it.
struct MailWindow: View {
    @Environment(MailStore.self) private var store

    var body: some View {
        @Bindable var store = store
        HSplitView {
            InboxView()
                .safeAreaPadding(.top, 26)   // clear of the window buttons
                .frame(minWidth: 520, idealWidth: 760)
            if let thread = store.selected {
                ThreadView(thread: thread)
                    .safeAreaPadding(.top, 20)
                    .frame(minWidth: 420, idealWidth: 560)
            }
        }
        .background(Theme.background)
        .ignoresSafeArea(edges: .top)
        .animation(.snappy(duration: 0.2), value: store.selectedID == nil)
        .sheet(isPresented: $store.isComposing) { NavigationStack { ComposeView() } }
        .alert("Couldn't reach Gmail", isPresented: Binding(get: { store.error != nil && !store.isLoading }, set: { if !$0 { store.error = nil } })) {
            Button("OK") { store.error = nil }
        } message: { Text(store.error ?? "") }
    }
}

/// Orvia-style keys: J/K next/previous, E archive, S star, R reply, C or ⌘N compose.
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
