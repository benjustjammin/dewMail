import SwiftUI

/// The middle column (or the main screen on iPhone): Starred pinned at the top of the inbox, then everything else.
struct ThreadList: View {
    @Environment(MailStore.self) private var store

    var body: some View {
        @Bindable var store = store
        List(selection: $store.selectedID) {
            if store.mailbox == .inbox, !store.starredThreads.isEmpty {
                Section(isExpanded: $store.starredExpanded) {
                    ForEach(store.starredThreads) { ThreadRow(thread: $0).tag($0.id) }
                } header: {
                    Label("Starred", systemImage: "star.fill").foregroundStyle(.orange)
                }
            }
            Section {
                ForEach(store.threads(in: store.mailbox)) { ThreadRow(thread: $0).tag($0.id) }
            } header: {
                if store.mailbox == .inbox, !store.starredThreads.isEmpty { Text("Inbox") }
            }
        }
        .listStyle(.sidebar)
        .overlay {
            if store.visibleThreads.isEmpty {
                ContentUnavailableView(store.mailbox == .inbox ? "All done" : "Nothing here",
                                       systemImage: store.mailbox == .inbox ? "checkmark.circle" : store.mailbox.symbol,
                                       description: Text(store.mailbox == .inbox ? "Your inbox is clear." : ""))
            }
        }
        .onChange(of: store.selectedID) { if let thread = store.selected { store.open(thread) } }
        .navigationTitle(store.mailbox.title)
    }
}

/// One conversation in the list: avatar, sender, time, subject, a line of the latest message, and its star.
struct ThreadRow: View {
    @Environment(MailStore.self) private var store
    let thread: MailThread

    var body: some View {
        HStack(alignment: .top, spacing: 11) {
            Avatar(person: thread.correspondent)
                .overlay(alignment: .topLeading) {
                    if thread.isUnread {
                        Circle().fill(Color.accentColor).frame(width: 9, height: 9).offset(x: -3, y: -1)
                    }
                }
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline) {
                    Text(thread.correspondent.displayName)
                        .font(.system(size: 13.5, weight: thread.isUnread ? .semibold : .regular))
                        .lineLimit(1)
                    if thread.messages.count > 1 {
                        Text("\(thread.messages.count)").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 6)
                    Text(thread.date.listTime).font(.system(size: 11.5)).foregroundStyle(.secondary)
                }
                Text(thread.subject)
                    .font(.system(size: 12.5, weight: thread.isUnread ? .medium : .regular))
                    .lineLimit(1)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(thread.snippet).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(2)
                    Spacer(minLength: 0)
                    if let tracking = thread.tracking, thread.latest.isFromMe || store.mailbox == .sent {
                        TrackingBadge(tracking: tracking)
                    }
                }
            }
            Button { store.toggleStar(thread.id) } label: {
                Image(systemName: thread.isStarred ? "star.fill" : "star")
                    .font(.system(size: 12))
                    .foregroundStyle(thread.isStarred ? Color.orange : Color.secondary.opacity(0.5))
            }
            .buttonStyle(.plain)
            .padding(.top, 1)
            .accessibilityLabel(thread.isStarred ? "Unstar" : "Star")
        }
        .padding(.vertical, 6)
        .contextMenu {
            Button(thread.isStarred ? "Unstar" : "Star", systemImage: "star") { store.toggleStar(thread.id) }
            Button("Mark as Unread", systemImage: "envelope.badge") { store.markUnread(thread.id) }
            Button("Archive", systemImage: "archivebox") { store.archive(thread.id) }
        }
        #if os(iOS)
        .swipeActions(edge: .leading) {
            Button { store.toggleStar(thread.id) } label: { Label("Star", systemImage: thread.isStarred ? "star.slash" : "star") }
                .tint(.orange)
        }
        .swipeActions(edge: .trailing) {
            Button { store.archive(thread.id) } label: { Label("Archive", systemImage: "archivebox") }.tint(.indigo)
        }
        #endif
    }
}
