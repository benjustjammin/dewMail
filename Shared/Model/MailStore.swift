import SwiftUI
import Observation
import UserNotifications
import CoreSpotlight

/// Everything the app shows: conversations, the selected mailbox and conversation, and the actions on them. Signed in,
/// it's your Gmail; signed out, sample mail (so the design can be judged without an account).
@MainActor @Observable
final class MailStore {
    var threads: [MailThread] = []
    var mailbox: Mailbox = .inbox
    var selectedID: MailThread.ID? {
        didSet { if selectedID != oldValue { poppedOut = false } }
    }
    /// Open Duo and iPad: the conversation fills the screen (just the current email), the list out of the way. The
    /// iPhone can't open a second window, so this is its pop-out.
    var poppedOut = false
    /// The email being written (kept here, so a reply can pop out of the conversation pane without losing a word).
    var draft: Draft? {
        didSet { if draft != nil, !suppressAutosave { scheduleDraftSave() } }
    }
    @ObservationIgnored private var suppressAutosave = false
    /// Shown in its own window/sheet; otherwise (Mac replies) at the bottom of the conversation pane.
    var isComposing = false
    /// Your Gmail address and its "Send mail as" aliases.
    var aliases: [Alias] = (UserDefaults.standard.data(forKey: "aliases")).flatMap { try? JSONDecoder().decode([Alias].self, from: $0) } ?? [] {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(aliases), forKey: "aliases") }
    }
    /// Settings → Privacy: remote images load in emails (with trackers taken out), or wait until you ask.
    var loadImages = UserDefaults.standard.object(forKey: "loadImages") == nil || UserDefaults.standard.bool(forKey: "loadImages") {
        didSet { UserDefaults.standard.set(loadImages, forKey: "loadImages") }
    }
    /// Settings → Privacy: take known tracking images (and other senders' read receipts) out of emails.
    var blockTrackers = UserDefaults.standard.object(forKey: "blockTrackers") == nil || UserDefaults.standard.bool(forKey: "blockTrackers") {
        didSet { UserDefaults.standard.set(blockTrackers, forKey: "blockTrackers") }
    }
    /// Settings: starred conversations pinned above the rest of the inbox (on), or in date order with everything else.
    var starredOnTop = UserDefaults.standard.object(forKey: "starredOnTop") == nil || UserDefaults.standard.bool(forKey: "starredOnTop") {
        didSet { UserDefaults.standard.set(starredOnTop, forKey: "starredOnTop") }
    }
    /// Settings: what you've sent shows in the inbox alongside what you've received, like Newton, so the last email you
    /// sent (and its tracking) is right there (on); or the inbox is just the inbox and Sent is just Sent (off).
    var sentInInbox = UserDefaults.standard.object(forKey: "sentInInbox") == nil || UserDefaults.standard.bool(forKey: "sentInInbox") {
        didSet {
            UserDefaults.standard.set(sentInInbox, forKey: "sentInInbox")
            if sentInInbox { Task { await refresh() } }   // lists Sent if it hasn't been yet
        }
    }
    /// Settings: a conversation's emails newest first (on) or oldest first, like a chat (off).
    var newestFirst = UserDefaults.standard.bool(forKey: "newestFirst") {
        didSet { UserDefaults.standard.set(newestFirst, forKey: "newestFirst") }
    }
    /// Your signatures (synced through iCloud); Gmail's is imported as the default.
    let signatures = SignatureBook()
    /// Where downloaded attachments go (Settings → Downloads).
    let downloads = DownloadLocation()
    var isLoading = false
    var lastSynced: Date?
    var error: String?
    var showsSettings = false

    @ObservationIgnored let auth = GoogleAuth()
    @ObservationIgnored let tracker = Tracker()
    /// Blocked and muted senders (shared through Dew's server).
    @ObservationIgnored private(set) lazy var senders = SenderRules(tracker: tracker)
    /// Who you might be writing to (suggested in To, Cc and Bcc).
    @ObservationIgnored let people = People(keeps: !MailStore.sampleOnly)
    @ObservationIgnored private var refreshLoop: Task<Void, Never>?
    /// Every account (the Google one and any others), behind Gmail's calls.
    @ObservationIgnored private(set) lazy var gmail = MailHub(auth: auth)
    /// The accounts besides the Google one (iCloud, personal Gmail…).
    var otherAccounts: [MailAccount] = AccountList.load()

    /// Debug: `-DewMailSample YES` shows sample mail only and never touches Gmail (screenshots).
    static let sampleOnly = UserDefaults.standard.bool(forKey: "DewMailSample")
    /// Debug: `-DewMailCleanShots YES` hides "sample mail" and Sign in (screenshots for the README).
    static let cleanShots = UserDefaults.standard.bool(forKey: "DewMailCleanShots")
    var isSignedIn: Bool { (auth.isSignedIn || !otherAccounts.isEmpty) && !Self.sampleOnly }
    var account: String? { auth.email }

    /// The app's store, for the buttons on notifications (handled before or without any window).
    nonisolated(unsafe) static weak var current: MailStore?

    init() {
        MailStore.current = self
        listenForFocus()
        NotificationCenter.default.addObserver(forName: .dewMailOpenThread, object: nil, queue: .main) { [weak self] note in
            let info = note.userInfo as? [String: String] ?? [:]
            MainActor.assumeIsolated {
                TapLog.note("store heard the tap (store \(self == nil ? "gone" : "here"))")
                NotificationPresenter.waiting = nil
                self?.openFromNotification(thread: info["thread"], message: info["message"] ?? info["track"].flatMap { self?.tracker.messageID(forTrack: $0) })
            }
        }
        // Debug: `-DewMailTapAfter t3` acts as if a notification about that conversation were tapped, 3 seconds in.
        if let id = UserDefaults.standard.string(forKey: "DewMailTapAfter") {
            let delay = UserDefaults.standard.object(forKey: "DewMailTapDelay") as? Double ?? 3
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                NotificationCenter.default.post(name: .dewMailOpenThread, object: nil, userInfo: ["thread": id])
            }
        }
        // The inbox as it was (kept on this device), so it shows at once; then only what changed is fetched.
        if isSignedIn, threads.isEmpty { threads = Self.loadCache() }
        if isSignedIn {
            Tracker.requestNotifications()   // asks once; after that it just sets up showing them
            startRefreshing()
            // Opened by tapping a notification, before Dew Mail was listening: show that email now.
            if let tapped = NotificationPresenter.waiting {
                TapLog.note("store started with a tap waiting")
                NotificationPresenter.waiting = nil
                openFromNotification(thread: tapped["thread"], message: tapped["message"] ?? tapped["track"].flatMap { tracker.messageID(forTrack: $0) })
            }
        } else {
            threads = SampleMail.threads()
            draftList = SampleMail.sampleDrafts
            scheduled = [ScheduledEmail(id: "s0", sendAt: Self.nextMorning(), to: "Sarah Mitchell <sarah@northfield-build.example>",
                                        subject: "Re: Signed quote: Grafton Underwood rewire", threadID: "t1")]
            lastSynced = .now
            if UserDefaults.standard.bool(forKey: "DewMailCompose") { compose() }   // debug: screenshots
            if UserDefaults.standard.bool(forKey: "DewMailSampleAccounts") {   // debug: screenshots of Settings › Account
                var icloud = MailAccount.new(.icloud, email: "ben@icloud.com", name: "Ben")
                icloud.colorIndex = 0
                var gmail = MailAccount.new(.gmail, email: "ben.personal@gmail.com", name: "Ben")
                gmail.colorIndex = 1
                otherAccounts = [icloud, gmail]
            }
            // Debug (sample mode, screenshots): `-DewMailDelete t4` deletes one at launch (the Undo bar);
            // `-DewMailScheduled YES` adds a scheduled email to Sent.
            if let id = UserDefaults.standard.string(forKey: "DewMailDelete") {
                Task { try? await Task.sleep(for: .seconds(1.5)); self.delete(id) }
            }
            if let ids = UserDefaults.standard.string(forKey: "DewMailPick") {   // debug: `t2,t5` picks several at launch
                picked = Set(ids.split(separator: ",").map(String.init))
            }
            if let id = UserDefaults.standard.string(forKey: "DewMailArchive") {   // debug: archive (or move back) at launch
                Task { try? await Task.sleep(for: .seconds(1.5)); self.archive(id) }
            }
            if let query = UserDefaults.standard.string(forKey: "DewMailSearch") { searchText = query }   // debug: screenshots
            if let pose = UserDefaults.standard.string(forKey: "DewMailSwipe"), let colon = pose.firstIndex(of: ":"),   // debug: `t4:-120`
               let offset = Double(pose[pose.index(after: colon)...]) { swipe(String(pose[..<colon]), by: offset) }
            if UserDefaults.standard.bool(forKey: "DewMailScheduled") {
                scheduled = [ScheduledEmail(id: "s1", sendAt: Self.nextMorning(), to: "tom@hughes-electrical.example",
                                            subject: "Materials list for Monday")]
                mailbox = .sent
            }
            // Debug: `-DewMailOpen t1` opens a sample thread at launch (screenshots).
            if let id = UserDefaults.standard.string(forKey: "DewMailOpen"), let thread = threads.first(where: { $0.id == id }) {
                open(thread)
                requestedThread = thread.id   // iPhone: full screen
                if UserDefaults.standard.bool(forKey: "DewMailReply") { compose(replyingTo: thread) }
                if UserDefaults.standard.bool(forKey: "DewMailForward") { forward(thread) }   // debug: screenshots
                if UserDefaults.standard.bool(forKey: "DewMailPoppedOut") { poppedOut = true }   // debug: screenshots
            }
        }
        NotificationCenter.default.addObserver(forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.tracker.load(); self?.applyTracking(); self?.loadDone(); self?.signatures.load()
                self?.accountsChanged()   // added or removed on another device
            }
        }
    }

    var selected: MailThread? { threads.first { $0.id == selectedID } }

    /// Mac: the row under the pointer. The single-key shortcuts act on it (or on the open conversation if there isn't one).
    @ObservationIgnored var hoveredID: MailThread.ID?
    var actionTargetID: MailThread.ID? { hoveredID.flatMap { id in threads.contains { $0.id == id } ? id : nil } ?? selectedID }
    var actionTarget: MailThread? { actionTargetID.flatMap { id in threads.first { $0.id == id } } }

    // MARK: What's shown

    /// Starred first (they never scroll away), then the rest, newest first.
    var starredThreads: [MailThread] { starred(everyAccount: false) }

    /// `everyAccount`: whichever account is being shown (still only the Focus's, even paused), for the badge.
    func starred(everyAccount: Bool) -> [MailThread] {
        threads.filter { $0.isStarred && isInInbox($0) && !hiddenIDs.contains($0.id) && (everyAccount ? alertsInFocus($0) : shows($0)) }
            .sorted { $0.date > $1.date }
    }

    /// In Gmail's inbox, or (with Sent in the inbox) a conversation where you sent the last email and haven't marked
    /// it done. A reply puts it back in Gmail's inbox; sending again on one you'd marked done brings it back too.
    func isInInbox(_ thread: MailThread) -> Bool {
        if thread.isInBin || thread.isSpam { return false }
        if !thread.isArchived { return true }
        guard sentInInbox, thread.latest.isFromMe, thread.labels.contains("SENT"),
              !thread.labels.contains("TRASH"), !thread.labels.contains("SPAM") else { return false }
        return done[thread.id] != thread.latest.id
    }

    /// Sent conversations you've archived from the inbox (conversation → its last message then). Synced through iCloud
    /// so they're gone on your other devices too; kept to the most recent few hundred.
    @ObservationIgnored private let cloud = NSUbiquitousKeyValueStore.default
    private var done: [String: String] = NSUbiquitousKeyValueStore.default.dictionary(forKey: "done") as? [String: String] ?? [:]

    private func loadDone() {
        done = cloud.dictionary(forKey: "done") as? [String: String] ?? [:]
        inviteAnswers = cloud.dictionary(forKey: "inviteAnswers") as? [String: String] ?? [:]
    }

    // MARK: Invitations

    /// Your answers to invitations (by the event's ID), shared with your other devices.
    private(set) var inviteAnswers: [String: String] = [:]

    func answer(for invite: Invite) -> Invite.Answer? { inviteAnswers[invite.uid].flatMap(Invite.Answer.init(rawValue:)) }

    /// Answers an invitation: on your Google Calendar when it's there (Google tells the organizer), else by email to
    /// the organizer, as other calendar apps do. Whether it went.
    func answer(_ invite: Invite, in message: Message, with answer: Invite.Answer) async -> Bool {
        if isSignedIn {
            do {
                var onCalendar = false
                do {
                    onCalendar = try await CalendarAPI(auth: auth).answer(invite, answer)
                } catch GoogleAuth.AuthError.cancelled {
                    return false   // you backed out of Google's page: nothing sent
                } catch {
                    onCalendar = false   // not on your Google Calendar, or Google said no: answer by email
                }
                if !onCalendar { try await emailAnswer(invite, answer, message: message) }
            } catch {
                self.error = "Couldn't answer the invitation: \(error.localizedDescription)"
                return false
            }
        }
        inviteAnswers[invite.uid] = answer.rawValue
        if inviteAnswers.count > 300 { inviteAnswers.removeValue(forKey: inviteAnswers.keys.first!) }
        cloud.set(inviteAnswers, forKey: "inviteAnswers")
        return true
    }

    /// The answer as an email to the organizer (iCalendar REPLY), from the address the invitation came to.
    private func emailAnswer(_ invite: Invite, _ answer: Invite.Answer, message: Message) async throws {
        guard let organizer = invite.organizer, !organizer.email.isEmpty else { throw CalendarAPI.CalendarError.unavailable }
        let addressed = Set((message.to + (message.cc ?? [])).map { $0.email.lowercased() })
        let me = (aliases.first { addressed.contains($0.id) } ?? defaultAlias)?.person ?? Person(name: "", email: auth.email ?? "")
        let boundary = "dew-" + GoogleAuth.randomString(12)
        let domain = me.email.split(separator: "@").last.map(String.init) ?? "dewmail"
        let who = me.name.isEmpty ? me.email : me.name
        let words = "\(who) has \(answer == .tentative ? "tentatively accepted" : answer == .accepted ? "accepted" : "declined") the invitation: \(invite.summary)"
        let raw = [
            "From: \(me.name.isEmpty ? me.email : "\(Tracker.encodeHeader(me.name)) <\(me.email)>")",
            "To: \(organizer.email)",
            "Subject: \(Tracker.encodeHeader("\(answer.subjectWord): \(invite.summary)"))",
            "Message-ID: <dew.\(GoogleAuth.randomString(18))@\(domain)>",
            "MIME-Version: 1.0",
            "Content-Type: multipart/alternative; boundary=\"\(boundary)\"",
            "",
            "--\(boundary)",
            "Content-Type: text/plain; charset=UTF-8",
            "",
            words,
            "--\(boundary)",
            "Content-Type: text/calendar; charset=UTF-8; method=REPLY",
            "",
            invite.reply(answer, from: me),
            "--\(boundary)--",
            "",
        ].joined(separator: "\r\n")
        _ = try await gmail.send(raw: Data(raw.utf8), threadID: nil, from: me.email)
    }

    private func markDone(_ thread: MailThread) {
        done[thread.id] = thread.latest.id
        if done.count > 400 {   // forget the oldest (Gmail IDs grow over time)
            for id in done.keys.sorted().prefix(done.count - 400) { done[id] = nil }
        }
        cloud.set(done, forKey: "done")
    }

    func threads(in mailbox: Mailbox, everyAccount: Bool = false) -> [MailThread] {
        let list: [MailThread]
        let all = self.threads.filter { !hiddenIDs.contains($0.id) && (everyAccount ? alertsInFocus($0) : shows($0)) }
        let threads = all.filter { !$0.isInBin && !$0.isSpam }   // the Bin and Spam only show in theirs
        switch mailbox {
        case .inbox: list = threads.filter { isInInbox($0) && (!$0.isStarred || !starredOnTop) }
        case .starred: list = threads.filter(\.isStarred)
        case .sent: list = threads.filter { $0.messages.contains(where: \.isFromMe) }
        case .archive: list = threads.filter { $0.isArchived && !isInInbox($0) }
        case .drafts: list = []   // Drafts shows Gmail's drafts and scheduled emails instead
        case .spam: list = all.filter(\.isSpam)
        case .trash: list = all.filter(\.isInBin)
        }
        return list.sorted { $0.date > $1.date }
    }

    /// What J/K move through: what's on screen, in order.
    var visibleThreads: [MailThread] {
        if let results = searchResults { return results.filter(passesFilters) }
        return mailbox == .inbox && starredOnTop ? starredThreads + threads(in: .inbox) : threads(in: mailbox)
    }

    /// Settings (Mac): the unread-only button by the title.
    var showUnreadFilter = UserDefaults.standard.object(forKey: "showUnreadFilter") == nil || UserDefaults.standard.bool(forKey: "showUnreadFilter") {
        didSet { UserDefaults.standard.set(showUnreadFilter, forKey: "showUnreadFilter"); if !showUnreadFilter { clearFilters() } }
    }

    // MARK: Search filters

    /// Who sent the last email in a conversation.
    enum Direction: String, CaseIterable, Identifiable {
        case all, received, sent
        var id: String { rawValue }
        var title: String { switch self { case .all: "All"; case .received: "Received"; case .sent: "Sent" } }
    }
    var unreadOnly = false
    var attachmentsOnly = false
    var direction = Direction.all
    var isFiltering: Bool { unreadOnly || attachmentsOnly || direction != .all }

    func clearFilters() {
        unreadOnly = false
        attachmentsOnly = false
        direction = .all
    }

    /// Whether a conversation is shown with the filters on (the one you're reading always is, so it doesn't vanish).
    private func passesFilters(_ thread: MailThread) -> Bool {
        if thread.id == selectedID { return true }
        if unreadOnly, !thread.isUnread { return false }
        if attachmentsOnly, !thread.hasAttachments { return false }
        switch direction {
        case .all: return true
        case .received: return !thread.latest.isFromMe
        case .sent: return thread.latest.isFromMe
        }
    }

    // MARK: Search

    /// What you've typed in the search field (Gmail's search: words, from:, has:attachment, before:…).
    var searchText = "" {
        didSet {
            guard searchText != oldValue else { return }
            searchTask?.cancel()
            let query = searchText.trimmingCharacters(in: .whitespaces)
            guard !query.isEmpty else { searchIDs = nil; isSearching = false; clearFilters(); return }
            searchTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(350))   // wait for a pause in typing
                guard !Task.isCancelled else { return }
                await self?.search(query)
            }
        }
    }
    private(set) var isSearching = false
    private(set) var searchProblem: String?
    /// Mac: the search field has the keyboard, so the single-key shortcuts stand aside (letters are for typing).
    var searchFocused = false

    /// Takes the keyboard out of the search field (Mac), so the single-key shortcuts work again.
    func leaveSearchField() {
        searchFocused = false
        #if os(macOS)
        // Only a one-line field (search); an email you're writing keeps the keyboard.
        if let window = NSApp.keyWindow, let editor = window.firstResponder as? NSTextView, editor.isFieldEditor {
            window.makeFirstResponder(nil)
        }
        #endif
    }

    /// iPhone and Duo: search is a button; this is whether its field is open.
    var showsSearch = false
    /// The matching conversations, in Gmail's order (nil when not searching).
    private var searchIDs: [MailThread.ID]?
    @ObservationIgnored private var searchTask: Task<Void, Never>?

    var searchResults: [MailThread]? {
        searchIDs.map { ids in
            let found = ids.compactMap { id in threads.first { $0.id == id && !hiddenIDs.contains(id) && !leftResults.contains(id) && shows($0) } }
            // Several accounts' results come one account after another; mixed together by date instead.
            return otherAccounts.isEmpty ? found : found.sorted { $0.date > $1.date }
        }
    }
    /// Results you've archived or deleted since searching (they leave the list straight away).
    private var leftResults: Set<MailThread.ID> = []
    @ObservationIgnored private var lastQuery = ""

    private func search(_ query: String) async {
        let again = query == lastQuery && searchIDs != nil
        if !again { leftResults = [] }   // the same search refreshed keeps what you've cleared away
        lastQuery = query
        isSearching = true
        defer { isSearching = false }
        guard isSignedIn else {
            // Sample mode: look through what's here.
            let words = query.lowercased()
            searchIDs = threads.filter { thread in
                ([thread.subject, thread.correspondent.displayName, thread.correspondent.email] + thread.messages.map(\.body))
                    .contains { $0.lowercased().contains(words) }
            }.sorted { $0.date > $1.date }.map(\.id)
            return
        }
        searchProblem = nil
        do {
            let (ids, next) = try await gmail.threadPage(query, max: 40)
            guard searchText.trimmingCharacters(in: .whitespaces) == query else { return }
            // The same search again (kept current each minute): older pages already shown stay, and so does where
            // the next one starts.
            let older = again ? (searchIDs ?? []).filter { !ids.contains($0) } : []
            if older.isEmpty { nextPage[query] = next }
            searchIDs = ids + older   // what's already here shows straight away; the rest fills in as it arrives
            try await fetch(ids.filter { id in !threads.contains { $0.id == id } })
        } catch {
            searchProblem = error.localizedDescription
        }
    }

    var unreadCount: Int { Set((threads(in: .inbox) + starredThreads).filter(\.isUnread).map(\.id)).count }

    struct Section { var title: String; var threads: [MailThread]; var isStarred = false }

    /// The list, as shown: in the inbox Starred comes first, then everything else grouped by day.
    var sections: [Section] {
        if let all = searchResults {
            let results = all.filter(passesFilters)
            return results.isEmpty ? [] : [Section(title: results.count == 1 ? "1 result" : "\(results.count) results", threads: results)]
        }
        var result: [Section] = []
        let starred = starredThreads
        if mailbox == .inbox, starredOnTop, !starred.isEmpty { result.append(Section(title: "Starred", threads: starred, isStarred: true)) }
        let calendar = Calendar.current
        func group(_ date: Date) -> String {
            if calendar.isDateInToday(date) { return "Today" }
            if calendar.isDateInYesterday(date) { return "Yesterday" }
            if let days = calendar.dateComponents([.day], from: date, to: .now).day, days < 7 { return "This Week" }
            // Older: by month ("November", or "October 2025" from another year), so a long list stays easy to scan.
            return date.formatted(calendar.isDate(date, equalTo: .now, toGranularity: .year)
                                  ? .dateTime.month(.wide) : .dateTime.month(.wide).year())
        }
        for thread in threads(in: mailbox) {
            let title = group(thread.date)
            if let index = result.firstIndex(where: { $0.title == title && !$0.isStarred }) { result[index].threads.append(thread) }
            else { result.append(Section(title: title, threads: [thread])) }
        }
        return result
    }

    /// "Today · 11 messages · 6 unread", under the title.
    var summary: String {
        if mailbox == .drafts {
            var parts = ["\(shownDrafts.count) draft\(shownDrafts.count == 1 ? "" : "s")"]
            if !shownScheduled.isEmpty { parts.append("\(shownScheduled.count) scheduled") }
            return parts.joined(separator: " · ")
        }
        let list = visibleThreads
        let today = list.filter { Calendar.current.isDateInToday($0.date) }.count
        let unread = list.filter(\.isUnread).count
        var parts = ["\(today) today"]
        if mailbox == .inbox || unread > 0 { parts.append("\(unread) unread") }
        if !isSignedIn, !Self.cleanShots { parts.append("sample mail") }
        return parts.joined(separator: " · ")
    }

    func markAllRead() {
        for thread in visibleThreads where thread.isUnread {
            update(thread.id) { $0.isUnread = false }
            remote(.modify(thread.id, remove: ["UNREAD"]))
        }
    }

    // MARK: Accounts

    /// Which account's mail is shown: nil for all of them together (the unified inbox), "" for the Google account, or
    /// another account's ID. Kept per device (a Focus can change it).
    var accountFilter: String? = UserDefaults.standard.string(forKey: "accountFilter") {
        didSet {
            UserDefaults.standard.set(accountFilter, forKey: "accountFilter")
            if let selectedID, let thread = threads.first(where: { $0.id == selectedID }), !shows(thread) { self.selectedID = nil }
            clearPicked()
        }
    }

    /// Whether a conversation is in the account (or accounts) being shown.
    func shows(_ thread: MailThread) -> Bool { showsAccount(of: thread.id) }

    /// Whether the account a conversation, draft or scheduled email (by its ID) is in is being shown.
    func showsAccount(of id: String) -> Bool {
        let key = MailAccount.key(of: id)
        if let focusAccounts, !focusAccounts.contains(key.isEmpty ? "main" : key) { return false }
        return accountFilter.map { $0 == key } ?? true
    }

    /// Drafts and scheduled emails in the accounts being shown.
    var shownDrafts: [DraftSummary] { draftList.filter { showsAccount(of: $0.id) } }
    var shownScheduled: [ScheduledEmail] { scheduled.filter { showsAccount(of: $0.id) } }

    /// The account an address of yours sends from ("" for the Google sign-in account's own addresses).
    func accountKey(ofAlias id: Alias.ID) -> String {
        otherAccounts.first { $0.email.lowercased() == id }?.id ?? ""
    }

    /// The addresses you can send from: the accounts the Focus shows (every address without a Focus filter, or
    /// with it paused).
    var sendingAliases: [Alias] {
        guard let focusAccounts else { return aliases }
        let allowed = aliases.filter { alias in
            let key = accountKey(ofAlias: alias.id)
            return focusAccounts.contains(key.isEmpty ? "main" : key)
        }
        return allowed.isEmpty ? aliases : allowed
    }

    /// A new email's From: the account you're looking at; else your default address, if the Focus allows it; else the
    /// first address it does.
    var newEmailAlias: Alias? {
        let choices = sendingAliases
        if let key = accountFilter {
            let own = choices.filter { accountKey(ofAlias: $0.id) == key }
            if let alias = own.first(where: \.isDefault) ?? own.first { return alias }
        }
        if let alias = defaultAlias, choices.contains(where: { $0.id == alias.id }) { return alias }
        return choices.first ?? defaultAlias
    }

    // MARK: Focus

    /// The accounts the Focus that's on shows (their focus keys: "main" for the Google sign-in one); nil when no
    /// Focus has a Dew Mail filter. Set by `AccountsFocusFilter`.
    private(set) var focusFilter: Set<String>? = FocusShared.accounts.map(Set.init) {
        didSet {
            guard focusFilter != oldValue else { return }
            focusPaused = false   // a new Focus filters again
            leaveHiddenAccount()
            updateBadge()
        }
    }

    /// Every account shown for now, though a Focus filter is on (as Calendar does); the filter's back when you say
    /// so or the Focus changes. Alerts stay filtered meanwhile.
    var focusPaused = false {
        didSet { leaveHiddenAccount() }
    }

    /// The accounts shown: the Focus filter's, unless it's paused (nil: every account).
    var focusAccounts: Set<String>? { focusPaused ? nil : focusFilter }

    private func leaveHiddenAccount() {
        if let accountFilter, let focusAccounts, !focusAccounts.contains(accountFilter.isEmpty ? "main" : accountFilter) {
            self.accountFilter = nil
        }
    }

    /// In an account shown with the current Focus (every account when there's no Focus filter, or it's paused).
    func inFocus(_ thread: MailThread) -> Bool {
        focusAccounts.map { $0.contains(MailAccount.focusKey(of: thread.id)) } ?? true
    }

    /// In an account the Focus filter lets alert you, paused or not.
    func alertsInFocus(_ thread: MailThread) -> Bool {
        focusFilter.map { $0.contains(MailAccount.focusKey(of: thread.id)) } ?? true
    }

    /// Asks which Focus filter is on (it may have changed while Dew Mail wasn't running).
    func checkFocus() async {
        guard let filter = try? await AccountsFocusFilter.current else { return }
        let keys = (filter.accounts ?? []).map(\.id)
        let before = FocusShared.accounts ?? []
        FocusShared.accounts = keys
        focusChanged()
        // The extension should have told the server already; if the Focus changed without it, the app does.
        if keys != before {
            FocusShared.log("app: Focus found \(keys.isEmpty ? "off" : keys.joined(separator: ",")) on coming forward")
            await FocusShared.tellServer(keys.isEmpty ? nil : keys, from: "app")
        }
    }

    /// A Focus filter came on or went off (it saves its accounts first).
    func focusChanged() {
        focusFilter = FocusShared.accounts.map(Set.init)
    }

    /// Gives the Focus filter the accounts to choose from (it may run in the extension, which can't see them).
    func shareFocusChoices() {
        FocusShared.choices = (auth.email.map { [("main", $0)] } ?? []) + otherAccounts.map { ($0.id, $0.email) }
        FocusShared.server = tracker.key.isEmpty ? nil : (tracker.host, tracker.key)
    }

    /// Listens for the extension saying a Focus changed while Dew Mail is open.
    private func listenForFocus() {
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), nil, { _, _, _, _, _ in
            Task { @MainActor in MailStore.current?.focusChanged() }
        }, FocusShared.changedNotification as CFString, nil, .deliverImmediately)
    }

    // MARK: Account settings

    func setColor(_ index: Int, forAccount key: String) {
        if key.isEmpty {
            MailAccount.primaryColorIndex = index
            primaryColorVersion += 1   // redraws what shows it
            return
        }
        AccountList.save(otherAccounts.map { account in
            var account = account
            if account.id == key { account.colorIndex = index }
            return account
        })
        otherAccounts = AccountList.load()
        gmail.reload()
    }
    /// Bumped when the main account's colour changes (it's kept in iCloud, not here).
    var primaryColorVersion = 0

    /// The name on emails from an account (not the Google ones: Gmail's own "Send mail as" name is used).
    func setName(_ name: String, forAccount key: String) {
        AccountList.save(otherAccounts.map { account in
            var account = account
            if account.id == key { account.name = name }
            return account
        })
        otherAccounts = AccountList.load()
        gmail.reload()
        if let account = otherAccounts.first(where: { $0.id == key }), let index = aliases.firstIndex(where: { $0.id == account.email.lowercased() }) {
            aliases[index].name = name
        }
    }

    /// The signature to start an email from this address with: the main account's default (or an alias's own), or
    /// the other account's.
    func defaultSignature(from address: Alias.ID?) -> Signature.ID? {
        guard let address else { return signatures.defaultID }
        if otherAccounts.contains(where: { $0.email.lowercased() == address }) { return signatures.defaultID(forAccount: address) }
        if address == defaultAlias?.id { return signatures.defaultID }
        return signatures.forAddress(address)?.id ?? signatures.defaultID
    }

    /// The signatures to offer for an email from this address: its account's own (as on that account's page).
    func signatureChoices(from address: Alias.ID?) -> [Signature] {
        let key = address.map(accountKey(ofAlias:)) ?? ""
        if key.isEmpty {
            let main = aliases.filter { accountKey(ofAlias: $0.id).isEmpty }.map(\.id) + [auth.email?.lowercased() ?? ""]
            return signatures.signatures(for: Set(main), isMain: true)
        }
        return signatures.signatures(for: [address ?? ""], isMain: false)
    }

    /// More than one account, so lists mark which each conversation is in.
    var hasSeveralAccounts: Bool { !otherAccounts.isEmpty && (auth.isSignedIn || otherAccounts.count > 1) }

    /// The accounts to switch between: the Google one ("") first, then the others.
    var accountChoices: [(id: String, name: String, color: Color)] {
        _ = primaryColorVersion
        let all = (auth.isSignedIn ? [("", auth.email ?? "Google", MailAccount.primaryColor)] : [])
            + otherAccounts.map { ($0.id, $0.email, $0.color) }
        // With a Focus filter on, only its accounts.
        return all.filter { choice in focusAccounts.map { $0.contains(choice.0.isEmpty ? "main" : choice.0) } ?? true }
    }

    /// The colour marking a conversation's account (nil with just one account).
    func accountColor(_ id: MailThread.ID) -> Color? {
        guard hasSeveralAccounts else { return nil }
        _ = primaryColorVersion
        let key = MailAccount.key(of: id)
        return key.isEmpty ? MailAccount.primaryColor : otherAccounts.first { $0.id == key }?.color
    }

    /// An account's colour, by its key ("" for the main account).
    func accountColor(forKey key: String) -> Color {
        _ = primaryColorVersion
        return key.isEmpty ? MailAccount.primaryColor : otherAccounts.first { $0.id == key }?.color ?? .secondary
    }

    func accountName(_ key: String?) -> String {
        guard let key else { return "All Inboxes" }
        if key.isEmpty { return auth.email ?? "Google" }
        return otherAccounts.first { $0.id == key }?.email ?? "Account"
    }

    /// Adds an account after checking its address and app password sign in (reading and sending). Throws why not.
    func addAccount(_ account: MailAccount, password: String) async throws {
        try await IMAPMailbox.check(account, password: password)
        save(account, secret: password)
    }

    /// A new app password for an iCloud (or other) account: checked first (reading and sending), then kept in iCloud
    /// Keychain, and given to the server for instant alerts. Throws why not.
    func changePassword(_ password: String, forAccount key: String) async throws {
        guard let account = otherAccounts.first(where: { $0.id == key }), account.kind != .google else { return }
        try await IMAPMailbox.check(account, password: password)
        AccountKeychain.write(key, password)
        gmail.reload()   // reconnects with it
        watchedAccounts.remove(key)
        await watchAccounts(asking: false)
        watchProblems[key] = nil
        await refresh()
    }

    /// Adds another Google account (a personal Gmail) with Google's sign-in, where you pick the account. Signing in to
    /// one that's already here just renews its sign-in.
    func addGoogleAccount() async throws {
        let (email, token) = try await GoogleAuth.signInAnother()
        if email.lowercased() == auth.email?.lowercased() { throw AccountError.alreadyAdded(email) }
        if let existing = otherAccounts.first(where: { $0.email.lowercased() == email.lowercased() }) {
            guard existing.kind == .google else { throw AccountError.alreadyAdded(email) }
            AccountKeychain.write(existing.id, token)
            accountsChanged(force: true)
            return
        }
        save(MailAccount.new(.google, email: email, name: ""), secret: token)
        // With instant alerts on, Google asks again: header-only access for the server (once the first sign-in's gone).
        if instantMail {
            try? await Task.sleep(for: .seconds(0.8))
            await watchAccounts(asking: true)
        }
    }

    enum AccountError: LocalizedError {
        case alreadyAdded(String)
        var errorDescription: String? {
            switch self { case .alreadyAdded(let email): "\(email) is already in Dew Mail." }
        }
    }

    /// Keeps a new account (its password or sign-in in iCloud Keychain) with the next free colour.
    private func save(_ account: MailAccount, secret: String) {
        var account = account
        let used = Set(otherAccounts.map(\.colorIndex))
        account.colorIndex = (0..<MailAccount.palette.count).first { !used.contains($0) } ?? otherAccounts.count
        AccountKeychain.write(account.id, secret)
        var list = otherAccounts.filter { $0.email.lowercased() != account.email.lowercased() }
        list.append(account)
        AccountList.save(list)
        accountsChanged()
    }

    /// Removes an account from Dew Mail on every device (nothing in the account itself changes).
    func removeAccount(_ id: String) {
        guard let account = otherAccounts.first(where: { $0.id == id }) else { return }
        AccountList.save(otherAccounts.filter { $0.id != id })
        AccountKeychain.delete(id)
        IMAPMailbox.forget(id)
        aliases.removeAll { $0.id == account.email.lowercased() }
        threads.removeAll { MailAccount.key(of: $0.id) == id }
        draftList.removeAll { MailAccount.key(of: $0.id) == id }
        if accountFilter == id { accountFilter = nil }
        accountsChanged()
        saveCache()
    }

    /// The accounts list changed (here or on another device): connect to the new ones and fetch their mail.
    func accountsChanged(force: Bool = false) {
        let list = AccountList.load()
        guard force || list != otherAccounts || gmail.accounts != list else { return }
        let added = list.filter { account in !otherAccounts.contains { $0.id == account.id } }
        otherAccounts = list
        gmail.reload()
        for account in list where !aliases.contains(where: { $0.id == account.email.lowercased() }) {
            aliases.append(Alias(email: account.email, name: account.name, signature: nil))
        }
        if let key = accountFilter, !key.isEmpty, !list.contains(where: { $0.id == key }) { accountFilter = nil }
        guard isSignedIn else { return }
        if refreshLoop == nil { startRefreshing() }
        if !added.isEmpty || force { Task { await refresh(); await loadDrafts(); await refreshAliases() } }
        Task { await watchAccounts(asking: false) }   // new mailboxes watched, removed ones let go
        shareFocusChoices()
    }

    /// Every account's addresses again (a new Google account brings its "Send mail as" names and signatures).
    private func refreshAliases() async {
        guard let found = try? await gmail.aliases(), !found.isEmpty else { return }
        aliases = found
        signatures.importFromGmail(found)
    }

    /// Accounts that couldn't be reached on the last refresh (one being down doesn't stop the others).
    var accountProblems: [String] {
        gmail.problems.map { "\(accountName($0.key)): \($0.value)" }.sorted()
    }

    // MARK: Account

    func signIn() async {
        do {
            try await auth.signIn()
            shareFocusChoices()
            threads = []
            selectedID = nil
            Tracker.requestNotifications()
            startRefreshing()
        } catch {
            if (error as? GoogleAuth.AuthError) != .cancelled { self.error = error.localizedDescription }
        }
    }

    func signOut() {
        try? FileManager.default.removeItem(at: Self.cacheURL)
        spotlight.removeAll()
        refreshLoop?.cancel()
        auth.signOut()
        shareFocusChoices()
        historyID = nil
        selectedID = nil
        if otherAccounts.isEmpty {
            threads = SampleMail.threads()
        } else {
            // The other accounts carry on; only the Google account's mail goes.
            threads.removeAll { MailAccount.key(of: $0.id).isEmpty }
            aliases.removeAll { alias in !otherAccounts.contains { $0.email.lowercased() == alias.id } }
            if accountFilter == "" { accountFilter = nil }
            startRefreshing()
        }
    }

    private func startRefreshing() {
        refreshLoop?.cancel()
        refreshLoop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                // Only asks Gmail what changed, so this stays light; sooner after a dropped connection.
                try? await Task.sleep(for: .seconds(self?.retrySoon == true ? 5 : 60))
            }
        }
        // Opens and clicks come from our own server, so check it more often than Gmail.
        trackLoop?.cancel()
        trackLoop = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                await self?.checkTracking()
            }
        }
    }

    @ObservationIgnored private var trackLoop: Task<Void, Never>?

    /// News from the tracking server, and any scheduled emails that are due (also run by iOS in the background now
    /// and then).
    func checkTracking() async {
        guard isSignedIn else { return }
        await loadDrafts()      // picks up emails scheduled on any device (one light request if nothing's changed)
        await checkScheduled()
        if await tracker.refresh() { applyTracking() }
        await senders.sync()
        binBlocked()
    }

    /// Brings the lists up to date. The first time (or if Gmail's history has expired) it lists the inbox, starred and
    /// the open mailbox; after that it only asks Gmail what changed since last time and fetches just those
    /// conversations, which keeps well inside Gmail's per-minute limits. Never two at once; backs off when Gmail asks.
    func refresh() async {
        guard isSignedIn, !isLoading, Date() >= backoffUntil else { return }
        isLoading = true
        defer { isLoading = false }
        // What you did offline goes first. One an account can't take yet waits; that conversation is left as it is
        // on screen (the server's older state would undo it), and the rest carry on.
        await sendWaitingChanges()
        let pending = Set(waitingChanges.map(\.id))
        // Tracking news (the dew drops) comes from the Dew server, whatever happens with the mail.
        defer { Task { await tracker.refresh(); applyTracking() } }
        do {
            if let historyID, !threads.isEmpty {
                do {
                    let (changed, latest) = try await gmail.changes(since: historyID)
                    // With ones that couldn't be fetched last time.
                    try await fetch(Array(changed.union(refetch).subtracting(pending)))
                    self.historyID = latest
                } catch GmailAPI.GmailError.historyExpired {
                    try await fullLoad()
                }
            } else {
                try await fullLoad()
            }
            if !loadedMailboxes.contains(mailbox) { try await list(mailbox) }
            if sentInInbox, !loadedMailboxes.contains(.sent) { try await list(.sent) }
            lastSynced = .now
            error = nil
            status = nil
            retrySoon = false
            binBlocked()
            announceNewMail()
            tidyNotifications()
            updateBadge()
            // A search on screen stays current (emails read, archived or arriving elsewhere).
            let query = searchText.trimmingCharacters(in: .whitespaces)
            if !query.isEmpty, !isSearching { Task { await search(query) } }
            saveCache()
            if let selected, !selected.isLoaded { await load(selected.id) }
        } catch GmailAPI.GmailError.busy {
            backoffUntil = Date().addingTimeInterval(60)   // Gmail's limits are per minute
            status = "Gmail asked to slow down; retrying in a minute"
        } catch where Self.isConnectionProblem(error) {
            // Usually just coming back from the background before the network has woken: a quiet note and a quick
            // retry, not an alert.
            retrySoon = true
            status = "Couldn't connect; trying again shortly"
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// The last refresh couldn't reach the network, so the refresh loop tries again in a few seconds.
    @ObservationIgnored private var retrySoon = false

    /// No connection, or one that dropped (the usual thing just after the app comes back to the front).
    static func isConnectionProblem(_ error: Error) -> Bool {
        // A mail server's connection (iCloud and other mailboxes): closed, silent, or lost underneath.
        if error is MailSocket.SocketError { return true }
        let ns = error as NSError
        if ns.domain == NSPOSIXErrorDomain { return true }
        if ns.domain == NSURLErrorDomain, let error = error as? URLError {
            return [.notConnectedToInternet, .networkConnectionLost, .cannotConnectToHost, .cannotFindHost,
                    .dnsLookupFailed, .timedOut, .dataNotAllowed, .internationalRoamingOff, .secureConnectionFailed,
                    .cancelled].contains(error.code)
        }
        return false
    }

    /// Back to the front: fresh connections (ones kept from before sleep can be dead), then catch up straight away
    /// rather than waiting for the loop.
    func cameForward() {
        Task { await checkFocus() }
        Task { await watchAccounts(asking: false); await checkWatches() }
        gmail.reload()
        shareFocusChoices()   // an app password changed on another device
        Task {
            await gmail.dropConnections()
            await URLSession.mail.flush(within: 2)
            await refresh()
        }
    }

    /// Gmail's change marker from the last refresh (persisted, so a relaunch only fetches what's new).
    @ObservationIgnored private var historyID: String? {
        get { UserDefaults.standard.string(forKey: "historyID") }
        set { UserDefaults.standard.set(newValue, forKey: "historyID") }
    }
    @ObservationIgnored private var backoffUntil = Date.distantPast
    @ObservationIgnored private var loadedMailboxes: Set<Mailbox> = []
    /// A quiet note under Synced (e.g. backing off), rather than an alert.
    var status: String?

    private func fullLoad() async throws {
        let marker = try await gmail.historyID()   // taken first, so nothing that happens meanwhile is missed
        if let found = try? await gmail.labels() { labels = found }
        // Refreshed in place (what's on screen stays until it's replaced), then anything no longer listed goes.
        loadedMailboxes = []
        var listed = Set<String>()
        nextPage = [:]   // older pages fetched before go (they're not kept below), so each list starts again
        for box in [Mailbox.inbox, .starred] + (sentInInbox ? [.sent] : []) {
            let (ids, next) = try await gmail.threadPage(query(for: box), max: box == .inbox ? 50 : 30, binAndSpam: box == .spam || box == .trash)
            nextPage[query(for: box)] = next
            try await fetch(ids)
            listed.formUnion(ids)
            loadedMailboxes.insert(box)
        }
        threads.removeAll { !listed.contains($0.id) && $0.id != selectedID && !gmail.unreachable($0.id) }
        historyID = marker
        if let found = try? await gmail.aliases(), !found.isEmpty {
            aliases = found
            signatures.importFromGmail(found)
        }
        status = nil
    }

    /// Lists a mailbox (once per session; changes after that come through history).
    private func query(for box: Mailbox) -> String {
        switch box {
        case .inbox: "in:inbox"
        case .starred: "is:starred"
        case .sent: "in:sent"
        case .archive: "-in:inbox -in:sent -in:spam -in:trash"
        case .drafts: ""
        case .spam: "in:spam"
        case .trash: "in:trash"
        }
    }

    private func list(_ box: Mailbox) async throws {
        if box == .drafts { await loadDrafts(); return }
        let (ids, next) = try await gmail.threadPage(query(for: box), max: box == .inbox ? 50 : 30, binAndSpam: box == .spam || box == .trash)
        nextPage[query(for: box)] = next
        try await fetch(ids.filter { id in !threads.contains { $0.id == id } })
        loadedMailboxes.insert(box)
    }

    // MARK: Unsubscribe

    /// Senders you've unsubscribed from (by address), so their emails say so instead of offering it again.
    private(set) var unsubscribed = Set(UserDefaults.standard.stringArray(forKey: "unsubscribed") ?? []) {
        didSet { UserDefaults.standard.set(Array(unsubscribed), forKey: "unsubscribed") }
    }

    enum UnsubscribeOutcome: Equatable {
        case done
        /// The sender wants it finished on their web page.
        case finishOnPage(URL)
        case failed(String)
    }

    /// Asks a mailing list to stop: by itself where the sender allows (one click, or an email from you), otherwise
    /// it hands back the sender's page to finish on.
    func unsubscribe(from message: Message) async -> UnsubscribeOutcome {
        guard let way = message.unsubscribe else { return .failed("This email doesn't say how to unsubscribe.") }
        let sender = message.from.email.lowercased()
        guard isSignedIn else { unsubscribed.insert(sender); return .done }   // sample mode
        if let url = way.oneClick {
            var request = URLRequest(url: url, timeoutInterval: 20)
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.httpBody = Data("List-Unsubscribe=One-Click".utf8)
            if let (_, response) = try? await URLSession.mail.data(for: request),
               let code = (response as? HTTPURLResponse)?.statusCode, (200..<300).contains(code) {
                unsubscribed.insert(sender)
                return .done
            }
        }
        var problem: String?
        if let mail = way.mail {
            do {
                try await emailUnsubscribe(mail, message: message)
                unsubscribed.insert(sender)
                return .done
            } catch { problem = error.localizedDescription }
        }
        if let web = way.web { return .finishOnPage(web) }
        return .failed(problem ?? "The sender's unsubscribe address didn't answer. Try the link at the bottom of their email.")
    }

    /// The email a list asks for (mailto:list-off@…?subject=unsubscribe), from the address its emails come to.
    private func emailUnsubscribe(_ mailto: URL, message: Message) async throws {
        guard let parts = URLComponents(url: mailto, resolvingAgainstBaseURL: false), !parts.path.isEmpty else {
            throw URLError(.badURL)
        }
        let field = { (name: String) in parts.queryItems?.first { $0.name.lowercased() == name }?.value }
        let addressed = Set((message.to + (message.cc ?? [])).map { $0.email.lowercased() })
        let me = (aliases.first { addressed.contains($0.id) } ?? defaultAlias)?.person ?? Person(name: "", email: auth.email ?? "")
        let domain = me.email.split(separator: "@").last.map(String.init) ?? "dewmail"
        let raw = [
            "From: \(me.name.isEmpty ? me.email : "\(Tracker.encodeHeader(me.name)) <\(me.email)>")",
            "To: \(parts.path)",
            "Subject: \(Tracker.encodeHeader(field("subject") ?? "unsubscribe"))",
            "Message-ID: <dew.\(GoogleAuth.randomString(18))@\(domain)>",
            "MIME-Version: 1.0",
            "Content-Type: text/plain; charset=UTF-8",
            "",
            field("body") ?? "unsubscribe",
            "",
        ].joined(separator: "\r\n")
        _ = try await gmail.send(raw: Data(raw.utf8), threadID: nil, from: me.email)
    }

    // MARK: Older emails

    /// Where each list's next page starts in Gmail, by its search ("in:inbox", or what's in the search field).
    private var nextPage: [String: String] = [:]
    private(set) var isLoadingMore = false

    /// The Gmail search behind what's on screen (nil for Drafts, which isn't paged).
    private var shownQuery: String? {
        if searchIDs != nil { return lastQuery }
        return mailbox == .drafts ? nil : query(for: mailbox)
    }

    /// Whether there are older emails to show at the bottom of the list.
    var canLoadMore: Bool { isSignedIn && shownQuery.map { nextPage[$0] != nil } ?? false }

    /// Fetches the next page of the list on screen (scrolling to the bottom does this).
    func loadMore() async {
        guard let query = shownQuery, let page = nextPage[query], !isLoadingMore else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        let box = mailbox
        do {
            let (ids, next) = try await gmail.threadPage(query, max: 50, binAndSpam: searchIDs == nil && (box == .spam || box == .trash),
                                                         from: page)
            guard nextPage[query] == page else { return }   // the list started again meanwhile
            nextPage[query] = next
            if searchIDs != nil, lastQuery == query { searchIDs = (searchIDs ?? []) + ids.filter { !(searchIDs ?? []).contains($0) } }
            try await fetch(ids.filter { id in !threads.contains { $0.id == id } })
            saveCache()
        } catch GmailAPI.GmailError.busy {
            status = "Gmail asked to slow down; scroll down again in a minute"
        } catch where Self.isConnectionProblem(error) {
            status = "Couldn't connect; scroll down to try again"
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// Fetches conversations' headers (five at a time) and merges them in, keeping text already loaded where nothing
    /// new arrived. Ones that no longer exist are dropped.
    /// Conversations a refresh couldn't fetch (an account unreachable for a moment, or Gmail asking to slow down):
    /// fetched with the next one, so nothing that changed is missed.
    @ObservationIgnored private var refetch: Set<String> = []

    /// Fetches conversations (five at a time). One that can't be fetched just now waits for the next refresh rather
    /// than stopping the others; only when none could be (no connection at all) does it throw.
    private func fetch(_ ids: [String]) async throws {
        let me = myAddresses
        var fetched = 0
        var firstFailure: Error?
        for chunk in stride(from: 0, to: ids.count, by: 5).map({ Array(ids[$0..<min($0 + 5, ids.count)]) }) {
            let results = await withTaskGroup(of: (String, Result<MailThread?, Error>).self) { group in
                for id in chunk {
                    group.addTask { @MainActor in
                        do { return (id, .success(try await self.gmail.thread(id, full: false, me: me))) }
                        catch GoogleAuth.AuthError.google(let message) where message.localizedCaseInsensitiveContains("not found") { return (id, .success(nil)) }
                        catch IMAPMailbox.MailboxError.notFound { return (id, .success(nil)) }
                        catch { return (id, .failure(error)) }
                    }
                }
                return await group.reduce(into: []) { $0.append($1) }
            }
            for (id, result) in results {
                let fresh: MailThread?
                switch result {
                case .success(let thread):
                    fresh = thread
                    fetched += 1
                    refetch.remove(id)
                case .failure(let error):
                    refetch.insert(id)
                    firstFailure = firstFailure ?? error
                    let key = MailAccount.key(of: id)
                    TapLog.mail("\(key.isEmpty ? "main" : key): couldn't fetch a conversation: \(TapLog.describe(error))")
                    continue
                }
                guard let fresh else { threads.removeAll { $0.id == id }; spotlight.remove([id]); continue }
                if let index = threads.firstIndex(where: { $0.id == id }) {
                    let known = threads[index]
                    if known.isLoaded, known.messages.count == fresh.messages.count {
                        threads[index].isStarred = fresh.isStarred
                        threads[index].isUnread = fresh.isUnread
                        threads[index].isArchived = fresh.isArchived
                        threads[index].labels = fresh.labels
                    } else {
                        threads[index] = fresh
                    }
                    keepOpenOneRead(id)
                } else {
                    threads.append(fresh)
                }
            }
        }
        if fetched == 0, let firstFailure { throw firstFailure }
    }

    /// Puts each tracked sent message's news on it.
    private func applyTracking() {
        for t in threads.indices {
            for m in threads[t].messages.indices where threads[t].messages[m].isFromMe {
                if let record = tracker.records[threads[t].messages[m].id] {
                    var tracking = record.tracking
                    // Per person: when each replied (opens after that are probably someone reading the quoted copy).
                    if var people = tracking.recipients {
                        let sentAt = threads[t].messages[m].date
                        for i in people.indices {
                            let addresses = Set(people[i].email.lowercased().split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) })
                            people[i].repliedAt = threads[t].messages.first { message in
                                !message.isFromMe && message.date > sentAt && addresses.contains(message.from.email.lowercased())
                            }?.date
                        }
                        tracking.recipients = people
                    }
                    threads[t].messages[m].tracking = tracking
                    tracker.subjects[threads[t].messages[m].id] = threads[t].subject
                }
            }
        }
    }

    // MARK: Attachments

    /// A received file on disk (downloaded once, then kept in the app's cache), ready to preview, open or save.
    func file(for attachment: MailAttachment) async throws -> URL {
        let folder = URL.cachesDirectory.appending(path: "Attachments/\(attachment.messageID)", directoryHint: .isDirectory)
        let safeName = attachment.name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        let url = folder.appending(path: safeName.isEmpty ? "attachment" : safeName)
        if FileManager.default.fileExists(atPath: url.path()) { return url }
        let data = try await gmail.attachment(attachment)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        return url
    }

    /// Downloads attachments to your download folder. Returns where they were saved.
    func download(_ attachments: [MailAttachment]) async throws -> [URL] {
        var files: [URL] = []
        for attachment in attachments { files.append(try await file(for: attachment)) }
        return try downloads.save(files)
    }

    /// The pictures shown inside an email (`cid:` images), as data: URLs to put in its HTML. Only small ones.
    func inlineImages(for message: Message, in html: String) async -> [String: String] {
        var found: [String: String] = [:]
        for file in message.attachments where file.size < 3_000_000 {
            guard let cid = file.contentID, html.range(of: "cid:" + cid, options: .caseInsensitive) != nil,
                  let data = try? await gmail.attachment(file) else { continue }
            found[cid] = "data:\(file.type);base64," + data.base64EncodedString()
        }
        return found
    }

    /// Fetches a conversation's full text.
    private func load(_ id: MailThread.ID) async {
        guard isSignedIn else { return }
        let thread: MailThread
        do { thread = try await gmail.thread(id, full: true, me: myAddresses) } catch {
            status = "Couldn't load that conversation; it'll try again on the next refresh"
            return
        }
        guard let index = threads.firstIndex(where: { $0.id == id }) else { return }
        threads[index] = thread
        keepOpenOneRead(id)
        applyTracking()
    }

    /// Fetches a conversation's full text if it hasn't been yet (a popped-out window).
    func ensureLoaded(_ id: MailThread.ID) {
        guard let thread = threads.first(where: { $0.id == id }) else { return }
        if thread.isUnread {
            update(id) { $0.isUnread = false }
            remote(.modify(id, remove: ["UNREAD"]))
        }
        if !thread.isLoaded { Task { await load(id) } }
    }

    /// The conversation on screen stays read, even if Gmail hasn't caught up with "read" by the time a fetch of it
    /// comes back (otherwise opening it, from a notification especially, could leave it unread).
    private func keepOpenOneRead(_ id: MailThread.ID) {
        guard id == selectedID, let index = threads.firstIndex(where: { $0.id == id }), threads[index].isUnread else { return }
        threads[index].isUnread = false
        remote(.modify(id, remove: ["UNREAD"]))
    }

    // MARK: Actions

    func open(_ thread: MailThread) {
        selectedID = thread.id
        if thread.isUnread {
            update(thread.id) { $0.isUnread = false }
            remote(.modify(thread.id, remove: ["UNREAD"]))
            tidyNotifications()
        }
        if !thread.isLoaded { Task { await load(thread.id) } }
    }

    /// Mac: a conversation opens underneath its row; clicking it again folds it away.
    func toggleOpen(_ thread: MailThread) {
        if selectedID == thread.id { selectedID = nil } else { open(thread) }
    }

    func toggleStar(_ id: MailThread.ID) { toggleStar([id]) }

    /// Moves conversations to Gmail's Bin; from the Bin (or Spam), deletes them for good.
    func delete(_ id: MailThread.ID) { delete([id]) }

    func delete(_ ids: [MailThread.ID]) {
        let forever = ids.filter { id in threads.first { $0.id == id }.map { $0.isInBin || $0.isSpam } ?? false }
        let binned = ids.filter { !forever.contains($0) }
        leave(binned, binned.count == 1 ? "Deleted" : "Deleted \(binned.count)", symbol: "trash") { store, id in
            store.update(id) { $0.labels.insert("TRASH"); $0.labels.remove("INBOX"); $0.isArchived = true }
            store.remote(.trash(id))
        }
        leave(forever, forever.count == 1 ? "Deleted for good" : "Deleted \(forever.count) for good", symbol: "trash.slash") { store, id in
            store.threads.removeAll { $0.id == id }
            store.spotlight.remove([id])
            store.remote(.deleteForever(id))
        }
        tidyNotifications(gone: Set(ids))
    }

    /// Delete, Archive and Move to Inbox: the conversation leaves the list at once (and the one open moves on), and
    /// Gmail is told once the undo time is up; Undo just brings it back.
    private func leave(_ ids: [MailThread.ID], _ title: String, symbol: String, searchResult: Bool = true,
                       then perform: @escaping @MainActor (MailStore, MailThread.ID) -> Void) {
        guard !ids.isEmpty else { return }
        if searchIDs != nil, searchResult { leftResults.formUnion(ids) }
        let open = selectedID.flatMap { ids.contains($0) ? $0 : nil }
        let index = open.flatMap { open in visibleThreads.firstIndex { $0.id == open } }
        hiddenIDs.formUnion(ids)
        picked.subtract(ids)
        queue(title, symbol: symbol) { [weak self] in
            guard let self else { return }
            self.hiddenIDs.subtract(ids)
            for id in ids { perform(self, id) }
        } undo: { [weak self] in
            self?.hiddenIDs.subtract(ids)
        }
        if let open { moveOn(from: open, at: index) }
    }

    /// Shows a mailbox (listing it from Gmail the first time).
    func show(_ box: Mailbox) {
        mailbox = box
        selectedID = nil
        clearPicked()
        if box == .drafts { Task { await loadDrafts() } }
        searchText = ""
        showsSearch = false
        clearFilters()
        Task { await refresh() }
    }

    /// What the archive button (E) does for a conversation: archive it, or bring it back from wherever it's been put.
    enum Filing { case archive, toInbox, restore, notSpam }

    func filing(_ thread: MailThread) -> Filing {
        if thread.isInBin { return .restore }
        if thread.isSpam { return .notSpam }
        return thread.isArchived && !isInInbox(thread) ? .toInbox : .archive
    }

    /// Archives conversations, or brings them back: from Archive to the inbox, out of the Bin, or out of Spam.
    func archive(_ id: MailThread.ID) { archive([id]) }

    func archive(_ ids: [MailThread.ID]) {
        let found = ids.compactMap { id in threads.first { $0.id == id } }
        func ones(_ kind: Filing) -> [MailThread.ID] { found.filter { filing($0) == kind }.map(\.id) }
        func title(_ word: String, _ count: Int) -> String { count == 1 ? word : "\(word) \(count)" }
        let archiving = ones(.archive)
        leave(archiving, title("Archived", archiving.count), symbol: "archivebox") { store, id in
            guard let thread = store.threads.first(where: { $0.id == id }) else { return }
            if thread.labels.contains("SENT") || thread.latest.isFromMe { store.markDone(thread) }
            let alsoRead = store.markReadOnArchive
            store.update(id) { $0.isArchived = true; $0.isStarred = false; $0.labels.remove("INBOX"); if alsoRead { $0.isUnread = false } }
            store.remote(.modify(id, remove: ["INBOX", "STARRED"] + (alsoRead ? ["UNREAD"] : [])))
            store.tidyNotifications()
        }
        let toInbox = ones(.toInbox)
        leave(toInbox, title("Moved to Inbox", toInbox.count), symbol: "tray.and.arrow.up", searchResult: mailbox != .inbox) { store, id in
            store.update(id) { $0.isArchived = false; $0.labels.insert("INBOX") }
            store.remote(.modify(id, add: ["INBOX"]))
        }
        let restoring = ones(.restore)
        leave(restoring, title("Restored", restoring.count), symbol: "arrow.uturn.backward") { store, id in
            store.update(id) { $0.labels.remove("TRASH") }
            store.remote(.untrash(id))
        }
        let notSpam = ones(.notSpam)
        leave(notSpam, title("Moved to Inbox", notSpam.count), symbol: "checkmark.shield") { store, id in
            store.update(id) { $0.labels.remove("SPAM"); $0.labels.insert("INBOX"); $0.isArchived = false }
            store.remote(.modify(id, add: ["INBOX"], remove: ["SPAM"]))
        }
    }

    // MARK: Blocked and muted senders

    /// Who a conversation's newest email from someone else is from (what Block and Mute apply to).
    func lastSender(_ thread: MailThread) -> Person? { thread.messages.last { !$0.isFromMe }?.from }

    /// Its newest email is from someone muted or blocked: no notification, not on the badge.
    func isQuiet(_ thread: MailThread) -> Bool {
        guard !thread.latest.isFromMe else { return false }
        return senders.rule(for: thread.latest.from.email) != nil
    }

    /// Blocks a sender: their conversations in the inbox go to the Bin now (with Undo), and anything new from them
    /// goes straight there.
    func block(_ person: Person) {
        senders.set(.block, for: person.email)
        let theirs = threads.filter { isInInbox($0) && !$0.isInBin && !$0.latest.isFromMe && $0.latest.from.email.lowercased() == person.email.lowercased() }
        if !theirs.isEmpty { delete(theirs.map(\.id)) }
        updateBadge()
    }

    /// Mutes a sender (or unmutes, or unblocks, with nil).
    func setRule(_ rule: SenderRules.Rule?, for person: Person) {
        if rule == .block { block(person); return }
        senders.set(rule, for: person.email)
        updateBadge()
    }

    /// New mail from blocked senders, out of the inbox and into the Bin (quietly: you asked for it).
    func binBlocked() {
        let blocked = threads.filter { isInInbox($0) && !$0.isInBin && !$0.latest.isFromMe && senders.isBlocked($0.latest.from.email) }
        guard !blocked.isEmpty else { return }
        for thread in blocked {
            update(thread.id) { $0.labels.insert("TRASH"); $0.labels.remove("INBOX"); $0.isArchived = true }
            remote(.trash(thread.id))
        }
        tidyNotifications(gone: Set(blocked.map(\.id)))
        updateBadge()
    }

    /// Into Spam (Gmail learns from it).
    func reportSpam(_ ids: [MailThread.ID]) {
        leave(ids, ids.count == 1 ? "Reported as spam" : "Reported \(ids.count) as spam", symbol: "exclamationmark.octagon") { store, id in
            store.update(id) { $0.labels.insert("SPAM"); $0.labels.remove("INBOX"); $0.isArchived = true }
            store.remote(.modify(id, add: ["SPAM"], remove: ["INBOX"]))
        }
    }

    // MARK: Labels

    /// Your Gmail labels, A to Z.
    var labels: [GmailLabel] = MailStore.sampleOnly ? [GmailLabel(id: "Label_1", name: "Clients"), GmailLabel(id: "Label_2", name: "Invoices"),
                                                       GmailLabel(id: "Label_3", name: "Suppliers/Electrical")] : []

    /// The label being looked at (its emails are a search for it).
    var shownLabel: GmailLabel? { labels.first { searchText.trimmingCharacters(in: .whitespaces) == $0.query } }

    /// Shows a label's emails.
    func show(_ label: GmailLabel) {
        if mailbox == .drafts { mailbox = .inbox }
        selectedID = nil
        clearPicked()
        searchText = label.query
        #if os(iOS)
        showsSearch = true
        #endif
    }

    /// Whether every one of these conversations has the label.
    func allHave(_ label: GmailLabel, _ ids: [MailThread.ID]) -> Bool {
        !ids.isEmpty && ids.allSatisfy { id in threads.first { $0.id == id }?.labels.contains(label.id) ?? false }
    }

    /// Adds the label to these conversations, or takes it off if they all have it.
    func toggle(_ label: GmailLabel, on ids: [MailThread.ID]) {
        // A label (or folder) belongs to one account: it only goes on that account's conversations.
        let ids = ids.filter { MailAccount.key(of: $0) == MailAccount.key(of: label.id) }
        let removing = allHave(label, ids)
        for id in ids {
            update(id) { if removing { $0.labels.remove(label.id) } else { $0.labels.insert(label.id) } }
            remote(removing ? .modify(id, remove: [label.id]) : .modify(id, add: [label.id]))
        }
        status = "\(removing ? "Removed" : "Added") \(label.name)"
    }

    // MARK: Picking several

    /// Conversations picked to act on together (⌘-click or Shift-click on the Mac; Select on iPhone).
    var picked: Set<MailThread.ID> = []
    /// Where a Shift-click range starts.
    @ObservationIgnored private var pickAnchor: MailThread.ID?

    func pick(_ id: MailThread.ID, range: Bool = false) {
        let list = visibleThreads.map(\.id)
        if range, let anchor = pickAnchor ?? selectedID, let from = list.firstIndex(of: anchor), let to = list.firstIndex(of: id) {
            picked.formUnion(list[min(from, to)...max(from, to)])
        } else if picked.contains(id) {
            picked.remove(id)
        } else {
            picked.insert(id)
        }
        pickAnchor = id
    }

    func pickAll() { picked = Set(visibleThreads.map(\.id)) }

    func clearPicked() {
        picked = []
        pickAnchor = nil
    }

    /// What the keys and menu act on: the picked ones, else the one under the pointer or open.
    var actionIDs: [MailThread.ID] { picked.isEmpty ? actionTargetID.map { [$0] } ?? [] : visibleThreads.map(\.id).filter(picked.contains) }

    /// Read if any are unread, else unread.
    func toggleRead(_ ids: [MailThread.ID]) {
        let anyUnread = ids.contains { id in threads.first { $0.id == id }?.isUnread ?? false }
        for id in ids {
            update(id) { $0.isUnread = !anyUnread }
            remote(anyUnread ? .modify(id, remove: ["UNREAD"]) : .modify(id, add: ["UNREAD"]))
        }
        if anyUnread { tidyNotifications() }
    }

    /// Starred if any aren't, else unstarred.
    func toggleStar(_ ids: [MailThread.ID]) {
        let anyUnstarred = ids.contains { id in !(threads.first { $0.id == id }?.isStarred ?? true) }
        for id in ids {
            update(id) { $0.isStarred = anyUnstarred }
            remote(anyUnstarred ? .modify(id, add: ["STARRED"]) : .modify(id, remove: ["STARRED"]))
        }
    }

    /// iPhone and the folded Duo: after Archive, Delete or Move to Inbox, back to the list (where the Undo bar shows)
    /// rather than on to the next email. Beside the list (Mac, iPad, open Duo) it can open the next one instead.
    var advancesAfterAction = true
    /// Settings (beside the list): after Archive or Delete, open the next email (like Newton) rather than closing
    /// the pane and going back to the inbox.
    var opensNextAfterAction = UserDefaults.standard.bool(forKey: "opensNextAfterAction") {
        didSet { UserDefaults.standard.set(opensNextAfterAction, forKey: "opensNextAfterAction") }
    }
    /// Counts conversations left that way, for the iPhone to go back to the list.
    private(set) var leftConversation = 0

    /// The open conversation has left the list.
    private func moveOn(from id: MailThread.ID, at index: Int?) {
        guard selectedID == id else { return }
        let remaining = visibleThreads.filter { $0.id != id }
        selectedID = nil
        guard advancesAfterAction, opensNextAfterAction else { leftConversation += 1; return }   // back to the inbox
        if let index, !remaining.isEmpty { open(remaining[min(index, remaining.count - 1)]) }
    }

    /// From the Bin or Spam, Delete is for good.
    func deleteLabel(_ thread: MailThread) -> String { thread.isInBin || thread.isSpam ? "Delete Forever" : "Delete" }

    /// The label and symbol for the archive button.
    func archiveLabel(_ thread: MailThread) -> (title: String, symbol: String) {
        switch filing(thread) {
        case .archive: ("Archive", "archivebox")
        case .toInbox: ("Move to Inbox", "tray.and.arrow.up")
        case .restore: ("Restore", "arrow.uturn.backward")
        case .notSpam: ("Not Spam", "checkmark.shield")
        }
    }

    func markUnread(_ id: MailThread.ID) {
        update(id) { $0.isUnread = true }
        remote(.modify(id, add: ["UNREAD"]))
    }

    func toggleRead(_ id: MailThread.ID) { toggleRead([id]) }

    // MARK: Swipes

    /// Settings: archiving also marks the conversation as read.
    var markReadOnArchive = UserDefaults.standard.object(forKey: "markReadOnArchive") == nil || UserDefaults.standard.bool(forKey: "markReadOnArchive") {
        didSet { UserDefaults.standard.set(markReadOnArchive, forKey: "markReadOnArchive") }
    }
    /// Settings: what swiping left and right on an email does.
    var swipeLeft = SwipeAction(rawValue: UserDefaults.standard.string(forKey: "swipeLeft") ?? "") ?? .archive {
        didSet { UserDefaults.standard.set(swipeLeft.rawValue, forKey: "swipeLeft") }
    }
    var swipeRight = SwipeAction(rawValue: UserDefaults.standard.string(forKey: "swipeRight") ?? "") ?? .read {
        didSet { UserDefaults.standard.set(swipeRight.rawValue, forKey: "swipeRight") }
    }

    /// The row being swiped and how far (positive is to the right).
    private(set) var swipingID: MailThread.ID?
    private(set) var swipeOffset: CGFloat = 0
    /// How far a row has to be pulled before letting go does the action (further on iPhone, so it isn't hair-trigger).
    static let swipeThreshold: CGFloat = {
        #if os(iOS)
        130
        #else
        90
        #endif
    }()

    func swipe(_ id: MailThread.ID, by offset: CGFloat) {
        let action = offset > 0 ? swipeRight : swipeLeft
        swipingID = id
        // Past the point of doing it, it gets harder to pull; with nothing set, it barely moves.
        let limit: CGFloat = action == .none ? 24 : 220
        swipeOffset = max(-limit, min(limit, offset))
    }

    /// Lets go: does the action if it was pulled far enough, and puts the row back.
    func endSwipe() {
        guard let id = swipingID else { return }
        let offset = swipeOffset
        withAnimation(.snappy(duration: 0.22)) { swipeOffset = 0; swipingID = nil }
        guard abs(offset) >= Self.swipeThreshold else { return }
        perform(offset > 0 ? swipeRight : swipeLeft, on: id)
    }

    func perform(_ action: SwipeAction, on id: MailThread.ID) {
        withAnimation(.snappy(duration: 0.22)) {
            switch action {
            case .archive: archive(id)
            case .delete: delete(id)
            case .star: toggleStar(id)
            case .read: toggleRead(id)
            case .none: break
            }
        }
    }

    func move(_ step: Int) {
        let list = visibleThreads
        guard !list.isEmpty else { return }
        let index = list.firstIndex { $0.id == selectedID }.map { $0 + step } ?? 0
        open(list[min(max(index, 0), list.count - 1)])
    }

    /// People to suggest for what you've typed in an address field (catching up on the conversations loaded since).
    func suggestPeople(_ typed: String, excluding: Set<String>) -> [Person] {
        people.learn(from: threads, me: myAddresses)
        people.useContacts()
        return people.suggestions(for: typed, excluding: excluding)
    }

    /// Every address that's you (lower case).
    var myAddresses: Set<String> {
        Set((aliases.map(\.email) + otherAccounts.map(\.email) + [auth.email ?? "", isSignedIn ? "" : SampleMail.me.email])
            .filter { !$0.isEmpty }.map { $0.lowercased() })
    }

    var defaultAlias: Alias? { aliases.first(where: \.isDefault) ?? aliases.first }

    /// Starts an email. A reply goes to whoever you're talking to, from the address they wrote to, with that
    /// address's signature; on the Mac it opens at the bottom of the conversation, and new emails in their own window.
    /// `all`: Reply All, to everyone on the email (in To and Cc as they were), less you.
    func compose(replyingTo thread: MailThread? = nil, all: Bool = false, message: Message? = nil) {
        // A reply already started in this conversation: carry on with it rather than starting a second.
        if let thread, !all, message == nil, let existing = drafts(in: thread.id).first {
            if draft?.replyTo?.id == thread.id { return }   // it's already open
            Task { await openDraft(existing) }
            return
        }
        self.draft = newDraft(replyingTo: thread, all: all, message: message)
        #if os(macOS)
        isComposing = thread == nil
        #else
        isComposing = true
        #endif
    }

    /// A new email, or a reply to a conversation: to whoever you're talking to (or everyone), from the address they
    /// wrote to, with that address's signature.
    private func newDraft(replyingTo thread: MailThread?, all: Bool, message: Message? = nil) -> Draft {
        var draft = Draft(track: UserDefaults.standard.bool(forKey: "trackByDefault"))
        // A new email from the account you're in (and the Focus allows); a reply from the conversation's own.
        draft.from = (thread == nil ? newEmailAlias : defaultAlias)?.id
        if let thread {
            draft.replyTo = thread
            if let message, message.id != thread.latest.id {
                // An email further up: back to whoever sent it (or, one of yours, to whoever it went to).
                draft.replyMessageID = message.id
                draft.to = (message.isFromMe ? message.to : [message.from]).map(\.email).joined(separator: ", ")
            } else {
                let other = thread.messages.last(where: { !$0.isFromMe })
                draft.to = (other.map { [$0.from] } ?? thread.latest.to).map(\.email).joined(separator: ", ")
            }
            if all {
                let (to, cc) = replyAllPeople(thread, message: message)
                draft.to = to.map(\.email).joined(separator: ", ")
                draft.cc = cc.map(\.email).joined(separator: ", ")
            }
            draft.subject = thread.subject.lowercased().hasPrefix("re:") ? thread.subject : "Re: " + thread.subject
            let addressed = Set(thread.messages.filter { !$0.isFromMe }.flatMap(\.to).map { $0.email.lowercased() })
            if let alias = aliases.first(where: { addressed.contains($0.id) }) {
                draft.from = alias.id
            } else if let account = otherAccounts.first(where: { $0.id == MailAccount.key(of: thread.id) }) {
                draft.from = account.email.lowercased()   // a conversation in another account: answered from it
            }
        }
        // Your default signature from your main address; an alias's own (imported) signature from that alias.
        draft.signatureID = defaultSignature(from: draft.from)
        return draft
    }

    /// Everyone on the email you're answering, less you: its sender and To in To, its Cc in Cc (each person once).
    func replyAllPeople(_ thread: MailThread, message: Message? = nil) -> (to: [Person], cc: [Person]) {
        let me = myAddresses.union(thread.messages.filter(\.isFromMe).map { $0.from.email.lowercased() })
        var seen = Set<String>()
        func keep(_ people: [Person]) -> [Person] {
            people.filter { person in
                let key = person.email.lowercased()
                return !key.isEmpty && !me.contains(key) && seen.insert(key).inserted
            }
        }
        let answering = message ?? thread.messages.last(where: { !$0.isFromMe }) ?? thread.latest
        let to = keep((answering.isFromMe ? [] : [answering.from]) + answering.to)
        return (to, keep(answering.cc ?? []))
    }

    /// Whether Reply All would reach more than one person.
    func canReplyAll(_ thread: MailThread, message: Message? = nil) -> Bool {
        let (to, cc) = replyAllPeople(thread, message: message)
        return to.count + cc.count > 1
    }

    /// Forwards a conversation's newest email: its full text (fetched if needed) and its attachments come along; you
    /// choose who it goes to.
    func forward(_ thread: MailThread) {
        Task {
            if !thread.isLoaded { await load(thread.id) }
            guard let current = threads.first(where: { $0.id == thread.id }) ?? Optional(thread) else { return }
            var draft = Draft(track: UserDefaults.standard.bool(forKey: "trackByDefault"))
            draft.forwardOf = current
            draft.from = newEmailAlias?.id
            let addressed = Set(current.messages.filter { !$0.isFromMe }.flatMap(\.to).map { $0.email.lowercased() })
            if let alias = aliases.first(where: { addressed.contains($0.id) }) { draft.from = alias.id }
            draft.subject = current.subject.lowercased().hasPrefix("fwd:") ? current.subject : "Fwd: " + current.subject
            draft.signatureID = defaultSignature(from: draft.from)
            for file in current.latest.attachments where file.contentID == nil {
                var data = file.data
                if data == nil, isSignedIn { data = try? await gmail.attachment(file) }
                if let data { draft.attachments.append(Attachment(name: file.name, type: file.type, data: data)) }
            }
            self.draft = draft
            isComposing = true   // its own window (or sheet): there's a recipient to choose
        }
    }

    /// Mac: moves the reply out of the conversation into its own window.
    func popOutDraft() { isComposing = true }

    /// Closes the draft and, once the undo time is up, deletes it from Gmail. Undo brings it back.
    func discardDraft() {
        guard let discarded = draft else { return finishCompose() }
        let id = discarded.gmailDraftID
        saveTask?.cancel()
        finishCompose()
        queue("Draft discarded", symbol: "trash") { [weak self] in
            await self?.saveTask?.value   // a save already under way finishes first, so it can be deleted too
            guard let self, let id = id ?? self.lastSavedDraftID else { return }
            self.lastSavedDraftID = nil
            try? await self.gmail.deleteDraft(id)
            self.draftList.removeAll { $0.id == id }
        } undo: { [weak self] in
            self?.restore(discarded)
        }
    }

    /// Closes the window but keeps the draft (saved to Gmail's Drafts now).
    func closeDraft() {
        guard let draft else { return finishCompose() }
        saveTask?.cancel()
        finishCompose()
        guard !draft.isEmpty, isSignedIn else { return }
        Task { await saveDraftNow(draft); await loadDrafts() }   // shows up in Drafts and its conversation
    }

    // MARK: Drafts (Gmail's, so they sync everywhere)

    /// Drafts in Gmail (not the ones waiting to be sent at a set time).
    private(set) var draftList: [DraftSummary] = []
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    /// The draft most recently saved for the open window (in case its window closed before the ID came back).
    @ObservationIgnored private var lastSavedDraftID: String?

    /// Saves the open draft to Gmail a couple of seconds after you stop typing.
    private func scheduleDraftSave() {
        guard isSignedIn, let draft, !draft.isEmpty else { return }
        let previous = saveTask
        previous?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled else { return }
            // One save at a time: a save still waiting on Gmail finishes first, so this one updates the draft it made
            // rather than making a second.
            await previous?.value
            guard let self, let current = self.draft else { return }
            await self.saveDraftNow(current)
        }
    }

    /// Writes a draft to Gmail (creating it the first time). The email is complete (signature, quote, attachments) so
    /// it looks right in Gmail too; a header keeps Dew Mail's settings for it.
    @discardableResult
    private func saveDraftNow(_ draft: Draft) async -> String? {
        do {
            let raw = try await prepare(draft, forDraft: true).raw
            let id = draft.gmailDraftID ?? self.draft?.gmailDraftID ?? lastSavedDraftID
            if let id {
                let saved = try await gmail.updateDraft(id, raw: raw, threadID: draft.replyTo?.id, from: draft.from)
                if saved != id {   // moved to another account (its From changed)
                    lastSavedDraftID = saved
                    if self.draft != nil {
                        suppressAutosave = true
                        self.draft?.gmailDraftID = saved
                        suppressAutosave = false
                    }
                    return saved
                }
            } else {
                let new = try await gmail.createDraft(raw: raw, threadID: draft.replyTo?.id, from: draft.from)
                lastSavedDraftID = new
                if self.draft != nil {
                    suppressAutosave = true
                    self.draft?.gmailDraftID = new
                    suppressAutosave = false
                }
                return new
            }
            return id
        } catch {
            // Named after the account it's saved in (iCloud's Drafts isn't Gmail).
            let key = draft.from.map(accountKey(ofAlias:)) ?? ""
            let place = key.isEmpty ? "Gmail" : otherAccounts.first { $0.id == key }.map { $0.kind == .google ? "Gmail" : $0.kind == .other ? "your mail server" : $0.kind.title } ?? "your account"
            status = "Couldn't save the draft to \(place): \(error.localizedDescription)"
            return nil
        }
    }

    /// Reads Gmail's drafts: the scheduled ones (their header says when) and the rest.
    func loadDrafts() async {
        guard isSignedIn else { return }
        do {
            let infos = try await gmail.drafts(known: draftCache)
            draftCache = Dictionary(infos.map { ($0.messageID, $0) }, uniquingKeysWith: { a, _ in a })
            scheduled = infos.compactMap { info -> ScheduledEmail? in
                guard let at = info.settings["sendAt"].flatMap(Double.init) else { return nil }
                return ScheduledEmail(id: info.summary.id, sendAt: Date(timeIntervalSince1970: at), to: info.summary.to,
                                      subject: info.summary.subject, threadID: info.summary.threadID,
                                      trackID: info.settings["trackID"], notify: info.settings["notify"] != "0")
            }.sorted { $0.sendAt < $1.sendAt }
            draftList = infos.filter { $0.settings["sendAt"] == nil }.map(\.summary)
        } catch {
            status = "Couldn't load drafts: \(error.localizedDescription)"
        }
    }
    @ObservationIgnored private var draftCache: [String: DraftInfo] = [:]

    /// Opens a draft to carry on writing: what you wrote with its formatting, attachments and settings.
    func openDraft(_ summary: DraftSummary) async {
        do {
            let fetched = try await gmail.draft(summary.id)
            var draft = Draft()
            draft.gmailDraftID = fetched.id
            draft.to = fetched.to
            draft.cc = fetched.cc
            draft.bcc = fetched.bcc
            draft.subject = fetched.subject
            var pictures: [String: (data: Data, type: String)] = [:]
            for file in fetched.pictures {
                if let id = file.contentID, let data = try? await gmail.attachment(file) { pictures[id] = (data, file.type) }
            }
            draft.body = fetched.bodyHTML.map { RichText.attributed(fromHTML: $0, pictures: pictures) }
                ?? NSAttributedString(string: fetched.text, attributes: RichText.baseAttributes)
            let settings = fetched.settings
            draft.track = settings["track"] == "1"
            draft.notify = settings["notify"] != "0"
            draft.signatureID = settings["signature"].flatMap(UUID.init(uuidString:))
            let fromEmail = (settings["from"] ?? GmailAPI.person(fetched.from).email).lowercased()
            draft.from = aliases.first { $0.id == fromEmail }?.id ?? defaultAlias?.id
            // A reply (Dew Mail says so, or it's a draft in a conversation that has emails of its own).
            if let threadID = fetched.threadID {
                if !threads.contains(where: { $0.id == threadID }) { try? await fetch([threadID]) }
                if let thread = threads.first(where: { $0.id == threadID }),
                   settings["reply"] == threadID || thread.messages.contains(where: { !$0.isFromMe || $0.date < summary.date.addingTimeInterval(-1) }) {
                    draft.replyTo = thread
                }
            }
            for file in fetched.attachments {
                if let data = try? await gmail.attachment(file) {
                    draft.attachments.append(Attachment(name: file.name, type: file.type, data: data))
                }
            }
            suppressAutosave = true
            restore(draft)
            suppressAutosave = false
        } catch {
            self.error = "Couldn't open the draft: \(error.localizedDescription)"
        }
    }

    /// Drafts waiting in a conversation (shown at its top, with a pencil to carry on writing).
    func drafts(in threadID: MailThread.ID) -> [DraftSummary] {
        draftList.filter { $0.threadID == threadID }
    }

    /// Replies scheduled in a conversation (shown at its top, in blue, with when they go).
    func scheduled(in threadID: MailThread.ID) -> [ScheduledEmail] {
        scheduled.filter { $0.threadID == threadID }
    }

    func deleteGmailDraft(_ id: DraftSummary.ID) {
        draftList.removeAll { $0.id == id }
        remote(.deleteDraft(id))
    }

    /// After sending or scheduling: the draft's work is done (scheduling reuses it).
    private func finishedWithDraft(_ draft: Draft, keep: String? = nil) async {
        await saveTask?.value
        let id = draft.gmailDraftID ?? lastSavedDraftID
        lastSavedDraftID = nil
        // Left-over copies of this reply in the conversation go too (it's been sent or scheduled).
        let others = draft.replyTo.map { drafts(in: $0.id).map(\.id) } ?? []
        for old in Set(others + [id].compactMap { $0 }) where old != keep {
            try? await gmail.deleteDraft(old)
            draftList.removeAll { $0.id == old }
        }
    }

    /// Settings → Import from Gmail: refreshes your addresses and the imported copies of their signatures.
    func importGmailSignature() async {
        guard isSignedIn else { return }
        do {
            aliases = try await gmail.aliases()
            signatures.importFromGmail(aliases, force: true)
        } catch { self.error = error.localizedDescription }
    }

    /// Sends the draft, with tracking if Track was on. Returns an error to show, or nil when it went.
    /// Sends the draft. With undo on (Settings), the window closes and "Sending… Undo" shows for a few seconds before
    /// Gmail is told; Undo brings the draft back. Returns an error to show in the window, or nil.
    func send(_ draft: Draft) async -> String? {
        people.wroteTo(Self.people(draft.to) + Self.people(draft.cc) + Self.people(draft.bcc), me: myAddresses)
        guard isSignedIn else {
            // Sample mode: just add it.
            let to = draft.to.split(separator: ",").map { GmailAPI.person(String($0)) }.filter { !$0.email.isEmpty }
            let message = Message(id: UUID().uuidString, from: SampleMail.me, to: to, date: .now, body: RichText.plain(draft.body),
                                  isFromMe: true, tracking: draft.track ? Tracking(notify: draft.notify) : nil)
            if let reply = draft.replyTo { update(reply.id) { $0.messages.append(message) } } else {
                threads.append(MailThread(id: UUID().uuidString, subject: draft.subject.isEmpty ? "(No subject)" : draft.subject, messages: [message]))
            }
            finishCompose()
            return nil
        }
        if draft.track, tracker.key.isEmpty { return Tracker.TrackError.noKey.localizedDescription }
        saveTask?.cancel()   // it's going now; no more saving
        var draft = draft
        draft.gmailDraftID = draft.gmailDraftID ?? self.draft?.gmailDraftID ?? lastSavedDraftID
        guard undoSeconds > 0 else {
            let problem = await deliver(draft)
            if problem == nil { finishCompose() }
            return problem
        }
        finishCompose()
        queue("Sending", symbol: "paperplane") { [weak self] in
            guard let self, let problem = await self.deliver(draft) else { return }
            self.restore(draft)   // nothing's lost: the draft comes back with the reason
            self.error = problem
        } undo: { [weak self] in
            self?.restore(draft)
        }
        return nil
    }

    /// Builds the email (tracking registered, signature, quote, attachments) ready for Gmail.
    private func prepare(_ draft: Draft, forDraft: Bool = false, sendAt: Date? = nil, fixedTrackID: String? = nil,
                         messageID: String? = nil, includeBcc: Bool = true) async throws -> (raw: Data, trackID: String?) {
        let to = Self.people(draft.to), cc = Self.people(draft.cc), bcc = includeBcc ? Self.people(draft.bcc) : []
        let signature = signatures.all.first { $0.id == draft.signatureID }?.html
        let from = aliases.first { $0.id == draft.from }?.person ?? Person(name: "", email: auth.email ?? "")
        var trackID = fixedTrackID   // per-person copies come with theirs already registered
        let links = RichText.links(in: draft.body)
        if draft.track, !forDraft, trackID == nil {   // drafts get their tracking when they're sent
            guard !tracker.key.isEmpty else { throw Tracker.TrackError.noKey }
            trackID = GoogleAuth.randomString(16)
            try await tracker.register(trackID!, links: links,
                                       alert: draft.notify ? Tracker.alertText(subject: draft.subject, to: Self.names(draft.to)) : nil)
        }
        let quote = draft.answering.map { answered in
            Tracker.Quote(date: answered.date, from: answered.from, html: answered.html, text: answered.body)
        } ?? draft.forwardOf.map { thread in
            Tracker.Quote(date: thread.latest.date, from: thread.latest.from, html: thread.latest.html, text: thread.latest.body,
                          forwarded: true, subject: thread.subject, to: thread.latest.to + (thread.latest.cc ?? []))
        }
        let raw = tracker.compose(from: from, to: to, cc: cc, bcc: bcc, subject: draft.subject, body: RichText.plain(draft.body), signature: signature,
                                  quote: quote, inReplyTo: draft.answering?.messageID, trackID: trackID, links: links,
                                  attachments: draft.attachments, richBody: draft.body,
                                  extraHeaders: forDraft || sendAt != nil ? [draftSettingsHeader(draft, sendAt: sendAt, trackID: trackID)] : [],
                                  messageID: messageID)
        guard raw.count < 34_000_000 else { throw DraftError.tooBig }
        return (raw, trackID)
    }

    /// Addresses typed in a To, Cc or Bcc field.
    static func people(_ text: String) -> [Person] {
        text.split(separator: ",").map { GmailAPI.person(String($0)) }.filter { !$0.email.isEmpty }
    }

    /// "Sarah Mitchell, Tom" from "Sarah Mitchell <sarah@…>, tom@…" (for notifications).
    static func names(_ to: String) -> String {
        to.split(separator: ",").map { GmailAPI.person(String($0)) }.filter { !$0.email.isEmpty }
            .map { $0.name.isEmpty ? $0.email : $0.name }.joined(separator: ", ")
    }

    /// Dew Mail's settings for a draft, kept with it in Gmail (so any device reopens it the same way).
    private func draftSettingsHeader(_ draft: Draft, sendAt: Date? = nil, trackID: String? = nil) -> String {
        var parts = ["track=\(draft.track ? 1 : 0)", "notify=\(draft.notify ? 1 : 0)"]
        if let sendAt { parts.append("sendAt=\(Int(sendAt.timeIntervalSince1970))") }   // a scheduled email: when it goes
        if let trackID { parts.append("trackID=\(trackID)") }
        if let signature = draft.signatureID { parts.append("signature=\(signature.uuidString)") }
        if let from = draft.from { parts.append("from=\(from)") }
        if let reply = draft.replyTo?.id { parts.append("reply=\(reply)") }
        return "X-DewMail-Draft: " + parts.joined(separator: "; ")
    }

    /// Sends it to Gmail now. Returns an error, or nil when it went.
    private func deliver(_ draft: Draft) async -> String? {
        do {
            if tracksEachPerson(draft) { return try await deliverPerPerson(draft) }
            let email = try await prepare(draft)
            let sent = try await gmail.send(raw: email.raw, threadID: draft.replyTo?.id, from: draft.from)
            if let trackID = email.trackID {
                tracker.remember(messageID: sent.message, thread: sent.thread, trackID: trackID, notify: draft.notify, subject: draft.subject,
                                 to: Self.names(draft.to))
            }
            await finishedWithDraft(draft)
            await arrived(sent.thread)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    // MARK: Tracking each person

    /// A tracked email to more than one person goes as one copy each (same To, Cc and Message-ID; each with its own
    /// tracking image) so each person's opens show separately. Needs Gmail's full access (SMTP); without it, one image.
    func tracksEachPerson(_ draft: Draft) -> Bool {
        draft.track && isSignedIn && (auth.hasFullMailAccess || gmail.sendsWithPassword(draft.from))
            && Self.people(draft.to).count + Self.people(draft.cc).count > 1
    }

    /// Whether a tracked group email could be tracked per person if you signed in again (for a hint in compose).
    func couldTrackEachPerson(_ draft: Draft) -> Bool {
        draft.track && isSignedIn && !auth.hasFullMailAccess && !gmail.sendsWithPassword(draft.from)
            && Self.people(draft.to).count + Self.people(draft.cc).count > 1
    }

    private func deliverPerPerson(_ draft: Draft) async throws -> String? {
        guard !tracker.key.isEmpty else { throw Tracker.TrackError.noKey }
        let from = aliases.first { $0.id == draft.from }?.person ?? Person(name: "", email: auth.email ?? "")
        let domain = from.email.split(separator: "@").last.map(String.init) ?? "dewmail"
        let messageID = "<dew.\(GoogleAuth.randomString(24))@\(domain)>"
        let links = RichText.links(in: draft.body)
        var copies: [(raw: Data, recipients: [String])] = []
        var people: [RecipientTracking] = []
        // Everyone in To and Cc gets their own copy; Bcc'd people share one (they can't be told apart anyway).
        var groups = (Self.people(draft.to) + Self.people(draft.cc)).map { (name: $0.name, emails: [$0.email]) }
        let bcc = Self.people(draft.bcc)
        if !bcc.isEmpty { groups.append((name: bcc.count == 1 ? bcc[0].displayName : "Bcc (\(bcc.count))", emails: bcc.map(\.email))) }
        for group in groups {
            let trackID = GoogleAuth.randomString(16)
            let person = group.name.isEmpty ? group.emails.joined(separator: ", ") : group.name
            try await tracker.register(trackID, links: links,
                                       alert: draft.notify ? Tracker.alertText(subject: draft.subject, to: "", person: person) : nil)
            let raw = try await prepare(draft, fixedTrackID: trackID, messageID: messageID, includeBcc: false).raw
            copies.append((raw, group.emails))
            people.append(RecipientTracking(trackID: trackID, name: group.name, email: group.emails.joined(separator: ", ")))
        }
        if gmail.sendsWithPassword(from.email) {
            try await gmail.send(copies: copies, from: from.email)
        } else {
            try await GmailSMTP.send(copies, from: from.email, account: auth.email ?? from.email, token: try await auth.token())
        }
        // Gmail files one copy in Sent (they share a Message-ID): find it to show the tracking on.
        var sent: (id: String, thread: String)?
        for attempt in 0..<8 {
            if attempt > 0 { try? await Task.sleep(for: .seconds(1)) }
            if let found = try? await gmail.messages("rfc822msgid:\(messageID.trimmingCharacters(in: CharacterSet(charactersIn: "<>")))",
                                                     from: from.email).first {
                sent = found
                break
            }
        }
        if let sent {
            tracker.remember(messageID: sent.id, thread: sent.thread, trackID: people[0].trackID, notify: draft.notify, subject: draft.subject,
                             to: Self.names(draft.to), recipients: people)
            await finishedWithDraft(draft)
            await arrived(sent.thread)
        } else {
            await finishedWithDraft(draft)
            status = "Sent; its tracking will show once Gmail lists it"
        }
        return nil
    }

    /// A sent email's conversation: fetched on its own (not a whole refresh), with its text if it's on screen.
    private func arrived(_ threadID: String) async {
        try? await fetch([threadID])
        applyTracking()
        if selectedID == threadID { await load(threadID) }
    }

    /// Puts a draft back where you were writing it (a reply at the bottom of its conversation on the Mac).
    private func restore(_ draft: Draft) {
        self.draft = draft
        #if os(macOS)
        if let reply = draft.replyTo, let thread = threads.first(where: { $0.id == reply.id }) {
            open(thread)
            isComposing = false
            return
        }
        #endif
        isComposing = true
    }

    // MARK: New mail notifications

    /// Settings (Mac): the little key caps on buttons (R on Reply, C on Compose…).
    var showKeyHints = UserDefaults.standard.object(forKey: "showKeyHints") == nil || UserDefaults.standard.bool(forKey: "showKeyHints") {
        didSet { UserDefaults.standard.set(showKeyHints, forKey: "showKeyHints") }
    }

    /// Settings: a "Draft" marker on inbox emails that have a draft reply waiting.
    var showDraftsInList = UserDefaults.standard.object(forKey: "showDraftsInList") == nil || UserDefaults.standard.bool(forKey: "showDraftsInList") {
        didSet { UserDefaults.standard.set(showDraftsInList, forKey: "showDraftsInList") }
    }

    /// Settings (iPhone): the mailboxes left out of the bottom bar (Inbox is always there).
    /// Spam and Bin start out of the bar (turn them on here); they're always in the Mac's tabs.
    var hiddenMailboxes: Set<Mailbox> = {
        let defaults = UserDefaults.standard
        var hidden = defaults.stringArray(forKey: "hiddenMailboxes") ?? []
        if !defaults.bool(forKey: "binAndSpamAdded") {
            hidden += ["spam", "trash"]
            defaults.set(hidden, forKey: "hiddenMailboxes")
            defaults.set(true, forKey: "binAndSpamAdded")
        }
        return Set(hidden.compactMap(Mailbox.init(rawValue:)))
    }() {
        didSet {
            UserDefaults.standard.set(hiddenMailboxes.map(\.rawValue), forKey: "hiddenMailboxes")
            if hiddenMailboxes.contains(mailbox) { show(.inbox) }
        }
    }
    var barMailboxes: [Mailbox] { Mailbox.allCases.filter { $0 == .inbox || !hiddenMailboxes.contains($0) } }

    /// Settings: what the number on the app icon counts (iPhone Home Screen, Mac Dock).
    enum BadgeCount: String, CaseIterable, Identifiable {
        case allUnread, newOnly
        var id: String { rawValue }
        var title: String { self == .allUnread ? "All unread in the inbox" : "New emails only" }
    }
    var badgeCount = BadgeCount(rawValue: UserDefaults.standard.string(forKey: "badgeCount") ?? "") ?? .allUnread {
        didSet { UserDefaults.standard.set(badgeCount.rawValue, forKey: "badgeCount"); updateBadge() }
    }
    /// When you last had Dew Mail open: "new" means unread emails that arrived after this.
    @ObservationIgnored private var lastLooked: Date = {
        let saved = UserDefaults.standard.double(forKey: "lastLooked")
        return saved > 0 ? Date(timeIntervalSince1970: saved) : .now
    }()

    /// You're looking at the app: everything here so far is no longer new.
    func lookedAtInbox() {
        lastLooked = .now
        UserDefaults.standard.set(lastLooked.timeIntervalSince1970, forKey: "lastLooked")
        updateBadge()
    }

    /// Puts the count on the app icon (all unread, or just the ones that arrived since you last looked).
    func updateBadge() {
        guard isSignedIn else { return }
        // Muted (and blocked) senders don't count.
        let count = switch badgeCount {
        case .allUnread: Set((threads(in: .inbox, everyAccount: true) + starred(everyAccount: true))
                .filter { $0.isUnread && !isQuiet($0) }.map(\.id)).count
        case .newOnly: Set((threads(in: .inbox, everyAccount: true) + starred(everyAccount: true))
                .filter { $0.isUnread && $0.date > lastLooked && !isQuiet($0) }.map(\.id)).count
        }
        #if os(macOS)
        NSApp.dockTile.badgeLabel = count > 0 ? "\(count)" : nil
        #else
        UNUserNotificationCenter.current().setBadgeCount(count)
        #endif
    }

    /// Settings: a notification for each new email (sender, subject, a line of it).
    var notifyNewMail = UserDefaults.standard.object(forKey: "notifyNewMail") == nil || UserDefaults.standard.bool(forKey: "notifyNewMail") {
        didSet { UserDefaults.standard.set(notifyNewMail, forKey: "notifyNewMail") }
    }

    /// iPhone: new-mail alerts come from the tracking server the moment mail arrives (this device's own checks only
    /// run when iOS lets them, often not until you unlock). Kept per device.
    var instantMail = UserDefaults.standard.bool(forKey: "instantMail") {
        didSet { UserDefaults.standard.set(instantMail, forKey: "instantMail") }
    }

    /// The accounts the server watches for this iPhone: "main" for the Google sign-in one, and the others' keys.
    /// (Before there were other accounts, alerts being on meant the Google one was watched.)
    private(set) var watchedAccounts = Set(UserDefaults.standard.stringArray(forKey: "watchedAccounts")
                                           ?? (UserDefaults.standard.bool(forKey: "instantMail") ? ["main"] : [])) {
        didSet { UserDefaults.standard.set(Array(watchedAccounts), forKey: "watchedAccounts") }
    }

    /// Turns the server's new-mail alerts on (Google asks you to allow header-only access, once for each Google
    /// account) or off, for every account.
    func setInstantMail(_ on: Bool) async {
        do {
            guard !tracker.key.isEmpty else { throw Tracker.TrackError.noKey }
            if on {
                if auth.isSignedIn {
                    let grant = try await auth.headerOnlyGrant()
                    try await tracker.setMailAlerts(grant: grant, me: Array(myAddresses))
                    watchedAccounts.insert("main")
                }
                instantMail = true
                await watchAccounts(asking: true)
            } else {
                try await tracker.setMailAlerts(grant: nil, me: [])
                try await tracker.setWatches([], keep: [])
                watchedAccounts = []
                instantMail = false
            }
        } catch GoogleAuth.AuthError.cancelled {
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// What's wrong with the server's watch on an account (by its key), to show on its page; none when all's well.
    private(set) var watchProblems: [String: String] = [:]

    /// Asks the server how its watch on each of your other accounts is going. An iCloud (or other) account it's
    /// stopped watching is simply given back; a Google one needs you to allow it again, so it's shown as a problem.
    func checkWatches() async {
        #if os(iOS)
        guard instantMail, !tracker.key.isEmpty else { watchProblems = [:]; return }
        guard let reply = await tracker.serverJSON("/v1/watch"), let list = reply["accounts"] as? [[String: Any]] else { return }
        var serverHas: [String: String?] = [:]
        for item in list {
            if let key = item["key"] as? String { serverHas[key] = item["problem"] as? String }
        }
        var problems: [String: String] = [:]
        var lost: Set<String> = []
        for account in otherAccounts where watchedAccounts.contains(account.id) {
            guard let problem = serverHas[account.id] else {
                lost.insert(account.id)
                if account.kind == .google {
                    problems[account.id] = "Instant alerts stopped: Google no longer lets the server see this account's new mail."
                }
                continue
            }
            guard let problem else { continue }
            let upper = problem.uppercased()
            if upper.contains("AUTHENTICATIONFAILED") || upper.contains("LOGIN") || upper.contains("PASSWORD") {
                problems[account.id] = "Instant alerts stopped: the server can't sign in with this account's app password. Change it below."
            } else {
                problems[account.id] = "Instant alerts may be late: the server can't reach this account just now (\(problem))."
            }
        }
        watchProblems = problems
        if !lost.isEmpty {
            watchedAccounts.subtract(lost)
            await watchAccounts(asking: false)   // iCloud and other mailboxes go straight back
        }
        #endif
    }

    /// A Google account's alerts again (Google asks you to allow header-only access).
    func rewatch(_ key: String) async {
        watchedAccounts.remove(key)
        await watchAccounts(asking: true)
        await checkWatches()
    }

    /// Gives the server the accounts it isn't watching yet and lets go of removed ones. iCloud and other mailboxes go
    /// with their app password; another Google account needs you to allow header-only access, so it's only asked
    /// (`asking`) when you've just turned alerts on or added it here.
    func watchAccounts(asking: Bool) async {
        #if os(iOS)
        guard instantMail, !tracker.key.isEmpty else { return }
        var entries: [[String: Any]] = []
        var adding: Set<String> = []
        for account in otherAccounts where !watchedAccounts.contains(account.id) {
            let me = [account.email.lowercased()]
            if account.kind == .google {
                guard asking else { continue }
                do {
                    let grant = try await GoogleAuth(account: account.id, email: account.email).headerOnlyGrant()
                    entries.append(["key": account.id, "kind": "gmail", "refresh": grant, "client": GoogleAuth.clientID, "me": me])
                } catch {
                    continue   // not allowed: this device's own checks carry on alerting for it
                }
            } else if let login = account.imapLogin {
                entries.append(["key": account.id, "kind": "imap", "host": login.host, "port": login.port, "user": login.user,
                                "password": login.password, "me": me])
            } else {
                continue
            }
            adding.insert(account.id)
        }
        let others = watchedAccounts.subtracting(["main"])
        let keep = others.filter { key in otherAccounts.contains { $0.id == key } }
        guard !entries.isEmpty || keep != others else { return }
        do {
            try await tracker.setWatches(entries, keep: Array(keep))
            watchedAccounts = watchedAccounts.intersection(keep.union(["main"])).union(adding)
        } catch {
            if asking { self.error = error.localizedDescription }
        }
        #endif
    }

    /// Notifies about unread inbox emails newer than the last ones this device told you about (the first time, it
    /// just takes note). More than a handful at once become one summary.
    private func announceNewMail() {
        let defaults = UserDefaults.standard
        let seen = defaults.double(forKey: "mailSeenUpTo")
        let inbox = threads.filter { !$0.isArchived && !hiddenIDs.contains($0.id) }
        let newest = inbox.map { $0.latest.date.timeIntervalSince1970 }.max() ?? Date().timeIntervalSince1970
        defer { defaults.set(max(seen, newest), forKey: "mailSeenUpTo") }
        guard seen > 0, notifyNewMail else { return }
        // Accounts the server watches have told you already.
        #if os(iOS)
        let toldAlready = instantMail && UserDefaults.standard.bool(forKey: "pushRegistered") ? watchedAccounts : []
        #else
        let toldAlready: Set<String> = []
        #endif
        let fresh = inbox.filter { $0.isUnread && !$0.latest.isFromMe && $0.latest.date.timeIntervalSince1970 > seen && !isQuiet($0) && alertsInFocus($0)
            && !toldAlready.contains(MailAccount.focusKey(of: $0.id)) }
            .sorted { $0.date > $1.date }
        guard !fresh.isEmpty else { return }
        if fresh.count > 5 {
            Tracker.notify(id: "mail.summary.\(Int(newest))", title: "\(fresh.count) new emails",
                           body: fresh.prefix(3).map(\.correspondent.displayName).joined(separator: ", ") + " and others")
        } else {
            for thread in fresh {
                Tracker.notify(id: "mail.\(thread.latest.id)", title: thread.correspondent.displayName, subtitle: thread.subject,
                               body: thread.latest.body.replacingOccurrences(of: "\n", with: " "), thread: thread.id,
                               message: thread.latest.id)
            }
        }
    }

    /// The buttons on a new-mail notification: done here and sent to Gmail straight away (iOS gives a few seconds in
    /// the background; without a connection the change waits like any other).
    enum NotificationButton: String, CaseIterable, Identifiable {
        case archive = "mail.archive", delete = "mail.delete", read = "mail.read", reply = "mail.reply"
        var id: String { rawValue }
        var title: String {
            switch self {
            case .archive: "Archive"
            case .delete: "Delete"
            case .read: "Mark as Read"
            case .reply: "Reply"
            }
        }
        var symbol: String {
            switch self {
            case .archive: "archivebox"
            case .delete: "trash"
            case .read: "envelope.open"
            case .reply: "arrowshape.turn.up.left"
            }
        }

        /// The ones on new-mail alerts (Settings → Notifications), in this order.
        static var chosen: [NotificationButton] {
            get {
                guard let saved = UserDefaults.standard.stringArray(forKey: "notificationButtons") else { return [.archive, .read, .reply] }
                return allCases.filter { saved.contains($0.rawValue) }
            }
            set {
                UserDefaults.standard.set(newValue.map(\.rawValue), forKey: "notificationButtons")
                Tracker.setUpAlertButtons()
            }
        }
    }

    func handle(_ button: NotificationButton, thread id: MailThread.ID, reply text: String?) async {
        guard isSignedIn else { return }
        if !threads.contains(where: { $0.id == id }) { try? await fetch([id]) }   // the alert came before the email did
        switch button {
        case .read:
            update(id) { $0.isUnread = false }
            remote(.modify(id, remove: ["UNREAD"]))
        case .archive:
            let alsoRead = markReadOnArchive
            if let thread = threads.first(where: { $0.id == id }), thread.labels.contains("SENT") || thread.latest.isFromMe { markDone(thread) }
            update(id) { $0.isArchived = true; $0.isStarred = false; $0.labels.remove("INBOX"); if alsoRead { $0.isUnread = false } }
            remote(.modify(id, remove: ["INBOX", "STARRED"] + (alsoRead ? ["UNREAD"] : [])))
        case .delete:
            update(id) { $0.labels.insert("TRASH"); $0.labels.remove("INBOX"); $0.isArchived = true }
            remote(.trash(id))
        case .reply:
            let words = (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !words.isEmpty else { return }
            await load(id)   // the full email, for the quote underneath and the reply's threading
            guard let thread = threads.first(where: { $0.id == id }) else { return }
            var draft = newDraft(replyingTo: thread, all: false)
            draft.body = NSAttributedString(string: words)
            if let problem = await deliver(draft) {
                // Nothing's lost: it comes back as a draft to finish in the app.
                restore(draft)
                Tracker.notify(id: "reply.failed.\(id)", title: "Your reply wasn't sent", body: problem, thread: id)
                return
            }
            update(id) { $0.isUnread = false }
            remote(.modify(id, remove: ["UNREAD"]))
        }
        await sendWaitingChanges()
        tidyNotifications()
        updateBadge()
        saveCache()
    }

    /// Takes away new-mail notifications for conversations you've since read, archived or deleted (here, in Gmail or
    /// on another device), so the lock screen only shows what still needs you. `gone`: just deleted.
    func tidyNotifications(gone: Set<MailThread.ID> = []) {
        let waiting = Set(threads.filter { $0.isUnread && !$0.isArchived && !hiddenIDs.contains($0.id) }.map(\.id))
        let known = Set(threads.map(\.id)).union(gone)
        Task {
            let center = UNUserNotificationCenter.current()
            let delivered = await center.deliveredNotifications()
            let old = delivered.filter { note in
                let id = note.request.identifier
                if id.hasPrefix("mail.summary") { return waiting.isEmpty }   // "5 new emails", once they're all dealt with
                guard let thread = note.request.content.userInfo["thread"] as? String else { return false }
                return known.contains(thread) && !waiting.contains(thread)
            }.map(\.request.identifier)
            if !old.isEmpty { center.removeDeliveredNotifications(withIdentifiers: old) }
        }
    }

    /// iOS's background refresh: new mail (and its notifications), opens and clicks, scheduled emails.
    func backgroundCheck() async {
        await refresh()
        await checkTracking()
    }

    /// Tapping a notification opens its conversation.
    /// Tapping a notification: the conversation it's about (new mail names it; a read notification names the email).
    func openFromNotification(thread threadID: String?, message messageID: String?) {
        mailbox = .inbox
        searchText = ""
        // The email itself first: it's always in the right conversation (the server can only guess for some accounts).
        var id = threads.first { $0.messages.contains { $0.id == messageID } }?.id ?? threadID
        let loaded = id.map { id in threads.contains { $0.id == id } } ?? false
        TapLog.note("looking for \(id ?? "message " + (messageID ?? "?")) (\(loaded ? "here already" : "to fetch"))")
        // Straight to its screen ("Loading…" until it's here), rather than waiting on the network first.
        if let id {
            selectedID = id
            requestedThread = id
        }
        guard !loaded else { return finishOpening(id!, message: messageID) }
        openingFailed = nil
        openingThread = id
        lastOpenRequest = (threadID, messageID)
        Task {
            // Opened by the tap, the network may still be waking (or a moment behind the alert): fresh connections,
            // and keep trying a while.
            await URLSession.mail.flush(within: 2)
            TapLog.note("connections fresh, fetching")
            for attempt in 0..<8 where id == nil || !threads.contains(where: { $0.id == id }) {
                if attempt > 0 { try? await Task.sleep(for: .seconds(1.5)) }
                do {
                    if id == nil, let messageID { id = try await gmail.threadID(ofMessage: messageID) }
                    if let id, !threads.contains(where: { $0.id == id }) { try await fetch([id]) }
                } catch {
                    // The server names an iCloud (or other mailbox) conversation by how the email starts it; if the
                    // app has it in another conversation, the email itself says which (once its inbox is looked at).
                    if let messageID, !MailAccount.key(of: messageID).isEmpty,
                       let found = try? await gmail.threadID(ofMessage: messageID), found != id {
                        TapLog.note("its email is in \(found)")
                        id = found
                        selectedID = found
                        requestedThread = found
                        continue
                    }
                    TapLog.note("attempt \(attempt + 1) didn't reach it: \(error.localizedDescription)")
                }
            }
            openingThread = nil
            guard let id, threads.contains(where: { $0.id == id }) else {
                TapLog.note("gave up: conversation \(id ?? "unknown") not found (signed in: \(isSignedIn), \(threads.count) conversations)")
                openingFailed = id
                return
            }
            if requestedThread == nil, selectedID != id { requestedThread = id }   // it wasn't known until now
            finishOpening(id, message: messageID)
        }
    }

    /// The conversation's here: open it, with the email the notification was about open and in view.
    private func finishOpening(_ id: MailThread.ID, message messageID: String?) {
        guard let thread = threads.first(where: { $0.id == id }) else { return }
        TapLog.note("opening \(id)")
        focusMessage = messageID   // that email, open and in view
        open(thread)
        #if os(macOS)
        NSApp.activate()
        NSApp.windows.first { $0.isVisible || $0.isMiniaturized }?.makeKeyAndOrderFront(nil)
        #endif
    }

    /// A conversation being fetched because a notification about it was tapped (its screen says "Loading…"), or one
    /// that couldn't be (it offers Try Again).
    private(set) var openingThread: MailThread.ID?
    private(set) var openingFailed: MailThread.ID?
    @ObservationIgnored private var lastOpenRequest: (thread: String?, message: String?)?

    func retryOpening() {
        guard let request = lastOpenRequest else { return }
        openFromNotification(thread: request.thread, message: request.message)
    }
    // MARK: Handoff

    static let handoffConversation = "com.automate.dewmail.conversation"
    static let handoffDraft = "com.automate.dewmail.draft"

    /// What this device offers your others: the draft you're writing (once it's saved to Gmail), or the conversation
    /// you're reading.
    var handoffDraftID: String? { draft?.gmailDraftID }
    var handoffThread: MailThread? { handoffDraftID == nil ? selected : nil }

    /// Gmail on the web, for a device without Dew Mail.
    static func gmailWebURL(thread id: String) -> URL? {
        MailAccount.key(of: id).isEmpty ? URL(string: "https://mail.google.com/mail/u/0/#all/\(id)") : nil   // other accounts have no web link
    }

    /// Carrying on from another device.
    func continueActivity(_ activity: NSUserActivity) {
        let info = activity.userInfo ?? [:]
        if let id = info["draft"] as? String {
            Task { await openDraft(DraftSummary(id: id, threadID: info["thread"] as? String, to: "", subject: "", snippet: "", date: .now)) }
        } else if let id = info["thread"] as? String ?? info[CSSearchableItemActivityIdentifier] as? String {
            openFromNotification(thread: id, message: nil)   // Handoff, or a Spotlight result
        }
    }

    /// A conversation to bring on screen (the iPhone's navigation watches this).
    var requestedThread: MailThread.ID?
    /// An email in it to show open and scrolled to (the one a notification was about); the conversation takes it.
    var focusMessage: Message.ID?

    // MARK: Scheduled

    /// Emails waiting to go, soonest first. Each is a Gmail draft whose header says when it goes, so every device knows
    /// straight away (no iCloud involved), and whichever has Dew Mail open sends it when it's due.
    private(set) var scheduled: [ScheduledEmail] = []

    /// Saves the draft to Gmail, tracked and marked with when it goes. Returns an error to show, or nil.
    func schedule(_ draft: Draft, at date: Date) async -> String? {
        let item: ScheduledEmail
        if isSignedIn {
            do {
                saveTask?.cancel()
                await saveTask?.value
                let email = try await prepare(draft, sendAt: date)
                let existing = draft.gmailDraftID ?? self.draft?.gmailDraftID ?? lastSavedDraftID
                let id: String
                if let existing {
                    // the same draft, now scheduled
                    id = try await gmail.updateDraft(existing, raw: email.raw, threadID: draft.replyTo?.id, from: draft.from)
                } else {
                    id = try await gmail.createDraft(raw: email.raw, threadID: draft.replyTo?.id, from: draft.from)
                }
                await finishedWithDraft(draft, keep: id)   // any other copies of this reply go
                draftList.removeAll { $0.id == id }
                item = ScheduledEmail(id: id, sendAt: date, to: draft.to, subject: draft.subject, threadID: draft.replyTo?.id,
                                      trackID: email.trackID, notify: draft.notify)
            } catch {
                return error.localizedDescription
            }
        } else {
            item = ScheduledEmail(id: UUID().uuidString, sendAt: date, to: draft.to, subject: draft.subject)   // sample mode
        }
        scheduled.removeAll { $0.id == item.id }
        scheduled.append(item)
        scheduled.sort { $0.sendAt < $1.sendAt }
        finishCompose()
        return nil
    }

    func sendScheduledNow(_ id: ScheduledEmail.ID) {
        guard let item = scheduled.first(where: { $0.id == id }) else { return }
        Task { await sendScheduled(item) }
    }

    func cancelScheduled(_ id: ScheduledEmail.ID) {
        scheduled.removeAll { $0.id == id }
        remote(.deleteDraft(id))
    }

    /// Sends whatever's due (the drafts are looked at first, so ones scheduled on another device count too).
    func checkScheduled() async {
        for item in scheduled where item.sendAt <= .now { await sendScheduled(item) }
    }

    /// Sends a scheduled draft. Gmail only sends a draft once: if another device got there first it's gone, and it's
    /// just dropped here.
    private func sendScheduled(_ item: ScheduledEmail) async {
        guard isSignedIn else { scheduled.removeAll { $0.id == item.id }; return }
        do {
            let sent = try await gmail.sendDraft(item.id)
            if let trackID = item.trackID {
                tracker.remember(messageID: sent.message, thread: sent.thread, trackID: trackID, notify: item.notify, subject: item.subject,
                                 to: Self.names(item.to))
            }
            scheduled.removeAll { $0.id == item.id }
            await arrived(sent.thread)
        } catch IMAPMailbox.MailboxError.notFound {
            scheduled.removeAll { $0.id == item.id }
        } catch GoogleAuth.AuthError.google(let message) where message.localizedCaseInsensitiveContains("not found") {
            scheduled.removeAll { $0.id == item.id }
        } catch {
            status = "A scheduled email couldn't be sent yet (\(error.localizedDescription)); trying again shortly"
        }
    }

    private static func nextMorning() -> Date {
        let calendar = Calendar.current
        return calendar.date(bySettingHour: 8, minute: 0, second: 0, of: calendar.date(byAdding: .day, value: 1, to: .now)!)!
    }

    // MARK: Undo

    /// Settings: how long Send and Delete wait (with Undo) before Gmail is told. 0 is straight away.
    var undoSeconds = UserDefaults.standard.object(forKey: "undoSeconds") as? Int ?? 10 {
        didSet { UserDefaults.standard.set(undoSeconds, forKey: "undoSeconds") }
    }

    /// Something that's happened on screen but not yet in Gmail, until its time runs out.
    struct Pending: Identifiable {
        let id = UUID()
        var title: String
        var symbol: String
        var deadline: Date
        var perform: @MainActor () async -> Void
        var undo: @MainActor () -> Void
    }
    private(set) var pending: [Pending] = []
    /// Conversations deleted but still in Gmail (hidden until the delete goes through, or back if undone).
    private var hiddenIDs: Set<MailThread.ID> = []

    private func queue(_ title: String, symbol: String, perform: @escaping @MainActor () async -> Void,
                       undo: @escaping @MainActor () -> Void) {
        guard undoSeconds > 0 else { Task { await perform() }; return }
        let item = Pending(title: title, symbol: symbol, deadline: .now.addingTimeInterval(Double(undoSeconds)), perform: perform, undo: undo)
        pending.append(item)
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(Double(self?.undoSeconds ?? 0)))
            await self?.complete(item.id)
        }
    }

    private func complete(_ id: Pending.ID) async {
        guard let index = pending.firstIndex(where: { $0.id == id }) else { return }   // undone, or already done
        let item = pending.remove(at: index)
        await item.perform()
    }

    func undo(_ id: Pending.ID) {
        guard let index = pending.firstIndex(where: { $0.id == id }) else { return }
        pending.remove(at: index).undo()
    }

    /// Does everything waiting now (quitting, or the iPhone going to the background), so nothing's left undone.
    func flushPending() async {
        while let item = pending.first {
            pending.removeFirst()
            await item.perform()
        }
    }

    private func finishCompose() {
        isComposing = false
        draft = nil
    }

    enum DraftError: LocalizedError {
        case tooBig
        var errorDescription: String? { "Attachments are too big for Gmail (25 MB in all). Try fewer, or share a link instead." }
    }

    // MARK: The inbox kept on this device

    nonisolated private static var cacheURL: URL { URL.cachesDirectory.appending(path: "inbox.json") }

    /// Saves the conversations' headers and the latest text (no pictures, attachments' contents or designed HTML,
    /// which are fetched again when you open one).
    private func saveCache() {
        guard isSignedIn else { return }
        // Every inbox and starred conversation (what shows first), then the newest of the rest, up to 600.
        let first = threads.filter { !$0.isArchived || $0.isStarred }.sorted { $0.date > $1.date }
        let rest = threads.filter { $0.isArchived && !$0.isStarred }.sorted { $0.date > $1.date }
        let light = (first + rest).prefix(600).map { thread -> MailThread in
            var thread = thread
            if thread.messages.contains(where: { $0.html != nil || $0.attachments.contains { $0.data != nil } }) { thread.isLoaded = false }
            thread.messages = thread.messages.map { message in
                var message = message
                message.html = nil
                message.attachments = message.attachments.map { var file = $0; file.data = nil; return file }
                return message
            }
            return thread
        }
        let data = try? JSONEncoder().encode(Array(light))
        Task.detached(priority: .utility) { try? data?.write(to: Self.cacheURL, options: .atomic) }
        spotlight.update(threads)
    }

    @ObservationIgnored private let spotlight = SpotlightIndex()

    private static func loadCache() -> [MailThread] {
        guard let data = try? Data(contentsOf: cacheURL) else { return [] }
        var threads = (try? JSONDecoder().decode([MailThread].self, from: data)) ?? []
        // Kept before HTML's codes were all decoded (emoji written as "&#128522;"): decoded once now.
        if !UserDefaults.standard.bool(forKey: "cacheEntitiesDecoded") {
            for t in threads.indices {
                for m in threads[t].messages.indices {
                    threads[t].messages[m].body = GmailAPI.decodeSnippet(threads[t].messages[m].body)
                }
            }
            UserDefaults.standard.set(true, forKey: "cacheEntitiesDecoded")
        }
        return threads
    }

    // MARK: Plumbing

    /// A change made here (the screen has already changed) for Gmail. It goes straight away; without a connection it
    /// waits, kept on the device, and goes in order once Gmail can be reached again, so nothing you did is lost.
    enum Change: Codable, Hashable {
        case modify(String, add: [String] = [], remove: [String] = [])
        case trash(String)
        case untrash(String)
        case deleteForever(String)
        case deleteDraft(String)

        /// The conversation (or draft) it's about, which says its account.
        var id: String {
            switch self {
            case .modify(let id, _, _), .trash(let id), .untrash(let id), .deleteForever(let id), .deleteDraft(let id): id
            }
        }

        func apply(_ gmail: MailHub) async throws {
            switch self {
            case .modify(let id, let add, let remove): try await gmail.modify(id, add: add, remove: remove)
            case .trash(let id): try await gmail.trash(id)
            case .untrash(let id): try await gmail.untrash(id)
            case .deleteForever(let id): try await gmail.deleteForever(id)
            case .deleteDraft(let id): try await gmail.deleteDraft(id)
            }
        }
    }

    /// Changes Gmail hasn't had yet, oldest first.
    private(set) var waitingChanges: [Change] = MailStore.loadWaitingChanges() {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(waitingChanges), forKey: "waitingChanges") }
    }
    @ObservationIgnored private var sendingChanges = false

    private static func loadWaitingChanges() -> [Change] {
        guard let data = UserDefaults.standard.data(forKey: "waitingChanges") else { return [] }
        return (try? JSONDecoder().decode([Change].self, from: data)) ?? []
    }

    private func remote(_ change: Change) {
        guard isSignedIn else { return }
        waitingChanges.append(change)
        Task { await sendWaitingChanges() }
    }

    /// Sends the waiting changes, in order. Without a connection (or when Gmail asks to slow down) they stay for the
    /// next try; one Gmail turns down is dropped with the reason shown, and the next refresh puts the screen right.
    /// Returns whether they've all gone.
    @discardableResult
    func sendWaitingChanges() async -> Bool {
        guard isSignedIn else { return true }
        while sendingChanges { try? await Task.sleep(for: .milliseconds(150)) }   // one sender at a time, in order
        sendingChanges = true
        defer { sendingChanges = false }
        // In order within each account; an account that can't be reached just now doesn't hold up the others.
        var waiting: Set<String> = []
        var index = 0
        while index < waitingChanges.count {
            let change = waitingChanges[index]
            let account = MailAccount.key(of: change.id)
            if waiting.contains(account) { index += 1; continue }
            do {
                try await change.apply(gmail)
            } catch where Self.isConnectionProblem(error) || (error as? GmailAPI.GmailError) == .busy {
                TapLog.mail("change for \(account.isEmpty ? "main" : account) waits: \(TapLog.describe(error))")
                waiting.insert(account)
                index += 1
                continue
            } catch IMAPMailbox.MailboxError.notFound {
                // Already gone from the account.
            } catch GoogleAuth.AuthError.google(let message) where message.localizedCaseInsensitiveContains("not found") {
                // Already gone in Gmail (deleted elsewhere): nothing left to do.
            } catch {
                TapLog.mail("change for \(account.isEmpty ? "main" : account) refused: \(TapLog.describe(error))")
                self.error = error.localizedDescription
            }
            waitingChanges.remove(at: index)
        }
        if !waitingChanges.isEmpty {
            retrySoon = true
            let count = waitingChanges.count
            let names = waiting.map { accountName($0) }.sorted().joined(separator: ", ")
            status = "Offline: \(count) change\(count == 1 ? "" : "s") waiting for \(names)"
            return false
        }
        return true
    }

    private func update(_ id: MailThread.ID, _ change: (inout MailThread) -> Void) {
        guard let index = threads.firstIndex(where: { $0.id == id }) else { return }
        change(&threads[index])
    }
}

extension GoogleAuth.AuthError: Equatable {
    static func == (a: Self, b: Self) -> Bool { a.localizedDescription == b.localizedDescription }
}

/// An email being written.
struct Draft {
    var replyTo: MailThread?
    /// The email in the conversation it answers (one picked further up); nil: the newest.
    var replyMessageID: Message.ID?
    /// That email: its sender and recipients are who the reply goes to, and it's the one quoted underneath.
    var answering: Message? {
        guard let thread = replyTo else { return nil }
        return replyMessageID.flatMap { id in thread.messages.first { $0.id == id } } ?? thread.latest
    }
    /// Forwarding this conversation's newest email (its text and attachments come along).
    var forwardOf: MailThread?
    var to = ""
    var cc = ""
    var bcc = ""
    var subject = ""
    /// What you've written, with its formatting (bold, italic, underline, links, lists).
    var body = NSAttributedString()
    var text: String { body.string }
    var from: Alias.ID?
    var signatureID: Signature.ID?
    var track = false
    var notify = true
    var attachments: [Attachment] = []
    /// The Gmail draft it's saved as (autosaved while you write, so it's on your other devices too).
    var gmailDraftID: String?
    var isEmpty: Bool { to.trimmingCharacters(in: .whitespaces).isEmpty && subject.isEmpty && body.length == 0 && attachments.isEmpty }
}
