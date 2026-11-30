import SwiftUI

/// A conversation, Newton-style (older messages fold to a line; the newest is open): full screen on iPhone, in the
/// pane beside the list on the Mac, with the actions and their keys under the subject.
struct ThreadView: View {
    @Environment(MailStore.self) private var store
    let thread: MailThread
    @State private var expanded: Set<Message.ID> = []

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Text(thread.subject).font(.system(size: 19, weight: .semibold)).textSelection(.enabled)
                    Spacer()
                    if thread.isStarred { Image(systemName: "star.fill").foregroundStyle(.orange) }
                    #if os(macOS)
                    Button { store.selectedID = nil } label: { Image(systemName: "xmark").font(.system(size: 11, weight: .semibold)) }
                        .buttonStyle(.plain).foregroundStyle(.secondary).help("Close (Esc)")
                    #endif
                }
                #if os(macOS)
                ConversationActions(thread: thread)
                #endif
                VStack(spacing: 0) {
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
                    if !thread.isLoaded { ProgressView().padding(10) }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .padding(16)
        }
        .background(Theme.background)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .bottomBar) {
                Button { store.archive(thread.id) } label: { Label("Archive", systemImage: "archivebox") }
                Spacer()
                Button { store.toggleStar(thread.id) } label: { Label("Star", systemImage: thread.isStarred ? "star.fill" : "star") }
                Spacer()
                Button { store.compose(replyingTo: thread) } label: { Label("Reply", systemImage: "arrowshape.turn.up.left") }
            }
        }
        #endif
    }
}

/// One message in a conversation. Folded: a single line (who, a line of it, when). Open: who it's to, the email as
/// designed (remote images held back until you allow them), and, on what you sent, how its tracking is doing.
struct MessageView: View {
    let message: Message
    let open: Bool
    @State private var allowImages = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 9) {
                Avatar(person: message.from, size: 24)
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 6) {
                        Text(message.isFromMe ? "You" : message.from.displayName).font(.system(size: 12.5, weight: .semibold))
                        if let tracking = message.tracking { ReadDrop(tracking: tracking) }
                    }
                    Text(open ? "to " + message.to.map(\.displayName).joined(separator: ", ")
                              : message.body.replacingOccurrences(of: "\n", with: " "))
                        .font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                Text(message.date.formatted(date: .abbreviated, time: .shortened)).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            if open {
                if let html = message.html {
                    if !allowImages, html.range(of: "<img[^>]+src=[\"']?https?:", options: [.regularExpression, .caseInsensitive]) != nil {
                        Button { allowImages = true } label: {
                            Label("Images are hidden so the sender can't tell you've opened it. Load images", systemImage: "photo")
                                .font(.system(size: 11))
                        }
                        .buttonStyle(.borderless)
                    }
                    HTMLMessage(html: html, allowRemote: allowImages)
                        .padding(.leading, 33)
                } else {
                    Text(message.body)
                        .font(.system(size: 13.5))
                        .lineSpacing(2.5)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.leading, 33)
                }
                if let tracking = message.tracking, tracking.status >= .delivered {
                    Text(ReadDrop(tracking: tracking).description)
                        .font(.system(size: 11)).foregroundStyle(tracking.status >= .opened ? Theme.opened : Color.secondary)
                        .padding(.leading, 33)
                }
            }
        }
        .padding(.vertical, 9)
    }
}
