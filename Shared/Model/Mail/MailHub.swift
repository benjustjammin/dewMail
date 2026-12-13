import Foundation

/// Every account at once, behind the same calls as `GmailAPI`: lists and changes are gathered from each account and
/// merged; anything about one conversation, email or draft goes to the account its ID belongs to (other accounts'
/// IDs start "~<account>~"; the main Google account's are Gmail's own). So the rest of the app works the same with
/// one account or several.
@MainActor
final class MailHub {
    let auth: GoogleAuth
    private(set) var accounts: [MailAccount] = []
    /// iCloud and other IMAP accounts.
    private var mailboxes: [String: IMAPMailbox] = [:]
    /// Other Google accounts (personal Gmail), through the Gmail API.
    private var googles: [String: GoogleMailbox] = [:]
    /// Accounts that couldn't be reached on the last list (their conversations are kept, not dropped), and why.
    private(set) var problems: [String: String] = [:]

    init(auth: GoogleAuth) {
        self.auth = auth
        reload()
    }

    private var gmail: GmailAPI { GmailAPI(auth: auth) }
    private var hasGmail: Bool { auth.isSignedIn }

    /// One account's mailbox, whichever kind.
    private enum Box {
        case primary
        case imap(IMAPMailbox)
        case google(GoogleMailbox)
    }

    /// Picks up the accounts list (added or removed here, or on another device).
    func reload() {
        accounts = AccountList.load()
        for account in accounts {
            if account.kind == .google {
                if googles[account.id]?.account != account { googles[account.id] = GoogleMailbox(account) }
            } else if mailboxes[account.id]?.account != account
                        || account.imapLogin.map({ $0 != mailboxes[account.id]?.login }) ?? false {
                // New, changed, or its password changed (here, or on another device through iCloud Keychain); a
                // keychain that can't be read just now changes nothing.
                if let old = mailboxes[account.id] { Task { await old.disconnect() } }
                mailboxes[account.id] = IMAPMailbox(account)
            }
        }
        for key in mailboxes.keys where !accounts.contains(where: { $0.id == key && $0.kind != .google }) {
            let old = mailboxes.removeValue(forKey: key)
            Task { await old?.disconnect() }
        }
        for key in googles.keys where !accounts.contains(where: { $0.id == key && $0.kind == .google }) {
            googles.removeValue(forKey: key)
        }
    }

    /// Back from the background: the mail servers' connections kept from before may be dead, so each makes a fresh
    /// one when next used (as the web requests' connections do).
    func dropConnections() async {
        for box in mailboxes.values { await box.dropConnection() }
    }

    /// Notes an account's trouble in the device's mail log.
    private func log(_ key: String, _ what: String, _ error: Error) {
        let kind = accounts.first { $0.id == key }?.kind.title ?? "Google"
        TapLog.mail("\(kind) \(key.isEmpty ? "main" : key): \(what) failed: \(TapLog.describe(error))")
    }

    /// Every account, the main Google one first.
    private var boxes: [(key: String, box: Box)] {
        (hasGmail ? [("", Box.primary)] : [])
            + accounts.compactMap { account in
                if let google = googles[account.id] { return (account.id, .google(google)) }
                if let imap = mailboxes[account.id] { return (account.id, .imap(imap)) }
                return nil
            }
    }

    var isEmpty: Bool { boxes.isEmpty }

    /// The account an ID belongs to.
    private func box(_ id: String) throws -> Box {
        let key = MailAccount.key(of: id)
        if key.isEmpty { return .primary }
        if let google = googles[key] { return .google(google) }
        if let imap = mailboxes[key] { return .imap(imap) }
        throw IMAPMailbox.MailboxError.notFound
    }

    /// The account that sends from an address (the main one if it's none of the others').
    private func sender(_ from: String?) -> Box? {
        guard let from = from?.lowercased() else { return nil }
        if let google = googles.values.first(where: { $0.account.email.lowercased() == from }) { return .google(google) }
        if let imap = mailboxes.values.first(where: { $0.account.email.lowercased() == from }) { return .imap(imap) }
        return nil
    }

    // MARK: Lists, merged

    /// Every account's part of a list, newest first within each. The page marker carries each account's own.
    func threadPage(_ query: String, max: Int = 50, binAndSpam: Bool = false, from page: String? = nil) async throws
        -> (ids: [String], next: String?) {
        let pages = page.map(Self.decode) ?? [:]
        var ids: [String] = []
        var next: [String: String] = [:]
        var failure: Error?
        let all = boxes
        for (key, box) in all where page == nil || pages[key] != nil {
            do {
                let result: (ids: [String], next: String?)
                switch box {
                case .primary: result = try await gmail.threadPage(query, max: max, binAndSpam: binAndSpam, from: pages[key])
                case .google(let google): result = try await google.threadPage(query, max: max, binAndSpam: binAndSpam, from: pages[key])
                case .imap(let imap): result = try await imap.threadPage(query, max: max, from: pages[key])
                }
                ids += result.ids
                next[key] = result.next
                problems[key] = nil
            } catch {
                log(key, "list", error)
                if all.count == 1 { throw error }
                failure = error
                problems[key] = error.localizedDescription
            }
        }
        if ids.isEmpty, let failure, problems.count >= all.count { throw failure }
        return (ids, next.isEmpty ? nil : Self.encode(next))
    }

    /// Whether an account's conversations should be kept though they weren't listed (it couldn't be reached).
    func unreachable(_ threadID: String) -> Bool { problems[MailAccount.key(of: threadID)] != nil }

    /// Where each account's changes are up to.
    func historyID() async throws -> String {
        var marks: [String: String] = [:]
        for (key, box) in boxes {
            switch box {
            case .primary: marks[key] = try await gmail.historyID()
            case .google(let google): marks[key] = try? await google.historyID()
            case .imap(let imap): marks[key] = imap.historyID
            }
        }
        return Self.encode(marks)
    }

    /// What changed in each account since the marker. An old single-account marker is Gmail's.
    func changes(since marker: String) async throws -> (threads: Set<String>, historyID: String) {
        var marks = marker.hasPrefix("{") ? Self.decode(marker) : ["": marker]
        var changed = Set<String>()
        for (key, box) in boxes {
            switch box {
            case .primary:
                if let since = marks[key] {
                    let result = try await gmail.changes(since: since)   // history gone: MailStore lists everything again
                    changed.formUnion(result.threads)
                    marks[key] = result.historyID
                } else {
                    marks[key] = try await gmail.historyID()
                }
            case .google(let google):
                do {
                    if let since = marks[key] {
                        let result = try await google.changes(since: since)
                        changed.formUnion(result.threads)
                        marks[key] = result.historyID
                    } else {
                        // New here: its inbox to start with.
                        changed.formUnion(try await google.threadPage("in:inbox", max: 50, binAndSpam: false, from: nil).ids)
                        marks[key] = try await google.historyID()
                    }
                    problems[key] = nil
                } catch GmailAPI.GmailError.historyExpired {
                    throw GmailAPI.GmailError.historyExpired
                } catch {
                    log(key, "refresh", error)
                    problems[key] = error.localizedDescription
                }
            case .imap(let imap):
                do {
                    changed.formUnion(try await imap.sync())
                    marks[key] = imap.historyID
                    problems[key] = nil
                } catch {
                    log(key, "refresh", error)
                    problems[key] = error.localizedDescription
                }
            }
        }
        let keys = Set(boxes.map(\.key))
        marks = marks.filter { keys.contains($0.key) }
        problems = problems.filter { keys.contains($0.key) }
        return (changed, Self.encode(marks))
    }

    func labels() async throws -> [GmailLabel] {
        var found: [GmailLabel] = []
        for (_, box) in boxes {
            switch box {
            case .primary: found += try await gmail.labels()
            case .google(let google): found += (try? await google.labels()) ?? []
            case .imap(let imap): found += (try? await imap.labels()) ?? []
            }
        }
        return found
    }

    /// The addresses you can send from: the main Google account's (and its aliases), then each other account's.
    func aliases() async throws -> [Alias] {
        var found: [Alias] = []
        for (_, box) in boxes {
            switch box {
            case .primary: found += try await gmail.aliases()
            case .google(let google):
                let theirs = (try? await google.aliases()) ?? []
                found += theirs.isEmpty ? [Alias(email: google.account.email, name: google.account.name, signature: nil)]
                    : theirs.map { var alias = $0; alias.isDefault = false; return alias }
            case .imap(let imap): found.append(imap.alias)
            }
        }
        return found
    }

    func drafts(known: [String: DraftInfo]) async throws -> [DraftInfo] {
        var found: [DraftInfo] = []
        for (_, box) in boxes {
            switch box {
            case .primary: found += try await gmail.drafts(known: known.filter { MailAccount.key(of: $0.key).isEmpty })
            case .google(let google): found += (try? await google.drafts(known: known)) ?? []
            case .imap(let imap): found += (try? await imap.drafts(known: known)) ?? []
            }
        }
        return found.sorted { $0.summary.date > $1.summary.date }
    }

    // MARK: One conversation, email or draft

    func thread(_ id: String, full: Bool, me: Set<String>) async throws -> MailThread {
        switch try box(id) {
        case .primary: try await gmail.thread(id, full: full, me: me)
        case .google(let google): try await google.thread(id, full: full, me: me)
        case .imap(let imap): try await imap.thread(id, full: full, me: me)
        }
    }

    func attachment(_ file: MailAttachment) async throws -> Data {
        switch try box(file.messageID) {
        case .primary: try await gmail.attachment(file)
        case .google(let google): try await google.attachment(file)
        case .imap(let imap): try await imap.attachment(file)
        }
    }

    func modify(_ threadID: String, add: [String] = [], remove: [String] = []) async throws {
        switch try box(threadID) {
        case .primary: try await gmail.modify(threadID, add: add.filter { !$0.hasPrefix("~") }, remove: remove.filter { !$0.hasPrefix("~") })
        case .google(let google): try await google.modify(threadID, add: add, remove: remove)
        case .imap(let imap): try await imap.modify(threadID, add: add, remove: remove)
        }
    }

    func trash(_ threadID: String) async throws {
        switch try box(threadID) {
        case .primary: try await gmail.trash(threadID)
        case .google(let google): try await google.trash(threadID)
        case .imap(let imap): try await imap.trash(threadID)
        }
    }

    func untrash(_ threadID: String) async throws {
        switch try box(threadID) {
        case .primary: try await gmail.untrash(threadID)
        case .google(let google): try await google.untrash(threadID)
        case .imap(let imap): try await imap.untrash(threadID)
        }
    }

    func deleteForever(_ threadID: String) async throws {
        switch try box(threadID) {
        case .primary: try await gmail.deleteForever(threadID)
        case .google(let google): try await google.deleteForever(threadID)
        case .imap(let imap): try await imap.deleteForever(threadID)
        }
    }

    func threadID(ofMessage id: String) async throws -> String? {
        switch try box(id) {
        case .primary: try await gmail.threadID(ofMessage: id)
        case .google(let google): try await google.threadID(ofMessage: id)
        case .imap(let imap): imap.threadID(ofMessage: id)
        }
    }

    /// Emails by search, in the account that sent from `from` (for finding a just-sent email).
    func messages(_ query: String, from: String?) async throws -> [(id: String, thread: String)] {
        switch sender(from) {
        case .google(let google): try await google.messages(query)
        case .imap(let imap): try await imap.messages(query)
        default: try await gmail.messages(query)
        }
    }

    // MARK: Sending and drafts

    /// Sends from the account that has the From address (else the account the conversation is in).
    func send(raw: Data, threadID: String?, from: String?) async throws -> (message: String, thread: String) {
        let target = try sender(from) ?? threadID.map(box) ?? .primary
        // A conversation in another account can't be continued from this one: it starts a new one.
        let thread = threadID.flatMap { id in sameAccount(id, target) ? id : nil }
        switch target {
        case .primary: return try await gmail.send(raw: raw, threadID: thread)
        case .google(let google): return try await google.send(raw: raw, threadID: thread)
        case .imap(let imap): return try await imap.send(raw: raw)
        }
    }

    private func sameAccount(_ id: String, _ box: Box) -> Bool {
        let key = MailAccount.key(of: id)
        switch box {
        case .primary: return key.isEmpty
        case .google(let google): return key == google.account.id
        case .imap(let imap): return key == imap.account.id
        }
    }

    /// Whether this address sends through an account that can send each person their own copy.
    func sendsWithPassword(_ from: String?) -> Bool { sender(from) != nil }

    func send(copies: [(raw: Data, recipients: [String])], from: String) async throws {
        switch sender(from) {
        case .google(let google): try await google.send(copies: copies, from: from)
        case .imap(let imap): try await imap.send(copies: copies)
        default: break
        }
    }

    func createDraft(raw: Data, threadID: String?, from: String?) async throws -> String {
        let target = sender(from) ?? .primary
        let thread = threadID.flatMap { id in sameAccount(id, target) ? id : nil }
        switch target {
        case .primary: return try await gmail.createDraft(raw: raw, threadID: thread)
        case .google(let google): return try await google.createDraft(raw: raw, threadID: thread)
        case .imap(let imap): return try await imap.createDraft(raw: raw)
        }
    }

    /// Saves over a draft. A draft moved to another account (its From changed) is made again there; returns its new ID.
    @discardableResult
    func updateDraft(_ id: String, raw: Data, threadID: String?, from: String?) async throws -> String {
        let target = sender(from) ?? .primary
        guard sameAccount(id, target) else {
            let new = try await createDraft(raw: raw, threadID: threadID, from: from)
            try? await deleteDraft(id)
            return new
        }
        let thread = threadID.flatMap { id in sameAccount(id, target) ? id : nil }
        switch target {
        case .primary: try await gmail.updateDraft(id, raw: raw, threadID: thread)
        case .google(let google): try await google.updateDraft(id, raw: raw, threadID: thread)
        case .imap(let imap): try await imap.updateDraft(id, raw: raw)
        }
        return id
    }

    func draft(_ id: String) async throws -> FetchedDraft {
        switch try box(id) {
        case .primary: try await gmail.draft(id)
        case .google(let google): try await google.draft(id)
        case .imap(let imap): try await imap.draft(id)
        }
    }

    func sendDraft(_ id: String) async throws -> (message: String, thread: String) {
        switch try box(id) {
        case .primary: try await gmail.sendDraft(id)
        case .google(let google): try await google.sendDraft(id)
        case .imap(let imap): try await imap.sendDraft(id)
        }
    }

    func deleteDraft(_ id: String) async throws {
        switch try box(id) {
        case .primary: try await gmail.deleteDraft(id)
        case .google(let google): try await google.deleteDraft(id)
        case .imap(let imap): try await imap.deleteDraft(id)
        }
    }

    // MARK: Markers

    private static func encode(_ marks: [String: String]) -> String {
        (try? String(data: JSONEncoder().encode(marks), encoding: .utf8)) ?? "{}"
    }

    private static func decode(_ text: String) -> [String: String] {
        guard text.hasPrefix("{") else { return ["": text] }
        return (try? JSONDecoder().decode([String: String].self, from: Data(text.utf8))) ?? [:]
    }
}
