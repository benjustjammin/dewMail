import SwiftUI
import QuickLook

/// A conversation: each message on its own card (older ones folded to a line, the newest open), the subject above,
/// and on the Mac the actions with their keys and your reply writing at the bottom of the pane. Full screen on iPhone.
struct ThreadView: View {
    @Environment(MailStore.self) private var store
    let thread: MailThread
    /// Beside the list (Mac, open iPhone Duo, iPad): the actions sit above the subject, with a close button.
    var inPane = false
    /// Popped out: on the Mac its own window (its ✕ closes the window); on the open Duo and iPad, the whole screen.
    var inWindow = false
    /// In its own window: the email it shows (one picked from further up), or nil for the newest.
    var windowMessage: Message.ID?
    #if os(macOS)
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismiss) private var dismissWindow
    #endif
    /// iPhone Duo: Back and the actions live in the side column instead.
    @Environment(\.duoLayout) private var duo
    @State private var expanded: Set<Message.ID> = []
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    private var compactPadding: Bool { sizeClass == .compact }
    #else
    private let compactPadding = false
    #endif
    /// The actions at the top are out of sight: they float at the bottom instead.
    @State private var actionsBelow = false

    private var showsPaneActions: Bool {
        #if os(macOS)
        true
        #else
        inPane && !duo
        #endif
    }

    /// The widest a conversation gets (lines any longer are hard to read); it grows with the text.
    static var readingWidth: CGFloat { 780 * TextScale.shared.fit }

    @State private var scrollTarget: Message.ID?
    /// Mac: the pane's own width when you've dragged it (the email fills it); nil: the usual reading width.
    @Environment(\.readingWidth) private var readingWidth

    private func showFocusedMessage() {
        guard let id = store.focusMessage, thread.messages.contains(where: { $0.id == id }) else { return }
        store.focusMessage = nil
        expanded.insert(id)
        scrollTarget = id
    }

    var body: some View {
        ScrollViewReader { scroller in
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if showsPaneActions {
                        HStack(spacing: 6) {
                            ConversationActions(thread: thread)
                            #if os(macOS)
                            if !inWindow {
                                // Its own window, so the list has the room back.
                                Button {
                                    openWindow(id: "conversation", value: thread.id)
                                    store.selectedID = nil
                                } label: {
                                    Image(systemName: "macwindow.on.rectangle").frame(width: 26, height: 26).contentShape(Rectangle())
                                }
                                .buttonStyle(.plain).foregroundStyle(.secondary).help("Open in its own window")
                                .accessibilityLabel("Open in its own window")
                            }
                            #else
                            // No second window on iOS: fill the screen instead (and back).
                            Button { store.poppedOut.toggle() } label: {
                                Image(systemName: store.poppedOut ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                                    .frame(width: 26, height: 26).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).foregroundStyle(.secondary)
                            .accessibilityLabel(store.poppedOut ? "Show the list" : "Pop out")
                            #endif
                            Button {
                                #if os(macOS)
                                if inWindow { dismissWindow(); return }
                                #endif
                                store.selectedID = nil
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "xmark")
                                    #if os(macOS)
                                    if store.showKeyHints { KeyHint(key: "esc") }
                                    #endif
                                }
                                .frame(minWidth: 26, minHeight: 26)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).foregroundStyle(.secondary).help("Close (Esc)")
                            .keyboardShortcut(inWindow ? .cancelAction : nil)   // Esc closes a popped-out window
                        }
                        .padding(.bottom, 4)
                    }
                    HStack(alignment: .firstTextBaseline) {
                        Text(thread.subject).font(.dm(size: 19, weight: .semibold)).tracking(-0.2).textSelection(.enabled)
                        Spacer()
                        if thread.isStarred { Image(systemName: "star.fill").foregroundStyle(.orange).font(.dm(size: 13)) }
                    }
                    .padding(.bottom, 2)
                    // A reply you started (here or in Gmail), at the top so it isn't missed: carry on writing it.
                    if !inWindow {
                        ForEach(store.scheduled(in: thread.id)) { ScheduledCard(item: $0) }
                        if store.draft?.replyTo?.id != thread.id {
                            ForEach(store.drafts(in: thread.id)) { DraftCard(draft: $0) }
                        }
                    }
                    // Popped out: just the current (newest) email.
                    ForEach(inWindow ? [windowMessage.flatMap { id in thread.messages.first { $0.id == id } } ?? thread.latest]
                                     : store.newestFirst ? thread.messages.reversed() : thread.messages) { message in
                        let open = inWindow || message.id == thread.latest.id || expanded.contains(message.id)
                        MessageCard(message: message, open: open,
                                    toggle: message.id == thread.latest.id || inWindow ? nil : {
                                        if open { expanded.remove(message.id) } else { expanded.insert(message.id) }
                                    },
                                    poppedOut: inWindow)
                            .id(message.id)
                    }
                    if !thread.isLoaded { ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(8) }
                    Color.clear.frame(height: 1).id("end")
                }
                .padding(.horizontal, compactPadding ? 8 : 22)
                .padding(.vertical, 16)
                .padding(.top, duo ? 22 : 0)   // no top bar on the Duo: room from the screen's edge
                .frame(maxWidth: readingWidth ?? Self.readingWidth, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            // Once the actions at the top have scrolled out of sight, they float at the bottom (until you scroll
            // back up to them). Not tied to the very end: emails grow a little as their pictures load.
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.contentOffset.y > 64
            } action: { _, below in
                withAnimation(.spring(response: 0.38, dampingFraction: 0.82)) { actionsBelow = below }
            }
            .overlay(alignment: .bottom) {
                if showsPaneActions, actionsBelow, store.draft?.replyTo?.id != thread.id {
                    ConversationActions(thread: thread)
                        .fixedSize()
                        .padding(.horizontal, 10).padding(.vertical, 8)
                        .background(Theme.card, in: Capsule())
                        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08)))
                        .shadow(color: .black.opacity(0.14), radius: 14, y: 4)
                        .padding(.bottom, 18)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            #if os(macOS)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if let draft = store.draft, draft.replyTo?.id == thread.id, !store.isComposing {
                    // The email you're answering stays where you were reading it.
                    ComposeView(inline: true)
                        .padding(.horizontal, 14).padding(.bottom, 14)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.snappy(duration: 0.2), value: store.draft?.replyTo?.id == thread.id && !store.isComposing)
            #endif
            .onChange(of: scrollTarget) {
                guard let id = scrollTarget else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { withAnimation { scroller.scrollTo(id, anchor: .top) } }
                scrollTarget = nil
            }
        }
        .background(Theme.background.ignoresSafeArea())
        .onAppear { if UserDefaults.standard.bool(forKey: "DewMailActionsBelow") { actionsBelow = true } }   // debug: screenshots
        // From a notification: its email open (even one further up the conversation) and in view.
        .onAppear { showFocusedMessage() }
        .onChange(of: store.focusMessage) { showFocusedMessage() }
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !inPane && !duo { ToolbarItemGroup(placement: .bottomBar) {
                Button { store.archive(thread.id) } label: { Label(store.archiveLabel(thread).title, systemImage: store.archiveLabel(thread).symbol) }
                Spacer()
                Button { store.toggleStar(thread.id) } label: { Label("Star", systemImage: thread.isStarred ? "star.fill" : "star") }
                Spacer()
                Button(role: .destructive) { store.delete(thread.id) } label: { Label(store.deleteLabel(thread), systemImage: "trash") }
                Spacer()
                Button { store.forward(thread) } label: { Label("Forward", systemImage: "arrowshape.turn.up.right") }
                Spacer()
                // Tap to reply; hold for Reply All.
                Menu {
                    if store.canReplyAll(thread) {
                        Button("Reply All", systemImage: "arrowshape.turn.up.left.2") { store.compose(replyingTo: thread, all: true) }
                    }
                } label: { Label("Reply", systemImage: "arrowshape.turn.up.left") } primaryAction: { store.compose(replyingTo: thread) }
            } }
        }
        #endif
    }
}

/// One message on its card. Folded: who, a line of it, when. Open: who it's to, the email (HTML as designed, with
/// trackers taken out), and on what you sent, the read status (tap or hover for every open and click).
struct MessageCard: View {
    /// Plain-text email with its web links, email addresses and phone numbers clickable.
    static func linked(_ text: String) -> AttributedString {
        var out = AttributedString(text)
        let types: NSTextCheckingResult.CheckingType = [.link, .phoneNumber]
        guard let detector = try? NSDataDetector(types: types.rawValue) else { return out }
        for match in detector.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(match.range, in: text),
                  let lower = AttributedString.Index(range.lowerBound, within: out),
                  let upper = AttributedString.Index(range.upperBound, within: out) else { continue }
            let url = match.url ?? match.phoneNumber.flatMap { URL(string: "tel:" + $0.filter { "+0123456789".contains($0) }) }
            guard let url else { continue }
            out[lower..<upper].link = url
            out[lower..<upper].foregroundColor = Color(red: 0.16, green: 0.44, blue: 0.91)
        }
        return out
    }

    @Environment(MailStore.self) private var store
    let message: Message
    let open: Bool
    /// An earlier email in the conversation: folds and unfolds. Folded, the whole card opens it; open, only its header
    /// folds it, so clicking, selecting or scrolling in the email leaves it open. Nil: the newest (always open).
    var toggle: (() -> Void)?
    /// Its own window (Mac) or the full screen (iPhone): the pop-out button is left off there.
    var poppedOut = false
    #if os(macOS)
    @Environment(\.openWindow) private var openWindow
    #else
    @State private var showingAlone = false
    #endif
    @State private var allowImages: Bool?
    @State private var showQuoted = false
    @State private var showDetails = false
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    private var cardPadding: CGFloat { sizeClass == .compact ? 11 : 14 }
    #else
    private let cardPadding: CGFloat = 14
    #endif
    @State private var cleaned: (html: String, removed: Int)?
    /// Dark mode: this email in the sender's own colours (on white) rather than turned dark.
    @State private var originalColors = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                Avatar(person: message.from, size: 28)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(message.isFromMe ? "You" : message.from.displayName).font(.dm(size: 13, weight: .semibold))
                        if let tracking = message.tracking { ReadDrop(tracking: tracking) }
                    }
                    if open {
                        // "to Sarah, Tom ⌄": tap for who exactly, and when.
                        Button { withAnimation(.snappy(duration: 0.18)) { showDetails.toggle() } } label: {
                            HStack(spacing: 3) {
                                Text("to " + (message.to + (message.cc ?? [])).map(\.displayName).joined(separator: ", ")).lineLimit(1)
                                Image(systemName: "chevron.down").font(.dm(size: 8, weight: .bold))
                                    .rotationEffect(.degrees(showDetails ? 180 : 0))
                            }
                            .font(.dm(size: 11.5)).foregroundStyle(.secondary)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(showDetails ? "Hide details" : "Show who it's from and to, and when")
                    } else {
                        Text(message.body.replacingOccurrences(of: "\n", with: " "))
                            .font(.dm(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                if open, !message.isFromMe, message.unsubscribe != nil { UnsubscribeButton(message: message) }
                if open { MessageReplyMenu(message: message) }
                if open, !poppedOut { popOutButton }
                Text(message.date.formatted(date: .abbreviated, time: .shortened)).font(.dm(size: 11)).foregroundStyle(.secondary)
                if open, toggle != nil {
                    Image(systemName: "chevron.up").font(.dm(size: 10, weight: .semibold)).foregroundStyle(.tertiary)
                        .help("Fold this email")
                }
            }
            // Open: the header (not the email itself) folds it.
            .contentShape(Rectangle())
            .gesture(TapGesture().onEnded { withAnimation(.snappy(duration: 0.18)) { toggle?() } },
                     including: open && toggle != nil ? .all : .subviews)
            if open, showDetails { details.transition(.opacity.combined(with: .move(edge: .top))) }
            if open, !message.isFromMe, let invite = message.calendar.flatMap(Invite.init) {
                InviteCard(invite: invite, message: message)
            }
            if open {
                if let html = message.html {
                    let page = cleaned?.html ?? html
                    let images = allowImages ?? store.loadImages
                    let quoted = QuoteTrimmer.hasQuote(html: html, subject: message.subject)
                    imageBar(page: page, images: images)
                    HTMLMessage(html: page, allowRemote: images, hideQuotes: quoted && !showQuoted, originalColors: originalColors)
                    if quoted { quoteToggle }
                } else {
                    let split = QuoteTrimmer.split(text: message.body, subject: message.subject)
                    Text(Self.linked(showQuoted || !split.trimmed ? message.body : split.main))
                        .font(.dm(size: 13.5))
                        .lineSpacing(2.5)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if split.trimmed { quoteToggle }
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
        .padding(cardPadding)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .shadow(color: .black.opacity(0.03), radius: 5, y: 1)
        .contentShape(Rectangle())
        // Folded: anywhere on it opens it. Open, this is off entirely, so clicks reach the email (links, selecting).
        .gesture(TapGesture().onEnded { withAnimation(.snappy(duration: 0.18)) { toggle?() } },
                 including: !open && toggle != nil ? .all : .subviews)
        #if os(iOS)
        .fullScreenCover(isPresented: $showingAlone) { MessageAlone(message: message) }
        #endif
        .onAppear(perform: clean)
        .onAppear { if UserDefaults.standard.bool(forKey: "DewMailDetails") { showDetails = true } }   // debug: screenshots
        .onChange(of: store.blockTrackers) { clean() }
        .onChange(of: message.html) { clean() }
    }

    /// The full header: who it's from, to, copied in, and the exact date.
    private var details: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 4) {
            row("From", [message.from])
            row("To", message.to)
            if let cc = message.cc, !cc.isEmpty { row("Cc", cc) }
            GridRow {
                Text("Date").foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                Text(message.date.formatted(date: .complete, time: .standard)).textSelection(.enabled)
            }
        }
        .font(.dm(size: 11.5))
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.background.opacity(0.7), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private func row(_ label: String, _ people: [Person]) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(people.enumerated()), id: \.offset) { _, person in
                    Text(person.name.isEmpty ? person.email : "\(person.name)  <\(person.email)>").textSelection(.enabled)
                }
            }
        }
    }

    /// Gmail's "•••": shows or hides the earlier emails quoted underneath this one.
    private var quoteToggle: some View {
        Button { withAnimation(.snappy(duration: 0.18)) { showQuoted.toggle() } } label: {
            Image(systemName: "ellipsis")
                .font(.dm(size: 11, weight: .bold))
                .foregroundStyle(.secondary)
                .frame(width: 34, height: 18)
                .background(Color.primary.opacity(showQuoted ? 0.12 : 0.07), in: Capsule())
        }
        .buttonStyle(.plain)
        .help(showQuoted ? "Hide the earlier emails" : "Show the earlier emails quoted here")
        .accessibilityLabel(showQuoted ? "Hide quoted text" : "Show quoted text")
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
    /// Just this email, on its own: a window on the Mac (sized as you like), the full screen on the iPhone.
    private var popOutButton: some View {
        Button {
            #if os(macOS)
            if let thread = store.threads.first(where: { $0.messages.contains { $0.id == message.id } }) {
                openWindow(id: "conversation", value: thread.id + "/" + message.id)
            }
            #else
            showingAlone = true
            #endif
        } label: {
            Image(systemName: "arrow.up.left.and.arrow.down.right").font(.dm(size: 10.5, weight: .medium))
                .frame(width: 22, height: 22).contentShape(Rectangle())
        }
        .buttonStyle(.plain).foregroundStyle(.secondary)
        .help("Open this email in its own window")
        .accessibilityLabel("Open this email on its own")
    }

    @ViewBuilder private func imageBar(page: String, images: Bool) -> some View {
        let hasRemote = page.range(of: "<img[^>]+src=[\"']?(https?:)?//", options: [.regularExpression, .caseInsensitive]) != nil
        let removed = cleaned?.removed ?? 0
        let colors = scheme == .dark && emailHasOwnColors(page)
        if hasRemote || removed > 0 || colors {
            HStack(spacing: 10) {
                if hasRemote {
                    Button { allowImages = !images } label: {
                        Label(images ? "Hide images" : "Images are hidden. Load images", systemImage: images ? "photo" : "photo.badge.exclamationmark")
                    }
                    .buttonStyle(.borderless)
                }
                if colors {
                    // A designed email turned dark can lose something (a dark logo on a see-through background).
                    Button { originalColors.toggle() } label: {
                        Label(originalColors ? "Dark colours" : "Original colours", systemImage: "circle.lefthalf.filled")
                    }
                    .buttonStyle(.borderless)
                    .help(originalColors ? "Turn this email's colours dark" : "Show this email in the sender's own colours")
                }
                if removed > 0 {
                    Label("\(removed) tracker\(removed == 1 ? "" : "s") blocked", systemImage: "hand.raised")
                        .foregroundStyle(.secondary)
                        .help("Images senders use to see when you've opened their email were taken out (Settings → Privacy).")
                }
            }
            .font(.dm(size: 11))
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
                Image(systemName: "chevron.down").font(.dm(size: 7, weight: .bold)).opacity(0.6)
            }
            .font(.dm(size: 11, weight: .medium))
            .foregroundStyle(tracking.status >= .opened ? Theme.opened : Color.secondary)
            .padding(.horizontal, 9).frame(height: 22)
            .background((tracking.status >= .opened ? Theme.opened : Color.primary).opacity(0.08), in: Capsule())
        }
        .buttonStyle(.plain)
        .trackingDetails(isPresented: $showing, tracking: tracking)
    }
}

/// The files that came with a message. Click for Quick Look (which can share or save on iPhone); on the Mac, the
/// menu also opens it in its app or saves a copy.
struct AttachmentChips: View {
    @Environment(MailStore.self) private var store
    let attachments: [MailAttachment]
    @State private var preview: URL?
    @State private var loading: Set<MailAttachment.ID> = []
    @State private var problem: String?
    @State private var saved: [URL] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            FlowRow(spacing: 6) {
                ForEach(attachments) { file in
                    chip(file)
                        .contextMenu {
                            Button("Quick Look", systemImage: "eye") { run(file) { preview = $0 } }
                            Button("Download to \(store.downloads.name)", systemImage: "arrow.down.circle") { download([file]) }
                            #if os(macOS)
                            Button("Open", systemImage: "arrow.up.forward.app") { run(file) { NSWorkspace.shared.open($0) } }
                            Button("Save As…", systemImage: "square.and.arrow.down") { run(file, then: saveAs) }
                            #endif
                        }
                        .help("\(file.name) · \(file.sizeText)")
                }
            }
            HStack(spacing: 12) {
                if attachments.count > 1 {
                    Button { download(attachments) } label: { Label("Download all", systemImage: "arrow.down.circle") }
                        .buttonStyle(.borderless)
                }
                if !saved.isEmpty {
                    Label("Saved to \(store.downloads.name)", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    #if os(macOS)
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(saved) }.buttonStyle(.borderless)
                    #endif
                }
                if let problem { Text(problem).foregroundStyle(.orange).lineLimit(2) }
            }
            .font(.dm(size: 11))
        }
        .quickLookPreview($preview)
    }

    /// Tap the file to look at it; the arrow downloads it.
    private func chip(_ file: MailAttachment) -> some View {
        HStack(spacing: 7) {
            Button { run(file) { preview = $0 } } label: {
                HStack(spacing: 7) {
                    Image(systemName: file.symbol).foregroundStyle(Theme.opened).frame(width: 16)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(file.name).font(.dm(size: 11.5, weight: .medium)).lineLimit(1).truncationMode(.middle)
                        Text(file.sizeText).font(.dm(size: 10)).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: 170, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button { download([file]) } label: {
                Group {
                    if loading.contains(file.id) { ProgressView().controlSize(.mini) }
                    else { Image(systemName: "arrow.down.circle").font(.dm(size: 14)).foregroundStyle(.secondary) }
                }
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Download to \(store.downloads.name)")
        }
        .padding(.leading, 9).padding(.trailing, 6).padding(.vertical, 6)
        .background(Theme.background, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color.primary.opacity(0.07)))
    }

    private func run(_ file: MailAttachment, then action: @escaping (URL) -> Void) {
        loading.insert(file.id)
        problem = nil
        Task {
            do { action(try await store.file(for: file)) } catch { problem = error.localizedDescription }
            loading.remove(file.id)
        }
    }

    private func download(_ files: [MailAttachment]) {
        loading.formUnion(files.map(\.id))
        problem = nil
        Task {
            do { saved = try await store.download(files) } catch {
                problem = "Couldn't save to \(store.downloads.name): \(error.localizedDescription) Choose another folder in Settings → Downloads."
            }
            loading.subtract(files.map(\.id))
        }
    }

    #if os(macOS)
    private func saveAs(_ url: URL) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = url.lastPathComponent
        panel.directoryURL = store.downloads.folder
        guard panel.runModal() == .OK, let target = panel.url else { return }
        try? FileManager.default.removeItem(at: target)
        do { try FileManager.default.copyItem(at: url, to: target); saved = [target] } catch { problem = error.localizedDescription }
    }
    #else
    private func saveAs(_ url: URL) {}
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

extension EnvironmentValues {
    /// Set on the iPhone Duo, whose buttons go in the side column (see iOS/DewMailApp.swift).
    @Entry var duoLayout = false
}

/// A draft in the conversation: what it says so far, and a pencil to carry on (in place on the Mac).
struct DraftCard: View {
    @Environment(MailStore.self) private var store
    let draft: DraftSummary
    @State private var opening = false

    var body: some View {
        Button {
            opening = true
            Task { await store.openDraft(draft); opening = false }
        } label: {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "doc.text").font(.dm(size: 14)).foregroundStyle(.red.opacity(0.8))
                    .frame(width: 28, height: 28)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("Draft").font(.dm(size: 13, weight: .semibold)).foregroundStyle(.red.opacity(0.85))
                        Text(draft.date.listTime).font(.dm(size: 11)).foregroundStyle(.secondary)
                    }
                    Text(draft.snippet.isEmpty ? "(Nothing written yet)" : draft.snippet)
                        .font(.dm(size: 12.5)).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer(minLength: 8)
                Group {
                    if opening { ProgressView().controlSize(.small) }
                    else { Image(systemName: "pencil").font(.dm(size: 13, weight: .semibold)) }
                }
                .frame(width: 30, height: 30)
                .background(Theme.background, in: Circle())
                .help("Carry on writing")
            }
            .padding(14)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.red.opacity(0.25), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Delete Draft", systemImage: "trash", role: .destructive) { store.deleteGmailDraft(draft.id) }
        }
    }
}

/// A reply waiting to go at a set time: when, and what it says; Send Now or Cancel. Blue, where a draft is red.
struct ScheduledCard: View {
    @Environment(MailStore.self) private var store
    let item: ScheduledEmail

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "clock").font(.dm(size: 14)).foregroundStyle(Theme.opened)
                .frame(width: 28, height: 28)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("Scheduled").font(.dm(size: 13, weight: .semibold)).foregroundStyle(Theme.opened)
                    Text("sends " + item.sendAt.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute()))
                        .font(.dm(size: 11)).foregroundStyle(.secondary)
                }
                Text("To " + MailStore.names(item.to)).font(.dm(size: 12.5)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            Menu {
                Button("Send Now", systemImage: "paperplane") { store.sendScheduledNow(item.id) }
                Button("Cancel Sending", systemImage: "xmark", role: .destructive) { store.cancelScheduled(item.id) }
            } label: {
                Image(systemName: "ellipsis").font(.dm(size: 13, weight: .semibold))
                    .frame(width: 30, height: 30).background(Theme.background, in: Circle())
            }
            .menuStyle(.button).menuIndicator(.hidden).buttonStyle(.plain).fixedSize()
        }
        .padding(14)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .strokeBorder(Theme.opened.opacity(0.35), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
    }
}

#if os(macOS)
/// A conversation in its own window (popped out of the pane). Closes itself if the conversation goes (deleted).
struct ConversationWindow: View {
    @Environment(MailStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    /// A conversation ("thread"), or one email in it ("thread/message").
    let value: String
    private var id: MailThread.ID { String(value.split(separator: "/").first ?? "") }
    private var messageID: Message.ID? { value.split(separator: "/").dropFirst().first.map(String.init) }

    init(id value: String) { self.value = value }

    var body: some View {
        Group {
            if let thread = store.threads.first(where: { $0.id == id }) {
                ThreadView(thread: thread, inWindow: true, windowMessage: messageID)
                    .navigationTitle(title(thread))
            } else {
                ContentUnavailableView("This conversation has gone", systemImage: "tray")
            }
        }
        .frame(minWidth: 520, minHeight: 420)
        .background(Theme.background)
        .onAppear { store.ensureLoaded(id) }
        .onChange(of: store.threads.contains { $0.id == id }) { _, exists in if !exists { dismiss() } }
    }

    /// The subject; for one email from further up, whose it is and when.
    private func title(_ thread: MailThread) -> String {
        guard let messageID, let message = thread.messages.first(where: { $0.id == messageID }) else { return thread.subject }
        return "\(message.isFromMe ? "You" : message.from.displayName), \(message.date.formatted(date: .abbreviated, time: .shortened)): \(thread.subject)"
    }
}
#endif

/// A calendar invitation: what, when, where and who from, with Accept, Maybe and Decline (your answer shows once
/// given, and can be changed). A cancelled event just says so.
struct InviteCard: View {
    @Environment(MailStore.self) private var store
    let invite: Invite
    let message: Message
    @State private var sending: Invite.Answer?

    var body: some View {
        let answered = store.answer(for: invite)
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: invite.kind == .cancelled ? "calendar.badge.minus" : "calendar")
                    .font(.dm(size: 18)).foregroundStyle(invite.kind == .cancelled ? Color.red : Theme.opened)
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(invite.summary).font(.dm(size: 14, weight: .semibold))
                        .strikethrough(invite.kind == .cancelled)
                    if !invite.when.isEmpty { Text(invite.when).font(.dm(size: 12.5)) }
                    if let location = invite.location {
                        Label(location, systemImage: "mappin.and.ellipse").font(.dm(size: 12)).foregroundStyle(.secondary)
                            .lineLimit(2).textSelection(.enabled)
                    }
                    if let organizer = invite.organizer {
                        Text("From \(organizer.displayName)").font(.dm(size: 12)).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
                if invite.kind == .cancelled {
                    Text("Cancelled").font(.dm(size: 12, weight: .semibold)).foregroundStyle(.red)
                } else if let answered, sending == nil {
                    Label(answered.done, systemImage: answered.symbol).font(.dm(size: 12, weight: .semibold))
                        .foregroundStyle(answered == .declined ? Color.secondary : Theme.opened)
                }
            }
            if invite.kind == .request {
                HStack(spacing: 6) {
                    ForEach(Invite.Answer.allCases) { answer in
                        Button {
                            sending = answer
                            Task {
                                _ = await store.answer(invite, in: message, with: answer)
                                sending = nil
                            }
                        } label: {
                            HStack(spacing: 5) {
                                if sending == answer { ProgressView().controlSize(.mini) } else { Image(systemName: answer.symbol) }
                                Text(answer.title)
                            }
                            .font(.dm(size: 12, weight: .medium))
                            .padding(.horizontal, 12).frame(height: 28)
                            .background(answered == answer ? Theme.opened.opacity(0.16) : Color.primary.opacity(0.05), in: Capsule())
                            .foregroundStyle(answered == answer ? Theme.opened : Color.primary)
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(sending != nil)
                    }
                }
                .padding(.leading, 34)
            }
        }
        .padding(12)
        .background(Theme.opened.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.opened.opacity(0.15)))
    }
}

/// "Unsubscribe" on a mailing list's email: asks first (with the choice to archive it too), then does it by itself
/// where the sender allows, or opens their page to finish.
private struct UnsubscribeButton: View {
    @Environment(MailStore.self) private var store
    @Environment(\.openURL) private var openURL
    let message: Message
    @State private var asking = false
    @State private var working = false
    @State private var problem: String?

    private var done: Bool { store.unsubscribed.contains(message.from.email.lowercased()) }

    var body: some View {
        Group {
            if done {
                Label("Unsubscribed", systemImage: "checkmark").foregroundStyle(.secondary)
            } else if working {
                ProgressView().controlSize(.mini)
            } else {
                Button("Unsubscribe") { asking = true }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color(red: 0.16, green: 0.44, blue: 0.91))
                    .help("Stop emails from \(message.from.email)")
            }
        }
        .font(.dm(size: 11, weight: .medium))
        .lineLimit(1)
        .confirmationDialog("Unsubscribe from \(message.from.displayName)?", isPresented: $asking, titleVisibility: .visible) {
            Button("Unsubscribe") { go(archive: false) }
            Button("Unsubscribe and Archive") { go(archive: true) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Dew Mail will ask \(message.from.email) to stop sending you emails.")
        }
        .alert("Couldn't unsubscribe", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("OK") { problem = nil }
        } message: { Text(problem ?? "") }
    }

    private func go(archive: Bool) {
        working = true
        Task {
            let outcome = await store.unsubscribe(from: message)
            working = false
            switch outcome {
            case .done: break
            case .finishOnPage(let url): openURL(url)
            case .failed(let text): problem = text; return
            }
            if archive, let thread = store.threads.first(where: { $0.messages.contains { $0.id == message.id } }) {
                store.archive(thread.id)
            }
        }
    }
}

/// On each open email in a conversation: reply to that one (its sender, and it's what's quoted); the menu adds
/// Reply All when it went to others too. Earlier emails can have had more people on them than the newest.
private struct MessageReplyMenu: View {
    @Environment(MailStore.self) private var store
    let message: Message
    @State private var blocking: Person?

    var body: some View {
        if let thread = store.threads.first(where: { $0.messages.contains { $0.id == message.id } }) {
            Menu {
                Button("Reply", systemImage: "arrowshape.turn.up.left") { store.compose(replyingTo: thread, message: message) }
                if store.canReplyAll(thread, message: message) {
                    Button("Reply All", systemImage: "arrowshape.turn.up.left.2") {
                        store.compose(replyingTo: thread, all: true, message: message)
                    }
                }
                if !message.isFromMe {
                    Divider()
                    SenderMenuItems(person: message.from, blocking: $blocking)
                }
            } label: {
                Image(systemName: store.canReplyAll(thread, message: message) ? "arrowshape.turn.up.left.2" : "arrowshape.turn.up.left")
                    .font(.dm(size: 11, weight: .medium))
            } primaryAction: {
                store.compose(replyingTo: thread, message: message)
            }
            #if os(macOS)
            .menuStyle(.borderlessButton)
            .menuIndicator(.visible)
            #endif
            .fixedSize()
            .foregroundStyle(.secondary)
            .help("Reply to this email (the arrow beside it: Reply All, Mute or Block the sender)")
            .accessibilityLabel("Reply to this email")
            .blockConfirmation($blocking)
        }
    }
}

extension EnvironmentValues {
    /// How wide a conversation's emails may get (nil: the usual reading width).
    @Entry var readingWidth: CGFloat? = nil
}

#if os(iOS)
/// iPhone: one email from a conversation, full screen, to read on its own.
private struct MessageAlone: View {
    @Environment(\.dismiss) private var dismiss
    let message: Message

    var body: some View {
        NavigationStack {
            ScrollView {
                MessageCard(message: message, open: true, poppedOut: true).padding(12)
            }
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle(message.subject ?? "")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}
#endif
