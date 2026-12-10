import SwiftUI
import UniformTypeIdentifiers

/// Writing, in the inbox's look. In its own window (new emails, or a reply popped out) or, on the Mac, at the bottom
/// of the conversation you're replying to. From (your aliases), To, Subject; the words with spelling and autocorrect;
/// your signature; attachments; then Track (the drop), Notify and Send. The draft lives in the store, so popping a
/// reply out keeps every word.
struct ComposeView: View {
    @Environment(MailStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    var inline = false

    @State private var sending = false
    @State private var problem: String?
    @State private var attaching = false
    @State private var dropping = false
    @State private var formatting = RichTextController()
    /// iOS: while the keyboard's up there's half the room, so the signature preview steps aside (its menu stays).
    @State private var keyboardUp = false
    @State private var showingLater = false
    @State private var choosingDay = false
    @State private var pickedTime = Date.now
    @FocusState private var focus: Field?
    private enum Field { case to, cc, bcc, subject }
    @State private var showingCopies = false
    /// People matching what you're typing in To, Cc or Bcc, and the one Return or Tab would pick.
    @State private var suggestions: [Person] = []
    @State private var suggestedFor: Field?
    @State private var highlight = 0
    /// An address field's height, so the suggestions open just beneath it.
    @State private var fieldHeight: CGFloat = 40

    private var draft: Binding<Draft> {
        Binding(get: { store.draft ?? Draft() }, set: { store.draft = $0 })
    }

    var body: some View {
        let reply = store.draft?.replyTo
        VStack(spacing: inline ? 8 : 10) {
            header(reply: reply)
            if !inline || store.sendingAliases.count > 1 || copiesShown {
                VStack(spacing: 0) {
                    if store.sendingAliases.count > 1 {
                        fromRow
                        if !inline || copiesShown { Divider() }
                    }
                    // The reply under a conversation: To, Cc and Bcc once you ask for them.
                    if inline, copiesShown {
                        field("To", text: draft.to, prompt: "name@example.com", focus: .to)
                        Divider()
                        field("Cc", text: draft.cc, prompt: "Copy in", focus: .cc)
                        Divider()
                        field("Bcc", text: draft.bcc, prompt: "Copy in privately", focus: .bcc)
                    }
                    if !inline {
                        field("To", text: draft.to, prompt: "name@example.com", focus: .to)
                            .overlay(alignment: .topTrailing) {   // on the To line, clear of any suggestions
                                if !copiesShown {
                                    Button("Cc Bcc") { withAnimation(.snappy(duration: 0.18)) { showingCopies = true } }
                                        .buttonStyle(.borderless).font(.dm(size: 11.5)).foregroundStyle(.secondary)
                                        .padding(.trailing, 4).padding(.top, 10)
                                }
                            }
                        Divider()
                        if copiesShown {
                            field("Cc", text: draft.cc, prompt: "Copy in", focus: .cc)
                            Divider()
                            field("Bcc", text: draft.bcc, prompt: "Copy in privately", focus: .bcc)
                            Divider()
                        }
                        field("Subject", text: draft.subject, prompt: "Subject", focus: .subject)
                        Divider()
                    }
                }
                // In its own window the fields sit straight on the page, divided by hairlines; the inline reply keeps a
                // soft panel.
                .background(inline ? Theme.background.opacity(0.6) : .clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .zIndex(1)   // address suggestions float over what's below
            }

            // The words get the room; the signature is a short preview underneath (it can be long: contact details,
            // banners), and the header, fields and Send bar never move.
            VStack(alignment: .leading, spacing: 0) {
                FormatBar(controller: formatting).padding(.bottom, 4)
                MailTextEditor(text: draft.body, controller: formatting, focusOnAppear: reply != nil)
                    .frame(minHeight: inline ? (showingLater ? 60 : 90) : (keyboardUp || showingLater) ? 60 : 110, maxHeight: inline ? 220 : .infinity)
                if !(store.draft?.attachments.isEmpty ?? true) { attachmentChips.padding(.top, 8) }
                Divider().opacity(0.6).padding(.top, 8)
                HStack(spacing: 12) {
                    signaturePicker
                    Spacer(minLength: 0)
                    if let answered = store.draft?.answering, !inline {
                        Text("Replying to \(answered.from.displayName)'s email of \(answered.date.formatted(date: .abbreviated, time: .omitted))")
                            .font(.dm(size: 11)).foregroundStyle(.tertiary).lineLimit(1)
                    }
                }
                .padding(.leading, 5).padding(.top, 8)
                if let signature, !inline, !keyboardUp, !showingLater {
                    ScrollView {
                        HTMLMessage(html: signature.html, allowRemote: true)
                            .allowsHitTesting(false)
                            .padding(.leading, 5)
                    }
                    .scrollIndicators(.never)
                    .frame(height: 92)
                    .mask(LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.75),
                                                 .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom))
                    .opacity(0.8)
                    .padding(.top, 6)
                    .help("Your signature, added under what you write")
                }
            }
            .padding(inline ? 10 : 0)
            .padding(.horizontal, inline ? 0 : 2)
            .frame(maxHeight: inline ? nil : .infinity, alignment: .top)   // the inline reply stays compact
            .background(inline ? Theme.background.opacity(0.6) : .clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.opened.opacity(dropping ? 0.6 : 0), lineWidth: 2))

            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle").font(.dm(size: 11.5)).foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if showingLater { laterPanel }
            if !inline { Divider() }
            bottomBar
        }
        #if os(iOS)
        // The sheet's corners are round and deep: more room at the top and sides. At the bottom, the safe area is
        // the gap (no extra padding on top of it), so the Send bar sits just above the home indicator.
        .padding(.horizontal, 24)
        .padding(.top, 22)
        .padding(.bottom, 2)
        #else
        .padding(inline ? 12 : 16)
        #endif
        .background((inline ? Theme.card : Theme.background).ignoresSafeArea())
        .clipShape(RoundedRectangle(cornerRadius: inline ? 14 : 0, style: .continuous))
        .shadow(color: .black.opacity(inline ? 0.12 : 0), radius: 14, y: 4)
        #if os(macOS)
        // Its own window: sized for the text size (a big display's larger text needs a bigger window), and never so
        // small that Send is cut off.
        .frame(minWidth: inline ? nil : 520 * TextScale.shared.factor, idealWidth: inline ? nil : 680 * TextScale.shared.factor,
               maxWidth: inline ? nil : .infinity,
               minHeight: inline ? nil : 500 * TextScale.shared.factor, idealHeight: inline ? nil : 640 * TextScale.shared.factor,
               maxHeight: inline ? nil : .infinity)
        #else
        .toolbar(.hidden, for: .navigationBar)
        .presentationBackground(Theme.background)   // no white strip under the page
        #endif
        .fileImporter(isPresented: $attaching, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { attach(urls) }
        }
        .onDrop(of: [.fileURL], isTargeted: $dropping) { providers in
            for provider in providers {
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    if let url { Task { @MainActor in attach([url]) } }
                }
            }
            return true
        }
        .modifier(LinkPrompt(controller: formatting))
        .onAppear {   // debug: `-DewMailLater YES` opens Send Later (screenshots)
            if UserDefaults.standard.bool(forKey: "DewMailLater") { pickedTime = Self.laterChoices()[2].1; showingLater = true }
        }
        #if os(iOS)
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            withAnimation(.snappy(duration: 0.2)) { keyboardUp = true }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            withAnimation(.snappy(duration: 0.2)) { keyboardUp = false }
        }
        #endif
        .onAppear { if reply == nil, store.draft?.to.isEmpty ?? true { focus = .to } }
    }

    // MARK: Parts

    private func header(reply: MailThread?) -> some View {
        HStack(spacing: 10) {
            if inline {
                Image(systemName: "arrowshape.turn.up.left").foregroundStyle(.secondary)
                Text("Reply to \(store.draft?.to ?? "")").font(.dm(size: 12, weight: .medium)).foregroundStyle(.secondary).lineLimit(1)
                if !copiesShown {
                    Button("Cc Bcc") { withAnimation(.snappy(duration: 0.18)) { showingCopies = true } }
                        .buttonStyle(.borderless).font(.dm(size: 11.5)).foregroundStyle(.secondary)
                        .help("Copy people in, openly (Cc) or privately (Bcc)")
                }
            } else {
                Text(reply != nil ? "Reply" : store.draft?.forwardOf != nil ? "Forward" : "New Email").font(.dm(size: 15, weight: .semibold))
            }
            Spacer()
            // Discard is at the bottom left, well away from Close (and from Send).
            if inline {
                Button { store.popOutDraft() } label: { Image(systemName: "arrow.up.left.and.arrow.down.right") }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help("Open in its own window")
            } else {
                Button("Close") { close() }.buttonStyle(.borderless).foregroundStyle(.secondary)
                    .keyboardShortcut(.cancelAction)
                    .help("Close; the draft is kept in Drafts")
            }
        }
        .font(.dm(size: 12))
    }

    private var fromRow: some View {
        HStack(spacing: 10) {
            Text("From").font(.dm(size: 12)).foregroundStyle(.secondary).frame(width: 52, alignment: .leading)
            // A plain menu (the address and a chevron), like the signature menu.
            Menu {
                ForEach(store.sendingAliases) { alias in
                    Button(alias.name.isEmpty ? alias.email : "\(alias.name) <\(alias.email)>") {
                        store.draft?.from = alias.id
                        // Each address (and account) brings its own signature.
                        store.draft?.signatureID = store.defaultSignature(from: alias.id)
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(store.aliases.first { $0.id == store.draft?.from }?.email ?? "Choose")
                    Image(systemName: "chevron.down").font(.dm(size: 9, weight: .semibold)).foregroundStyle(.secondary)
                }
                .foregroundStyle(.primary)
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(.plain)
            .fixedSize()
            Spacer()
        }
        .font(.dm(size: 13))
        .padding(.horizontal, inline ? 12 : 2)
        .padding(.vertical, 5)
    }

    private func field(_ label: String, text: Binding<String>, prompt: String, focus field: Field) -> some View {
        let address = field != .subject
        let showing = address && suggestedFor == field && focus == field && !suggestions.isEmpty
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Text(label).font(.dm(size: 12)).foregroundStyle(.secondary).frame(width: 52, alignment: .leading)
                TextField(prompt, text: text)
                    .textFieldStyle(.plain).font(.dm(size: 13))
                    .focused($focus, equals: field)
                    #if os(iOS)
                    .keyboardType(field == .subject ? .default : .emailAddress)
                    .textInputAutocapitalization(field == .subject ? .sentences : .never)
                    #endif
                    .autocorrectionDisabled(address)
                    .onChange(of: text.wrappedValue) { _, typed in if address { suggest(typed, for: field) } }
                    // Return or Tab picks the highlighted person; the arrows move between them.
                    .onSubmit { if showing { pick(suggestions[min(highlight, suggestions.count - 1)], into: text) } }
                    .onKeyPress(.tab) {
                        guard showing else { return .ignored }
                        pick(suggestions[min(highlight, suggestions.count - 1)], into: text)
                        return .handled
                    }
                    .onKeyPress(.downArrow) {
                        guard showing else { return .ignored }
                        highlight = min(highlight + 1, suggestions.count - 1)
                        return .handled
                    }
                    .onKeyPress(.upArrow) {
                        guard showing else { return .ignored }
                        highlight = max(highlight - 1, 0)
                        return .handled
                    }
                    .onKeyPress(.escape) {
                        guard showing else { return .ignored }
                        suggestions = []
                        return .handled
                    }
            }
            .padding(.horizontal, inline ? 12 : 2)
            .padding(.vertical, 10)
        }
        // Floats over the fields below (so the window doesn't grow and push its top out of sight).
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fieldHeight = $0 }
        .overlay(alignment: .topLeading) {
            if showing {
                suggestionList(into: text).fixedSize(horizontal: false, vertical: true).padding(.top, fieldHeight - 4)
            }
        }
        .zIndex(showing ? 1 : 0)
    }

    /// The people to pick from, under the field.
    private func suggestionList(into text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            ForEach(Array(suggestions.enumerated()), id: \.element.email) { index, person in
                Button { pick(person, into: text) } label: {
                    HStack(spacing: 9) {
                        Avatar(person: person, size: 24)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(person.displayName).font(.dm(size: 12.5, weight: .medium)).lineLimit(1)
                            if !person.name.isEmpty {
                                Text(person.email).font(.dm(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 8).padding(.vertical, 5)
                    .background(index == highlight ? Theme.opened.opacity(0.12) : .clear,
                                in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                #if os(macOS)
                .onHover { if $0 { highlight = index } }
                #endif
            }
        }
        .padding(4)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
        .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
        .padding(.leading, inline ? 62 : 52)
        .padding(.trailing, inline ? 12 : 2)
    }

    /// What's being typed (after the last comma) against the people you know.
    private func suggest(_ typed: String, for field: Field) {
        let current = typed.components(separatedBy: ",").last?.trimmingCharacters(in: .whitespaces) ?? ""
        guard current.count >= 1, !current.contains("<") else { suggestions = []; return }
        let already = Set(MailStore.people(typed).map { $0.email.lowercased() })
        suggestions = store.suggestPeople(current, excluding: already)
        suggestedFor = field
        highlight = 0
    }

    /// Puts the person in place of what was being typed, ready for the next.
    private func pick(_ person: Person, into text: Binding<String>) {
        var parts = text.wrappedValue.components(separatedBy: ",").dropLast()
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let name = person.name.replacingOccurrences(of: ",", with: " ").replacingOccurrences(of: "\"", with: "")
            .trimmingCharacters(in: .whitespaces)
        parts.append(name.isEmpty ? person.email : "\(name) <\(person.email)>")
        suggestions = []
        text.wrappedValue = parts.joined(separator: ", ") + ", "
    }

    /// Cc and Bcc show once asked for, or when a draft already has them.
    private var copiesShown: Bool {
        showingCopies || !(store.draft?.cc.isEmpty ?? true) || !(store.draft?.bcc.isEmpty ?? true)
    }

    private var signature: Signature? { store.signatures.all.first { $0.id == store.draft?.signatureID } }

    /// Which signature this email ends with.
    @ViewBuilder private var signaturePicker: some View {
        let choices = store.signatureChoices(from: store.draft?.from)
        if !choices.isEmpty || signature != nil {
            Menu {
                Picker("Signature", selection: draft.signatureID) {
                    Text("No signature").tag(Signature.ID?.none)
                    // This account's signatures (and the one the draft has, if it came from elsewhere).
                    ForEach(choices + (signature.map { chosen in choices.contains { $0.id == chosen.id } ? [] : [chosen] } ?? [])) {
                        Text($0.name).tag(Signature.ID?.some($0.id))
                    }
                }
                .pickerStyle(.inline)
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "signature")
                    Text(signature?.name ?? "No signature")
                    Image(systemName: "chevron.down").font(.dm(size: 8, weight: .semibold))
                }
                .font(.dm(size: 11)).foregroundStyle(.secondary)
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(.plain)
            .fixedSize()
        }
    }

    private var attachmentChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(store.draft?.attachments ?? []) { file in
                    HStack(spacing: 5) {
                        Image(systemName: "doc").foregroundStyle(.secondary)
                        Text(file.name).lineLimit(1).truncationMode(.middle).frame(maxWidth: 180, alignment: .leading)
                        Text(file.size).foregroundStyle(.tertiary)
                        Button { store.draft?.attachments.removeAll { $0.id == file.id } } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).foregroundStyle(.tertiary)
                    }
                    .font(.dm(size: 11))
                    .padding(.horizontal, 8).frame(height: 24)
                    .background(Theme.card, in: Capsule())
                    .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08)))
                }
            }
        }
    }

    private var bottomBar: some View {
        HStack(spacing: 8) {
            // Narrow (the folded Duo, an iPhone): Track and Notify as icons only, so Send keeps its size.
            ViewThatFits(in: .horizontal) {
                tools(words: true)
                tools(words: false)
            }
            .frame(maxWidth: .infinity, alignment: .leading)   // everything Send doesn't need
            sendButton.fixedSize()
        }
    }

    /// Discard (well away from Send), attach, Track and Notify.
    private func tools(words: Bool) -> some View {
        let track = store.draft?.track ?? false
        let notify = store.draft?.notify ?? false
        return HStack(spacing: 8) {
            Button {
                store.discardDraft()
                if !inline { dismiss() }
            } label: {
                Image(systemName: "trash").font(.dm(size: 12, weight: .medium)).foregroundStyle(.secondary)
                    .frame(width: 26, height: 26).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Discard this draft (you can undo)")
            .accessibilityLabel("Discard draft")
            Divider().frame(height: 16).padding(.horizontal, 2)
            Button { attaching = true } label: {
                Image(systemName: "paperclip").font(.dm(size: 12, weight: .medium)).foregroundStyle(.secondary)
                    .frame(width: 26, height: 26)
                    .background(Theme.card, in: Circle())
                    .overlay(Circle().strokeBorder(Color.primary.opacity(0.08)))
            }
            .buttonStyle(.plain)
            .help("Attach files (or drop them here)")
            .accessibilityLabel("Attach files")
            pill(words ? "Track" : nil, track ? "drop.fill" : "drop", on: track) { store.draft?.track.toggle() }
                .help("Know when this email is opened and its links are clicked")
                .accessibilityLabel("Track")
            if track {
                pill(words ? "Notify" : nil, notify ? "bell.fill" : "bell", on: notify) { store.draft?.notify.toggle() }
                    .help("Tell me when it's opened")
                    .accessibilityLabel("Notify me")
            }
            // A tracked group email: tracked per person, or how to get that.
            if words, let current = store.draft, store.tracksEachPerson(current) {
                Label("Each person", systemImage: "person.2").font(.dm(size: 11)).foregroundStyle(Theme.opened)
                    .help("Each person gets their own copy (everyone still sees the same To and Cc), so you'll see who opened it")
            } else if words, let current = store.draft, store.couldTrackEachPerson(current) {
                Text("Sign in again to track each person").font(.dm(size: 11)).foregroundStyle(.orange)
                    .help("Settings → Account → Sign Out, then Sign in with Google, to allow Gmail's sending server")
            }
        }
        .fixedSize()
    }

    /// Track and Notify: a capsule, blue when on.
    private func pill(_ title: String?, _ symbol: String, on: Bool, run: @escaping () -> Void) -> some View {
        Button(action: run) {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                if let title { Text(title) }
            }
            .font(.dm(size: 12, weight: .medium))
            .foregroundStyle(on ? Theme.opened : Color.secondary)
            .padding(.horizontal, title == nil ? 8 : 10).frame(height: 26)
            .background(on ? Theme.opened.opacity(0.12) : Theme.card, in: Capsule())
            .overlay(Capsule().strokeBorder(Color.primary.opacity(on ? 0 : 0.08)))
        }
        .buttonStyle(.plain)
    }

    /// Send, with an arrow for Send Later (one black capsule).
    private var sendButton: some View {
            let unsendable = sending || (store.draft?.to.trimmingCharacters(in: .whitespaces).isEmpty ?? true) || (store.draft?.text.isEmpty ?? true)
            return HStack(spacing: 0) {
                Button(action: send) {
                    HStack(spacing: 6) {
                        Text(sending ? "Sending…" : "Send")
                        #if os(macOS)
                        Text("⌘↩").font(.dm(size: 10.5)).opacity(0.5)
                        #endif
                    }
                    .padding(.leading, 14).padding(.trailing, 10).frame(height: 28)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.return, modifiers: .command)
                Rectangle().fill(Theme.composeText.opacity(0.25)).frame(width: 1, height: 14)
                Button {
                    if !showingLater { pickedTime = Self.laterChoices()[2].1 }
                    withAnimation(.snappy(duration: 0.2)) { showingLater.toggle() }
                } label: {
                    Image(systemName: "chevron.up").font(.dm(size: 10, weight: .bold))
                        .rotationEffect(.degrees(showingLater ? 180 : 0))
                        .frame(width: 30, height: 28).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.return, modifiers: [.command, .shift])
                .help("Send later (⇧⌘↩)")
                .accessibilityLabel("Send later")
            }
            .font(.dm(size: 12.5, weight: .semibold))
            .foregroundStyle(Theme.composeText)
            .background(Theme.compose, in: Capsule())
            .opacity(unsendable ? 0.45 : 1)
            .disabled(unsendable)
    }

    // MARK: Actions

    /// Send Later, in the compose window's own style: quick times as chips, or a date and time, then Schedule. Opened
    /// from the arrow on the Send button. The email waits in Gmail as a draft and goes from whichever device is on.
    private var laterPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Send later", systemImage: "clock").font(.dm(size: 12.5, weight: .semibold))
                Spacer()
                Button { withAnimation(.snappy(duration: 0.2)) { showingLater = false } } label: { Image(systemName: "xmark") }
                    .buttonStyle(.plain).foregroundStyle(.secondary).font(.dm(size: 11, weight: .semibold))
                    .accessibilityLabel("Close")
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(Self.laterChoices(), id: \.0) { title, date in
                        Button { pickedTime = date } label: {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(title).font(.dm(size: 12, weight: .medium))
                                Text(date.formatted(.dateTime.weekday(.abbreviated).hour().minute()))
                                    .font(.dm(size: 10.5)).foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .background(Self.sameMinute(pickedTime, date) ? Theme.opened.opacity(0.12) : Theme.card,
                                        in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .strokeBorder(Self.sameMinute(pickedTime, date) ? Theme.opened.opacity(0.5) : Color.primary.opacity(0.08)))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            HStack(spacing: 8) {
                dayMenu
                timeMenu
                Spacer()
                Button { schedule(at: pickedTime) } label: {
                    Text("Schedule").font(.dm(size: 12.5, weight: .semibold)).foregroundStyle(Theme.composeText)
                        .padding(.horizontal, 14).frame(height: 28).background(Theme.compose, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(sending || pickedTime < .now)
            }
        }
        .padding(12)
        .background(Theme.background.opacity(inline ? 0.6 : 0), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    /// The first quarter hour (:00, :15, :30, :45) at or after `date`.
    static func nextQuarter(after date: Date) -> Date {
        let calendar = Calendar.current
        let minute = calendar.component(.minute, from: date)
        let start = calendar.date(bySetting: .second, value: 0, of: date) ?? date
        return calendar.date(byAdding: .minute, value: (15 - minute % 15) % 15, to: start) ?? date
    }

    private static func sameMinute(_ a: Date, _ b: Date) -> Bool { abs(a.timeIntervalSince(b)) < 60 }

    /// The day as a soft pill: Today, Tomorrow, the next few days, or a calendar.
    private var dayMenu: some View {
        let calendar = Calendar.current
        let days = (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: calendar.startOfDay(for: .now)) }
        return Menu {
            ForEach(days, id: \.self) { day in
                Button(Self.dayName(day)) { pickedTime = Self.combine(day: day, time: pickedTime) }
            }
            Divider()
            Button("Pick a Date…") { choosingDay = true }
        } label: {
            pill(Self.dayName(pickedTime), symbol: "calendar")
        }
        .menuStyle(.button).menuIndicator(.hidden).buttonStyle(.plain).fixedSize()
        .popover(isPresented: $choosingDay) {
            DatePicker("Day", selection: Binding(get: { pickedTime }, set: { pickedTime = Self.combine(day: $0, time: pickedTime) }),
                       in: Date.now..., displayedComponents: .date)
                .datePickerStyle(.graphical).labelsHidden().padding(12).frame(width: 300)
                #if os(iOS)
                .presentationCompactAdaptation(.popover)
                #endif
        }
    }

    /// The time as a soft pill. Today: every 15 minutes from the next quarter hour to midnight. Other days: every
    /// half hour from 7:00 to 20:30.
    private var timeMenu: some View {
        let calendar = Calendar.current
        let today = calendar.isDateInToday(pickedTime)
        let (from, to, step) = today ? (0, 23 * 60 + 45, 15) : (7 * 60, 20 * 60 + 30, 30)
        let times = stride(from: from, through: to, by: step).compactMap {
            calendar.date(bySettingHour: $0 / 60, minute: $0 % 60, second: 0, of: pickedTime)
        }.filter { $0 > Date.now.addingTimeInterval(60) }
        return Menu {
            ForEach(times, id: \.self) { time in
                Button(time.formatted(date: .omitted, time: .shortened)) { pickedTime = time }
            }
        } label: {
            pill(pickedTime.formatted(date: .omitted, time: .shortened), symbol: "clock")
        }
        .menuStyle(.button).menuIndicator(.hidden).buttonStyle(.plain).fixedSize()
    }

    private func pill(_ title: String, symbol: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: symbol).font(.dm(size: 11)).foregroundStyle(.secondary)
            Text(title).font(.dm(size: 12.5, weight: .medium))
            Image(systemName: "chevron.down").font(.dm(size: 8, weight: .bold)).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 10).frame(height: 28)
        .background(Theme.card, in: Capsule())
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08)))
    }

    private static func dayName(_ date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return "Today" }
        if calendar.isDateInTomorrow(date) { return "Tomorrow" }
        return date.formatted(.dateTime.weekday(.wide).day().month(.abbreviated))
    }

    /// `day`'s date at `time`'s time of day.
    private static func combine(day: Date, time: Date) -> Date {
        let calendar = Calendar.current
        let parts = calendar.dateComponents([.hour, .minute], from: time)
        return calendar.date(bySettingHour: parts.hour ?? 8, minute: parts.minute ?? 0, second: 0, of: day) ?? day
    }

    /// In an hour; tomorrow 8:00 and 13:00; Monday 8:00.
    static func laterChoices() -> [(String, Date)] {
        let calendar = Calendar.current
        let now = Date.now
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now))!
        let monday = calendar.nextDate(after: now, matching: DateComponents(weekday: 2), matchingPolicy: .nextTime)!
        func at(_ day: Date, _ hour: Int) -> Date { calendar.date(bySettingHour: hour, minute: 0, second: 0, of: day)! }
        return [("In 15 minutes", Self.nextQuarter(after: now.addingTimeInterval(14 * 60))), ("In an hour", now.addingTimeInterval(3600)), ("Tomorrow morning", at(tomorrow, 8)),
                ("Tomorrow afternoon", at(tomorrow, 13)), ("Monday morning", at(monday, 8))]
    }

    private func schedule(at date: Date) {
        guard let current = store.draft else { return }
        sending = true
        problem = nil
        Task {
            problem = await store.schedule(current, at: date)
            sending = false
            if problem == nil, !inline { dismiss() }
        }
    }

    private func send() {
        guard let current = store.draft else { return }
        sending = true
        problem = nil
        Task {
            problem = await store.send(current)
            sending = false
            if problem == nil, !inline { dismiss() }
        }
    }

    private func attach(_ urls: [URL]) {
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: url) else { continue }
            let type = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
            store.draft?.attachments.append(Attachment(name: url.lastPathComponent, type: type, data: data))
        }
        let total = store.draft?.attachments.reduce(0) { $0 + $1.data.count } ?? 0
        problem = total > 25_000_000 ? "That's over Gmail's 25 MB limit; take something off before sending." : nil
    }

    /// Closes the window, keeping what you wrote in Drafts (saved to Gmail).
    private func close() {
        store.closeDraft()
        dismiss()
    }
}
