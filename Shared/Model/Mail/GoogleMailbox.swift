import Foundation

/// Another Google account (a personal Gmail), signed in with Google and read through the Gmail API, like the main
/// account. Its IDs carry the account ("~<account>~<Gmail's ID>") so they never mix with the main account's; this
/// adds the mark on the way out and takes it off on the way to Gmail. Gmail's own labels (INBOX, UNREAD, STARRED…)
/// stay as they are; your labels ("Label_12") are marked like IDs.
@MainActor
final class GoogleMailbox {
    let account: MailAccount
    let auth: GoogleAuth
    private var gmail: GmailAPI { GmailAPI(auth: auth) }
    private let prefix: String

    init(_ account: MailAccount) {
        self.account = account
        auth = GoogleAuth(account: account.id, email: account.email)
        prefix = "~\(account.id)~"
    }

    // MARK: Marking IDs

    private func mark(_ id: String) -> String { prefix + id }
    private func unmark(_ id: String) -> String { id.hasPrefix(prefix) ? String(id.dropFirst(prefix.count)) : id }
    private func markLabel(_ label: String) -> String { label.hasPrefix("Label_") ? mark(label) : label }
    private func unmarkLabels(_ labels: [String]) -> [String] {
        labels.compactMap { label in
            if label.hasPrefix(prefix) { return unmark(label) }
            return label.hasPrefix("~") ? nil : label   // another account's label means nothing here
        }
    }

    private func mark(_ thread: MailThread) -> MailThread {
        MailThread(id: mark(thread.id), subject: thread.subject, messages: thread.messages.map(mark),
                   isStarred: thread.isStarred, isUnread: thread.isUnread, isArchived: thread.isArchived,
                   labels: Set(thread.labels.map(markLabel)), isLoaded: thread.isLoaded)
    }

    private func mark(_ message: Message) -> Message {
        var copy = Message(id: mark(message.id), from: message.from, to: message.to, cc: message.cc, date: message.date,
                           body: message.body, isFromMe: message.isFromMe, tracking: message.tracking, subject: message.subject,
                           html: message.html, messageID: message.messageID, attachments: message.attachments.map(mark),
                           hasAttachments: message.hasAttachments, calendar: message.calendar, unsubscribe: message.unsubscribe)
        copy.tracking = message.tracking
        return copy
    }

    private func mark(_ file: MailAttachment) -> MailAttachment {
        var file = file
        file.messageID = mark(file.messageID)
        return file
    }

    private func mark(_ info: DraftInfo) -> DraftInfo {
        var info = info
        info.summary = DraftSummary(id: mark(info.summary.id), threadID: info.summary.threadID.map(mark), to: info.summary.to,
                                    subject: info.summary.subject, snippet: info.summary.snippet, date: info.summary.date)
        info.messageID = mark(info.messageID)
        return info
    }

    private func unmark(_ info: DraftInfo) -> DraftInfo {
        var info = info
        info.summary = DraftSummary(id: unmark(info.summary.id), threadID: info.summary.threadID.map(unmark), to: info.summary.to,
                                    subject: info.summary.subject, snippet: info.summary.snippet, date: info.summary.date)
        info.messageID = unmark(info.messageID)
        return info
    }

    // MARK: Gmail, marked

    func threadPage(_ query: String, max: Int, binAndSpam: Bool, from page: String?) async throws -> (ids: [String], next: String?) {
        let result = try await gmail.threadPage(query, max: max, binAndSpam: binAndSpam, from: page)
        return (result.ids.map(mark), result.next)
    }

    func thread(_ id: String, full: Bool, me: Set<String>) async throws -> MailThread {
        mark(try await gmail.thread(unmark(id), full: full, me: me))
    }

    func attachment(_ file: MailAttachment) async throws -> Data {
        var file = file
        file.messageID = unmark(file.messageID)
        return try await gmail.attachment(file)
    }

    func modify(_ threadID: String, add: [String], remove: [String]) async throws {
        try await gmail.modify(unmark(threadID), add: unmarkLabels(add), remove: unmarkLabels(remove))
    }

    func trash(_ threadID: String) async throws { try await gmail.trash(unmark(threadID)) }
    func untrash(_ threadID: String) async throws { try await gmail.untrash(unmark(threadID)) }
    func deleteForever(_ threadID: String) async throws { try await gmail.deleteForever(unmark(threadID)) }

    func threadID(ofMessage id: String) async throws -> String? {
        try await gmail.threadID(ofMessage: unmark(id)).map(mark)
    }

    func messages(_ query: String) async throws -> [(id: String, thread: String)] {
        try await gmail.messages(query).map { (mark($0.id), mark($0.thread)) }
    }

    func send(raw: Data, threadID: String?) async throws -> (message: String, thread: String) {
        let sent = try await gmail.send(raw: raw, threadID: threadID.map(unmark))
        return (mark(sent.message), mark(sent.thread))
    }

    /// One copy per person (tracking each), through Gmail's sending server.
    func send(copies: [(raw: Data, recipients: [String])], from: String) async throws {
        try await GmailSMTP.send(copies, from: from, account: account.email, token: try await auth.token())
    }

    func createDraft(raw: Data, threadID: String?) async throws -> String {
        mark(try await gmail.createDraft(raw: raw, threadID: threadID.map(unmark)))
    }

    func updateDraft(_ id: String, raw: Data, threadID: String?) async throws {
        try await gmail.updateDraft(unmark(id), raw: raw, threadID: threadID.map(unmark))
    }

    func draft(_ id: String) async throws -> FetchedDraft {
        var draft = try await gmail.draft(unmark(id))
        draft.id = mark(draft.id)
        draft.threadID = draft.threadID.map(mark)
        draft.attachments = draft.attachments.map(mark)
        draft.pictures = draft.pictures.map(mark)
        return draft
    }

    func sendDraft(_ id: String) async throws -> (message: String, thread: String) {
        let sent = try await gmail.sendDraft(unmark(id))
        return (mark(sent.message), mark(sent.thread))
    }

    func deleteDraft(_ id: String) async throws { try await gmail.deleteDraft(unmark(id)) }

    func drafts(known: [String: DraftInfo]) async throws -> [DraftInfo] {
        // Only this account's drafts, as Gmail knows them (so unchanged ones aren't fetched again).
        let mine = Dictionary(known.filter { $0.key.hasPrefix(prefix) }.map { (unmark($0.key), unmark($0.value)) },
                              uniquingKeysWith: { a, _ in a })
        return try await gmail.drafts(known: mine).map(mark)
    }

    func labels() async throws -> [GmailLabel] {
        try await gmail.labels().map { GmailLabel(id: mark($0.id), name: $0.name) }
    }

    func aliases() async throws -> [Alias] { try await gmail.aliases() }

    func historyID() async throws -> String { try await gmail.historyID() }

    func changes(since historyID: String) async throws -> (threads: Set<String>, historyID: String) {
        let result = try await gmail.changes(since: historyID)
        return (Set(result.threads.map(mark)), result.historyID)
    }
}
