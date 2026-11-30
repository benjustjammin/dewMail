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
    @State private var choosingTime = false
    @State private var pickedTime = Date.now
    @FocusState private var focus: Field?
    private enum Field { case to, subject }

    private var draft: Binding<Draft> {
        Binding(get: { store.draft ?? Draft() }, set: { store.draft = $0 })
    }

    var body: some View {
        let reply = store.draft?.replyTo
        VStack(spacing: inline ? 8 : 10) {
            header(reply: reply)
            if !inline || store.aliases.count > 1 {
                VStack(spacing: 0) {
                    if store.aliases.count > 1 {
                        fromRow
                        if !inline { Divider() }
                    }
                    if !inline {
                        field("To", text: draft.to, prompt: "name@example.com", focus: .to)
                        Divider()
                        field("Subject", text: draft.subject, prompt: "Subject", focus: .subject)
                        Divider()
                    }
                }
                // In its own window the fields sit straight on the page, divided by hairlines; the inline reply keeps a
                // soft panel.
                .background(inline ? Theme.background.opacity(0.6) : .clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            // The words get the room; the signature is a short preview underneath (it can be long: contact details,
            // banners), and the header, fields and Send bar never move.
            VStack(alignment: .leading, spacing: 0) {
                FormatBar(controller: formatting).padding(.bottom, 4)
                MailTextEditor(text: draft.body, controller: formatting, focusOnAppear: reply != nil)
                    .frame(minHeight: inline ? 90 : keyboardUp ? 60 : 150, maxHeight: inline ? 220 : .infinity)
                if !(store.draft?.attachments.isEmpty ?? true) { attachmentChips.padding(.top, 8) }
                Divider().opacity(0.6).padding(.top, 8)
                HStack(spacing: 12) {
                    signaturePicker
                    Spacer(minLength: 0)
                    if let reply, !inline {
                        Text("Replying to \(reply.latest.from.displayName)'s email of \(reply.latest.date.formatted(date: .abbreviated, time: .omitted))")
                            .font(.system(size: 11)).foregroundStyle(.tertiary).lineLimit(1)
                    }
                }
                .padding(.leading, 5).padding(.top, 8)
                if let signature, !inline, !keyboardUp {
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
                Label(problem, systemImage: "exclamationmark.triangle").font(.system(size: 11.5)).foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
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
        .frame(width: inline ? nil : 680, height: inline ? nil : 600)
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
                Text("Reply to \(store.draft?.to ?? "")").font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary).lineLimit(1)
            } else {
                Text(reply == nil ? "New Email" : "Reply").font(.system(size: 15, weight: .semibold))
            }
            Spacer()
            if inline {
                Button { store.popOutDraft() } label: { Image(systemName: "arrow.up.left.and.arrow.down.right") }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help("Open in its own window")
                Button { store.discardDraft() } label: { Image(systemName: "trash") }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help("Discard")
            } else {
                Button("Cancel") { close() }.buttonStyle(.borderless).foregroundStyle(.secondary)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .font(.system(size: 12))
    }

    private var fromRow: some View {
        HStack(spacing: 10) {
            Text("From").font(.system(size: 12)).foregroundStyle(.secondary).frame(width: 52, alignment: .leading)
            // A plain menu (the address and a chevron), like the signature menu.
            Menu {
                ForEach(store.aliases) { alias in
                    Button(alias.name.isEmpty ? alias.email : "\(alias.name) <\(alias.email)>") {
                        store.draft?.from = alias.id
                        // An alias's own signature comes with it.
                        if let own = store.signatures.forAddress(alias.email) { store.draft?.signatureID = own.id }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(store.aliases.first { $0.id == store.draft?.from }?.email ?? "Choose")
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
                }
                .foregroundStyle(.primary)
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(.plain)
            .fixedSize()
            Spacer()
        }
        .font(.system(size: 13))
        .padding(.horizontal, inline ? 12 : 2)
        .padding(.vertical, 5)
    }

    private func field(_ label: String, text: Binding<String>, prompt: String, focus field: Field) -> some View {
        HStack(spacing: 10) {
            Text(label).font(.system(size: 12)).foregroundStyle(.secondary).frame(width: 52, alignment: .leading)
            TextField(prompt, text: text)
                .textFieldStyle(.plain).font(.system(size: 13))
                .focused($focus, equals: field)
                #if os(iOS)
                .keyboardType(field == .to ? .emailAddress : .default)
                .textInputAutocapitalization(field == .to ? .never : .sentences)
                #endif
                .autocorrectionDisabled(field == .to)
        }
        .padding(.horizontal, inline ? 12 : 2)
        .padding(.vertical, 10)
    }

    private var signature: Signature? { store.signatures.all.first { $0.id == store.draft?.signatureID } }

    /// Which signature this email ends with.
    @ViewBuilder private var signaturePicker: some View {
        if !store.signatures.all.isEmpty {
            Menu {
                Picker("Signature", selection: draft.signatureID) {
                    Text("No signature").tag(Signature.ID?.none)
                    ForEach(store.signatures.all) { Text($0.name).tag(Signature.ID?.some($0.id)) }
                }
                .pickerStyle(.inline)
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "signature")
                    Text(signature?.name ?? "No signature")
                    Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
                }
                .font(.system(size: 11)).foregroundStyle(.secondary)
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
                    .font(.system(size: 11))
                    .padding(.horizontal, 8).frame(height: 24)
                    .background(Theme.card, in: Capsule())
                    .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08)))
                }
            }
        }
    }

    private var bottomBar: some View {
        let track = store.draft?.track ?? false
        return HStack(spacing: 8) {
            Button { attaching = true } label: {
                Image(systemName: "paperclip").font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                    .frame(width: 26, height: 26)
                    .background(Theme.card, in: Circle())
                    .overlay(Circle().strokeBorder(Color.primary.opacity(0.08)))
            }
            .buttonStyle(.plain)
            .help("Attach files (or drop them here)")
            Button { store.draft?.track.toggle() } label: {
                HStack(spacing: 5) {
                    Image(systemName: track ? "drop.fill" : "drop")
                    Text("Track")
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(track ? Theme.opened : Color.secondary)
                .padding(.horizontal, 10).frame(height: 26)
                .background(track ? Theme.opened.opacity(0.12) : Theme.card, in: Capsule())
                .overlay(Capsule().strokeBorder(Color.primary.opacity(track ? 0 : 0.08)))
            }
            .buttonStyle(.plain)
            .help("Know when this email is opened and its links are clicked")
            if track {
                Toggle("Notify me", isOn: draft.notify)
                    .font(.system(size: 12))
                    #if os(macOS)
                    .toggleStyle(.checkbox)
                    #endif
            }
            Spacer()
            sendLater
            Button(action: send) {
                HStack(spacing: 6) {
                    Text(sending ? "Sending…" : "Send")
                    #if os(macOS)
                    Text("⌘↩").font(.system(size: 10.5)).opacity(0.5)
                    #endif
                }
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(Theme.composeText)
                .padding(.horizontal, 14).frame(height: 28)
                .background(Theme.compose, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(sending || (store.draft?.to.trimmingCharacters(in: .whitespaces).isEmpty ?? true) || (store.draft?.text.isEmpty ?? true))
            .keyboardShortcut(.return, modifiers: .command)
        }
    }

    // MARK: Actions

    /// Send Later: quick times, or pick one. The email waits in Gmail as a draft and goes from whichever device is on.
    private var sendLater: some View {
        Menu {
            Section("Send Later") {
                ForEach(Self.laterChoices(), id: \.0) { title, date in
                    Button("\(title) · \(date.formatted(.dateTime.weekday(.abbreviated).hour().minute()))") { schedule(at: date) }
                }
                Button("Choose a Time…") { pickedTime = Self.laterChoices()[1].1; choosingTime = true }
            }
        } label: {
            Image(systemName: "clock")
                .font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                .frame(width: 28, height: 28)
                .background(Theme.card, in: Circle())
                .overlay(Circle().strokeBorder(Color.primary.opacity(0.08)))
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .fixedSize()
        .disabled(sending || (store.draft?.to.trimmingCharacters(in: .whitespaces).isEmpty ?? true) || (store.draft?.text.isEmpty ?? true))
        .help("Send later")
        .popover(isPresented: $choosingTime) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Send Later").font(.system(size: 13, weight: .semibold))
                DatePicker("When", selection: $pickedTime, in: Date.now.addingTimeInterval(60)...)
                    .labelsHidden()
                    #if os(macOS)
                    .datePickerStyle(.graphical)
                    #endif
                HStack {
                    Spacer()
                    Button("Cancel") { choosingTime = false }
                    Button("Schedule") { choosingTime = false; schedule(at: pickedTime) }.keyboardShortcut(.defaultAction)
                }
            }
            .padding(16)
            .frame(minWidth: 280)
            #if os(iOS)
            .presentationCompactAdaptation(.popover)
            #endif
        }
    }

    /// In an hour; tomorrow 8:00 and 13:00; Monday 8:00.
    static func laterChoices() -> [(String, Date)] {
        let calendar = Calendar.current
        let now = Date.now
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now))!
        let monday = calendar.nextDate(after: now, matching: DateComponents(weekday: 2), matchingPolicy: .nextTime)!
        func at(_ day: Date, _ hour: Int) -> Date { calendar.date(bySettingHour: hour, minute: 0, second: 0, of: day)! }
        return [("In an hour", now.addingTimeInterval(3600)), ("Tomorrow morning", at(tomorrow, 8)),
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

    private func close() {
        store.discardDraft()
        dismiss()
    }
}
