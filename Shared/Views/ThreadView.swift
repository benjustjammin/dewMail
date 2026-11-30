import SwiftUI

/// The reading view: the conversation, expanded. Like Orvia, older messages in a long thread fold away (one tap to
/// open); the latest is always open. Sent messages show how their tracking is doing.
struct ThreadView: View {
    @Environment(MailStore.self) private var store
    let thread: MailThread
    @State private var expanded: Set<Message.ID> = []

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .firstTextBaseline) {
                    Text(thread.subject).font(.system(size: 22, weight: .semibold)).textSelection(.enabled)
                    Spacer()
                    if thread.isStarred { Image(systemName: "star.fill").foregroundStyle(.orange) }
                }
                ForEach(thread.messages) { message in
                    let open = message.id == thread.latest.id || expanded.contains(message.id)
                    MessageCard(message: message, open: open)
                        .onTapGesture { if message.id != thread.latest.id { toggle(message.id) } }
                }
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 22)
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .toolbar {
            ToolbarItemGroup {
                Button { store.archive(thread.id) } label: { Label("Archive", systemImage: "archivebox") }
                    .help("Archive (E)")
                Button { store.toggleStar(thread.id) } label: {
                    Label(thread.isStarred ? "Unstar" : "Star", systemImage: thread.isStarred ? "star.fill" : "star")
                }
                .help("Star (S)")
                Button { store.compose(replyingTo: thread) } label: { Label("Reply", systemImage: "arrowshape.turn.up.left") }
                    .help("Reply (R)")
            }
        }
        .onChange(of: thread.id) { expanded = [] }
    }

    private func toggle(_ id: Message.ID) {
        if expanded.contains(id) { expanded.remove(id) } else { expanded.insert(id) }
    }
}

private struct MessageCard: View {
    let message: Message
    let open: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                Avatar(person: message.from, size: 30)
                VStack(alignment: .leading, spacing: 1) {
                    Text(message.isFromMe ? "You" : message.from.displayName).font(.system(size: 13, weight: .semibold))
                    if open {
                        Text("to " + message.to.map(\.displayName).joined(separator: ", "))
                            .font(.system(size: 11.5)).foregroundStyle(.secondary)
                    } else {
                        Text(message.body.replacingOccurrences(of: "\n", with: " "))
                            .font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                Text(message.date.formatted(date: .abbreviated, time: .shortened))
                    .font(.system(size: 11.5)).foregroundStyle(.secondary)
            }
            if open {
                Text(message.body)
                    .font(.system(size: 14))
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let tracking = message.tracking {
                    TrackingBadge(tracking: tracking, long: true)
                        .padding(.horizontal, 9).padding(.vertical, 5)
                        .background(.quaternary.opacity(0.5), in: Capsule())
                }
            }
        }
        .padding(14)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .contentShape(Rectangle())
    }
}
