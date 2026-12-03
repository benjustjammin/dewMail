import SwiftUI
import Sparkle

@main
struct DewMailApp: App {
    @NSApplicationDelegateAdaptor private var appDelegate: AppDelegate
    @State private var store = MailStore()
    /// The download updates itself (Sparkle): it checks the feed in Info.plist daily and installs new versions in the
    /// background, ready the next time Dew Mail opens. Off in sample-mode runs (screenshots and testing).
    private let updater = SPUStandardUpdaterController(startingUpdater: !MailStore.sampleOnly, updaterDelegate: nil,
                                                       userDriverDelegate: nil)

    var body: some Scene {
        Window("Dew Mail", id: "main") {
            MailWindow().environment(store)
                .onAppear { appDelegate.store = store }
                .modifier(HandoffModifier(store: store))
                .frame(minWidth: 900, minHeight: 520)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1280, height: 800)
        .commands {
            MailCommands(store: store)
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") { updater.checkForUpdates(nil) }
            }
        }

        // Writing an email (or a reply popped out of the conversation): its own window, sized as you like, with the
        // inbox still usable beside it.
        Window("New Email", id: "compose") { ComposeWindow().environment(store) }
            // Opens at the size the compose needs at the current text size (within the screen); can't be shrunk past
            // where Send would be cut off.
            .defaultWindowPlacement { content, context in
                let ideal = content.sizeThatFits(.unspecified)
                let screen = context.defaultDisplay.visibleRect.size
                return WindowPlacement(size: CGSize(width: min(ideal.width, screen.width * 0.9),
                                                    height: min(ideal.height, screen.height * 0.9)))
            }
            .windowResizability(.contentMinSize)
            .windowToolbarStyle(.unifiedCompact)
            .restorationBehavior(.disabled)   // never reopened empty at launch

        // A conversation popped out of the pane into its own window.
        WindowGroup("Conversation", id: "conversation", for: String.self) { $id in
            if let id { ConversationWindow(id: id).environment(store) }
        }
        .defaultSize(width: 760, height: 820)
        .windowToolbarStyle(.unifiedCompact)

        Settings { SettingsView().environment(store) }
    }
}

/// A slim top bar (window buttons, the mailbox tabs centred, actions on the right), the inbox, and the open
/// conversation in a pane beside it.
struct MailWindow: View {
    @Environment(MailStore.self) private var store
    @Environment(\.openSettings) private var openSettings
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    @FocusState private var searchFocused: Bool
    @State private var showingShortcuts = false

    var body: some View {
        @Bindable var store = store
        VStack(spacing: 0) {
            ZStack {
                // The search in the middle (⌘K, or ⌘F); Settings on the right. The mailboxes and actions sit with
                // the title below.
                SearchField(focus: $searchFocused, hint: "⌘K").frame(maxWidth: 440)
                    .padding(.horizontal, 120)
                Button("") { searchFocused = true }.keyboardShortcut("k").hidden().frame(width: 0)
                Button("") { searchFocused = true }.keyboardShortcut("f").hidden().frame(width: 0)
                HStack(spacing: 2) {
                    Spacer()
                    Button { showingShortcuts.toggle() } label: {
                        Image(systemName: "keyboard").font(.dm(size: 13)).frame(width: 30, height: 30)
                    }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help("Keyboard shortcuts (⌘/)")
                    .keyboardShortcut("/", modifiers: .command)
                    .popover(isPresented: $showingShortcuts, arrowEdge: .bottom) { ShortcutsList() }
                    SettingsLink { Image(systemName: "gearshape").font(.dm(size: 13)).frame(width: 30, height: 30) }
                        .buttonStyle(.plain).foregroundStyle(.secondary).help("Settings (⌘,)")
                }
            }
            .padding(.leading, 80)   // clear of the window buttons
            .padding(.trailing, 14)
            .frame(height: 50)
            .background(TitleBarArea())   // drag to move the window; double-click to zoom (as System Settings says)
            GeometryReader { window in
                HStack(spacing: 0) {
                    // The list takes its new width at once (animating it re-wraps every row as it goes).
                    InboxView()
                        .transaction { $0.animation = nil }
                    if let thread = store.selected {
                        Divider()
                        // Half the window, but no wider than the email's reading width: the list has the rest.
                        ThreadView(thread: thread)
                            .id(thread.id)   // each conversation starts folded and scrolled to the top
                            .frame(width: min(max(window.size.width * 0.5, 440), window.size.width - 360,
                                              ThreadView.readingWidth))
                            .transition(.opacity)
                    }
                }
                .animation(.snappy(duration: 0.2), value: store.selectedID == nil)
                .onChange(of: window.size.width, initial: true) { TextScale.shared.fit(width: window.size.width) }
            }
        }
        .background(Theme.background)
        .ignoresSafeArea(edges: .top)
        .onAppear { installEventMonitors() }
        .onAppear {
            // The window shouldn't open typing into search (it's the first text field); ⌘K or a click puts you there.
            DispatchQueue.main.async { searchFocused = false; NSApp.keyWindow?.makeFirstResponder(nil) }
            AppIconChoice.current.apply()   // the Dock shows the chosen icon (and the Dock plug-in learns it)
            AppearanceChoice.current.apply()   // light, dark or as the system is
            if UserDefaults.standard.bool(forKey: "DewMailSettings") { openSettings() }   // debug: screenshots
            if let id = UserDefaults.standard.string(forKey: "DewMailPopOut") { openWindow(id: "conversation", value: id) }   // debug
        }
        .onChange(of: store.unreadCount) { store.updateBadge() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in store.lookedAtInbox() }
        .overlay(alignment: .bottom) { UndoBar().padding(.bottom, 18) }
        .animation(.snappy(duration: 0.2), value: store.pending.count)
        .onChange(of: store.isComposing, initial: true) {
            if store.isComposing { openWindow(id: "compose") } else { dismissWindow(id: "compose") }
        }
        .alert("Couldn't reach Gmail", isPresented: Binding(get: { store.error != nil && !store.isLoading }, set: { if !$0 { store.error = nil } })) {
            Button("OK") { store.error = nil }
        } message: { Text(store.error ?? "") }
    }
}

extension MailWindow {
    /// Two-finger swipes over an email (the trackpad's sideways scroll) swipe it; Esc closes the open email and goes
    /// back to the list (a menu shortcut alone misses Esc when the email's web view has the keyboard).
    func installEventMonitors() {
        guard !EventMonitors.installed else { return }
        EventMonitors.installed = true
        let store = self.store
        // Monitors run on the main thread; only a yes/no ("handled it, swallow the event") crosses back, not the event.
        NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
            let handled = MainActor.assumeIsolated { EventMonitors.scroll(event, store: store) }
            return handled ? nil : event
        }
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let handled = MainActor.assumeIsolated { () -> Bool in
                guard event.keyCode == 53, event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty,
                      store.draft == nil else { return false }
                if !store.picked.isEmpty { store.clearPicked(); return true }   // Esc: stop picking first
                guard store.selectedID != nil,
                      let window = event.window, window.attachedSheet == nil, window.sheetParent == nil,
                      !(window.firstResponder is NSTextView) else { return false }   // typing: Esc is the field's
                withAnimation(.snappy(duration: 0.2)) { store.selectedID = nil }
                return true
            }
            return handled ? nil : event
        }
    }
}

@MainActor
private enum EventMonitors {
    static var installed = false
    /// The row a trackpad swipe started on, and whether this gesture turned out sideways.
    static var row: MailThread.ID?
    static var sideways: Bool?
    static var total: CGFloat = 0

    /// Whether the event was a swipe on an email (and is used up).
    static func scroll(_ event: NSEvent, store: MailStore) -> Bool {
        guard event.hasPreciseScrollingDeltas else { return false }   // a mouse wheel just scrolls
        if event.phase == .began {
            row = store.hoveredID
            sideways = nil
            total = 0
        }
        if !event.momentumPhase.isEmpty { return sideways == true }   // the coast after a swipe
        guard let row else { return false }
        if sideways == nil, event.phase == .changed || event.phase == .began {
            if abs(event.scrollingDeltaX) + abs(event.scrollingDeltaY) > 2 {
                sideways = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) * 1.3
            }
        }
        guard sideways == true else { return false }
        // Natural scrolling: the row follows your fingers.
        total += event.scrollingDeltaX * (event.isDirectionInvertedFromDevice ? 1 : -1)
        if event.phase == .ended || event.phase == .cancelled {
            store.endSwipe()
            self.row = nil
        } else {
            store.swipe(row, by: total)
        }
        return true
    }
}

/// Keys: J/K next/previous (opening each beside the list), E archive, S star, R reply, C compose, Esc closes.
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
            // Single keys are for reading (on the email under the pointer, or the open one); while you're writing
            // they're just letters.
            Group {
                Button("Next") { store.move(1) }.keyboardShortcut("j", modifiers: [])
                Button("Previous") { store.move(-1) }.keyboardShortcut("k", modifiers: [])
                Divider()
                Button("Reply") {
                    guard let thread = store.actionTarget else { return }
                    if store.selectedID != thread.id { store.open(thread) }   // the reply opens under its conversation
                    store.compose(replyingTo: thread)
                }
                .keyboardShortcut("r", modifiers: [])
                Button("Reply All") {
                    guard let thread = store.actionTarget else { return }
                    if store.selectedID != thread.id { store.open(thread) }
                    store.compose(replyingTo: thread, all: true)
                }
                .keyboardShortcut("a", modifiers: [])
                Button("Forward") { if let thread = store.actionTarget { store.forward(thread) } }.keyboardShortcut("f", modifiers: [])
                // With several picked, these act on them all.
                Button(store.actionTarget.map { store.archiveLabel($0).title } ?? "Archive") { store.archive(store.actionIDs) }.keyboardShortcut("e", modifiers: [])
                Button("Star") { store.toggleStar(store.actionIDs) }.keyboardShortcut("s", modifiers: [])
                Button("Mark as Unread") {
                    if store.picked.isEmpty { if let id = store.actionTargetID { store.markUnread(id) } } else { store.toggleRead(store.actionIDs) }
                }
                .keyboardShortcut("u", modifiers: [])
                Button("Report Spam") { store.reportSpam(store.actionIDs) }
                Button("Mark All as Read") { store.markAllRead() }
                Button(store.actionTarget.map { store.deleteLabel($0) } ?? "Delete") { store.delete(store.actionIDs) }.keyboardShortcut(.delete, modifiers: [])
            }
            .disabled(store.draft != nil || store.searchFocused)   // writing or searching: letters are for typing
            Button("Close Conversation") { store.selectedID = nil }.keyboardShortcut(.escape, modifiers: [])
                .disabled(store.draft != nil || store.searchFocused)
        }
    }
}

/// Behind the top bar: works like a real title bar. Dragging moves the window; double-clicking does what System
/// Settings › Desktop & Dock › "Double-click a window's title bar to" says (zoom by default, or minimise, or nothing).
struct TitleBarArea: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Area() }
    func updateNSView(_ view: NSView, context: Context) {}

    final class Area: NSView {
        override var mouseDownCanMoveWindow: Bool { false }

        override func mouseDown(with event: NSEvent) {
            guard let window else { return }
            if event.clickCount == 2 {
                switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
                case "Minimize": window.performMiniaturize(nil)
                case "None": break
                default: window.performZoom(nil)   // "Maximize"/"Fill", and the default
                }
            } else {
                window.performDrag(with: event)
            }
        }
    }
}

/// Quitting with a send or delete still in its undo time: do it first, then quit.
final class AppDelegate: NSObject, NSApplicationDelegate {
    var store: MailStore?

    /// SwiftUI keeps a single-window scene's window (the main window, Compose) out of the Window menu, and so out of
    /// the Dock's right-click list too. Each of Dew Mail's windows is listed there as it comes forward (not Settings).
    func applicationDidFinishLaunching(_ notification: Notification) {
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didBecomeMainNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { note in
                guard let window = note.object as? NSWindow else { return }
                MainActor.assumeIsolated { Self.list(window) }
            }
        }
        DispatchQueue.main.async { NSApp.windows.forEach(Self.list) }   // the main window, already open
    }

    @MainActor private static func list(_ window: NSWindow) {
        guard window.isExcludedFromWindowsMenu, window.canBecomeMain, !window.title.isEmpty,
              !(window.identifier?.rawValue.localizedCaseInsensitiveContains("settings") ?? false) else { return }
        window.isExcludedFromWindowsMenu = false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let store, !store.pending.isEmpty else { return .terminateNow }
        Task { @MainActor in
            await store.flushPending()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

/// The compose window. Closing it with the window's own button keeps the draft, like Close; when Dew Mail closes it
/// (sent, or a reply going back into its conversation) the draft is already taken care of.
struct ComposeWindow: View {
    @Environment(MailStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Group {
            if store.draft != nil { ComposeView() } else { Color.clear }
        }
        .navigationTitle(title)
        .onAppear { if store.draft == nil { dismiss() } }
        .onDisappear {
            guard store.isComposing else { return }   // Dew Mail closed it
            store.closeDraft()
        }
    }

    private var title: String {
        guard let draft = store.draft else { return "New Email" }
        if !draft.subject.isEmpty { return draft.subject }
        return draft.replyTo != nil ? "Reply" : draft.forwardOf != nil ? "Forward" : "New Email"
    }
}
