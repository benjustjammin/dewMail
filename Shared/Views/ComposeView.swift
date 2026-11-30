import SwiftUI

/// Writing, in the same look as the inbox: a warm page, the To and Subject lines in a soft card, the words on a calm
/// white canvas with your Gmail signature underneath, and a bottom bar with Track (the drop), Notify and Send.
/// Tracking is per email.
struct ComposeView: View {
    @Environment(MailStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @AppStorage("trackByDefault") private var trackByDefault = false

    @State private var to = ""
    @State private var subject = ""
    @State private var text = ""
    @State private var track = false
    @State private var notify = true
    @State private var sending = false
    @State private var problem: String?
    @State private var signatureID: Signature.ID?
    @FocusState private var bodyFocused: Bool

    var body: some View {
        let reply = store.replyingTo
        VStack(spacing: 10) {
            HStack {
                Text(reply == nil ? "New Email" : "Reply").font(.system(size: 15, weight: .semibold))
                Spacer()
                Button("Cancel") { close() }.buttonStyle(.borderless).foregroundStyle(.secondary)
                    .keyboardShortcut(.cancelAction)
            }
            VStack(spacing: 0) {
                field("To", text: $to, prompt: "name@example.com")
                Divider().padding(.leading, 64)
                field("Subject", text: $subject, prompt: "Subject")
            }
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            VStack(alignment: .leading, spacing: 0) {
                TextEditor(text: $text)
                    .font(.system(size: 13.5))
                    .lineSpacing(3)
                    .scrollContentBackground(.hidden)
                    .focused($bodyFocused)
                    .frame(minHeight: 160)
                if !store.signatures.all.isEmpty {
                    signaturePicker.padding(.leading, 5).padding(.top, 6)
                }
                if let signature {
                    HTMLMessage(html: signature.html).opacity(0.75).padding(.leading, 5).padding(.top, 4)
                }
                if let reply {
                    Text("On \(reply.latest.date.formatted(date: .abbreviated, time: .shortened)), \(reply.latest.from.displayName) wrote: …")
                        .font(.system(size: 11)).foregroundStyle(.tertiary).padding(.leading, 5).padding(.top, 8)
                }
            }
            .padding(12)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle").font(.system(size: 11.5)).foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            HStack(spacing: 8) {
                Button { track.toggle() } label: {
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
                    Toggle("Notify me when opened", isOn: $notify)
                        .font(.system(size: 12))
                        #if os(macOS)
                        .toggleStyle(.checkbox)
                        #endif
                }
                Spacer()
                Button {
                    let people = to.split(separator: ",").map { GmailAPI.person(String($0)) }
                    sending = true
                    problem = nil
                    Task {
                        problem = await store.send(to: people, subject: subject, body: text, signature: signature?.html, track: track, notify: notify)
                        sending = false
                        if problem == nil { dismiss() }
                    }
                } label: {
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
                .disabled(sending || to.trimmingCharacters(in: .whitespaces).isEmpty || text.isEmpty)
                .keyboardShortcut(.return, modifiers: .command)
            }
        }
        .padding(16)
        .background(Theme.background)
        #if os(macOS)
        .frame(width: 620, height: 560)
        #else
        .toolbar(.hidden, for: .navigationBar)
        #endif
        .onAppear {
            track = trackByDefault
            signatureID = store.signatures.defaultID
            if let reply {
                to = reply.correspondent.email
                subject = reply.subject.lowercased().hasPrefix("re:") ? reply.subject : "Re: " + reply.subject
                bodyFocused = true
            }
        }
    }

    private var signature: Signature? { store.signatures.all.first { $0.id == signatureID } }

    /// Which signature this email ends with (your default to start with).
    private var signaturePicker: some View {
        Menu {
            Picker("Signature", selection: $signatureID) {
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

    private func field(_ label: String, text: Binding<String>, prompt: String) -> some View {
        HStack(spacing: 10) {
            Text(label).font(.system(size: 12)).foregroundStyle(.secondary).frame(width: 52, alignment: .leading)
            TextField(prompt, text: text).textFieldStyle(.plain).font(.system(size: 13))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }

    private func close() {
        store.isComposing = false
        store.replyingTo = nil
        dismiss()
    }
}
