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

/// iPhone and iPad: the same inbox with the tabs on top; a conversation opens full screen, as in Newton.
struct PhoneMail: View {
    @Environment(MailStore.self) private var store
    @State private var path: [MailThread.ID] = []

    var body: some View {
        @Bindable var store = store
        NavigationStack(path: $path) {
            InboxView { thread in
                store.open(thread)
                path = [thread.id]
            }
            .safeAreaInset(edge: .top) {
                ScrollView(.horizontal, showsIndicators: false) { MailboxTabs().padding(.horizontal, 18) }
                    .padding(.vertical, 6)
                    .background(Theme.background)
            }
            .overlay(alignment: .bottomTrailing) { ComposeButton(compact: true).padding(22).shadow(radius: 8, y: 3) }
            .refreshable { await store.refresh() }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { store.showsSettings = true } label: { Image(systemName: "gearshape") }.accessibilityLabel("Settings")
                }
            }
            .toolbarBackground(Theme.background, for: .navigationBar)
            .navigationDestination(for: MailThread.ID.self) { id in
                if let thread = store.threads.first(where: { $0.id == id }) { ThreadView(thread: thread) }
            }
        }
        .sheet(isPresented: $store.isComposing) { ComposeView() }
        .sheet(isPresented: $store.showsSettings) {
            NavigationStack {
                SettingsView().navigationTitle("Settings")
                    .toolbar { Button("Done") { store.showsSettings = false } }
            }
        }
        .alert("Couldn't reach Gmail", isPresented: Binding(get: { store.error != nil && !store.isLoading }, set: { if !$0 { store.error = nil } })) {
            Button("OK") { store.error = nil }
        } message: { Text(store.error ?? "") }
    }
}
