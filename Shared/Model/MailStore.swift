import SwiftUI
import Observation

/// Everything the app shows: threads, the selected mailbox and thread, and the actions on them. Gmail plugs in behind
/// this later; for now it starts with sample mail so the design can be judged.
@MainActor @Observable
final class MailStore {
    var threads: [MailThread] = []
    var mailbox: Mailbox = .inbox
    var selectedID: MailThread.ID?
    var isComposing = false
    var replyingTo: MailThread?
    /// The inbox's Starred section, folded away or not.
    var starredExpanded = true

    init() {
        threads = SampleMail.threads()
        // Debug: `-DewMailOpen t1` opens a thread at launch (screenshots).
        if let id = UserDefaults.standard.string(forKey: "DewMailOpen"), let thread = threads.first(where: { $0.id == id }) { open(thread) }
    }

    var selected: MailThread? { threads.first { $0.id == selectedID } }

    /// Starred first (they never scroll away), then the rest, newest first.
    var starredThreads: [MailThread] {
        threads.filter { $0.isStarred && !$0.isArchived }.sorted { $0.date > $1.date }
    }

    func threads(in mailbox: Mailbox) -> [MailThread] {
        let list: [MailThread]
        switch mailbox {
        case .inbox: list = threads.filter { !$0.isArchived && !$0.isStarred && $0.messages.contains { !$0.isFromMe } }
        case .starred: list = threads.filter(\.isStarred)
        case .sent: list = threads.filter { $0.messages.contains(where: \.isFromMe) }
        case .archive: list = threads.filter(\.isArchived)
        }
        return list.sorted { $0.date > $1.date }
    }

    /// What J/K move through: what's on screen, in order.
    var visibleThreads: [MailThread] {
        mailbox == .inbox ? (starredExpanded ? starredThreads : []) + threads(in: .inbox) : threads(in: mailbox)
    }

    var unreadCount: Int { threads(in: .inbox).filter(\.isUnread).count + starredThreads.filter(\.isUnread).count }

    // MARK: Actions

    func open(_ thread: MailThread) {
        selectedID = thread.id
        update(thread.id) { $0.isUnread = false }
    }

    func toggleStar(_ id: MailThread.ID) { update(id) { $0.isStarred.toggle() } }

    func archive(_ id: MailThread.ID) {
        let list = visibleThreads
        let index = list.firstIndex { $0.id == id }
        update(id) { $0.isArchived = true; $0.isStarred = false }
        // Straight on to the next one, like Newton.
        if selectedID == id, let index {
            let remaining = visibleThreads
            selectedID = remaining.isEmpty ? nil : remaining[min(index, remaining.count - 1)].id
        }
    }

    func markUnread(_ id: MailThread.ID) { update(id) { $0.isUnread = true } }

    func move(_ step: Int) {
        let list = visibleThreads
        guard !list.isEmpty else { return }
        let index = list.firstIndex { $0.id == selectedID }.map { $0 + step } ?? 0
        open(list[min(max(index, 0), list.count - 1)])
    }

    func compose(replyingTo thread: MailThread? = nil) {
        replyingTo = thread
        isComposing = true
    }

    /// Sends (sample mode: adds it to the thread, with tracking if it was on).
    func send(to: [Person], subject: String, body: String, track: Bool, notify: Bool) {
        let message = Message(id: UUID().uuidString, from: SampleMail.me, to: to, date: .now, body: body, isFromMe: true,
                              tracking: track ? Tracking(notify: notify) : nil)
        if let thread = replyingTo {
            update(thread.id) { $0.messages.append(message) }
        } else {
            threads.append(MailThread(id: UUID().uuidString, subject: subject.isEmpty ? "(No subject)" : subject, messages: [message]))
        }
        isComposing = false
        replyingTo = nil
    }

    private func update(_ id: MailThread.ID, _ change: (inout MailThread) -> Void) {
        guard let index = threads.firstIndex(where: { $0.id == id }) else { return }
        change(&threads[index])
    }
}
