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

/// iPhone and iPad: the same overview; tapping a conversation opens it.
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
            .refreshable { await store.refresh() }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { store.showsSettings = true } label: { Image(systemName: "gearshape") }.accessibilityLabel("Settings")
                }
            }
            .navigationDestination(for: MailThread.ID.self) { id in
                if let thread = store.threads.first(where: { $0.id == id }) { ThreadView(thread: thread) }
            }
        }
        .sheet(isPresented: $store.isComposing) { NavigationStack { ComposeView() } }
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
