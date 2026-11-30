import SwiftUI
import QuickLook

/// A conversation: each message on its own card (older ones folded to a line, the newest open), the subject above,
/// and on the Mac the actions with their keys and your reply writing at the bottom of the pane. Full screen on iPhone.
struct ThreadView: View {
    @Environment(MailStore.self) private var store
    let thread: MailThread
    @State private var expanded: Set<Message.ID> = []

    var body: some View {
        ScrollViewReader { scroller in
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    #if os(macOS)
                    HStack(spacing: 6) {
                        ConversationActions(thread: thread)
                        Button { store.selectedID = nil } label: { Image(systemName: "xmark").frame(width: 26, height: 26) }
                            .buttonStyle(.plain).foregroundStyle(.secondary).help("Close (Esc)")
                    }
                    .padding(.bottom, 4)
                    #endif
                    HStack(alignment: .firstTextBaseline) {
                        Text(thread.subject).font(.system(size: 19, weight: .semibold)).tracking(-0.2).textSelection(.enabled)
                        Spacer()
                        if thread.isStarred { Image(systemName: "star.fill").foregroundStyle(.orange).font(.system(size: 13)) }
                    }
                    .padding(.bottom, 2)
                    ForEach(thread.messages) { message in
                        let open = message.id == thread.latest.id || expanded.contains(message.id)
                        MessageCard(message: message, open: open)
                            .onTapGesture {
                                guard message.id != thread.latest.id else { return }
                                withAnimation(.snappy(duration: 0.18)) { if open { expanded.remove(message.id) } else { expanded.insert(message.id) } }
                            }
                    }
                    if !thread.isLoaded { ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(8) }
                    Color.clear.frame(height: 1).id("end")
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 16)
                .frame(maxWidth: 780, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            #if os(macOS)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if let draft = store.draft, draft.replyTo?.id == thread.id, !store.isComposing {
                    ComposeView(inline: true)
                        .padding(.horizontal, 14).padding(.bottom, 14)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                        .onAppear { withAnimation { scroller.scrollTo("end") } }
                }
            }
            .animation(.snappy(duration: 0.2), value: store.draft?.replyTo?.id == thread.id && !store.isComposing)
            #endif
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

/// One message on its card. Folded: who, a line of it, when. Open: who it's to, the email (HTML as designed, with
/// trackers taken out), and on what you sent, the read status (tap or hover for every open and click).
struct MessageCard: View {
    @Environment(MailStore.self) private var store
    let message: Message
    let open: Bool
    @State private var allowImages: Bool?
    @State private var cleaned: (html: String, removed: Int)?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                Avatar(person: message.from, size: 28)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(message.isFromMe ? "You" : message.from.displayName).font(.system(size: 13, weight: .semibold))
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
                    let page = cleaned?.html ?? html
                    let images = allowImages ?? store.loadImages
                    imageBar(page: page, images: images)
                    HTMLMessage(html: page, allowRemote: images)
                } else {
                    Text(message.body)
                        .font(.system(size: 13.5))
                        .lineSpacing(2.5)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                let shown = inlineIDs
                if message.attachments.contains(where: { !shown.contains($0.contentID ?? "") }) {
                    AttachmentChips(attachments: message.attachments.filter { !shown.contains($0.contentID ?? "") })
                }
                if let tracking = message.tracking, tracking.status >= .delivered {
                    TrackingPill(tracking: tracking)
                }
            }
        }
        .padding(14)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .shadow(color: .black.opacity(0.03), radius: 5, y: 1)
        .contentShape(Rectangle())
        .onAppear(perform: clean)
        .onChange(of: store.blockTrackers) { clean() }
        .onChange(of: message.html) { clean() }
    }

    /// Pictures that appear inside the email (so they aren't listed again as attachments).
    private var inlineIDs: Set<String> {
        guard let html = message.html else { return [] }
        return Set(message.attachments.compactMap(\.contentID).filter { html.range(of: "cid:" + $0, options: .caseInsensitive) != nil })
    }

    private func clean() {
        guard let html = message.html else { return }
        let result = TrackerFilter.clean(html, blockTrackers: store.blockTrackers, ownHost: store.tracker.host)
        cleaned = result
        guard !inlineIDs.isEmpty else { return }
        // Fill in the pictures sent with the email (logos in signatures, photos pasted in).
        Task {
            var page = result.html
            for (cid, url) in await store.inlineImages(for: message, in: page) {
                page = page.replacingOccurrences(of: "cid:" + cid, with: url, options: .caseInsensitive)
            }
            cleaned = (page, result.removed)
        }
    }

    /// Images: hidden (with Load images) or shown (with Hide images), and how many trackers were taken out.
    @ViewBuilder private func imageBar(page: String, images: Bool) -> some View {
        let hasRemote = page.range(of: "<img[^>]+src=[\"']?(https?:)?//", options: [.regularExpression, .caseInsensitive]) != nil
        let removed = cleaned?.removed ?? 0
        if hasRemote || removed > 0 {
            HStack(spacing: 10) {
                if hasRemote {
                    Button { allowImages = !images } label: {
                        Label(images ? "Hide images" : "Images are hidden. Load images", systemImage: images ? "photo" : "photo.badge.exclamationmark")
                    }
                    .buttonStyle(.borderless)
                }
                if removed > 0 {
                    Label("\(removed) tracker\(removed == 1 ? "" : "s") blocked", systemImage: "hand.raised")
                        .foregroundStyle(.secondary)
                        .help("Images senders use to see when you've opened their email were taken out (Settings → Privacy).")
                }
            }
            .font(.system(size: 11))
        }
    }
}

/// "Opened 12:24 · 3 times" under a sent message; tap for the full timeline.
struct TrackingPill: View {
    let tracking: Tracking
    @State private var showing = false

    var body: some View {
        Button { showing.toggle() } label: {
            HStack(spacing: 5) {
                Image(systemName: tracking.status >= .opened ? "drop.fill" : "drop")
                Text(ReadDrop(tracking: tracking).description)
                Image(systemName: "chevron.down").font(.system(size: 7, weight: .bold)).opacity(0.6)
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(tracking.status >= .opened ? Theme.opened : Color.secondary)
            .padding(.horizontal, 9).frame(height: 22)
            .background((tracking.status >= .opened ? Theme.opened : Color.primary).opacity(0.08), in: Capsule())
        }
        .buttonStyle(.plain)
        .popover(isPresented: $showing, arrowEdge: .bottom) { TrackingDetails(tracking: tracking) }
    }
}

/// The files that came with a message. Click for Quick Look (which can share or save on iPhone); on the Mac, the
/// menu also opens it in its app or saves a copy.
struct AttachmentChips: View {
    @Environment(MailStore.self) private var store
    let attachments: [MailAttachment]
    @State private var preview: URL?
    @State private var loading: MailAttachment.ID?
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            FlowRow(spacing: 6) {
                ForEach(attachments) { file in
                    Button { run(file) { preview = $0 } } label: { chip(file) }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button("Quick Look", systemImage: "eye") { run(file) { preview = $0 } }
                            #if os(macOS)
                            Button("Open", systemImage: "arrow.up.forward.app") { run(file) { NSWorkspace.shared.open($0) } }
                            Button("Save…", systemImage: "square.and.arrow.down") { run(file, then: save) }
                            #endif
                        }
                        .help("\(file.name) · \(file.sizeText)")
                }
            }
            if let problem { Text(problem).font(.system(size: 11)).foregroundStyle(.orange) }
        }
        .quickLookPreview($preview)
    }

    private func chip(_ file: MailAttachment) -> some View {
        HStack(spacing: 7) {
            if loading == file.id { ProgressView().controlSize(.mini).frame(width: 16) }
            else { Image(systemName: file.symbol).foregroundStyle(Theme.opened).frame(width: 16) }
            VStack(alignment: .leading, spacing: 0) {
                Text(file.name).font(.system(size: 11.5, weight: .medium)).lineLimit(1).truncationMode(.middle)
                Text(file.sizeText).font(.system(size: 10)).foregroundStyle(.secondary)
            }
            .frame(maxWidth: 170, alignment: .leading)
        }
        .padding(.horizontal, 9).padding(.vertical, 6)
        .background(Theme.background, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color.primary.opacity(0.07)))
        .contentShape(Rectangle())
    }

    private func run(_ file: MailAttachment, then action: @escaping (URL) -> Void) {
        loading = file.id
        problem = nil
        Task {
            do { action(try await store.file(for: file)) } catch { problem = error.localizedDescription }
            loading = nil
        }
    }

    #if os(macOS)
    private func save(_ url: URL) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = url.lastPathComponent
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        guard panel.runModal() == .OK, let target = panel.url else { return }
        try? FileManager.default.removeItem(at: target)
        do { try FileManager.default.copyItem(at: url, to: target) } catch { problem = error.localizedDescription }
    }
    #else
    private func save(_ url: URL) {}
    #endif
}

/// Lays chips out in rows, wrapping when the row is full.
struct FlowRow: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0, widest: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width { y += row + spacing; x = 0; row = 0 }
            x += size.width + spacing
            row = max(row, size.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: min(widest, width), height: y + row)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, row: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX { y += row + spacing; x = bounds.minX; row = 0 }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            row = max(row, size.height)
        }
    }
}
