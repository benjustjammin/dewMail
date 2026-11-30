import SwiftUI

@main
struct DewMailApp: App {
    @State private var store = MailStore()

    var body: some Scene {
        WindowGroup {
            PhoneMail().environment(store)
        }
    }
}

/// iPhone: the list (Starred on top) with mailboxes in a menu, tapping into the conversation. iPad gets columns.
struct PhoneMail: View {
    @Environment(MailStore.self) private var store

    var body: some View {
        @Bindable var store = store
        NavigationSplitView {
            ThreadList()
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Menu {
                            Picker("Mailbox", selection: $store.mailbox) {
                                ForEach(Mailbox.allCases) { Label($0.title, systemImage: $0.symbol).tag($0) }
                            }
                            Divider()
                            Button("Settings", systemImage: "gearshape") { store.showsSettings = true }
                        } label: {
                            Image(systemName: "line.3.horizontal")
                        }
                    }
                    ToolbarItem(placement: .bottomBar) {
                        HStack {
                            Spacer()
                            Button { store.compose() } label: { Image(systemName: "square.and.pencil") }
                                .accessibilityLabel("New Email")
                        }
                    }
                }
        } detail: {
            if let thread = store.selected {
                ThreadView(thread: thread)
            } else {
                ContentUnavailableView("No email selected", systemImage: "envelope")
            }
        }
        .sheet(isPresented: $store.isComposing) { NavigationStack { ComposeView() } }
        .sheet(isPresented: $store.showsSettings) {
            NavigationStack {
                SettingsView().navigationTitle("Settings")
                    .toolbar { Button("Done") { store.showsSettings = false } }
            }
        }
        .refreshable { await store.refresh() }
        .alert("Couldn't reach Gmail", isPresented: Binding(get: { store.error != nil }, set: { if !$0 { store.error = nil } })) {
            Button("OK") { store.error = nil }
        } message: { Text(store.error ?? "") }
    }
}
