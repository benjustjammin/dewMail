import Foundation

/// One IMAP account (iCloud, a personal Gmail, others), speaking the same language as `GmailAPI` so MailStore doesn't
/// need to know the difference: conversations by ID, Gmail's label names (INBOX, UNREAD, STARRED, SENT, SPAM, TRASH)
/// for where they are and what's set on them, and Gmail's search words for lists.
///
/// IMAP has folders and per-message flags, not conversations or labels, so this keeps an index of the recent emails
/// in the account's main folders (kept on the device): which folder each is in, its flags, its headers and a line of
/// it, and which conversation it belongs to (by its References and In-Reply-To headers; Gmail's own thread IDs on
/// Gmail). Lists come straight from the index; a conversation's full text is fetched when it's opened.
@MainActor
final class IMAPMailbox {
    let account: MailAccount
    private let client: IMAPClient
    private let lock = AsyncLock()
    private var index: Index
    /// The account's folders, by what they're for.
    private var roles: [Role: String] = [:]
    private var userFolders: [IMAPClient.Folder] = []
    private var foldersLoaded: Date?

    enum Role: String, Codable, CaseIterable {
        case inbox, sent, archive, junk, trash, drafts
        /// Gmail's label for it.
        var label: String? {
            switch self {
            case .inbox: "INBOX"
            case .sent: "SENT"
            case .junk: "SPAM"
            case .trash: "TRASH"
            case .drafts: "DRAFT"
            case .archive: nil
            }
        }
    }

    /// The folders kept up to date in the index (Drafts are listed separately).
    private static let synced: [Role] = [.inbox, .sent, .archive, .junk, .trash]
    /// How many of each folder's newest emails are kept in the index at first (older ones load as you scroll).
    private static let window = 60

    convenience init?(_ account: MailAccount) {
        guard let login = account.imapLogin else { return nil }
        self.init(account, login: login)
    }

    init(_ account: MailAccount, login: IMAPClient.Login) {
        self.account = account
        client = IMAPClient(login)
        index = Index.load(account.id)
    }

    enum MailboxError: LocalizedError {
        case notFound, noFolder(String)
        var errorDescription: String? {
            switch self {
            case .notFound: "Not found."
            case .noFolder(let what): "This account has no \(what) folder."
            }
        }
    }

    // MARK: IDs

    /// "~ab12cd~t~<conversation>", "~ab12cd~m~<email>", "~ab12cd~d~<draft>", "~ab12cd~f~<folder>".
    private func id(_ kind: String, _ value: String) -> String { "~\(account.id)~\(kind)~\(value)" }
    private func value(of id: String) -> String {
        let parts = id.split(separator: "~", maxSplits: 2, omittingEmptySubsequences: true)
        guard parts.count == 3 else { return id }
        return String(parts[2])
    }
    func threadID(_ key: String) -> String { id("t", key) }
    func messageID(forHeader header: String) -> String { id("m", Self.hash(header)) }
    func labelID(_ path: String) -> String { id("f", path) }

    /// FNV-1a: short, and the same on every device.
    nonisolated static func hash(_ text: String) -> String {
        var value: UInt64 = 0xcbf29ce484222325
        for byte in text.utf8 { value = (value ^ UInt64(byte)) &* 0x100000001b3 }
        return String(value, radix: 36)
    }

    // MARK: The index

    struct Entry: Codable, Hashable {
        var folder: String
        /// 0: just moved here, its new UID not known until the folder is next looked at.
        var uid: UInt32
        var messageID: String
        var thread: String
        var date: Date
        var flags: Set<String>
        /// The email as listed (headers and a line of text).
        var message: Message
        /// Where it was before it went to the Bin (so Restore puts it back).
        var origin: String?
        /// When we moved it (while its UID in the new folder isn't known yet).
        var movedAt: Date?
    }

    struct FolderState: Codable {
        var uidValidity: UInt64 = 0
        var uidNext: UInt64 = 0
        var modSeq: UInt64?
        /// The oldest UID fetched (older ones are fetched when you scroll down).
        var oldest: UInt32 = 0
        var complete = false
    }

    struct Index: Codable {
        var entries: [Entry] = []
        var folders: [String: FolderState] = [:]
        /// Message-ID → conversation, for every email seen (so a reply joins its conversation).
        var threadOf: [String: String] = [:]
        var changes = 0

        nonisolated static func url(_ id: String) -> URL {
            URL.applicationSupportDirectory.appending(path: "Accounts/\(id).json")
        }
        static func load(_ id: String) -> Index {
            (try? Data(contentsOf: url(id))).flatMap { try? JSONDecoder().decode(Index.self, from: $0) } ?? Index()
        }
        func save(_ id: String) {
            let data = try? JSONEncoder().encode(self)
            Task.detached(priority: .utility) {
                try? FileManager.default.createDirectory(at: Index.url(id).deletingLastPathComponent(), withIntermediateDirectories: true)
                try? data?.write(to: Index.url(id), options: .atomic)
            }
        }
    }

    /// Takes away what's kept on the device (the account was removed).
    static func forget(_ id: String) {
        try? FileManager.default.removeItem(at: Index.url(id))
    }

    private func entries(of thread: String) -> [Entry] { index.entries.filter { $0.thread == thread } }

    // MARK: Folders

    private func loadFolders() async throws {
        if let foldersLoaded, Date().timeIntervalSince(foldersLoaded) < 600, !roles.isEmpty { return }
        let folders = try await client.folders()
        var found: [Role: String] = [:]
        // Marked for what they are (RFC 6154), else by the usual names.
        let names: [Role: [String]] = [
            .sent: ["sent messages", "sent items", "sent", "[gmail]/sent mail", "sent mail"],
            .archive: ["archive", "archives", "[gmail]/all mail", "all mail"],
            .junk: ["junk", "spam", "[gmail]/spam", "junk e-mail", "bulk mail"],
            .trash: ["deleted messages", "trash", "[gmail]/bin", "[gmail]/trash", "deleted items", "bin"],
            .drafts: ["drafts", "[gmail]/drafts", "draft"],
        ]
        let uses: [Role: [String]] = [.sent: ["sent"], .archive: ["archive", "all"], .junk: ["junk"], .trash: ["trash"], .drafts: ["drafts"]]
        for role in Role.allCases {
            if role == .inbox { found[role] = folders.first { $0.uses.contains("inbox") }?.path ?? "INBOX"; continue }
            let byUse = uses[role]?.lazy.compactMap { use in folders.first { $0.selectable && $0.uses.contains(use) } }.first
            let byName = names[role]?.lazy.compactMap { name in folders.first { $0.selectable && $0.name.lowercased() == name } }.first
            if let folder = byUse ?? byName { found[role] = folder.path }
        }
        roles = found
        let special = Set(found.values).union(["INBOX"])
        userFolders = folders.filter { folder in
            folder.selectable && !special.contains(folder.path) && !folder.path.uppercased().hasPrefix("[GMAIL]")
                && !folder.uses.contains("all") && !folder.uses.contains("flagged") && !folder.uses.contains("important")
                && folder.name.lowercased() != "notes"
        }
        foldersLoaded = .now
    }

    private func role(of folder: String) -> Role? { roles.first { $0.value == folder }?.key }

    // MARK: Keeping up to date

    /// Brings the index up to date with the server: new emails, flags changed, emails gone. Returns the conversations
    /// that changed.
    func sync(_ folders: [String]? = nil) async throws -> Set<String> {
        try await lock.run {
            try await self.loadFolders()
            var changed = Set<String>()
            let targets = folders ?? Self.synced.compactMap { self.roles[$0] }
            for folder in targets { changed.formUnion(try await self.syncFolder(folder)) }
            if !changed.isEmpty { self.index.changes += 1 }
            self.index.save(self.account.id)
            return Set(changed.map(self.threadID))
        }
    }

    private func syncFolder(_ folder: String) async throws -> Set<String> {
        let state = try await client.select(folder)
        var saved = index.folders[folder] ?? FolderState()
        var changed = Set<String>()
        if saved.uidValidity != state.uidValidity {
            // The folder's UIDs were renumbered (or it's new to us): start it again.
            changed.formUnion(index.entries.filter { $0.folder == folder }.map(\.thread))
            index.entries.removeAll { $0.folder == folder && $0.uid != 0 }
            saved = FolderState(uidValidity: state.uidValidity)
        }
        // New since last time (on the first look, the newest few).
        var fresh: [UInt32]
        if saved.uidNext == 0 {
            let all = try await client.uidSearch(["ALL"])
            fresh = Array(all.suffix(Self.window))
            saved.oldest = fresh.first ?? 0
            saved.complete = all.count <= Self.window
        } else if state.uidNext > saved.uidNext || state.uidNext == 0 {
            fresh = try await client.uidSearch([.text("UID \(saved.uidNext):*")]).filter { UInt64($0) >= saved.uidNext }
        } else {
            fresh = []
        }
        if !fresh.isEmpty { changed.formUnion(try await fetchHeaders(fresh, in: folder)) }

        // Flags (read, starred) on what's already known; with CONDSTORE only what changed.
        let known = index.entries.filter { $0.folder == folder && $0.uid != 0 && !fresh.contains($0.uid) }
        if !known.isEmpty {
            let range = "\(known.map(\.uid).min()!):\(known.map(\.uid).max()!)"
            let flagItems: String
            if let modSeq = saved.modSeq, let now = state.highestModSeq {
                flagItems = now == modSeq ? "" : "UID FLAGS) (CHANGEDSINCE \(modSeq)"
            } else {
                flagItems = "UID FLAGS"
            }
            if !flagItems.isEmpty {
                for item in try await client.uidFetch(range, flagItems) {
                    guard let i = index.entries.firstIndex(where: { $0.folder == folder && $0.uid == item.uid }),
                          index.entries[i].flags != item.flags else { continue }
                    index.entries[i].flags = item.flags
                    changed.insert(index.entries[i].thread)
                }
            }
            // Gone (deleted, or moved elsewhere): what the server no longer has in the range we know.
            let present = Set(try await client.uidSearch([.text("UID \(range)")]))
            let gone = index.entries.filter { $0.folder == folder && $0.uid != 0 && !present.contains($0.uid) && !fresh.contains($0.uid) }
            if !gone.isEmpty {
                changed.formUnion(gone.map(\.thread))
                index.entries.removeAll { entry in entry.folder == folder && entry.uid != 0 && gone.contains(entry) }
            }
        }
        // Moved here by us: once the folder has it under a UID (Gmail's All Mail already did), or a while has gone by
        // without it showing up, the stand-in goes.
        let here = Set(index.entries.filter { $0.folder == folder && $0.uid != 0 }.map(\.messageID))
        index.entries.removeAll { entry in
            entry.folder == folder && entry.uid == 0
                && (here.contains(entry.messageID) || (entry.movedAt ?? .distantPast) < Date().addingTimeInterval(-600))
        }
        saved.uidNext = state.uidNext
        saved.modSeq = state.highestModSeq
        index.folders[folder] = saved
        return changed
    }

    /// Fetches emails' headers and the start of their text into the index. Returns their conversations.
    @discardableResult
    private func fetchHeaders(_ uids: [UInt32], in folder: String) async throws -> Set<String> {
        var changed = Set<String>()
        let gmail = await client.isGmail
        let items = "UID FLAGS INTERNALDATE RFC822.SIZE\(gmail ? " X-GM-THRID" : "") BODY.PEEK[HEADER] BODY.PEEK[TEXT]<0.2000>"
        let me = account.email.lowercased()
        let isSent = role(of: folder) == .sent
        for chunk in stride(from: 0, to: uids.count, by: 50).map({ Array(uids[$0..<min($0 + 50, uids.count)]) }) {
            let fetched = try await client.uidFetch(Self.set(chunk), items)
            for item in fetched {
                guard let header = item.section("BODY[HEADER]") else { continue }
                var raw = header
                raw.append(Data("\r\n".utf8))
                raw.append(item.section("BODY[TEXT]") ?? Data())
                let root = MIME.parse(raw)
                let headerID = root.header("Message-ID")?.trimmingCharacters(in: .whitespaces)
                    ?? "<\(folder)/\(index.folders[folder]?.uidValidity ?? 0)/\(item.uid)@\(account.id)>"
                let thread = threadKey(root, headerID: headerID, gmailThread: item.items["X-GM-THRID"]?.text)
                var message = MIME.message(root, id: messageID(forHeader: headerID), full: false, me: [me], isSent: isSent,
                                           fallbackDate: item.internalDate)
                if message.hasAttachments == false, item.size > 200_000, root.type == "multipart/mixed" { message.hasAttachments = true }
                let entry = Entry(folder: folder, uid: item.uid, messageID: headerID, thread: thread,
                                  date: message.date, flags: item.flags, message: message)
                // Something we moved here, now with its UID; or the same email fetched again.
                if let i = index.entries.firstIndex(where: { $0.folder == folder && ($0.uid == item.uid || ($0.uid == 0 && $0.messageID == headerID)) }) {
                    var updated = entry
                    updated.origin = index.entries[i].origin
                    index.entries[i] = updated
                } else {
                    index.entries.append(entry)
                }
                changed.insert(thread)
            }
        }
        return changed
    }

    /// Which conversation an email belongs to: Gmail's own thread; else whichever conversation an email it answers is
    /// in; else one named after the first email of the chain (so everyone in a chain lands together, in any order).
    private func threadKey(_ root: MIMEPart, headerID: String, gmailThread: String?) -> String {
        if let gmailThread { index.threadOf[headerID] = gmailThread; return gmailThread }
        if let known = index.threadOf[headerID] { return known }
        let references = MIME.messageIDs(root.header("References")) + MIME.messageIDs(root.header("In-Reply-To"))
        let key = references.lazy.compactMap { self.index.threadOf[$0] }.first ?? Self.hash(references.first ?? headerID)
        index.threadOf[headerID] = key
        return key
    }

    /// "4,7,9:12"
    nonisolated static func set(_ uids: [UInt32]) -> String {
        let sorted = uids.sorted()
        var parts: [String] = []
        var i = 0
        while i < sorted.count {
            var j = i
            while j + 1 < sorted.count, sorted[j + 1] == sorted[j] + 1 { j += 1 }
            parts.append(i == j ? "\(sorted[i])" : "\(sorted[i]):\(sorted[j])")
            i = j + 1
        }
        return parts.joined(separator: ",")
    }

    // MARK: Conversations

    /// A conversation's labels, Gmail-style, from where its emails are and how they're flagged.
    private func labels(_ entries: [Entry]) -> Set<String> {
        var labels = Set<String>()
        for entry in entries {
            if let role = role(of: entry.folder) {
                if let label = role.label { labels.insert(label) }
            } else {
                labels.insert(labelID(entry.folder))
            }
            if !entry.flags.contains("\\seen"), role(of: entry.folder) != .sent { labels.insert("UNREAD") }
            if entry.flags.contains("\\flagged") { labels.insert("STARRED") }
        }
        return labels
    }

    /// One email per Message-ID (Gmail has the same one in Inbox and All Mail), preferring the non-archive copy.
    private func distinct(_ entries: [Entry]) -> [Entry] {
        var byID: [String: Entry] = [:]
        for entry in entries {
            if let existing = byID[entry.messageID], role(of: existing.folder) != .archive || role(of: entry.folder) == .archive { continue }
            byID[entry.messageID] = entry
        }
        return byID.values.sorted { $0.date < $1.date }
    }

    func thread(_ id: String, full: Bool, me: Set<String>) async throws -> MailThread {
        let key = value(of: id)
        var all = entries(of: key)
        if all.isEmpty, full { _ = try? await sync() ; all = entries(of: key) }
        guard !all.isEmpty else { throw MailboxError.notFound }
        let labels = labels(all)
        let shown = distinct(all.filter { role(of: $0.folder) != .drafts })
        var messages = shown.map { entry -> Message in
            var message = entry.message
            message.isFromMe = role(of: entry.folder) == .sent || me.contains(message.from.email.lowercased())
            return message
        }
        if full {
            // One request per folder for the whole conversation.
            messages = try await lock.run {
                var raws: [String: Data] = [:]
                for (folder, group) in Dictionary(grouping: shown.filter { $0.uid != 0 }, by: \.folder) {
                    try await self.client.use(folder)
                    for item in try await self.client.uidFetch(Self.set(group.map(\.uid)), "UID BODY.PEEK[]") {
                        if let raw = item.section("BODY[]") { raws["\(folder)/\(item.uid)"] = raw }
                    }
                }
                return shown.map { entry in
                    guard let raw = raws["\(entry.folder)/\(entry.uid)"] else { return entry.message }   // just moved: as listed
                    var message = MIME.message(MIME.parse(raw), id: entry.message.id, full: true, me: me,
                                               isSent: self.role(of: entry.folder) == .sent, fallbackDate: entry.date)
                    message.date = entry.date
                    message.isFromMe = message.isFromMe || self.role(of: entry.folder) == .sent
                    return message
                }
            }
        }
        return MailThread(id: id, subject: messages.first?.subject ?? "(No subject)", messages: messages,
                          isStarred: labels.contains("STARRED"), isUnread: labels.contains("UNREAD"),
                          isArchived: !labels.contains("INBOX"), labels: labels, isLoaded: full)
    }

    /// The whole email (inside the lock).
    private func fullMessage(_ entry: Entry, me: Set<String>) async throws -> Message? {
        guard entry.uid != 0 else { return entry.message }   // just moved; shown as listed until it's found again
        guard let raw = try await rawMessage(entry) else { return nil }
        var message = MIME.message(MIME.parse(raw), id: entry.message.id, full: true, me: me,
                                   isSent: role(of: entry.folder) == .sent, fallbackDate: entry.date)
        message.date = entry.date
        return message
    }

    private func rawMessage(_ entry: Entry) async throws -> Data? {
        try await client.use(entry.folder)
        return try await client.uidFetch(String(entry.uid), "UID BODY.PEEK[]").first?.section("BODY[]")
    }

    func threadID(ofMessage id: String) -> String? {
        index.entries.first { $0.message.id == id }.map { threadID($0.thread) }
    }

    /// Emails by Message-ID ("rfc822msgid:…" searches).
    func messages(_ query: String) async throws -> [(id: String, thread: String)] {
        guard query.hasPrefix("rfc822msgid:") else { return [] }
        let header = "<" + query.dropFirst("rfc822msgid:".count).trimmingCharacters(in: CharacterSet(charactersIn: "<> ")) + ">"
        if !index.entries.contains(where: { $0.messageID == header }), let sent = roles[.sent] { _ = try await sync([sent]) }
        return index.entries.filter { $0.messageID == header }.map { ($0.message.id, threadID($0.thread)) }
    }

    /// A file's contents (fetched again: files aren't kept in the index).
    func attachment(_ file: MailAttachment) async throws -> Data {
        if let data = file.data { return data }
        guard let entry = index.entries.first(where: { $0.message.id == file.messageID && $0.uid != 0 }) else { throw MailboxError.notFound }
        let message = try await lock.run { try await self.fullMessage(entry, me: []) }
        guard let data = message?.attachments.first(where: { $0.id == file.id || ($0.name == file.name && $0.contentID == file.contentID) })?.data else {
            throw MailboxError.notFound
        }
        return data
    }

    // MARK: Lists

    /// A page of conversations matching one of Gmail's searches, from the index (newest first): "in:inbox",
    /// "is:starred", "in:sent", "in:spam", "in:trash", the Archive's "-in:inbox -in:sent…", "label:…", or words,
    /// which the server searches for. `page` is where the last page ended.
    func threadPage(_ query: String, max: Int, from page: String?) async throws -> (ids: [String], next: String?) {
        try await loadFoldersLocked()
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        let offset = page.flatMap(Int.init) ?? 0
        var keys: [String]
        var folderForMore: String?
        switch trimmed {
        case "in:inbox": keys = threads(in: .inbox); folderForMore = roles[.inbox]
        case "in:sent": keys = threads(in: .sent); folderForMore = roles[.sent]
        case "in:spam": keys = threads(in: .junk); folderForMore = roles[.junk]
        case "in:trash": keys = threads(in: .trash); folderForMore = roles[.trash]
        case "is:starred": keys = sortedThreads { $0.flags.contains("\\flagged") && ![.trash, .junk].contains(self.role(of: $0.folder)) }
        case "-in:inbox -in:sent -in:spam -in:trash":
            keys = sortedThreads { _ in true }.filter { key in
                let labels = labels(entries(of: key))
                return !labels.contains("INBOX") && !labels.contains("TRASH") && !labels.contains("SPAM")
                    && entries(of: key).contains { role(of: $0.folder) == .archive || role(of: $0.folder) == nil }
            }
            folderForMore = roles[.archive]
        default:
            if trimmed.hasPrefix("label:") {
                let wanted = String(trimmed.dropFirst(6))
                guard let folder = userFolders.first(where: { Self.labelQuery($0.name) == wanted }) else { return ([], nil) }
                if index.folders[folder.path] == nil { _ = try await sync([folder.path]) }
                keys = sortedThreads { $0.folder == folder.path }
                folderForMore = folder.path
            } else {
                keys = try await search(trimmed)
            }
        }
        // Past what's in the index: older emails from the server.
        if offset + max > keys.count, let folder = folderForMore, index.folders[folder]?.complete == false, offset > 0 {
            try await loadOlder(folder)
            return try await threadPage(query, max: max, from: page)
        }
        let slice = Array(keys.dropFirst(offset).prefix(max))
        let more = offset + max < keys.count || (folderForMore.flatMap { index.folders[$0]?.complete == false } ?? false)
        return (slice.map(threadID), more && !slice.isEmpty ? String(offset + slice.count) : nil)
    }

    nonisolated static func labelQuery(_ name: String) -> String {
        name.lowercased().replacingOccurrences(of: " ", with: "-").replacingOccurrences(of: "/", with: "-")
    }

    private func loadFoldersLocked() async throws {
        try await lock.run { try await self.loadFolders() }
    }

    private func threads(in role: Role) -> [String] {
        guard let folder = roles[role] else { return [] }
        return sortedThreads { $0.folder == folder }
    }

    /// Conversations with an email matching, newest first (by their newest email).
    private func sortedThreads(_ matching: (Entry) -> Bool) -> [String] {
        var newest: [String: Date] = [:]
        for entry in index.entries where matching(entry) && role(of: entry.folder) != .drafts {
            newest[entry.thread] = max(newest[entry.thread] ?? .distantPast, entry.date)
        }
        for entry in index.entries where newest[entry.thread] != nil {
            newest[entry.thread] = max(newest[entry.thread]!, entry.date)
        }
        return newest.sorted { $0.value > $1.value }.map(\.key)
    }

    private func loadOlder(_ folder: String) async throws {
        try await lock.run {
            guard var state = self.index.folders[folder], !state.complete else { return }
            guard state.oldest > 1 else { state.complete = true; self.index.folders[folder] = state; return }
            try await self.client.select(folder)
            let older = try await self.client.uidSearch([.text("UID 1:\(state.oldest - 1)")])
            let batch = Array(older.suffix(100))
            state.oldest = batch.first ?? state.oldest
            state.complete = older.count <= 100
            self.index.folders[folder] = state
            try await self.fetchHeaders(batch, in: folder)
            self.index.save(self.account.id)
        }
    }

    /// The server's search (words in the headers or text) across Inbox, Sent and Archive.
    private func search(_ words: String) async throws -> [String] {
        let text = words.replacingOccurrences(of: "\"", with: "")
        return try await lock.run {
            try await self.loadFolders()
            var keys = Set<String>()
            for role in [Role.inbox, .sent, .archive] {
                guard let folder = self.roles[role] else { continue }
                try await self.client.select(folder)
                var criteria: [IMAPClient.Part] = text.allSatisfy(\.isASCII) ? [] : ["CHARSET UTF-8 "]
                criteria += ["TEXT ", .string(text)]
                let found = (try? await self.client.uidSearch(criteria)) ?? []
                let newest = Array(found.suffix(40))
                let missing = newest.filter { uid in !self.index.entries.contains { $0.folder == folder && $0.uid == uid } }
                if !missing.isEmpty { try await self.fetchHeaders(missing, in: folder) }
                for uid in newest { if let entry = self.index.entries.first(where: { $0.folder == folder && $0.uid == uid }) { keys.insert(entry.thread) } }
            }
            self.index.save(self.account.id)
            return self.sortedThreads { keys.contains($0.thread) }
        }
    }

    // MARK: Changes (Gmail's labels, done with folders and flags)

    /// Stars, reads, archives, files: Gmail's label changes, made with IMAP's flags and folders.
    func modify(_ threadID: String, add: [String] = [], remove: [String] = []) async throws {
        let key = value(of: threadID)
        try await lock.run {
            try await self.loadFolders()
            let all = self.entries(of: key)
            if remove.contains("UNREAD") { try await self.store(all, "+FLAGS.SILENT (\\Seen)") }
            if add.contains("UNREAD"), let last = all.filter({ self.role(of: $0.folder) != .sent }).max(by: { $0.date < $1.date }) {
                try await self.store([last], "-FLAGS.SILENT (\\Seen)")
            }
            if add.contains("STARRED"), let last = all.max(by: { $0.date < $1.date }) { try await self.store([last], "+FLAGS.SILENT (\\Flagged)") }
            if remove.contains("STARRED") { try await self.store(all.filter { $0.flags.contains("\\flagged") }, "-FLAGS.SILENT (\\Flagged)") }

            let inbox = self.roles[.inbox] ?? "INBOX"
            if add.contains("SPAM"), let junk = self.roles[.junk] {
                try await self.move(all.filter { [.inbox, .archive, nil].contains(self.role(of: $0.folder)) }, to: junk)
            } else if remove.contains("SPAM") {
                try await self.move(self.entries(of: key).filter { self.role(of: $0.folder) == .junk }, to: inbox)
            }
            if remove.contains("INBOX") {
                guard let archive = self.roles[.archive] else { throw MailboxError.noFolder("Archive") }
                try await self.move(self.entries(of: key).filter { $0.folder == inbox }, to: archive)
            } else if add.contains("INBOX") {
                let filed = self.entries(of: key).filter { [.archive, nil].contains(self.role(of: $0.folder)) }
                if self.role(of: filed.first?.folder ?? "") == .archive, self.account.kind == .gmail {
                    try await self.copy(filed, to: inbox)   // Gmail: All Mail keeps everything; copying adds the Inbox label
                } else {
                    try await self.move(filed, to: inbox)
                }
            }
            // Your own folders, as labels.
            for label in add where label.hasPrefix("~") {
                let folder = self.value(of: label)
                if let last = self.entries(of: key).filter({ $0.folder != folder }).max(by: { $0.date < $1.date }) { try await self.copy([last], to: folder) }
            }
            for label in remove where label.hasPrefix("~") {
                let folder = self.value(of: label)
                try await self.delete(self.entries(of: key).filter { $0.folder == folder })
            }
            self.index.save(self.account.id)
        }
    }

    func trash(_ threadID: String) async throws {
        let key = value(of: threadID)
        try await lock.run {
            try await self.loadFolders()
            guard let trash = self.roles[.trash] else { throw MailboxError.noFolder("Deleted") }
            let moving = self.entries(of: key).filter { $0.folder != trash && self.role(of: $0.folder) != .drafts }
            try await self.move(moving, to: trash, rememberOrigin: true)
            self.index.save(self.account.id)
        }
    }

    func untrash(_ threadID: String) async throws {
        let key = value(of: threadID)
        try await lock.run {
            try await self.loadFolders()
            let binned = self.entries(of: key).filter { self.role(of: $0.folder) == .trash }
            for (origin, group) in Dictionary(grouping: binned, by: { $0.origin ?? ($0.message.isFromMe ? self.roles[.sent] : nil) ?? self.roles[.inbox] ?? "INBOX" }) {
                try await self.move(group, to: origin)
            }
            self.index.save(self.account.id)
        }
    }

    func deleteForever(_ threadID: String) async throws {
        let key = value(of: threadID)
        try await lock.run {
            try await self.loadFolders()
            try await self.delete(self.entries(of: key).filter { [.trash, .junk].contains(self.role(of: $0.folder)) })
            self.index.save(self.account.id)
        }
    }

    // Inside the lock:

    private func store(_ entries: [Entry], _ change: String) async throws {
        for (folder, group) in Dictionary(grouping: entries.filter { $0.uid != 0 }, by: \.folder) {
            try await client.use(folder)
            try await client.uidStore(Self.set(group.map(\.uid)), change)
            let flag = change.contains("Seen") ? "\\seen" : "\\flagged"
            for entry in group {
                guard let i = index.entries.firstIndex(of: entry) else { continue }
                if change.hasPrefix("+") { index.entries[i].flags.insert(flag) } else { index.entries[i].flags.remove(flag) }
            }
        }
    }

    private func move(_ entries: [Entry], to destination: String, rememberOrigin: Bool = false) async throws {
        for (folder, group) in Dictionary(grouping: entries.filter { $0.uid != 0 && $0.folder != destination }, by: \.folder) {
            try await client.use(folder)
            try await client.uidMove(Self.set(group.map(\.uid)), to: destination)
            for entry in group {
                guard let i = index.entries.firstIndex(of: entry) else { continue }
                // Kept, in its new folder, until the folder's next look finds its new UID.
                index.entries[i].folder = destination
                index.entries[i].uid = 0
                index.entries[i].movedAt = .now
                if rememberOrigin { index.entries[i].origin = folder } else if role(of: destination) != .trash { index.entries[i].origin = nil }
            }
        }
    }

    private func copy(_ entries: [Entry], to destination: String) async throws {
        for (folder, group) in Dictionary(grouping: entries.filter { $0.uid != 0 }, by: \.folder) {
            try await client.use(folder)
            try await client.uidCopy(Self.set(group.map(\.uid)), to: destination)
            for entry in group {
                var copy = entry
                copy.folder = destination
                copy.uid = 0
                copy.movedAt = .now
                index.entries.append(copy)
            }
        }
    }

    private func delete(_ entries: [Entry]) async throws {
        for (folder, group) in Dictionary(grouping: entries.filter { $0.uid != 0 }, by: \.folder) {
            try await client.use(folder)
            let set = Self.set(group.map(\.uid))
            try await client.uidStore(set, "+FLAGS.SILENT (\\Deleted)")
            try await client.expunge(set)
            index.entries.removeAll { group.contains($0) }
        }
    }

    // MARK: Labels and addresses

    func labels() async throws -> [GmailLabel] {
        try await loadFoldersLocked()
        return userFolders.map { GmailLabel(id: labelID($0.path), name: $0.name) }
    }

    var alias: Alias { Alias(email: account.email, name: account.name, signature: nil, isDefault: false) }

    /// A marker that moves on whenever the index changes.
    var historyID: String { String(index.changes) }

    // MARK: Sending

    /// Sends an email (SMTP), then files a copy in Sent (unless the server does). Returns its message and
    /// conversation IDs.
    func send(raw: Data) async throws -> (message: String, thread: String) {
        guard let login = account.smtpLogin else { throw MailboxError.notFound }
        let (prepared, headerID, recipients) = Self.prepareForSending(raw, from: account.email)
        try await MailSMTP.send([(prepared.withoutBcc, recipients)], from: account.email, login: login)
        try await fileSent(prepared.withoutBcc)
        let key = await recordSent(prepared.withoutBcc, headerID: headerID)
        return (messageID(forHeader: headerID), threadID(key))
    }

    /// Several copies (one per person, for tracking each): sent, and one filed in Sent.
    func send(copies: [(raw: Data, recipients: [String])]) async throws {
        guard let login = account.smtpLogin, let first = copies.first else { return }
        let prepared = copies.map { (Self.prepareForSending($0.raw, from: account.email).raw.withoutBcc, $0.recipients) }
        try await MailSMTP.send(prepared, from: account.email, login: login)
        try await fileSent(Self.prepareForSending(first.raw, from: account.email).raw.withoutBcc)
        _ = try? await sync(roles[.sent].map { [$0] })
    }

    private func fileSent(_ raw: Data) async throws {
        guard !account.serverSavesSent else { return }
        try await lock.run {
            try await self.loadFolders()
            guard let sent = self.roles[.sent] else { return }
            try await self.client.append(raw, to: sent, flags: ["\\Seen"])
        }
    }

    /// Puts what was just sent in the index straight away (Sent's next look gives it its UID).
    private func recordSent(_ raw: Data, headerID: String) async -> String {
        let root = MIME.parse(raw)
        let key = threadKey(root, headerID: headerID, gmailThread: nil)
        if let sent = roles[.sent] {
            let message = MIME.message(root, id: messageID(forHeader: headerID), full: false, me: [account.email.lowercased()],
                                       isSent: true, fallbackDate: .now)
            index.entries.append(Entry(folder: sent, uid: 0, messageID: headerID, thread: key, date: .now, flags: ["\\seen"], message: message,
                                       movedAt: .now))
            index.changes += 1
            index.save(account.id)
        }
        return key
    }

    /// Adds what Gmail would (Date, Message-ID), and works out who it goes to (To, Cc and Bcc).
    nonisolated static func prepareForSending(_ raw: Data, from: String) -> (raw: Prepared, headerID: String, recipients: [String]) {
        let root = MIME.parse(raw)
        var extra = ""
        var headerID = root.header("Message-ID")?.trimmingCharacters(in: .whitespaces) ?? ""
        if headerID.isEmpty {
            let domain = from.split(separator: "@").last.map(String.init) ?? "dewmail"
            headerID = "<dew.\(UUID().uuidString.lowercased())@\(domain)>"
            extra += "Message-ID: \(headerID)\r\n"
        }
        if root.header("Date") == nil {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "EEE, d MMM yyyy HH:mm:ss Z"
            extra += "Date: \(formatter.string(from: .now))\r\n"
        }
        let full = Data(extra.utf8) + raw
        let recipients = (MIME.addresses(root.header("To")) + MIME.addresses(root.header("Cc")) + MIME.addresses(root.header("Bcc")))
            .map(\.email)
        return (Prepared(full: full), headerID, Array(NSOrderedSet(array: recipients)) as? [String] ?? recipients)
    }

    struct Prepared {
        var full: Data
        /// Bcc'd people get it, but no one sees their names (nor in Sent).
        var withoutBcc: Data { MIMEStrip.removeHeaders(["Bcc"], from: full) }
    }

    // MARK: Drafts (in the account's Drafts folder, each with a key that stays the same as it's saved again)

    private static let draftKeyHeader = "X-DewMail-Draft-Key"

    func createDraft(raw: Data) async throws -> String {
        let key = UUID().uuidString.lowercased()
        try await saveDraft(raw, key: key)
        return id("d", key)
    }

    func updateDraft(_ id: String, raw: Data) async throws {
        let key = value(of: id)
        try await saveDraft(raw, key: key)
    }

    private func saveDraft(_ raw: Data, key: String) async throws {
        let stamped = Data("\(Self.draftKeyHeader): \(key)\r\n".utf8) + MIMEStrip.removeHeaders([Self.draftKeyHeader], from: raw)
        try await lock.run {
            try await self.loadFolders()
            guard let drafts = self.roles[.drafts] else { throw MailboxError.noFolder("Drafts") }
            let old = try await self.draftUIDs(key, in: drafts)
            try await self.client.append(stamped, to: drafts, flags: ["\\Draft", "\\Seen"])
            if !old.isEmpty {
                try await self.client.use(drafts)
                try await self.client.uidStore(Self.set(old), "+FLAGS.SILENT (\\Deleted)")
                try await self.client.expunge(Self.set(old))
            }
        }
    }

    /// The draft's copies in Drafts (normally one). Read from each draft's own header rather than searched for:
    /// iCloud can't search a header it doesn't know ("NO [UNAVAILABLE] Unexpected exception").
    private func draftUIDs(_ key: String, in drafts: String) async throws -> [UInt32] {
        try await client.select(drafts)
        let uids = try await client.uidSearch(["NOT DELETED"])
        guard !uids.isEmpty else { return [] }
        let fetched = try await client.uidFetch(Self.set(Array(uids.suffix(500))),
                                                "UID BODY.PEEK[HEADER.FIELDS (\(Self.draftKeyHeader))]")
        return fetched.filter { item in
            guard let header = item.section("BODY[HEADER") else { return false }
            return MIME.parse(header).header(Self.draftKeyHeader)?.trimmingCharacters(in: .whitespaces) == key
        }.map(\.uid)
    }

    func drafts(known: [String: DraftInfo]) async throws -> [DraftInfo] {
        try await lock.run {
            try await self.loadFolders()
            guard let drafts = self.roles[.drafts] else { return [] }
            try await self.client.select(drafts)
            let uids = Array(try await self.client.uidSearch(["NOT DELETED"]).suffix(100))
            guard !uids.isEmpty else { return [] }
            let fetched = try await self.client.uidFetch(Self.set(uids), "UID INTERNALDATE BODY.PEEK[HEADER] BODY.PEEK[TEXT]<0.2000>")
            return fetched.compactMap { item -> DraftInfo? in
                guard let header = item.section("BODY[HEADER]") else { return nil }
                let root = MIME.parse(header + Data("\r\n".utf8) + (item.section("BODY[TEXT]") ?? Data()))
                // Drafts made elsewhere (Apple Mail) have no key: their UID stands in (it changes if they're saved again).
                let key = root.header(Self.draftKeyHeader) ?? "uid\(item.uid)"
                let references = MIME.messageIDs(root.header("In-Reply-To")) + MIME.messageIDs(root.header("References"))
                let thread = references.lazy.compactMap { self.index.threadOf[$0] }.first.map(self.threadID)
                let settings = GmailAPI.settings(root.header("X-DewMail-Draft"))
                let message = MIME.message(root, id: "", full: false, me: [], isSent: true, fallbackDate: item.internalDate)
                let summary = DraftSummary(id: self.id("d", key), threadID: settings["reply"] ?? thread,
                                           to: root.decodedHeader("To") ?? "", subject: root.decodedHeader("Subject") ?? "",
                                           snippet: message.body, date: item.internalDate ?? message.date)
                return DraftInfo(summary: summary, messageID: self.id("d", key) + "#\(item.uid)", settings: settings)
            }.sorted { $0.summary.date > $1.summary.date }
        }
    }

    /// One draft in full, to carry on writing.
    func draft(_ id: String) async throws -> FetchedDraft {
        let (raw, _) = try await draftRaw(id)
        let root = MIME.parse(raw)
        let contents = MIME.contents(root, messageID: id)
        var body: String?
        if let html = contents.html, let start = html.range(of: "<!--dew-body-->"),
           let end = html.range(of: "<!--/dew-body-->", range: start.upperBound..<html.endIndex) {
            body = String(html[start.upperBound..<end.lowerBound])
        }
        let settings = GmailAPI.settings(root.header("X-DewMail-Draft"))
        let references = MIME.messageIDs(root.header("In-Reply-To"))
        let thread = settings["reply"] ?? references.lazy.compactMap { self.index.threadOf[$0] }.first.map(threadID)
        let text = contents.plain ?? contents.html.map(GmailAPI.stripHTML) ?? ""
        return FetchedDraft(id: id, threadID: thread, to: root.decodedHeader("To") ?? "", cc: root.decodedHeader("Cc") ?? "",
                            bcc: root.decodedHeader("Bcc") ?? "", subject: root.decodedHeader("Subject") ?? "",
                            bodyHTML: body, text: text, settings: settings, from: root.decodedHeader("From") ?? "",
                            attachments: contents.attachments.filter { $0.contentID == nil },
                            pictures: contents.attachments.filter { $0.contentID != nil })
    }

    private func draftRaw(_ id: String) async throws -> (Data, UInt32) {
        let key = value(of: id)
        return try await lock.run {
            try await self.loadFolders()
            guard let drafts = self.roles[.drafts] else { throw MailboxError.notFound }
            let uids = key.hasPrefix("uid") ? [UInt32(key.dropFirst(3)) ?? 0] : try await self.draftUIDs(key, in: drafts)
            try await self.client.select(drafts)
            guard let uid = uids.last, let raw = try await self.client.uidFetch(String(uid), "UID BODY.PEEK[]").first?.section("BODY[]") else {
                throw MailboxError.notFound
            }
            return (raw, uid)
        }
    }

    /// Sends a saved draft (a scheduled email): it goes, and the draft goes.
    /// The draft is taken out of Drafts first, so if another device is sending it too, only one gets it (the other
    /// finds it gone); if sending fails, it goes back.
    func sendDraft(_ id: String) async throws -> (message: String, thread: String) {
        let (raw, uid) = try await draftRaw(id)
        let claimed = try await lock.run {
            guard let drafts = self.roles[.drafts] else { return false }
            try await self.client.use(drafts)
            guard try await self.client.uidSearch([.text("UID \(uid) NOT DELETED")]).contains(uid) else { return false }
            try await self.client.uidStore(String(uid), "+FLAGS.SILENT (\\Deleted)")
            try await self.client.expunge(String(uid))
            return true
        }
        guard claimed else { throw MailboxError.notFound }
        let clean = MIMEStrip.removeHeaders([Self.draftKeyHeader, "X-DewMail-Draft"], from: raw)
        do {
            return try await send(raw: clean)
        } catch {
            try? await lock.run {
                guard let drafts = self.roles[.drafts] else { return }
                try await self.client.append(raw, to: drafts, flags: ["\\Draft", "\\Seen"])
            }
            throw error
        }
    }

    func deleteDraft(_ id: String) async throws {
        let key = value(of: id)
        try await lock.run {
            try await self.loadFolders()
            guard let drafts = self.roles[.drafts] else { return }
            let uids = key.hasPrefix("uid") ? [UInt32(key.dropFirst(3)) ?? 0] : try await self.draftUIDs(key, in: drafts)
            guard !uids.isEmpty else { return }
            try await self.client.use(drafts)
            try await self.client.uidStore(Self.set(uids), "+FLAGS.SILENT (\\Deleted)")
            try await self.client.expunge(Self.set(uids))
        }
    }

    /// Checks the address and password work (both reading and sending) before the account is added.
    static func check(_ account: MailAccount, password: String) async throws {
        let client = IMAPClient(IMAPClient.Login(host: account.imapHost, port: account.imapPort, user: account.login, password: password))
        try await client.connect()
        await client.logout()
        try await MailSMTP.check(MailSMTP.Login(host: account.smtpHost, port: account.smtpPort, user: account.login, password: password))
    }

    func disconnect() async { await client.logout() }

    /// Lets go of the connection without a word (it may already be dead): the next call connects afresh.
    func dropConnection() async { await client.drop() }

    /// What it signs in with (to notice a password changed on another device).
    var login: IMAPClient.Login { client.login }
}

/// Taking headers out of a raw email (Bcc before it's filed; Dew Mail's draft headers before it's sent).
enum MIMEStrip {
    static func removeHeaders(_ names: [String], from raw: Data) -> Data {
        let bytes = [UInt8](raw)
        // The headers end at the first blank line.
        var end = bytes.count
        var i = 0
        while i + 1 < bytes.count {
            if bytes[i] == 10, bytes[i + 1] == 10 { end = i + 1; break }
            if bytes[i] == 10, i + 2 < bytes.count, bytes[i + 1] == 13, bytes[i + 2] == 10 { end = i + 1; break }
            i += 1
        }
        let lowered = Set(names.map { $0.lowercased() })
        var out = Data()
        var skipping = false
        var lineStart = 0
        while lineStart < end {
            var lineEnd = lineStart
            while lineEnd < end, bytes[lineEnd] != 10 { lineEnd += 1 }
            let line = bytes[lineStart..<min(lineEnd + 1, bytes.count)]
            let first = bytes[lineStart]
            if first == 32 || first == 9 {
                if !skipping { out.append(contentsOf: line) }
            } else {
                let name = String(decoding: line.prefix { $0 != UInt8(ascii: ":") }, as: UTF8.self).lowercased()
                skipping = lowered.contains(name)
                if !skipping { out.append(contentsOf: line) }
            }
            lineStart = lineEnd + 1
        }
        if end < bytes.count { out.append(contentsOf: bytes[end...]) }
        return out
    }
}

/// One at a time: IMAP connections answer one command after another, and a folder stays open between them.
@MainActor
final class AsyncLock {
    private var busy = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func run<T>(_ body: @MainActor () async throws -> T) async throws -> T {
        if busy {
            await withCheckedContinuation { waiting.append($0) }
        }
        busy = true
        defer {
            if waiting.isEmpty { busy = false } else { waiting.removeFirst().resume() }
        }
        return try await body()
    }
}
