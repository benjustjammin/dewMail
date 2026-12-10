import SwiftUI
import BackgroundTasks
import UserNotifications

@main
struct DewMailApp: App {
    @UIApplicationDelegateAdaptor private var appDelegate: AppDelegate
    @State private var store = MailStore()
    @Environment(\.scenePhase) private var phase
    nonisolated static let refreshTask = "com.automate.dewmail.refresh"

    var body: some Scene {
        WindowGroup {
            if let page = UserDefaults.standard.string(forKey: "DewMailSettingsPage") {
                // Debug: `-DewMailSettingsPage account` shows just that Settings page (screenshots).
                NavigationStack {
                    if page.hasPrefix("account:") {   // `account:` the main account, `account:<id>` another, `account:first`
                        let key = String(page.dropFirst(8))
                        AccountDetailView(key: key == "first" ? store.otherAccounts.first?.id ?? "" : key)
                    } else {
                        SettingsView.page(page).navigationTitle("Account")
                    }
                }
                .environment(store)
            } else {
                PhoneMail().environment(store)
                    .modifier(HandoffModifier(store: store))
            }
        }
        .onChange(of: phase) {
            if phase == .active { store.lookedAtInbox(); store.cameForward() }
            guard phase == .background else { return }
            Self.scheduleRefresh()
            // A send or delete still in its undo time goes now (iOS gives a little time to finish).
            let task = UIApplication.shared.beginBackgroundTask()
            Task { @MainActor in
                await store.flushPending()
                UIApplication.shared.endBackgroundTask(task)
            }
        }
        // Now and then (iOS decides when, from minutes to hours), check for opens and clicks while Dew Mail is closed.
        .backgroundTask(.appRefresh(Self.refreshTask)) {
            Self.scheduleRefresh()
            await store.backgroundCheck()
        }
    }

    nonisolated static func scheduleRefresh() {
        let request = BGAppRefreshTaskRequest(identifier: refreshTask)
        request.earliestBeginDate = .now.addingTimeInterval(15 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }
}

/// Listens for notification taps from the very start (iOS hands over the tap that opened Dew Mail only to a listener
/// that's there before launching finishes), and registers for pushed alerts from the tracking server.
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, willFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = NotificationPresenter.shared
        return true
    }

    /// Asks for this iPhone's push address (each launch: it can change), for alerts from the tracking server.
    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        if !MailStore.sampleOnly { application.registerForRemoteNotifications() }
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken token: Data) {
        Task { await Tracker.registerDevice(token) }
    }

    /// A silent push from the tracking server: conversations dealt with elsewhere (read, archived, deleted on the Mac
    /// or in Gmail). Their alerts come off the lock screen, then a quick refresh puts the badge right.
    /// The push's contents (not safe to pass between threads) are read here, straight away on the main thread; only
    /// the conversation IDs (plain strings) go on into the work that follows.
    func application(_ application: UIApplication, didReceiveRemoteNotification info: [AnyHashable: Any],
                     fetchCompletionHandler done: @escaping (UIBackgroundFetchResult) -> Void) {
        guard let gone = info["tidy"] as? [String], !gone.isEmpty else { return done(.noData) }
        let threads = Set(gone)
        Task {
            let center = UNUserNotificationCenter.current()
            let old = await center.deliveredNotifications()
                .filter { threads.contains($0.request.content.userInfo["thread"] as? String ?? "") }
                .map(\.request.identifier)
            center.removeDeliveredNotifications(withIdentifiers: old)
            await MailStore.current?.refresh()
            done(.newData)
        }
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        UserDefaults.standard.set(false, forKey: "pushRegistered")   // the app's own alerts carry on
    }
}

/// Picks the layout for the screen, like Dew: iPhone (a conversation opens full screen, Compose floats), and the
/// iPhone Duo folded (the same) or open (the list and the conversation side by side). On the Duo the buttons live in
/// its side column, under the clock: the mailboxes above Compose, Refresh and Settings; in a conversation, Back above
/// Reply, Archive, Star, Unread and Delete.
/// "Loading…" for a tapped notification's email that isn't here yet (or Try Again if it couldn't be fetched).
private struct OpeningPlaceholder: View {
    @Environment(MailStore.self) private var store
    let id: MailThread.ID

    var body: some View {
        VStack(spacing: 14) {
            if store.openingFailed == id {
                Image(systemName: "wifi.exclamationmark").font(.system(size: 34)).foregroundStyle(.secondary)
                Text("Couldn't load this email").font(.dm(size: 17, weight: .semibold))
                Text("Check your connection and try again.").font(.dm(size: 14)).foregroundStyle(.secondary)
                Button("Try Again") { store.retryOpening() }.buttonStyle(.borderedProminent)
            } else {
                ProgressView()
                Text("Loading…").font(.dm(size: 14)).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.background.ignoresSafeArea())
    }
}

struct PhoneMail: View {
    @Environment(MailStore.self) private var store
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var path: [MailThread.ID] = []
    @Environment(\.scenePhase) private var scenePhase
    /// A setup link from the Mac's QR code, waiting for you to say yes.
    @State private var setup: SetupLink?

    /// A conversation asked for (a tapped notification): full screen on the iPhone and the folded Duo.
    private func showRequested(_ when: String) {
        guard let id = store.requestedThread else { return }
        TapLog.note("showing \(id)\(when) (size class \(sizeClass == .regular ? "regular" : sizeClass == .compact ? "compact" : "unknown"), path was \(path.count))")
        if sizeClass != .regular { path = [id] }
        store.requestedThread = nil
    }

    var body: some View {
        @Bindable var store = store
        GeometryReader { proxy in
            // iPhone Duo puts the status bar in a strip down the side: a wide side inset, little top inset.
            let safe = proxy.safeAreaInsets
            let isDuo = (max(safe.leading, safe.trailing) >= 44 && safe.top < 20)
                || UserDefaults.standard.bool(forKey: "DewMailForceDuo")   // debug: simulator
            let wide = sizeClass == .regular
            Group {
                if wide {
                    WideMail(isDuo: isDuo)
                } else {
                    NarrowMail(isDuo: isDuo, path: $path)
                }
            }
            .environment(\.duoLayout, isDuo)
            .frame(width: proxy.size.width, height: proxy.size.height)
            // The warm page right to the edges (under the Duo's side column, the top and the bottom bar).
            .background(Theme.background.ignoresSafeArea())
            // The side column's buttons, anchored to the bottom of the strip (it's on the left in landscape).
            .overlay(alignment: safe.leading > safe.trailing ? .bottomLeading : .bottomTrailing) {
                if isDuo {
                    let leading = safe.leading > safe.trailing
                    let strip = leading ? safe.leading : safe.trailing
                    // The mailboxes are in a centred bar at the bottom (folded or open); the column has the actions.
                    DuoColumn(thread: wide || !path.isEmpty ? store.selected : nil, showsMailboxes: false, canPopOut: wide) {
                        path = []
                        store.selectedID = nil
                    }
                    .frame(width: max(strip, 56))
                    .offset(x: leading ? -strip : strip, y: max(safe.bottom - 20, 0))
                    .padding(.bottom, 8)
                }
            }
        }
        .overlay(alignment: .bottom) { UndoBar().padding(.bottom, 78) }   // above the mailbox bar
        .animation(.snappy(duration: 0.2), value: store.pending.count)
        // Swiping the sheet away keeps the draft, like Close.
        .sheet(isPresented: $store.isComposing, onDismiss: { if store.draft != nil { store.closeDraft() } }) { ComposeView() }
        .sheet(isPresented: $store.showsSettings) {
            NavigationStack {
                // Debug: `-DewMailSettingsPage account` opens straight on a page (screenshots).
                SettingsView().navigationTitle("Settings")
                    .toolbar { Button("Done") { store.showsSettings = false } }
            }
        }
        .onChange(of: store.unreadCount) { store.updateBadge() }
        .onAppear { AppearanceChoice.current.apply() }   // light, dark or as the system is
        .onAppear {   // one asked for at launch (sample mode's -DewMailOpen)
            if let id = store.requestedThread { TapLog.note("showing \(id) at launch") }
            if let id = store.requestedThread, sizeClass != .regular { path = [id] }
            store.requestedThread = nil
        }
        // A notification was tapped: show its conversation (full screen on the iPhone and folded Duo).
        .onChange(of: store.requestedThread) { showRequested("") }
        // In case the request came while the screen wasn't listening (Dew Mail still coming to the front).
        .onChange(of: scenePhase) { if scenePhase == .active { showRequested(" on becoming active") } }
        .onOpenURL { url in setup = SetupLink(url: url) }
        .alert("Use your Mac's settings?", isPresented: Binding(get: { setup != nil }, set: { if !$0 { setup = nil } })) {
            Button("Use Them") { setup?.apply(to: store); setup = nil }
            Button("Cancel", role: .cancel) { setup = nil }
        } message: {
            Text("Read tracking (\(setup?.host ?? "")) and your inbox, reading and privacy choices will be set to match the Mac.")
        }
        .alert("Couldn't reach Gmail", isPresented: Binding(get: { store.error != nil && !store.isLoading }, set: { if !$0 { store.error = nil } })) {
            Button("OK") { store.error = nil }
        } message: { Text(store.error ?? "") }
    }
}

/// The mailbox tabs under the top of the screen (iPhone; on the Duo they're in the side column).
private struct TabsInset: ViewModifier {
    let show: Bool
    /// Room above the title when the tabs aren't here (the Duo has no top safe area).
    var spacer: CGFloat = 22

    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .top) {
            if show {
                ScrollView(.horizontal, showsIndicators: false) { MailboxTabs().padding(.horizontal, 18) }
                    .padding(.vertical, 6)
                    .background(Theme.background)
            } else {
                // The Duo has no top bar or top safe area, so give the title room from the screen's edge.
                Theme.background.frame(height: spacer)
            }
        }
    }
}

/// iPhone and the folded Duo: the inbox; a conversation opens full screen, as in Newton.
private struct NarrowMail: View {
    @Environment(MailStore.self) private var store
    let isDuo: Bool
    @Binding var path: [MailThread.ID]

    var body: some View {
        NavigationStack(path: $path) {
            InboxView(onOpen: { thread in
                store.open(thread)
                path = [thread.id]
            }, titleAccessory: isDuo ? nil : AnyView(
                HStack(spacing: 10) {
                    Button { withAnimation(.snappy(duration: 0.2)) { store.showsSearch.toggle() } } label: {
                        Image(systemName: "magnifyingglass").font(.dm(size: 17, weight: .medium)).frame(width: 40, height: 40)
                    }
                    .buttonStyle(.plain)
                    .modifier(GlassCapsule())
                    .accessibilityLabel("Search")
                    if !store.labels.isEmpty {
                        LabelsMenu { Image(systemName: store.shownLabel == nil ? "tag" : "tag.fill").font(.dm(size: 17, weight: .medium)).frame(width: 40, height: 40) }
                            .modifier(GlassCapsule())
                    }
                    Button { store.showsSettings = true } label: {
                        Image(systemName: "gearshape").font(.dm(size: 17, weight: .medium)).frame(width: 40, height: 40)
                    }
                    .buttonStyle(.plain)
                    .modifier(GlassCapsule())
                    .accessibilityLabel("Settings")
                }
            ))
            .modifier(TabsInset(show: false, spacer: isDuo ? 22 : 6))
            // iPhone: the mailboxes in a floating bar at the bottom, with Compose beside it (the Duo has its column).
            // The folded Duo has the bar too (its side column only has room for the actions), without Compose.
            .safeAreaInset(edge: .bottom) {
                HStack(alignment: .center) {
                    if isDuo {
                        // Centred (Compose is in the side column).
                        Spacer(minLength: 0)
                        MailboxBar()
                        Spacer(minLength: 0)
                    } else {
                        MailboxBar()
                        Spacer(minLength: 12)
                        ComposeButton(compact: true).shadow(color: .black.opacity(0.2), radius: 8, y: 3)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 4)
            }
            .refreshable { await store.refresh() }
            .toolbar(.hidden, for: .navigationBar)
            .background(Theme.background.ignoresSafeArea())
            .toolbarBackground(Theme.background, for: .navigationBar)
            .navigationDestination(for: MailThread.ID.self) { id in
                if let thread = store.threads.first(where: { $0.id == id }) {
                    ThreadView(thread: thread)
                        .toolbar(isDuo ? .hidden : .automatic, for: .navigationBar)
                } else {
                    OpeningPlaceholder(id: id)   // a tapped notification's email, still on its way
                }
            }
        }
        .onChange(of: path) { if path.isEmpty { store.selectedID = nil } }
        // Archived, deleted or moved: back to the list, where the Undo bar shows.
        .onChange(of: store.leftConversation) { path = [] }
        .onAppear { store.advancesAfterAction = false }
        .onDisappear { store.advancesAfterAction = true }   // opened out (Duo): the next one opens beside the list
    }
}

/// The open Duo (and iPad): the list and the open conversation side by side, like the Mac.
private struct WideMail: View {
    @Environment(MailStore.self) private var store
    let isDuo: Bool

    var body: some View {
        NavigationStack {
            GeometryReader { proxy in
                HStack(spacing: 0) {
                    InboxView()
                        .modifier(TabsInset(show: !isDuo))
                        // The open Duo: the mailboxes in a centred bar at the bottom of the list.
                        .safeAreaInset(edge: .bottom) {
                            if isDuo {
                                HStack { Spacer(minLength: 0); MailboxBar(); Spacer(minLength: 0) }.padding(.bottom, 4)
                            }
                        }
                        .refreshable { await store.refresh() }
                        .frame(width: store.selected == nil ? proxy.size.width
                               : store.poppedOut ? 0 : max(proxy.size.width * 0.44, 320))
                        .opacity(store.selected != nil && store.poppedOut ? 0 : 1)
                    if let thread = store.selected {
                        if !store.poppedOut { Divider() }
                        ThreadView(thread: thread, inPane: true, inWindow: store.poppedOut)
                            .id(thread.id)
                            .transition(.move(edge: .trailing).combined(with: .opacity))
                    }
                }
                .animation(.snappy(duration: 0.2), value: store.selectedID == nil)
                .animation(.snappy(duration: 0.25), value: store.poppedOut)
            }
            .background(Theme.background.ignoresSafeArea())
            .toolbar {
                if !isDuo {
                    ToolbarItemGroup(placement: .primaryAction) {
                        Button { store.compose() } label: { Label("Compose", systemImage: "square.and.pencil") }
                        Button { Task { await store.refresh() } } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                        Button { store.showsSettings = true } label: { Label("Settings", systemImage: "gearshape") }
                    }
                }
            }
            .toolbar(isDuo ? .hidden : .automatic, for: .navigationBar)
            .toolbarBackground(Theme.background, for: .navigationBar)
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

/// The Duo's side column: two glass capsules, anchored to the bottom. In the inbox, the mailboxes above Compose,
/// Refresh and Settings; in a conversation, Back above its actions.
private struct DuoColumn: View {
    @Environment(MailStore.self) private var store
    let thread: MailThread?
    /// The open Duo has room for the mailboxes here; folded, they're in a bar at the bottom of the screen.
    var showsMailboxes = true
    /// Open Duo: the conversation can fill the screen.
    var canPopOut = false
    let back: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            if let thread {
                // On its own, Back is a circle the width of the capsules (a one-button capsule is an oval).
                control("Back", "chevron.backward", action: back)
                    .frame(width: 52, height: 52)
                    .modifier(GlassCapsule())
                capsule {
                    if canPopOut {
                        control(store.poppedOut ? "Show the List" : "Pop Out", store.poppedOut
                                ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right") {
                            store.poppedOut.toggle()
                        }
                    }
                    // Tap to reply; hold for Reply All.
                    Menu {
                        if store.canReplyAll(thread) {
                            Button("Reply All", systemImage: "arrowshape.turn.up.left.2") { store.compose(replyingTo: thread, all: true) }
                        }
                    } label: {
                        Image(systemName: "arrowshape.turn.up.left").frame(width: 44, height: 44).contentShape(Rectangle())
                    } primaryAction: { store.compose(replyingTo: thread) }
                    .buttonStyle(.plain).foregroundStyle(.primary).accessibilityLabel("Reply")
                    control("Forward", "arrowshape.turn.up.right") { store.forward(thread) }
                    control(store.archiveLabel(thread).title, store.archiveLabel(thread).symbol) { store.archive(thread.id) }
                    control(thread.isStarred ? "Unstar" : "Star", thread.isStarred ? "star.fill" : "star",
                            tint: thread.isStarred ? .orange : nil) { store.toggleStar(thread.id) }
                    control("Mark as Unread", "envelope.badge") { store.markUnread(thread.id); back() }
                    control(store.deleteLabel(thread), "trash", tint: .red) { store.delete(thread.id) }
                }
            } else {
                if showsMailboxes { capsule {
                    ForEach(Mailbox.allCases) { box in
                        let selected = store.mailbox == box
                        Button { store.show(box) } label: {
                            Image(systemName: selected ? box.symbol + ".fill" : box.symbol)
                                .frame(width: 44, height: 44)
                                .background(selected ? Color.primary.opacity(0.08) : .clear, in: Circle())
                                .overlay(alignment: .topTrailing) {
                                    if box == .inbox, store.unreadCount > 0 {
                                        Text("\(min(store.unreadCount, 99))")
                                            .font(.dm(size: 10, weight: .bold)).foregroundStyle(.white)
                                            .padding(.horizontal, 4).frame(minWidth: 16, minHeight: 16)
                                            .background(Theme.unread, in: Capsule())
                                            .offset(x: 2, y: 2)
                                    }
                                }
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(selected ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                        .accessibilityLabel(box.title)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                } }
                capsule {
                    control("Compose", "square.and.pencil") { store.compose() }
                    control("Search", "magnifyingglass") { withAnimation(.snappy(duration: 0.2)) { store.showsSearch.toggle() } }
                    if !store.labels.isEmpty {
                        LabelsMenu { Image(systemName: store.shownLabel == nil ? "tag" : "tag.fill").frame(width: 44, height: 44).contentShape(Rectangle()) }
                    }
                    control("Refresh", "arrow.clockwise") { Task { await store.refresh() } }
                    control("Settings", "gearshape") { store.showsSettings = true }
                }
            }
        }
        .font(.dm(size: 19, weight: .medium))
        .animation(.snappy(duration: 0.2), value: thread?.id)
    }

    private func capsule<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing: 4) { content() }
            .padding(.vertical, 8)
            .frame(width: 52)
            .modifier(GlassCapsule())
    }

    private func control(_ title: String, _ symbol: String, tint: Color? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(tint.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.primary))
        .accessibilityLabel(title)
    }
}

/// iPhone: the mailboxes as a floating glass bar (Inbox with its unread count, Starred, Sent, Archive).
private struct MailboxBar: View {
    @Environment(MailStore.self) private var store

    var body: some View {
        HStack(spacing: 2) {
            ForEach(store.barMailboxes) { box in
                let selected = store.mailbox == box
                Button { store.show(box) } label: {
                    Image(systemName: selected ? box.symbol + ".fill" : box.symbol)
                        .font(.dm(size: 18, weight: .medium))
                        .frame(width: 52, height: 40)
                        .background(selected ? Color.primary.opacity(0.08) : .clear, in: Capsule())
                        .overlay(alignment: .topTrailing) {
                            if box == .inbox, store.unreadCount > 0 {
                                Text("\(min(store.unreadCount, 99))")
                                    .font(.dm(size: 10, weight: .bold)).foregroundStyle(.white)
                                    .padding(.horizontal, 4).frame(minWidth: 16, minHeight: 16)
                                    .background(Theme.unread, in: Capsule())
                                    .offset(x: -4, y: 1)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(selected ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                .accessibilityLabel(box.title)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(4)
        .modifier(GlassCapsule())
    }
}

/// Liquid Glass on iOS 26+, a material capsule before that (as in Dew).
private struct GlassCapsule: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular.interactive(), in: Capsule())
        } else {
            content
                .background(.regularMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(.primary.opacity(0.08)))
                .shadow(color: .black.opacity(0.12), radius: 10, y: 3)
        }
    }
}
