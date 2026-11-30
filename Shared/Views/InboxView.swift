import SwiftUI

/// The inbox overview, after Orvia: a big title with a one-line summary, Synced and Compose on the right, the
/// mailboxes as tabs in a pill, and the conversations in soft cards on a warm background, grouped by day with Starred
/// always first. Sent emails carry Dew's read status (a drop: grey = delivered, blue = opened).
struct InboxView: View {
    @Environment(MailStore.self) private var store
    /// iPhone: tapping a row pushes the conversation instead of selecting it beside the list.
    var onOpen: ((MailThread) -> Void)?

    var body: some View {
        ScrollViewReader { scroller in
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header
                    tabs
                    ForEach(store.sections, id: \.title) { section in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 6) {
                                if section.isStarred { Image(systemName: "star.fill").foregroundStyle(.orange).font(.system(size: 11)) }
                                Text(section.title)
                            }
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .padding(.leading, 6)
                            VStack(spacing: 0) {
                                ForEach(Array(section.threads.enumerated()), id: \.element.id) { index, thread in
                                    InboxRow(thread: thread, isSelected: store.selectedID == thread.id)
                                        .id(thread.id)
                                        .onTapGesture { onOpen?(thread) ?? store.open(thread) }
                                    if index < section.threads.count - 1 { Divider().padding(.leading, 74) }
                                }
                            }
                            .padding(.vertical, 6)
                            .background(Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                            .shadow(color: .black.opacity(0.04), radius: 10, y: 2)
                        }
                    }
                    if store.sections.isEmpty {
                        ContentUnavailableView(store.mailbox == .inbox ? "All done" : "Nothing here",
                                               systemImage: store.mailbox == .inbox ? "checkmark.circle" : store.mailbox.symbol)
                            .padding(.top, 40)
                    }
                }
                .padding(.horizontal, 28)
                .padding(.top, 18)
                .padding(.bottom, 40)
            }
            .onChange(of: store.selectedID) { if let id = store.selectedID { withAnimation { scroller.scrollTo(id) } } }
        }
        .background(Theme.background)
    }

    // MARK: Header

    @ViewBuilder private var header: some View {
        ViewThatFits(in: .horizontal) {
            wideHeader
            narrowHeader
        }
    }

    /// iPhone: title and summary, with Compose as a round button.
    private var narrowHeader: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 4) {
                Text(store.mailbox.title).font(.system(size: 30, weight: .bold)).tracking(-0.5)
                summaryLine(size: 13)
            }
            Spacer()
            Button { store.compose() } label: {
                Image(systemName: "square.and.pencil").font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Theme.composeText).frame(width: 46, height: 46).background(Theme.compose, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Compose")
        }
    }

    private var wideHeader: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                Text(store.mailbox.title).font(.system(size: 34, weight: .bold)).tracking(-0.5)
                summaryLine(size: 14)
            }
            Spacer(minLength: 12)
            if let synced = store.lastSynced {
                VStack(alignment: .trailing, spacing: 2) {
                    Circle().fill(store.error == nil && store.status == nil ? Color.green : Color.orange).frame(width: 7, height: 7)
                    Text(store.isLoading ? "Syncing…" : "Synced " + synced.formatted(date: .omitted, time: .shortened))
                        .font(.system(size: 13)).foregroundStyle(.secondary)
                    if let status = store.status {
                        Text(status).font(.system(size: 11)).foregroundStyle(.orange)
                    }
                }
                .padding(.top, 8)
            }
            HStack(spacing: 2) {
                Button { Task { await store.refresh() } } label: { Image(systemName: "arrow.clockwise").frame(width: 34, height: 34) }
                    .help("Refresh (⇧⌘R)")
                Button { store.markAllRead() } label: { Image(systemName: "checkmark.circle").frame(width: 34, height: 34) }
                    .help("Mark all as read")
                #if os(macOS)
                SettingsLink { Image(systemName: "gearshape").frame(width: 34, height: 34) }.help("Settings (⌘,)")
                #endif
            }
            .buttonStyle(.plain)
            .font(.system(size: 15))
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(Theme.card, in: Capsule())
            Button { store.compose() } label: {
                HStack(spacing: 8) {
                    Image(systemName: "square.and.pencil")
                    Text("Compose")
                    #if os(macOS)
                    Text("C").font(.system(size: 11, weight: .medium, design: .rounded)).opacity(0.55)
                    #endif
                }
                .font(.system(size: 14.5, weight: .semibold))
                .foregroundStyle(Theme.composeText)
                .padding(.horizontal, 18)
                .frame(height: 42)
                .background(Theme.compose, in: Capsule())
            }
            .buttonStyle(.plain)
            .keyboardShortcut("c", modifiers: [])
        }
    }

    /// "4 today · 3 unread", then who's signed in, or a Sign in button while it's sample mail.
    private func summaryLine(size: CGFloat) -> some View {
        HStack(spacing: 10) {
            Text(store.summary).font(.system(size: size)).foregroundStyle(.secondary)
            if store.isSignedIn {
                #if os(macOS)
                Text(store.account ?? "").font(.system(size: size - 1)).foregroundStyle(.tertiary).lineLimit(1)
                #endif
            } else {
                Button("Sign in with Google") { Task { await store.signIn() } }
                    .font(.system(size: size - 1, weight: .medium))
                    .buttonStyle(.borderless)
            }
        }
    }

    // MARK: Tabs

    private var tabs: some View {
        ScrollView(.horizontal, showsIndicators: false) { tabRow }.scrollClipDisabled()
    }

    private var tabRow: some View {
        HStack(spacing: 2) {
            ForEach(Mailbox.allCases) { box in
                let selected = store.mailbox == box
                let count = box == .inbox ? store.unreadCount : 0
                Button {
                    store.mailbox = box
                    store.selectedID = nil
                    Task { await store.refresh() }   // lists Sent or Archive the first time
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: selected ? box.symbol + ".fill" : box.symbol)
                        Text(box.title)
                        if count > 0 {
                            Text("\(count)").font(.system(size: 11, weight: .bold))
                                .foregroundStyle(selected ? Theme.compose : Theme.composeText)
                                .frame(minWidth: 20, minHeight: 20)
                                .background(selected ? Theme.composeText : Theme.compose, in: Circle())
                        }
                    }
                    .font(.system(size: 14, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Theme.composeText : Color.primary)
                    .padding(.horizontal, 16)
                    .frame(height: 38)
                    .background(selected ? Theme.compose : Color.clear, in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .background(Theme.card, in: Capsule())
    }
}

/// One conversation: unread dot, avatar, sender, subject (after the read-status drop on sent mail), a line of the
/// latest message; star, message count and time on the right.
struct InboxRow: View {
    @Environment(MailStore.self) private var store
    let thread: MailThread
    var isSelected = false
    @State private var hovering = false

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Circle().fill(thread.isUnread ? Theme.unread : .clear).frame(width: 8, height: 8).padding(.top, 15)
            Avatar(person: thread.correspondent, size: 40)
            VStack(alignment: .leading, spacing: 3) {
                Text(thread.correspondent.displayName)
                    .font(.system(size: 15, weight: thread.isUnread ? .semibold : .medium))
                    .lineLimit(1)
                HStack(spacing: 6) {
                    if let tracking = thread.tracking { ReadDrop(tracking: tracking) }
                    Text(thread.subject).font(.system(size: 14)).lineLimit(1)
                }
                Text(thread.snippet).font(.system(size: 13.5)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 12)
            HStack(spacing: 8) {
                if hovering || thread.isStarred {
                    Button { store.toggleStar(thread.id) } label: {
                        Image(systemName: thread.isStarred ? "star.fill" : "star")
                            .foregroundStyle(thread.isStarred ? Color.orange : Color.secondary)
                    }
                    .buttonStyle(.plain)
                    .help(thread.isStarred ? "Unstar (S)" : "Star (S)")
                }
                if thread.messages.count > 1 {
                    Text("\(thread.messages.count)").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.secondary)
                        .frame(minWidth: 22, minHeight: 20).background(.quaternary.opacity(0.6), in: Circle())
                }
                Text(thread.date.listTime).font(.system(size: 13)).foregroundStyle(.secondary).monospacedDigit()
            }
            .font(.system(size: 13))
            .padding(.top, 2)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 13)
        .background(isSelected ? Color.accentColor.opacity(0.10) : hovering ? Color.primary.opacity(0.03) : .clear,
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .padding(.horizontal, 6)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .contextMenu {
            Button(thread.isStarred ? "Unstar" : "Star", systemImage: "star") { store.toggleStar(thread.id) }
            Button("Mark as Unread", systemImage: "envelope.badge") { store.markUnread(thread.id) }
            Button("Archive", systemImage: "archivebox") { store.archive(thread.id) }
        }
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
                        Image(systemName: "arrow.up.right").font(.system(size: 6.5, weight: .heavy)).foregroundStyle(Theme.opened)
                            .offset(x: 5, y: 1)
                    }
            }
        }
        .font(.system(size: 11.5, weight: .semibold))
        .frame(width: 14)
        .help(description)
        .accessibilityLabel(description)
    }

    private var description: String {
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

/// The warm, soft palette (Orvia-like), in light and dark.
enum Theme {
    static let background = dynamic(light: (0.965, 0.957, 0.945), dark: (0.10, 0.098, 0.094))
    static let card = dynamic(light: (1, 1, 1), dark: (0.15, 0.145, 0.14))
    static let compose = dynamic(light: (0.10, 0.10, 0.10), dark: (0.95, 0.94, 0.92))
    static let composeText = dynamic(light: (1, 1, 1), dark: (0.08, 0.08, 0.08))
    static let unread = Color(red: 0.72, green: 0.36, blue: 0.24)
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
