import SwiftUI

/// Writing, Orvia-style: a calm canvas for the words, with To, Subject and the tracking switches in a panel above it.
/// Tracking is per email: Track (an eye) adds read tracking to this one; Notify me tells you when it's opened.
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
    @FocusState private var bodyFocused: Bool

    var body: some View {
        let reply = store.replyingTo
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                field("To", text: $to, prompt: "name@example.com")
                Divider()
                field("Subject", text: $subject, prompt: "Subject")
                Divider()
                HStack(spacing: 16) {
                    Toggle(isOn: $track) { Label("Track", systemImage: track ? "eye.fill" : "eye") }
                        .help("Know when this email is opened and its links are clicked")
                    Toggle("Notify me when opened", isOn: $notify).disabled(!track)
                    Spacer()
                }
                .toggleStyle(.button)
                .font(.system(size: 12.5))
                .padding(.vertical, 8)
            }
            .padding(.horizontal, 18)
            .background(.background.secondary)

            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle").font(.system(size: 12)).foregroundStyle(.orange)
                    .padding(.horizontal, 18).padding(.top, 8).frame(maxWidth: .infinity, alignment: .leading)
            }
            TextEditor(text: $text)
                .font(.system(size: 15))
                .lineSpacing(4)
                .scrollContentBackground(.hidden)
                .focused($bodyFocused)
                .padding(.horizontal, 22)
                .padding(.vertical, 14)
        }
        .frame(minWidth: 520, minHeight: 420)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { close() } }
            ToolbarItem(placement: .confirmationAction) {
                Button(sending ? "Sending…" : "Send") {
                    let people = to.split(separator: ",").map { GmailAPI.person(String($0)) }
                    sending = true
                    problem = nil
                    Task {
                        problem = await store.send(to: people, subject: subject, body: text, track: track, notify: notify)
                        sending = false
                        if problem == nil { dismiss() }
                    }
                }
                .disabled(sending || to.trimmingCharacters(in: .whitespaces).isEmpty || text.isEmpty)
                .keyboardShortcut(.return, modifiers: .command)
            }
        }
        .navigationTitle(reply == nil ? "New Email" : "Reply")
        .onAppear {
            track = trackByDefault
            if let reply {
                to = reply.correspondent.email
                subject = reply.subject.hasPrefix("Re:") ? reply.subject : "Re: " + reply.subject
                bodyFocused = true
            }
        }
    }

    private func field(_ label: String, text: Binding<String>, prompt: String) -> some View {
        HStack(spacing: 10) {
            Text(label).font(.system(size: 12.5)).foregroundStyle(.secondary).frame(width: 56, alignment: .leading)
            TextField(prompt, text: text).textFieldStyle(.plain).font(.system(size: 13.5))
        }
        .padding(.vertical, 10)
    }

    private func close() {
        store.isComposing = false
        store.replyingTo = nil
        dismiss()
    }
}
