import SwiftUI
import BackgroundTasks

@main
struct DewMailApp: App {
    @State private var store = MailStore()
    @Environment(\.scenePhase) private var phase
    nonisolated static let refreshTask = "com.automate.dewmail.refresh"

    var body: some Scene {
        WindowGroup {
            PhoneMail().environment(store)
        }
        .onChange(of: phase) { if phase == .background { Self.scheduleRefresh() } }
        // Now and then (iOS decides when, from minutes to hours), check for opens and clicks while Dew Mail is closed.
        .backgroundTask(.appRefresh(Self.refreshTask)) {
            Self.scheduleRefresh()
            await store.checkTracking()
        }
    }

    nonisolated static func scheduleRefresh() {
        let request = BGAppRefreshTaskRequest(identifier: refreshTask)
        request.earliestBeginDate = .now.addingTimeInterval(15 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }
}

/// Picks the layout for the screen, like Dew: iPhone (a conversation opens full screen, Compose floats), iPhone Duo
/// folded (the same, with the buttons in the Duo's side column), and iPhone Duo open or iPad (the list and the
/// conversation side by side, like the Mac).
struct PhoneMail: View {
    @Environment(MailStore.self) private var store
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        @Bindable var store = store
        GeometryReader { proxy in
            // iPhone Duo puts the status bar in a strip down the side: a wide side inset, little top inset.
            let insets = proxy.safeAreaInsets
            let isDuo = (max(insets.leading, insets.trailing) >= 44 && insets.top < 20)
                || UserDefaults.standard.bool(forKey: "DewMailForceDuo")   // debug: simulator
            Group {
                if sizeClass == .regular {
                    WideMail()
                } else {
                    NarrowMail(isDuo: isDuo)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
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

/// The tabs under the top of the screen.
private struct TabsInset: ViewModifier {
    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .top) {
            ScrollView(.horizontal, showsIndicators: false) { MailboxTabs().padding(.horizontal, 18) }
                .padding(.vertical, 6)
                .background(Theme.background)
        }
    }
}

/// Compose, Refresh and Settings as toolbar buttons: on the Duo, iOS puts these in its side column.
private struct MailToolbar: ToolbarContent {
    let store: MailStore
    var compose = true

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            if compose {
                Button { store.compose() } label: { Label("Compose", systemImage: "square.and.pencil") }
            }
            Button { Task { await store.refresh() } } label: { Label("Refresh", systemImage: "arrow.clockwise") }
            Button { store.showsSettings = true } label: { Label("Settings", systemImage: "gearshape") }
        }
    }
}

/// iPhone and the folded Duo: the inbox; a conversation opens full screen, as in Newton.
private struct NarrowMail: View {
    @Environment(MailStore.self) private var store
    let isDuo: Bool
    @State private var path: [MailThread.ID] = []

    var body: some View {
        NavigationStack(path: $path) {
            InboxView { thread in
                store.open(thread)
                path = [thread.id]
            }
            .modifier(TabsInset())
            .overlay(alignment: .bottomTrailing) {
                // The Duo has Compose in its side column instead.
                if !isDuo { ComposeButton(compact: true).padding(22).shadow(radius: 8, y: 3) }
            }
            .refreshable { await store.refresh() }
            .toolbar {
                if isDuo {
                    MailToolbar(store: store)
                } else {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { store.showsSettings = true } label: { Image(systemName: "gearshape") }.accessibilityLabel("Settings")
                    }
                }
            }
            .toolbarBackground(Theme.background, for: .navigationBar)
            .navigationDestination(for: MailThread.ID.self) { id in
                if let thread = store.threads.first(where: { $0.id == id }) { ThreadView(thread: thread) }
            }
        }
    }
}

/// The open Duo and iPad: the list and the open conversation side by side, like the Mac.
private struct WideMail: View {
    @Environment(MailStore.self) private var store

    var body: some View {
        NavigationStack {
            GeometryReader { proxy in
                HStack(spacing: 0) {
                    InboxView()
                        .modifier(TabsInset())
                        .refreshable { await store.refresh() }
                        .frame(width: store.selected == nil ? proxy.size.width : max(proxy.size.width * 0.44, 320))
                    if let thread = store.selected {
                        Divider()
                        ThreadView(thread: thread, inPane: true)
                            .id(thread.id)
                            .transition(.move(edge: .trailing).combined(with: .opacity))
                    }
                }
                .animation(.snappy(duration: 0.2), value: store.selectedID == nil)
            }
            .background(Theme.background)
            .toolbar { MailToolbar(store: store) }
            .toolbarBackground(Theme.background, for: .navigationBar)
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}
