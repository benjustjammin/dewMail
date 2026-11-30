import SwiftUI

/// The inbox: a blend of Newton (centred tabs, ring avatars, slim rows, conversations opening underneath) and Orvia
/// (the title with a one-line summary, soft cards on a warm background, a black Compose). Grouped by day, with
/// Starred first if you like (Settings). Sent mail shows Dew's read status, a drop.
struct InboxView: View {
    @Environment(MailStore.self) private var store
    /// iPhone: tapping a row opens the conversation full screen instead of expanding it underneath.
    var onOpen: ((MailThread) -> Void)?

    var body: some View {
        ScrollViewReader { scroller in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    titleRow
                    ForEach(store.sections, id: \.title) { section in
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 5) {
                                if section.isStarred { Image(systemName: "star.fill").foregroundStyle(.orange) }
                                Text(section.title)
                            }
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .padding(.leading, 4)
                            VStack(spacing: 0) {
                                ForEach(Array(section.threads.enumerated()), id: \.element.id) { index, thread in
                                    let open = onOpen == nil && store.selectedID == thread.id
                                    InboxRow(thread: thread, isOpen: open)
                                        .id(thread.id)
                                        .onTapGesture {
                                            if let onOpen { onOpen(thread) }
                                            else { withAnimation(.snappy(duration: 0.22)) { store.toggleOpen(thread) } }
                                        }
                                    if open { ConversationInline(thread: thread).transition(.opacity) }
                                    if index < section.threads.count - 1 { Divider().padding(.leading, 56) }
                                }
                            }
                            .padding(.vertical, 4)
                            .background(Theme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .shadow(color: .black.opacity(0.035), radius: 6, y: 1)
                        }
                    }
                    if store.sections.isEmpty {
                        ContentUnavailableView(store.mailbox == .inbox ? "All done" : "Nothing here",
                                               systemImage: store.mailbox == .inbox ? "checkmark.circle" : store.mailbox.symbol)
                            .padding(.top, 30)
                    }
                }
                .padding(.horizontal, 22)
                .padding(.top, 10)
                .padding(.bottom, 30)
                .frame(maxWidth: 980)
                .frame(maxWidth: .infinity)
            }
            .onChange(of: store.selectedID) { if let id = store.selectedID { withAnimation { scroller.scrollTo(id, anchor: .top) } } }
        }
        .background(Theme.background)
    }

    /// "Inbox", the one-line summary, and when it last synced.
    private var titleRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(store.mailbox.title).font(.system(size: 22, weight: .semibold)).tracking(-0.3)
            HStack(spacing: 8) {
                Text(store.summary).font(.system(size: 12.5)).foregroundStyle(.secondary).lineLimit(1)
                if !store.isSignedIn {
                    Button("Sign in with Google") { Task { await store.signIn() } }
                        .font(.system(size: 12, weight: .medium)).buttonStyle(.borderless)
                }
            }
            Spacer(minLength: 8)
            if let synced = store.lastSynced {
                HStack(spacing: 5) {
                    Circle().fill(store.error == nil && store.status == nil ? Color.green : Color.orange).frame(width: 6, height: 6)
                    Text(store.status ?? (store.isLoading ? "Syncing…" : "Synced " + synced.formatted(date: .omitted, time: .shortened)))
                }
                .font(.system(size: 11.5))
                .foregroundStyle(store.status == nil ? Color.secondary : Color.orange)
                .lineLimit(1)
            }
        }
        .padding(.horizontal, 4)
    }
}

/// Newton's tabs (centred in the window's top bar on the Mac, under the title on iPhone).
struct MailboxTabs: View {
    @Environment(MailStore.self) private var store

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Mailbox.allCases) { box in
                let selected = store.mailbox == box
                let count = box == .inbox ? store.unreadCount : 0
                Button {
                    store.mailbox = box
                    store.selectedID = nil
                    Task { await store.refresh() }   // lists Sent or Archive the first time
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: selected ? box.symbol + ".fill" : box.symbol).font(.system(size: 12))
                        Text(box.title)
                        if count > 0 { Text("\(count)").foregroundStyle(.secondary).monospacedDigit() }
                    }
                    .font(.system(size: 13, weight: selected ? .medium : .regular))
                    .padding(.horizontal, 11)
                    .frame(height: 28)
                    .background(selected ? Color.primary.opacity(0.08) : .clear, in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
    }
}

/// One conversation: unread dot, ring avatar, sender with message count and time; then the read-status drop, the
/// subject and a line of the latest message.
struct InboxRow: View {
    @Environment(MailStore.self) private var store
    let thread: MailThread
    var isOpen = false
    @State private var hovering = false

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Circle().fill(thread.isUnread ? Theme.unread : .clear).frame(width: 6, height: 6).padding(.top, 12)
            Avatar(person: thread.correspondent, size: 30)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(thread.correspondent.displayName)
                        .font(.system(size: 13, weight: thread.isUnread ? .semibold : .medium))
                        .lineLimit(1)
                    if thread.messages.count > 1 {
                        Text("\(thread.messages.count)").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.secondary)
                            .padding(.horizontal, 5).frame(minHeight: 16).background(.quaternary.opacity(0.7), in: Capsule())
                    }
                    Spacer(minLength: 8)
                    if hovering || thread.isStarred {
                        Button { store.toggleStar(thread.id) } label: {
                            Image(systemName: thread.isStarred ? "star.fill" : "star")
                                .foregroundStyle(thread.isStarred ? Color.orange : Color.secondary)
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 11.5))
                        .help(thread.isStarred ? "Unstar (S)" : "Star (S)")
                    }
                    Text(thread.date.listTime).font(.system(size: 11.5)).foregroundStyle(.secondary).monospacedDigit()
                }
                HStack(spacing: 5) {
                    if let tracking = thread.tracking { ReadDrop(tracking: tracking) }
                    (Text(thread.subject).foregroundStyle(.primary)
                        + Text(isOpen ? "" : "  " + thread.snippet).foregroundStyle(.secondary))
                        .font(.system(size: 12.5, weight: isOpen ? .medium : .regular))
                        .lineLimit(1)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(isOpen ? Color.accentColor.opacity(0.07) : hovering ? Color.primary.opacity(0.03) : .clear,
                    in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .padding(.horizontal, 4)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .contextMenu {
            Button(thread.isStarred ? "Unstar" : "Star", systemImage: "star") { store.toggleStar(thread.id) }
            Button("Mark as Unread", systemImage: "envelope.badge") { store.markUnread(thread.id) }
            Button("Archive", systemImage: "archivebox") { store.archive(thread.id) }
        }
    }
}

/// Newton's conversation, opened underneath its row: older messages as one-line headers (click to expand), the
/// newest open, and the actions with their keys.
struct ConversationInline: View {
    @Environment(MailStore.self) private var store
    let thread: MailThread
    @State private var expanded: Set<Message.ID> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(thread.messages) { message in
                let open = message.id == thread.latest.id || expanded.contains(message.id)
                MessageView(message: message, open: open)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        guard message.id != thread.latest.id else { return }
                        withAnimation(.snappy(duration: 0.18)) { if open { expanded.remove(message.id) } else { expanded.insert(message.id) } }
                    }
                if message.id != thread.latest.id { Divider().opacity(0.5) }
            }
            if !thread.isLoaded { ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(8) }
            ConversationActions(thread: thread).padding(.top, 6)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Theme.background.opacity(0.55), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .padding(.horizontal, 10)
        .padding(.bottom, 8)
    }
}

/// Reply, Archive, Star, Unread: each with its key (Mac).
struct ConversationActions: View {
    @Environment(MailStore.self) private var store
    let thread: MailThread

    var body: some View {
        HStack(spacing: 6) {
            action("Reply", "arrowshape.turn.up.left", key: "R") { store.compose(replyingTo: thread) }
            action("Archive", "archivebox", key: "E") { store.archive(thread.id) }
            action(thread.isStarred ? "Unstar" : "Star", thread.isStarred ? "star.fill" : "star", key: "S") { store.toggleStar(thread.id) }
            action("Unread", "envelope.badge", key: nil) { store.markUnread(thread.id); store.selectedID = nil }
            Spacer()
        }
    }

    private func action(_ title: String, _ symbol: String, key: String?, run: @escaping () -> Void) -> some View {
        Button(action: run) {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                Text(title)
                if let key { KeyHint(key: key) }
            }
            .font(.system(size: 12, weight: .medium))
            .padding(.horizontal, 9)
            .frame(height: 26)
            .background(Theme.card, in: Capsule())
            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08)))
        }
        .buttonStyle(.plain)
    }
}

/// Dew's read status on a sent email, Newton's ticks reimagined as a drop: grey outline = delivered, blue = opened,
/// blue with an arrow = a link was clicked. Hover (or VoiceOver) gives the details.
struct ReadDrop: View {
    let tracking: Tracking

    var body: some View {
        Group {
            switch tracking.status {
            case .sent: Image(systemName: "drop").foregroundStyle(.tertiary)
            case .delivered: Image(systemName: "drop").foregroundStyle(.secondary)
            case .opened: Image(systemName: "drop.fill").foregroundStyle(Theme.opened)
            case .clicked:
                Image(systemName: "drop.fill").foregroundStyle(Theme.opened)
                    .overlay(alignment: .bottomTrailing) {
                        Image(systemName: "arrow.up.right").font(.system(size: 6, weight: .heavy)).foregroundStyle(Theme.opened)
                            .offset(x: 4.5, y: 1)
                    }
            }
        }
        .font(.system(size: 10.5, weight: .semibold))
        .frame(width: 12)
        .help(description)
        .accessibilityLabel(description)
    }

    var description: String {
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

    var body: some View {
        Button { store.compose() } label: {
            HStack(spacing: 6) {
                Image(systemName: "square.and.pencil")
                if !compact {
                    Text("Compose")
                    #if os(macOS)
                    Text("C").font(.system(size: 10.5, weight: .medium, design: .rounded)).opacity(0.5)
                    #endif
                }
            }
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(Theme.composeText)
            .padding(.horizontal, compact ? 0 : 13)
            .frame(width: compact ? 40 : nil, height: compact ? 40 : 28)
            .background(Theme.compose, in: Capsule())
        }
        .buttonStyle(.plain)
        .keyboardShortcut("c", modifiers: [])
        .accessibilityLabel("Compose")
    }
}
