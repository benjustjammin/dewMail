import SwiftUI

/// The inbox: a blend of Newton (centred tabs, ring avatars, slim rows) and Orvia
/// (the title with a one-line summary, soft cards on a warm background, a black Compose). Grouped by day, with
/// Starred first if you like (Settings). Sent mail shows Dew's read status, a drop.
struct InboxView: View {
    @Environment(MailStore.self) private var store
    /// iPhone: tapping a row opens the conversation full screen. Mac: it opens in the pane beside the list.
    var onOpen: ((MailThread) -> Void)?
    /// iPhone: a button level with the title (settings), with the summary moving to a line beneath.
    var titleAccessory: AnyView?
    @Environment(\.duoLayout) private var duo
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    private var compactPadding: Bool { sizeClass == .compact }
    #else
    private let compactPadding = false
    #endif
    /// Mac: the header's width, which decides how much of the toolbar shows.
    @State private var headerWidth: CGFloat = 900

    /// On its own the list keeps to a comfortable width (growing with the text); beside an open conversation on the
    /// Mac it fills its side, so a big window has no empty strips.
    private var listWidth: CGFloat {
        #if os(macOS)
        if store.selected != nil { return .infinity }
        return 980 * TextScale.shared.fit
        #else
        return 980
        #endif
    }

    var body: some View {
        ScrollViewReader { scroller in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    titleRow
                    if store.searchResults != nil, store.showUnreadFilter { SearchFilters() }
                    if store.mailbox == .drafts {
                        if !store.shownScheduled.isEmpty { ScheduledSection() }
                        if !store.shownDrafts.isEmpty { DraftsSection() }
                        if store.shownScheduled.isEmpty, store.shownDrafts.isEmpty {
                            ContentUnavailableView("No drafts", systemImage: "doc.text",
                                                   description: Text("What you're writing is saved here (and in Gmail) as you go."))
                                .padding(.top, 30)
                        }
                    }
                    ForEach(store.sections, id: \.title) { section in
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 5) {
                                if section.isStarred { Image(systemName: "star.fill").foregroundStyle(.orange) }
                                Text(section.title)
                            }
                            .font(.dm(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .padding(.leading, 4)
                            VStack(spacing: 0) {
                                ForEach(Array(section.threads.enumerated()), id: \.element.id) { index, thread in
                                    InboxRow(thread: thread, isOpen: onOpen == nil && store.selectedID == thread.id)
                                        .swipeable(thread)
                                        .id(thread.id)
                                        .onTapGesture { tapped(thread) }
                                    if index < section.threads.count - 1 {
                                        let next = section.threads[index + 1].id
                                        Divider().padding(.leading, 56)
                                            .opacity(onOpen == nil && (store.selectedID == thread.id || store.selectedID == next) ? 0 : 1)
                                    }
                                }
                            }
                            .background(Theme.card)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .shadow(color: .black.opacity(0.035), radius: 6, y: 1)
                        }
                    }
                    // The bottom of the list: older emails come in as it scrolls into view.
                    if store.canLoadMore, !store.sections.isEmpty {
                        OlderEmails()
                    }
                    if store.sections.isEmpty, store.mailbox != .drafts {
                        if store.searchResults != nil || store.searchProblem != nil {
                            if let problem = store.searchProblem {
                                ContentUnavailableView("Search didn't work", systemImage: "exclamationmark.magnifyingglass",
                                                       description: Text(problem))
                                    .padding(.top, 30)
                            } else {
                                ContentUnavailableView(store.isSearching ? "Searching…" : "No results", systemImage: "magnifyingglass")
                                    .padding(.top, 30)
                            }
                        } else if !store.isSearching {
                            ContentUnavailableView(store.mailbox == .inbox ? "All done" : "Nothing here",
                                                   systemImage: store.mailbox == .inbox ? "checkmark.circle" : store.mailbox.symbol)
                                .padding(.top, 30)
                        }
                    }
                }
                .padding(.horizontal, compactPadding ? 10 : 22)
                .padding(.top, 10)
                .padding(.bottom, 30)
                .frame(maxWidth: listWidth)
                .frame(maxWidth: .infinity)
            }
            .onChange(of: store.selectedID) { if let id = store.selectedID { withAnimation { scroller.scrollTo(id) } } }
        }
        .background(Theme.background.ignoresSafeArea().onTapGesture { store.leaveSearchField() })
        .overlay(alignment: .bottom) {
            if !store.picked.isEmpty { PickedBar().padding(.bottom, 12).transition(.move(edge: .bottom).combined(with: .opacity)) }
        }
        .animation(.snappy(duration: 0.2), value: store.picked.isEmpty)
    }

    /// A click or tap on a row: opens it, or (picking several) picks it. Mac: ⌘-click picks one, Shift-click a run.
    private func tapped(_ thread: MailThread) {
        store.leaveSearchField()   // clicking an email (a search result too) leaves the field
        #if os(macOS)
        let keys = NSEvent.modifierFlags
        if keys.contains(.command) || keys.contains(.shift) {
            if store.picked.isEmpty, let open = store.selectedID, open != thread.id, keys.contains(.command) { store.pick(open) }
            store.pick(thread.id, range: keys.contains(.shift))
            return
        }
        store.clearPicked()
        #else
        if !store.picked.isEmpty { store.pick(thread.id); return }
        #endif
        if let onOpen { onOpen(thread) } else { store.toggleOpen(thread) }
    }

    /// "Inbox", the one-line summary, and when it last synced.
    @ViewBuilder private var titleRow: some View {
        if let titleAccessory {
            // iPhone: the title level with the button beside it (settings); the summary and sync on a line beneath.
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .center) {
                    Text(store.shownLabel?.name ?? store.mailbox.title).font(.dm(size: 28, weight: .bold)).tracking(-0.4)
                    Spacer(minLength: 8)
                    titleAccessory
                }
                HStack(spacing: 8) {
                    AccountSwitcher()
                    SummaryText()
                    if !store.isSignedIn, !MailStore.cleanShots {
                        Button("Sign in with Google") { Task { await store.signIn() } }
                            .font(.dm(size: 12, weight: .medium)).buttonStyle(.borderless)
                    }
                    Spacer(minLength: 8)
                    syncStatus
                }
                if store.showsSearch || !store.searchText.isEmpty { OpenSearch().padding(.top, 6) }
            }
            .padding(.horizontal, 4)
        } else {
            #if os(macOS)
            // The title and its summary, with Synced, the actions and Compose beside it; the mailboxes beneath.
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(store.shownLabel?.name ?? store.mailbox.title).font(.dm(size: 28, weight: .bold)).tracking(-0.5)
                        HStack(spacing: 8) {
                            AccountSwitcher()
                            SummaryText()
                            if !store.isSignedIn, !MailStore.cleanShots {
                                Button("Sign in with Google") { Task { await store.signIn() } }
                                    .font(.dm(size: 12, weight: .medium)).buttonStyle(.borderless)
                            }
                        }
                    }
                    .layoutPriority(1)
                    Spacer(minLength: 8)
                    // Chosen from the list's width (fixed steps, so it never flickers between sizes as it's resized).
                    HStack(spacing: 10) {
                        if headerWidth >= 760 { syncStatus.fixedSize() }
                        if headerWidth >= 430 { TitleActions() }
                        ComposeButton(large: headerWidth >= 560, iconOnly: headerWidth < 560)
                    }
                    .fixedSize()
                }
                MailboxTabs()
            }
            .padding(.horizontal, 4)
            .padding(.top, 6)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { headerWidth = ($0 / 10).rounded() * 10 }
            #else
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(store.shownLabel?.name ?? store.mailbox.title).font(.dm(size: 22, weight: .semibold)).tracking(-0.3)
                HStack(spacing: 8) {
                    AccountSwitcher()
                    SummaryText()
                    if !store.isSignedIn, !MailStore.cleanShots {
                        Button("Sign in with Google") { Task { await store.signIn() } }
                            .font(.dm(size: 12, weight: .medium)).buttonStyle(.borderless)
                    }
                }
                Spacer(minLength: 8)
                syncStatus
            }
            .padding(.horizontal, 4)
            // iPad: always there. The Duo: opened from the 🔍 in its side column.
            if !duo || store.showsSearch || !store.searchText.isEmpty {
                Group { if duo { OpenSearch() } else { SearchField() } }.padding(.horizontal, 4).padding(.top, 2)
            }
            #endif
        }
    }

    @ViewBuilder private var syncStatus: some View {
        if let synced = store.lastSynced {
            let words = store.status ?? (store.isLoading ? "Syncing…" : "Synced " + synced.formatted(date: .omitted, time: .shortened))
            // With the Focus pill there too, just the dot (a problem still says what it is).
            let dotOnly = store.status == nil && store.focusFilter != nil && store.hasSeveralAccounts
            HStack(spacing: 5) {
                Circle().fill(store.error == nil && store.status == nil ? Color.green : Color.orange).frame(width: 6, height: 6)
                if !dotOnly { Text(words) }
            }
            .font(.dm(size: 11.5))
            .foregroundStyle(store.status == nil ? Color.secondary : Color.orange)
            .lineLimit(1)
            .help(words)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(words)
        }
    }
}

/// Your drafts (Gmail's, so they're the same everywhere): tap to carry on writing.
struct DraftsSection: View {
    @Environment(MailStore.self) private var store
    @State private var opening: DraftSummary.ID?

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Drafts").font(.dm(size: 11.5, weight: .medium)).foregroundStyle(.secondary).padding(.leading, 4)
            VStack(spacing: 0) {
                ForEach(Array(store.shownDrafts.enumerated()), id: \.element.id) { index, item in
                    Button {
                        opening = item.id
                        Task { await store.openDraft(item); opening = nil }
                    } label: {
                        HStack(alignment: .top, spacing: 10) {
                            Group {
                                if opening == item.id { ProgressView().controlSize(.small) }
                                else { Image(systemName: "doc.text").font(.dm(size: 15)).foregroundStyle(.secondary) }
                            }
                            .frame(width: 30, height: 30)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text(item.to.isEmpty ? "No recipient yet" : "To " + item.to)
                                        .font(.dm(size: 13, weight: .medium)).lineLimit(1)
                                    Spacer(minLength: 8)
                                    Text(item.date.listTime).font(.dm(size: 11.5)).foregroundStyle(.secondary)
                                }
                                (Text(item.subject.isEmpty ? "(No subject)" : item.subject).foregroundStyle(.primary)
                                 + Text("  " + item.snippet).foregroundStyle(.secondary))
                                    .font(.dm(size: 12.5)).lineLimit(1)
                            }
                        }
                        .padding(.horizontal, 16).padding(.vertical, 10)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button("Delete Draft", systemImage: "trash", role: .destructive) { store.deleteGmailDraft(item.id) }
                    }
                    if index < store.shownDrafts.count - 1 { Divider().padding(.leading, 56) }
                }
            }
            .background(Theme.card)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .shadow(color: .black.opacity(0.035), radius: 6, y: 1)
        }
    }
}

/// Emails waiting to go (top of Drafts): who to, the subject, when; Send Now or Cancel.
struct ScheduledSection: View {
    @Environment(MailStore.self) private var store

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Image(systemName: "clock").foregroundStyle(Theme.opened)
                Text("Scheduled")
            }
            .font(.dm(size: 11.5, weight: .medium))
            .foregroundStyle(.secondary)
            .padding(.leading, 4)
            VStack(spacing: 0) {
                ForEach(Array(store.shownScheduled.enumerated()), id: \.element.id) { index, item in
                    HStack(spacing: 10) {
                        Image(systemName: "clock.arrow.circlepath").font(.dm(size: 15)).foregroundStyle(Theme.opened)
                            .frame(width: 30, height: 30)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("To " + item.to).font(.dm(size: 13, weight: .semibold)).lineLimit(1)
                            Text(item.subject.isEmpty ? "(No subject)" : item.subject).font(.dm(size: 12.5))
                                .foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        Text(item.sendAt.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute()))
                            .font(.dm(size: 11.5, weight: .medium)).foregroundStyle(Theme.opened)
                        Menu {
                            Button("Send Now", systemImage: "paperplane") { store.sendScheduledNow(item.id) }
                            Button("Cancel Sending", systemImage: "xmark", role: .destructive) { store.cancelScheduled(item.id) }
                        } label: {
                            Image(systemName: "ellipsis").frame(width: 24, height: 24).contentShape(Rectangle())
                        }
                        .menuStyle(.button).menuIndicator(.hidden).buttonStyle(.plain).foregroundStyle(.secondary).fixedSize()
                    }
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    if index < store.shownScheduled.count - 1 { Divider().padding(.leading, 56) }
                }
            }
            .background(Theme.card)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .shadow(color: .black.opacity(0.035), radius: 6, y: 1)
        }
    }
}

/// Newton's tabs (centred in the window's top bar on the Mac, under the title on iPhone).
struct MailboxTabs: View {
    @Environment(MailStore.self) private var store

    var body: some View {
        // With their names when they fit; else just their icons (names on hover), never names cut to "…".
        ViewThatFits(in: .horizontal) {
            tabs(named: true)
            tabs(named: false)
        }
    }

    private func tabs(named: Bool) -> some View {
        HStack(spacing: 2) {
            ForEach(Mailbox.allCases) { box in
                let selected = store.mailbox == box
                let count = box == .inbox ? store.unreadCount : 0
                Button { store.show(box) } label: {
                    HStack(spacing: 6) {
                        Image(systemName: selected ? box.symbol + ".fill" : box.symbol).font(.dm(size: named ? 12 : 13))
                        if named { Text(box.title) }
                        if count > 0 { Text("\(count)").foregroundStyle(.secondary).monospacedDigit() }
                    }
                    .font(.dm(size: 13, weight: selected ? .medium : .regular))
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, named ? 11 : 9)
                    .frame(height: 28)
                    .background(selected ? Color.primary.opacity(0.08) : .clear, in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help(box.title)
                .accessibilityLabel(count > 0 ? "\(box.title), \(count) unread" : box.title)
            }
        }
    }
}

/// One conversation: ring avatar, sender with message count and time; then the read-status drop, the subject and a
/// line of the latest message. Unread ones are bold and full strength (with a blue time); read ones are lighter.
struct InboxRow: View {
    @Environment(MailStore.self) private var store
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    private var narrow: Bool { sizeClass == .compact }
    #else
    private let narrow = false
    #endif
    let thread: MailThread
    var isOpen = false
    @State private var hovering = false
    @State private var blocking: Person?

    var body: some View {
        let unread = thread.isUnread
        let picked = store.picked.contains(thread.id)
        HStack(alignment: .top, spacing: 10) {
            if picked {
                Image(systemName: "checkmark.circle.fill").font(.dm(size: 26)).foregroundStyle(Theme.opened)
                    .frame(width: 30, height: 30)
            } else {
                Avatar(person: thread.correspondent, size: 30)
                    .overlay(alignment: .bottomTrailing) { AccountDot(threadID: thread.id).offset(x: 2, y: 2) }
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(thread.correspondent.displayName)
                        .font(.dm(size: 13, weight: unread ? .bold : .regular))
                        .foregroundStyle(unread ? Color.primary : Color.primary.opacity(0.72))
                        .lineLimit(1)
                    if thread.messages.count > 1 {
                        Text("\(thread.messages.count)").font(.dm(size: 10.5, weight: .semibold)).foregroundStyle(.secondary)
                            .padding(.horizontal, 5).frame(minHeight: 16).background(.quaternary.opacity(0.7), in: Capsule())
                    }
                    Spacer(minLength: 8)
                    if thread.hasAttachments {
                        Image(systemName: "paperclip").font(.dm(size: 11, weight: .medium)).foregroundStyle(.secondary)
                            .accessibilityLabel("Has attachments")
                    }
                    Text(thread.date.listTime)
                        .font(.dm(size: 11.5, weight: unread ? .semibold : .regular))
                        .foregroundStyle(unread ? Theme.unread : Color.secondary)
                        .monospacedDigit()
                    // Always the same slot at the end of the row, so stars line up whatever the time says.
                    Button { store.toggleStar(thread.id) } label: {
                        Image(systemName: thread.isStarred ? "star.fill" : "star")
                            .foregroundStyle(thread.isStarred ? Color.orange : Color.secondary)
                            .opacity(hovering || thread.isStarred ? 1 : 0)
                            .frame(width: 14)
                    }
                    .buttonStyle(.plain)
                    .font(.dm(size: 11.5))
                    .help(thread.isStarred ? "Unstar (S)" : "Star (S)")
                }
                HStack(spacing: 5) {
                    if store.showDraftsInList, !store.scheduled(in: thread.id).isEmpty {
                        Label("Scheduled", systemImage: "clock").labelStyle(.titleAndIcon)
                            .font(.dm(size: 11.5, weight: .semibold)).foregroundStyle(Theme.opened)
                    } else if store.showDraftsInList, !store.drafts(in: thread.id).isEmpty {
                        Text("Draft").font(.dm(size: 11.5, weight: .semibold)).foregroundStyle(.red.opacity(0.85))
                    }
                    if let tracking = thread.tracking { ReadDrop(tracking: tracking) }
                    if narrow {
                        // Narrow screens: the subject on its own line, the start of the email underneath.
                        Text(thread.subject)
                            .fontWeight(unread ? .semibold : .regular)
                            .foregroundStyle(unread ? Color.primary : Color.primary.opacity(0.62))
                            .font(.dm(size: 12.5)).lineLimit(1)
                    } else {
                        (Text(thread.subject)
                            .fontWeight(unread ? .semibold : .regular)
                            .foregroundStyle(unread ? Color.primary : Color.primary.opacity(0.62))
                         + Text("  " + thread.snippet).foregroundStyle(unread ? Color.secondary : Color.secondary.opacity(0.8)))
                            .font(.dm(size: 12.5))
                            .lineLimit(1)
                    }
                }
                if narrow {
                    Text(thread.snippet)
                        .font(.dm(size: 12)).foregroundStyle(unread ? Color.secondary : Color.secondary.opacity(0.8))
                        .lineLimit(1)
                }
            }
        }
        .padding(.horizontal, narrow ? 12 : 16)
        .padding(.vertical, 10)
        .background(picked ? Theme.opened.opacity(0.14) : isOpen ? Theme.opened.opacity(0.09) : hovering ? Color.primary.opacity(0.03) : .clear)
        .contentShape(Rectangle())
        .accessibilityValue(thread.isUnread ? "Unread" : "")   // the dot used to say this
        .onHover { inside in
            hovering = inside
            if inside { store.hoveredID = thread.id } else if store.hoveredID == thread.id { store.hoveredID = nil }
        }
        .contextMenu {
            if store.picked.isEmpty {
                Button("Select", systemImage: "checkmark.circle") { store.pick(thread.id) }
                Divider()
                if store.canReplyAll(thread) {
                    Button("Reply All", systemImage: "arrowshape.turn.up.left.2") { store.compose(replyingTo: thread, all: true) }
                }
                Button(thread.isStarred ? "Unstar" : "Star", systemImage: "star") { store.toggleStar(thread.id) }
                Button("Mark as Unread", systemImage: "envelope.badge") { store.markUnread(thread.id) }
                Button("Forward", systemImage: "arrowshape.turn.up.right") { store.forward(thread) }
                Button(store.archiveLabel(thread).title, systemImage: store.archiveLabel(thread).symbol) { store.archive(thread.id) }
                if !store.labels.isEmpty { LabelPicker(ids: [thread.id]) }
                if !thread.isSpam, !thread.isInBin {
                    Button("Report Spam", systemImage: "exclamationmark.octagon") { store.reportSpam([thread.id]) }
                }
                if let sender = store.lastSender(thread) {
                    Divider()
                    SenderMenuItems(person: sender, blocking: $blocking)
                }
                Divider()
                Button(store.deleteLabel(thread), systemImage: "trash", role: .destructive) { store.delete(thread.id) }
            }
        }
        .blockConfirmation($blocking)
    }
}

/// Mute and Block for a sender (or Unmute, Unblock), in a menu. Block asks first (see `blockConfirmation`).
struct SenderMenuItems: View {
    @Environment(MailStore.self) private var store
    let person: Person
    @Binding var blocking: Person?

    var body: some View {
        let rule = store.senders.rule(for: person.email)
        let who = person.name.isEmpty ? person.email : person.name.split(separator: " ").first.map(String.init) ?? person.name
        if rule == .mute {
            Button("Unmute \(who)", systemImage: "bell") { store.setRule(nil, for: person) }
        } else if rule != .block {
            Button("Mute \(who)", systemImage: "bell.slash") { store.setRule(.mute, for: person) }
        }
        if rule == .block {
            Button("Unblock \(who)", systemImage: "hand.raised.slash") { store.setRule(nil, for: person) }
        } else {
            Button("Block \(who)…", systemImage: "hand.raised") { blocking = person }
        }
    }
}

extension View {
    /// "Block Bob?": their emails in the inbox go to the Bin, and new ones go straight there.
    func blockConfirmation(_ person: Binding<Person?>) -> some View {
        modifier(BlockConfirmation(person: person))
    }
}

private struct BlockConfirmation: ViewModifier {
    @Environment(MailStore.self) private var store
    @Binding var person: Person?

    func body(content: Content) -> some View {
        content.confirmationDialog("Block \(person?.displayName ?? "")?", isPresented: Binding(get: { person != nil }, set: { if !$0 { person = nil } }),
                                   titleVisibility: .visible, presenting: person) { person in
            Button("Block", role: .destructive) { store.block(person) }
            Button("Cancel", role: .cancel) {}
        } message: { person in
            Text("Emails from \(person.email) will go straight to the Bin, on all your devices. Their conversations in your inbox go there now. Unblock them in Settings › Inbox.")
        }
    }
}

/// Reply, Archive, Star, Unread: each with its key (Mac). Too narrow for the words, just the icons (with tooltips).
struct ConversationActions: View {
    @Environment(MailStore.self) private var store
    let thread: MailThread

    var body: some View {
        ViewThatFits(in: .horizontal) {
            buttons(words: true, keys: true)
            buttons(words: true, keys: false)
            buttons(words: false, keys: true)
            buttons(words: false, keys: false)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func buttons(words: Bool, keys: Bool) -> some View {
        HStack(spacing: 6) {
            action("Reply", "arrowshape.turn.up.left", key: "R", words, keys) { store.compose(replyingTo: thread) }
            if store.canReplyAll(thread) {
                action("Reply All", "arrowshape.turn.up.left.2", key: "A", words, keys) { store.compose(replyingTo: thread, all: true) }
            }
            action("Forward", "arrowshape.turn.up.right", key: "F", words, keys) { store.forward(thread) }
            action(store.archiveLabel(thread).title, store.archiveLabel(thread).symbol, key: "E", words, keys) { store.archive(thread.id) }
            action(thread.isStarred ? "Unstar" : "Star", thread.isStarred ? "star.fill" : "star", key: "S", words, keys) { store.toggleStar(thread.id) }
            action("Unread", "envelope.badge", key: nil, words, keys) { store.markUnread(thread.id); store.selectedID = nil }
            action(store.deleteLabel(thread), "trash", key: "⌫", words, keys) { store.delete(thread.id) }
        }
    }

    private func action(_ title: String, _ symbol: String, key: String?, _ words: Bool, _ keys: Bool,
                        run: @escaping () -> Void) -> some View {
        let hint = keys && store.showKeyHints && key != nil
        return Button(action: run) {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                if words { Text(title).lineLimit(1) }
                if hint, let key { KeyHint(key: key) }
            }
            .font(.dm(size: 12, weight: .medium))
            .padding(.horizontal, hint ? 7 : words ? 10 : 8)
            .frame(height: 26)
            .background(Theme.card, in: Capsule())
            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08)))
            .fixedSize()
        }
        .buttonStyle(.plain)
        .help(key.map { "\(title) (\($0))" } ?? title)   // the shortcuts are listed under the keyboard button
    }
}

/// Dew's read status on a sent email, Newton's ticks reimagined as a drop: grey outline = delivered, blue = opened,
/// blue with an arrow = a link was clicked. Hover (Mac) or tap shows the details: every open and click, and when.
struct ReadDrop: View {
    let tracking: Tracking
    @MainActor private static var shownDebug = false
    @State private var showing = false
    @State private var pinned = false
    @State private var hoverTask: Task<Void, Never>?

    var body: some View {
        Button {
            pinned.toggle()
            showing = pinned
        } label: { icon.frame(width: 14, height: 14).contentShape(Rectangle()) }
        .buttonStyle(.plain)
        .onHover { inside in
            hoverTask?.cancel()
            guard !pinned else { return }
            hoverTask = Task {
                try? await Task.sleep(for: .milliseconds(inside ? 350 : 150))
                if !Task.isCancelled { showing = inside }
            }
        }
        .trackingDetails(isPresented: $showing, tracking: tracking)
        .onChange(of: showing) { if !showing { pinned = false } }
        .task(id: tracking.events?.count) {   // debug: `-DewMailShowTracking YES` opens one popup for screenshots
            guard UserDefaults.standard.bool(forKey: "DewMailShowTracking"), (tracking.events?.count ?? 0) > 3, !Self.shownDebug else { return }
            Self.shownDebug = true
            try? await Task.sleep(for: .seconds(1.5))
            pinned = true
            showing = true
        }
        .accessibilityLabel(description)
    }

    private var icon: some View {
        Group {
            switch tracking.status {
            case .sent: Image(systemName: "drop").foregroundStyle(.tertiary)
            case .delivered: Image(systemName: "drop").foregroundStyle(.secondary)
            case .opened: Image(systemName: "drop.fill").foregroundStyle(Theme.opened)
            case .clicked:
                Image(systemName: "drop.fill").foregroundStyle(Theme.opened)
                    .overlay(alignment: .bottomTrailing) {
                        Image(systemName: "arrow.up.right").font(.dm(size: 6, weight: .heavy)).foregroundStyle(Theme.opened)
                            .offset(x: 4.5, y: 1)
                    }
            }
        }
        .font(.dm(size: 10.5, weight: .semibold))
    }

    var description: String {
        if let people = tracking.recipients, people.count > 1 {
            let opened = tracking.openedCount
            return opened == 0 ? "Not opened yet by any of \(people.count)" : "Opened by \(opened) of \(people.count)"
        }
        switch tracking.status {
        case .sent: return "Sent, not yet delivered"
        case .delivered: return "Delivered, not opened yet"
        case .opened, .clicked:
            var text = tracking.status == .clicked ? "Clicked" : "Opened"
            if let at = tracking.openedAt { text += " " + at.formatted(date: .omitted, time: .shortened) }
            if tracking.opens > 1 { text += " · \(tracking.opens) times" }
            if let link = tracking.clicked { text += " · \(link)" }
            return text
        }
    }
}

/// The popup: a headline (opened 3 times), first and last open, and the timeline of opens, deliveries and clicks.
struct TrackingDetails: View {
    let tracking: Tracking

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: tracking.status >= .opened ? "drop.fill" : "drop")
                    .foregroundStyle(tracking.status >= .opened ? Theme.opened : Color.secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(headline).font(.dm(size: 13, weight: .semibold))
                    if let sub { Text(sub).font(.dm(size: 11)).foregroundStyle(.secondary) }
                }
            }
            // Tracked per person: each of them, and how they're doing.
            if let people = tracking.recipients, !people.isEmpty {
                Divider()
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(people) { person in
                        HStack(spacing: 8) {
                            Image(systemName: person.status >= .opened ? "drop.fill" : "drop")
                                .font(.dm(size: 11, weight: .semibold))
                                .foregroundStyle(person.status >= .opened ? Theme.opened : Color.secondary)
                                .frame(width: 14)
                            Text(person.displayName).font(.dm(size: 12, weight: .medium)).lineLimit(1)
                            Spacer(minLength: 10)
                            Text(personStatus(person)).font(.dm(size: 11))
                                .foregroundStyle(person.status >= .opened ? Theme.opened : Color.secondary)
                        }
                    }
                }
            }
            let events = (tracking.events ?? []).reversed()
            if !events.isEmpty {
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(events.prefix(12).enumerated()), id: \.offset) { _, event in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Image(systemName: symbol(event.kind)).frame(width: 14)
                                .foregroundStyle(event.kind == .delivered ? Color.secondary : Theme.opened)
                            VStack(alignment: .leading, spacing: 0) {
                                Text(label(event)).font(.dm(size: 12))
                                    .foregroundStyle(isQuietOpen(event) ? Color.secondary : Color.primary)
                                if let detail = event.detail, event.kind == .clicked {
                                    Text(detail).font(.dm(size: 10.5)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                                }
                            }
                            Spacer(minLength: 12)
                            if let symbol = event.deviceSymbol {
                                Image(systemName: symbol)
                                    .font(.dm(size: 11)).foregroundStyle(.secondary).frame(width: 16)
                                    .help(event.deviceName)
                                    .accessibilityLabel(event.deviceName)
                            }
                            Text(event.at.formatted(.dateTime.day().month(.abbreviated).hour().minute()))
                                .font(.dm(size: 11)).foregroundStyle(.secondary).monospacedDigit()
                        }
                    }
                    if events.count > 12 { Text("and \(events.count - 12) earlier").font(.dm(size: 11)).foregroundStyle(.tertiary) }
                }
            }
            if tracking.status == .delivered || tracking.events?.contains(where: { $0.kind == .delivered }) == true {
                Text("Delivered means their mail app fetched the email (Apple Mail does this for privacy) but nobody has opened it for certain yet.")
                    .font(.dm(size: 10.5)).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
            }
        }
        #if os(macOS)
        .padding(14)
        .frame(width: 290)
        #else
        .padding(.horizontal, 24)
        .padding(.top, 26)
        .padding(.bottom, 16)
        .frame(maxWidth: 460, alignment: .leading)
        #endif
    }

    private var headline: String {
        if let people = tracking.recipients, people.count > 1 {
            return tracking.openedCount == 0 ? "Not opened yet" : "Opened by \(tracking.openedCount) of \(people.count)"
        }
        return switch tracking.status {
        case .sent: "Not opened yet"
        case .delivered: "Delivered"
        case .opened: tracking.opens > 1 ? "Opened \(tracking.opens) times" : "Opened"
        case .clicked: "Opened and clicked"
        }
    }

    private var sub: String? {
        let opens = (tracking.events ?? []).filter { $0.kind != .delivered }.map(\.at)
        guard let first = opens.min() ?? tracking.openedAt else {
            return tracking.status == .sent ? "You'll see it here when they open it." : nil
        }
        let style = Date.FormatStyle.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute()
        if let last = opens.max(), last.timeIntervalSince(first) > 60 {
            return "First \(first.formatted(style)) · last \(last.formatted(style))"
        }
        return "First opened \(first.formatted(style))"
    }

    private func symbol(_ kind: TrackEvent.Kind) -> String {
        switch kind {
        case .delivered: "tray.and.arrow.down"
        case .opened: "eye"
        case .clicked: "cursorarrow.click"
        }
    }

    private func label(_ event: TrackEvent) -> String {
        let person = person(for: event)
        let who = person.map { $0.firstName + " " } ?? ""
        switch event.kind {
        case .delivered: return person == nil ? "Delivered" : "Delivered to \(person!.firstName)"
        case .clicked: return who + (who.isEmpty ? "Clicked a link" : "clicked a link")
        case .opened:
            guard let person else { return "Opened" }
            // After they replied, their image loads when anyone reads the quoted copy; and a repeat is less certain.
            if let replied = person.repliedAt, event.at > replied { return "In the thread (\(person.firstName))" }
            let earlier = (tracking.events ?? []).contains { $0.who == event.who && $0.kind == .opened && $0.at < event.at }
            return earlier ? "\(person.firstName) opened again (probably)" : "\(person.firstName) opened"
        }
    }

    private func person(for event: TrackEvent) -> RecipientTracking? {
        guard let who = event.who else { return nil }
        return tracking.recipients?.first { $0.email == who }
    }

    /// Opens that are less certain (a repeat, or after they replied), shown quieter.
    private func isQuietOpen(_ event: TrackEvent) -> Bool {
        guard event.kind == .opened, let person = person(for: event) else { return false }
        if let replied = person.repliedAt, event.at > replied { return true }
        return (tracking.events ?? []).contains { $0.who == event.who && $0.kind == .opened && $0.at < event.at }
    }

    private func personStatus(_ person: RecipientTracking) -> String {
        if let replied = person.repliedAt, person.status < .opened || (person.openedAt ?? replied) <= replied {
            return "Replied " + replied.formatted(date: .omitted, time: .shortened)
        }
        switch person.status {
        case .sent: return "Not opened yet"
        case .delivered: return "Delivered"
        case .opened, .clicked:
            var text = (person.status == .clicked ? "Clicked " : "Opened ") + (person.openedAt?.formatted(date: .omitted, time: .shortened) ?? "")
            if person.opens > 1 { text += " · \(person.opens)×" }
            return text
        }
    }
}

/// The warm, soft palette, in light and dark.
enum Theme {
    static let background = dynamic(light: (0.962, 0.955, 0.943), dark: (0.10, 0.098, 0.094))
    static let card = dynamic(light: (1, 1, 1), dark: (0.152, 0.147, 0.142))
    static let compose = dynamic(light: (0.11, 0.11, 0.11), dark: (0.94, 0.93, 0.91))
    static let composeText = dynamic(light: (1, 1, 1), dark: (0.08, 0.08, 0.08))
    static let unread = Color(red: 0.16, green: 0.45, blue: 0.95)
    static let opened = Color(red: 0.16, green: 0.45, blue: 0.95)

    private static func dynamic(light: (Double, Double, Double), dark: (Double, Double, Double)) -> Color {
        #if os(macOS)
        Color(NSColor(name: nil) { appearance in
            let c = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: 1)
        })
        #else
        Color(UIColor { traits in
            let c = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: c.0, green: c.1, blue: c.2, alpha: 1)
        })
        #endif
    }
}

/// Black Compose with its key, Orvia's one touch kept.
struct ComposeButton: View {
    @Environment(MailStore.self) private var store
    var compact = false
    /// Beside the Mac's title: bigger.
    var large = false
    /// Just the pencil, in a circle the height of the large one (the Mac's title when a conversation is open).
    var iconOnly = false

    /// Whether the C key cap is showing (Mac, with key caps on).
    private var showsKey: Bool {
        #if os(macOS)
        store.showKeyHints
        #else
        false
        #endif
    }

    var body: some View {
        Button { store.compose() } label: {
            HStack(spacing: 7) {
                Image(systemName: "square.and.pencil")
                if !compact {
                    if !iconOnly { Text("Compose").lineLimit(1) }
                    #if os(macOS)
                    if store.showKeyHints {
                        // A key cap like the others, light on the dark button (kept when the word is dropped).
                        Text("C").font(.dm(size: 10, weight: .semibold, design: .rounded))
                            .foregroundStyle(Theme.composeText.opacity(0.75))
                            .frame(minWidth: 16, minHeight: 16)
                            .background(Theme.composeText.opacity(0.16), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                    }
                    #endif
                }
            }
            .font(.dm(size: large || iconOnly ? 14 : 12.5, weight: .semibold))
            .foregroundStyle(Theme.composeText)
            .padding(.horizontal, compact ? 0 : iconOnly ? (showsKey ? 13 : 0) : large ? 18 : 13)
            .frame(width: compact ? 48 : iconOnly && !showsKey ? 40 : nil, height: compact ? 48 : large || iconOnly ? 40 : 28)
            .background(Theme.compose, in: Capsule())
            .fixedSize()
        }
        .help("Compose (C)")
        .buttonStyle(.plain)
        .keyboardShortcut(store.draft == nil && !store.searchFocused ? KeyboardShortcut("c", modifiers: []) : nil)
        .accessibilityLabel("Compose")
    }
}

/// Search: Gmail's own (words, from:, to:, has:attachment, before:, label:…). Results replace the list until cleared.
struct SearchField: View {
    @Environment(MailStore.self) private var store
    var focus: FocusState<Bool>.Binding?
    /// A key cap at the end while it's empty (the Mac's ⌘K).
    var hint: String?
    /// Takes the keyboard as it appears (opened from the 🔍 button).
    var autofocus = false
    @FocusState private var ownFocus: Bool

    var body: some View {
        @Bindable var store = store
        HStack(spacing: 6) {
            if store.isSearching { ProgressView().controlSize(.mini).frame(width: 14) }
            else { Image(systemName: "magnifyingglass").font(.dm(size: 12, weight: .medium)).foregroundStyle(.secondary).frame(width: 14) }
            TextField("Search mail", text: $store.searchText)
                .textFieldStyle(.plain)
                .font(.dm(size: 13))
                .autocorrectionDisabled()
                .focused(focus ?? $ownFocus)
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .submitLabel(.search)
                #endif
                // Esc clears the search; Esc again (or on an empty one) leaves the field.
                .onKeyPress(.escape) {
                    if store.searchText.isEmpty { store.leaveSearchField() } else { store.searchText = "" }
                    return .handled
                }
                .onChange(of: focus?.wrappedValue ?? ownFocus) { _, focused in store.searchFocused = focused }
                // Leaving the field from elsewhere (Return, pointing at a result, clicking the list): let go here too,
                // or SwiftUI would hand the keyboard straight back to the field.
                .onChange(of: store.searchFocused) { _, focused in
                    guard !focused else { return }
                    if let focus { focus.wrappedValue = false } else { ownFocus = false }
                }
                .onSubmit { store.leaveSearchField() }   // Return: done typing, shortcuts are for the results
            if !store.searchText.isEmpty {
                #if os(macOS)
                if store.showKeyHints { KeyHint(key: "esc") }   // Esc clears it
                #endif
                Button { store.searchText = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary) }
                    .buttonStyle(.plain)
                    .help("Clear search (Esc)")
                    .accessibilityLabel("Clear search")
            } else if let hint {
                Text(hint).font(.dm(size: 10.5, weight: .medium, design: .rounded)).foregroundStyle(.secondary)
                    .padding(.horizontal, 6).frame(height: 18)
                    .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 5))
            }
        }
        .onAppear { if autofocus { DispatchQueue.main.async { ownFocus = true } } }
        .padding(.horizontal, 12)
        #if os(macOS)
        .frame(height: 32)
        .background(Theme.card, in: Capsule())
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.07)))
        #else
        .frame(height: 36)
        .background(Color.primary.opacity(0.06), in: Capsule())
        #endif
    }
}

/// Beside the Mac's title: refresh, mark all as read, and scheduled emails (with how many), in one soft capsule.
struct TitleActions: View {
    @Environment(MailStore.self) private var store

    var body: some View {
        HStack(spacing: 2) {
            button("arrow.clockwise", "Refresh (⇧⌘R)") { Task { await store.refresh() } }
                .rotationEffect(.degrees(store.isLoading ? 360 : 0))
                .animation(store.isLoading ? .linear(duration: 1).repeatForever(autoreverses: false) : .default, value: store.isLoading)
            Divider().frame(height: 16).padding(.horizontal, 3)
            LabelsMenu { Image(systemName: store.shownLabel == nil ? "tag" : "tag.fill").font(.dm(size: 14, weight: .medium))
                    .foregroundStyle(store.shownLabel == nil ? Color.secondary : Theme.opened).frame(width: 34, height: 34).contentShape(Rectangle()) }
                .help("Labels")
            button("clock", store.shownScheduled.isEmpty ? "Scheduled emails (none)" : "Scheduled emails (\(store.shownScheduled.count))") {
                store.show(.drafts)
            }
            .overlay(alignment: .topTrailing) {
                if !store.shownScheduled.isEmpty {
                    Text("\(store.shownScheduled.count)").font(.dm(size: 9, weight: .bold)).foregroundStyle(.white)
                        .frame(minWidth: 14, minHeight: 14).background(Theme.opened, in: Circle()).offset(x: -2, y: 3)
                }
            }
        }
        .padding(.horizontal, 6)
        .frame(height: 40)
        .background(Theme.card, in: Capsule())
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.07)))
    }

    private func button(_ symbol: String, _ help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.dm(size: 14, weight: .medium)).foregroundStyle(.secondary)
                .frame(width: 34, height: 34).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }
}


/// iPhone and Duo: the search field opened from its button, with Cancel to close it (and clear the search).
struct OpenSearch: View {
    @Environment(MailStore.self) private var store

    var body: some View {
        HStack(spacing: 10) {
            SearchField(autofocus: store.searchText.isEmpty)
            Button("Cancel") {
                withAnimation(.snappy(duration: 0.2)) {
                    store.searchText = ""
                    store.showsSearch = false
                }
            }
            .font(.dm(size: 15))
            .buttonStyle(.borderless)
        }
        .transition(.move(edge: .top).combined(with: .opacity))
    }
}

/// The keyboard shortcuts, from the ⌨ button by Settings (and ⌘/).
struct ShortcutsList: View {
    static let groups: [(String, [(String, String)])] = [
        ("Reading", [("Next / previous email", "J  K"), ("Close the conversation", "Esc"), ("Search", "⌘K"), ("Refresh", "⇧⌘R")]),
        ("On the email under the pointer, or the open one", [("Reply", "R"), ("Reply All", "A"), ("Forward", "F"), ("Archive / Move to Inbox", "E"), ("Star / unstar", "S"),
                                                             ("Mark as unread", "U"), ("Delete (to Gmail's Bin)", "⌫")]),
        ("Writing", [("New email", "C  ⌘N"), ("Send", "⌘↩"), ("Send later", "⇧⌘↩"), ("Bold, italic, underline", "⌘B ⌘I ⌘U"), ("Bulleted list", "⇧⌘8"), ("Numbered list", "⇧⌘7"),
                     ("Add link", "⌘K"), ("Clear formatting", "⌘\\"),
                     ("Close (keeps the draft)", "Esc")]),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Keyboard shortcuts").font(.dm(size: 14, weight: .semibold))
            ForEach(Self.groups, id: \.0) { group in
                VStack(alignment: .leading, spacing: 6) {
                    Text(group.0).font(.dm(size: 11, weight: .medium)).foregroundStyle(.secondary)
                    ForEach(group.1, id: \.0) { item in
                        HStack {
                            Text(item.0).font(.dm(size: 12.5))
                            Spacer(minLength: 16)
                            HStack(spacing: 3) {
                                ForEach(item.1.split(separator: " ").map(String.init), id: \.self) { key in
                                    Text(key).font(.dm(size: 11, weight: .medium, design: .rounded))
                                        .padding(.horizontal, 5).frame(minWidth: 20, minHeight: 20)
                                        .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                                }
                            }
                        }
                    }
                }
            }
        }
        .padding(18)
        .frame(width: 340)
    }
}

extension View {
    /// The opens-and-clicks details: a popover on the Mac; on iPhone a short sheet from the bottom (a popover there can
    /// end up off the top of the screen).
    func trackingDetails(isPresented: Binding<Bool>, tracking: Tracking) -> some View {
        #if os(macOS)
        popover(isPresented: isPresented, arrowEdge: .bottom) { TrackingDetails(tracking: tracking) }
        #else
        sheet(isPresented: isPresented) {
            ScrollView { TrackingDetails(tracking: tracking) }
                .presentationDetents([.height(min(CGFloat(130 + 30 * min(tracking.events?.count ?? 1, 12)), 500)), .large])
                .presentationDragIndicator(.visible)
                .presentationBackground(Theme.background)
        }
        #endif
    }
}

// MARK: - Swiping an email

/// Swipe a row (finger on iPhone; two-finger swipe on a Mac trackpad, handled by the window) to do what Settings says:
/// the row slides over a coloured action, and past a point the action happens when you let go.
private struct Swipeable: ViewModifier {
    @Environment(MailStore.self) private var store
    let thread: MailThread
    @State private var horizontal: Bool?

    func body(content: Content) -> some View {
        let offset = store.swipingID == thread.id ? store.swipeOffset : 0
        let action = offset > 0 ? store.swipeRight : store.swipeLeft
        let armed = abs(offset) >= MailStore.swipeThreshold
        content
            .background(Theme.card)
            .offset(x: offset)
            .background {
                if offset != 0, action != .none {
                    HStack {
                        if offset < 0 { Spacer() }
                        Image(systemName: action.symbol(for: thread, restoring: thread.isArchived && !store.isInInbox(thread)))
                            .font(.dm(size: armed ? 19 : 16, weight: .semibold))
                            .foregroundStyle(.white)
                            .scaleEffect(armed ? 1.1 : 0.9)
                            .padding(.horizontal, 26)
                        if offset > 0 { Spacer() }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(action.color.opacity(armed ? 1 : 0.65))
                    .animation(.snappy(duration: 0.15), value: armed)
                }
            }
            .clipped()
            #if os(iOS)
            .simultaneousGesture(
                DragGesture(minimumDistance: 24)
                    .onChanged { value in
                        // Only clearly sideways drags swipe; up and down still scrolls.
                        if horizontal == nil { horizontal = abs(value.translation.width) > abs(value.translation.height) * 1.6 }
                        // The row moves a bit slower than your finger, so it feels deliberate.
                        if horizontal == true { store.swipe(thread.id, by: value.translation.width * 0.75) }
                    }
                    .onEnded { _ in
                        if horizontal == true { store.endSwipe() }
                        horizontal = nil
                    }
            )
            // A tap of feedback as it arms (and as it disarms), so you feel the point where letting go does it.
            .sensoryFeedback(.impact(weight: .light), trigger: armed) { _, now in store.swipingID == thread.id || !now }
            #else
            // A Force Touch trackpad gives a little click as the swipe arms (and as it disarms).
            .onChange(of: armed) { if store.swipingID == thread.id || !armed {
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
            } }
            #endif
    }
}

extension View {
    func swipeable(_ thread: MailThread) -> some View { modifier(Swipeable(thread: thread)) }
}

/// Filters for search results: unread, with attachments, and received or sent, as chips above the results.
struct SearchFilters: View {
    @Environment(MailStore.self) private var store

    var body: some View {
        @Bindable var store = store
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                chip("Unread", "envelope.badge", on: store.unreadOnly) { store.unreadOnly.toggle() }
                chip("Attachments", "paperclip", on: store.attachmentsOnly) { store.attachmentsOnly.toggle() }
                chip("Received", "tray.and.arrow.down", on: store.direction == .received) {
                    store.direction = store.direction == .received ? .all : .received
                }
                chip("Sent", "paperplane", on: store.direction == .sent) {
                    store.direction = store.direction == .sent ? .all : .sent
                }
                if store.isFiltering {
                    Button("Clear") { store.clearFilters() }.buttonStyle(.borderless).font(.dm(size: 12))
                }
            }
            .padding(.horizontal, 4)
        }
    }

    private func chip(_ title: String, _ symbol: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button { withAnimation(.snappy(duration: 0.15)) { action() } } label: {
            Label(title, systemImage: symbol)
                .font(.dm(size: 12, weight: .medium))
                .foregroundStyle(on ? Theme.opened : Color.primary.opacity(0.75))
                .padding(.horizontal, 10).frame(height: 26)
                .background(on ? Theme.opened.opacity(0.12) : Theme.card, in: Capsule())
                .overlay(Capsule().strokeBorder(on ? Theme.opened.opacity(0.4) : Color.primary.opacity(0.08)))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// Picking several emails: how many, and what to do with them all (Esc or ✕ to stop picking).
struct PickedBar: View {
    @Environment(MailStore.self) private var store

    var body: some View {
        let ids = store.actionIDs
        let threads = ids.compactMap { id in store.threads.first { $0.id == id } }
        let filing = threads.first.map { store.archiveLabel($0) } ?? ("Archive", "archivebox")
        let anyUnread = threads.contains(where: \.isUnread)
        HStack(spacing: 4) {
            Button { store.clearPicked() } label: { Image(systemName: "xmark").frame(width: 30, height: 30).contentShape(Rectangle()) }
                .accessibilityLabel("Stop selecting")
            Text("\(ids.count) selected").font(.dm(size: 13, weight: .medium)).monospacedDigit().padding(.trailing, 6)
            if ids.count < store.visibleThreads.count {
                button("All", "checklist") { store.pickAll() }
            }
            button(filing.0, filing.1) { store.archive(ids) }
            button(anyUnread ? "Read" : "Unread", anyUnread ? "envelope.open" : "envelope.badge") { store.toggleRead(ids) }
            button("Star", "star") { store.toggleStar(ids) }
            if !store.labels.isEmpty {
                Menu { LabelPicker(ids: ids, inline: true) } label: { Image(systemName: "tag").frame(width: 36, height: 32).contentShape(Rectangle()) }
                    .menuStyle(.button).menuIndicator(.hidden).fixedSize()
                    .help("Label").accessibilityLabel("Label")
            }
            if store.mailbox != .spam, store.mailbox != .trash {
                button("Spam", "exclamationmark.octagon") { store.reportSpam(ids) }
            }
            button(store.mailbox == .spam || store.mailbox == .trash ? "Delete Forever" : "Delete", "trash", tint: .red) { store.delete(ids) }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(.primary.opacity(0.08)))
        .shadow(color: .black.opacity(0.15), radius: 10, y: 3)
        .fixedSize()
    }

    private func button(_ title: String, _ symbol: String, tint: Color? = nil, run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Image(systemName: symbol).frame(width: 36, height: 32).contentShape(Rectangle())
        }
        .font(.dm(size: 13))
        .foregroundStyle(tint ?? .primary)
        .help(title)
        .accessibilityLabel(title)
    }
}

/// Your labels: pick one to see its emails (pick it again, or clear the search, to go back).
struct LabelsMenu<Face: View>: View {
    @Environment(MailStore.self) private var store
    @ViewBuilder let face: () -> Face

    var body: some View {
        Menu {
            if store.labels.isEmpty {
                Text("No labels yet (make them in Gmail)")
            }
            ForEach(store.labels) { label in
                let showing = store.shownLabel == label
                Button { if showing { store.searchText = "" } else { store.show(label) } } label: {
                    Label(label.name, systemImage: showing ? "checkmark" : "tag")
                }
            }
        } label: { face() }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityLabel("Labels")
    }
}

/// Labels to add to (or take off) emails: ticked where they all have it.
struct LabelPicker: View {
    @Environment(MailStore.self) private var store
    let ids: [MailThread.ID]
    /// Already inside a menu of its own (no "Label" submenu).
    var inline = false

    var body: some View {
        if inline { choices } else { Menu("Label", systemImage: "tag") { choices } }
    }

    @ViewBuilder private var choices: some View {
        ForEach(store.labels) { label in
            Button { store.toggle(label, on: ids) } label: {
                Label(label.name, systemImage: store.allHave(label, ids) ? "checkmark" : "tag")
            }
        }
    }
}

/// At the bottom of the list: fetches the next page from Gmail when it comes into view (or when tapped, after a
/// problem).
private struct OlderEmails: View {
    @Environment(MailStore.self) private var store

    var body: some View {
        Group {
            if store.isLoadingMore {
                ProgressView().controlSize(.small)
            } else {
                Button("Show older emails") { Task { await store.loadMore() } }
                    .buttonStyle(.plain)
                    .font(.dm(size: 12.5, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .onAppear { Task { await store.loadMore() } }
    }
}

/// "5 today · 4 unread" beside the account switcher: as much of it as fits ("4 unread" alone when room is short),
/// never a bare "…".
private struct SummaryText: View {
    @Environment(MailStore.self) private var store

    var body: some View {
        let full = store.summary
        let parts = full.components(separatedBy: " · ")
        ViewThatFits(in: .horizontal) {
            line(full)
            if parts.count > 1 { line(parts.dropFirst().joined(separator: " · ")) }
            if parts.count > 2, let last = parts.last { line(last) }
            Color.clear.frame(width: 0, height: 0)
        }
    }

    private func line(_ text: String) -> some View {
        Text(text).font(.dm(size: 12.5)).foregroundStyle(.secondary).lineLimit(1).fixedSize()
    }
}
