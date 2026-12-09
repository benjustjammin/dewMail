import SwiftUI

/// Someone an email is from or to.
struct Person: Hashable, Codable {
    var name: String
    var email: String

    var displayName: String { name.isEmpty ? email : name }
    var initials: String {
        let words = displayName.split(whereSeparator: { $0 == " " || $0 == "." || $0 == "@" }).prefix(2)
        return words.compactMap(\.first).map(String.init).joined().uppercased()
    }
    /// A soft, steady colour per person (the same everywhere), like Newton's avatars.
    var color: Color {
        let palette: [Color] = [.blue, .indigo, .purple, .pink, .orange, .teal, .green, .cyan, .mint, .brown]
        let hash = email.lowercased().unicodeScalars.reduce(5381) { ($0 &* 33) &+ Int($1.value) }
        return palette[abs(hash) % palette.count]
    }
}

/// Read tracking for one email you sent (per email: only when Track was on).
struct Tracking: Hashable, Codable {
    enum Status: Int, Codable, Comparable {
        case sent, delivered, opened, clicked
        static func < (a: Status, b: Status) -> Bool { a.rawValue < b.rawValue }
    }
    var status: Status = .sent
    /// When it was first opened by a person (not Apple's pre-loading), and the last link they clicked.
    var openedAt: Date?
    var opens = 0
    var clicked: String?
    var notify = true
    /// Tracked each person separately (one copy each): how each of them is doing.
    var recipients: [RecipientTracking]?
    /// Each open, delivery and click with when it happened (newest 30), for the details popup. Optional so records
    /// saved before it existed still load.
    var events: [TrackEvent]?

    /// "2 of 3": how many of the people have opened it.
    var openedCount: Int { recipients?.filter { $0.status >= .opened }.count ?? 0 }
}

/// One person's copy of an email tracked per person.
struct RecipientTracking: Hashable, Codable, Identifiable {
    var trackID: String
    var name: String
    var email: String
    var status: Tracking.Status = .sent
    var openedAt: Date?
    var opens = 0
    /// When they replied (set from the conversation): opens after that are probably someone reading the quoted copy.
    var repliedAt: Date?
    var id: String { trackID }
    var displayName: String { name.isEmpty ? email : name }
    var firstName: String { String(displayName.split(separator: " ").first ?? Substring(displayName)) }
}

/// One thing the tracking server saw.
struct TrackEvent: Hashable, Codable {
    enum Kind: String, Codable { case delivered, opened, clicked }
    var kind: Kind
    var at: Date
    /// For clicks, the link.
    var detail: String?
    /// The kind of device the tracking server saw (iphone, ipad, android, mac, pc, gmail, apple-private, unknown).
    var device: String?
    /// Tracked per person: whose copy it was (their address).
    var who: String?

    /// Its icon and name. Gmail and Apple Mail fetch images through their own servers, so those hide the device.
    var deviceSymbol: String? {
        switch device {
        case "iphone": "iphone"
        case "ipad": "ipad"
        case "android": "candybarphone"
        case "mac": "laptopcomputer"
        case "pc": "pc"
        case "gmail": "envelope"
        case "apple-private": "lock.shield"
        case "unknown": "questionmark.circle"
        default: nil
        }
    }
    var deviceName: String {
        switch device {
        case "iphone": "iPhone"
        case "ipad": "iPad"
        case "android": "Android phone"
        case "mac": "Mac"
        case "pc": "Windows or Linux computer"
        case "gmail": "Gmail (it hides which device)"
        case "apple-private": "Apple Mail with Privacy Protection (it hides which device)"
        default: "Unknown device"
        }
    }
}

/// An address you can send from: your Gmail account and its "Send mail as" aliases, each with its own signature.
struct Alias: Hashable, Codable, Identifiable {
    var email: String
    var name: String
    var signature: String?
    var isDefault = false
    var id: String { email.lowercased() }
    var person: Person { Person(name: name, email: email) }
}

/// An email waiting to go at a set time. The email itself is a Gmail draft (so every device has it, attachments
/// and all); this, synced through iCloud, says when it goes, and whichever device is running then sends it.
struct ScheduledEmail: Codable, Identifiable, Hashable {
    var id: String          // the Gmail draft
    var sendAt: Date
    var to: String
    var subject: String
    var threadID: String?
    var trackID: String?
    var notify = true
}

/// What swiping an email does (Settings → General).
enum SwipeAction: String, CaseIterable, Identifiable {
    case archive, delete, star, read, none
    var id: String { rawValue }
    var title: String {
        switch self {
        case .archive: "Archive"
        case .delete: "Delete"
        case .star: "Star / Unstar"
        case .read: "Read / Unread"
        case .none: "Nothing"
        }
    }
    /// `restoring`: archiving would move it back to the inbox (it's in Archive).
    func symbol(for thread: MailThread, restoring: Bool = false) -> String {
        switch self {
        case .archive: restoring ? "tray.and.arrow.up.fill" : "archivebox.fill"
        case .delete: "trash.fill"
        case .star: thread.isStarred ? "star.slash.fill" : "star.fill"
        case .read: thread.isUnread ? "envelope.open.fill" : "envelope.badge.fill"
        case .none: ""
        }
    }
    var color: Color {
        switch self {
        case .archive: Color(red: 0.2, green: 0.62, blue: 0.4)
        case .delete: .red
        case .star: .orange
        case .read: Color(red: 0.16, green: 0.45, blue: 0.95)
        case .none: .clear
        }
    }
}

/// A Gmail draft, as listed in Drafts.
struct DraftSummary: Identifiable, Hashable {
    var id: String          // the Gmail draft
    var threadID: String?
    var to: String
    var subject: String
    var snippet: String
    var date: Date
}

/// A draft as listed, with Dew Mail's settings from its header (including, for scheduled ones, when it goes).
struct DraftInfo {
    var summary: DraftSummary
    var messageID: String
    var settings: [String: String]
}

/// A draft fetched to carry on writing: what Dew Mail wrote (between its markers), or the whole text if it was
/// started elsewhere; and Dew Mail's own settings for it.
struct FetchedDraft {
    var id: String
    var threadID: String?
    var to: String
    var cc: String
    var bcc: String
    var subject: String
    var bodyHTML: String?
    var text: String
    var settings: [String: String]
    var from: String
    var attachments: [MailAttachment]
    /// Pictures in what was written (`<img src="cid:…">`).
    var pictures: [MailAttachment] = []
}

/// A file going out with an email.
struct Attachment: Identifiable, Hashable {
    let id = UUID()
    var name: String
    var type: String
    var data: Data
    var size: String { ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file) }
}

struct Message: Identifiable, Hashable, Codable {
    let id: String
    var from: Person
    var to: [Person]
    /// Copied in (Cc); optional so emails kept on the device before this still load.
    var cc: [Person]?
    var date: Date
    var body: String
    var isFromMe = false
    var tracking: Tracking?
    var subject: String?
    /// The HTML version, when the email has one (shown as designed; `body` is its readable text).
    var html: String?
    /// The Message-ID header, for threading replies.
    var messageID: String?
    /// Files that came with it (known once its full text is fetched), including pictures shown inside the email.
    var attachments: [MailAttachment] = []
    /// Whether it has files, known even from the light listing (Gmail packs emails with attachments as
    /// multipart/mixed). Pictures shown inside an email don't count.
    var hasAttachments = false
    /// A calendar invitation's details (iCalendar), when it is one.
    var calendar: String?
    /// How to stop a mailing list's emails (its List-Unsubscribe header), known once its full text is fetched.
    var unsubscribe: Unsubscribe?
}

/// A mailing list's ways out, from its List-Unsubscribe headers: a one-click address Dew Mail can use by itself, a
/// web page to finish on, or an email to send.
struct Unsubscribe: Hashable, Codable {
    var oneClick: URL?
    var web: URL?
    var mail: URL?

    /// From the headers' text ("<mailto:…>, <https://…>"); nil if there's nothing usable.
    init?(header: String?, post: String?) {
        guard let header else { return nil }
        let links = header.split(separator: ",").compactMap { part -> URL? in
            let trimmed = part.trimmingCharacters(in: CharacterSet(charactersIn: " \t\r\n<>"))
            return URL(string: trimmed)
        }
        web = links.first { $0.scheme?.lowercased() == "https" || $0.scheme?.lowercased() == "http" }
        mail = links.first { $0.scheme?.lowercased() == "mailto" }
        // RFC 8058: the sender takes a POST to its https address, no page to visit.
        if let post, post.localizedCaseInsensitiveContains("One-Click"), let web, web.scheme?.lowercased() == "https" { oneClick = web }
        if web == nil, mail == nil { return nil }
    }
}

/// A file someone sent. Downloaded from Gmail when you open it; small ones arrive with the email.
struct MailAttachment: Identifiable, Hashable, Codable {
    var id: String
    var messageID: String
    var name: String
    var type: String
    var size: Int
    /// For pictures shown inside the email (`<img src="cid:…">`).
    var contentID: String?
    var data: Data?
    var sizeText: String { ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file) }
    var symbol: String {
        if type.hasPrefix("image/") { return "photo" }
        if type == "application/pdf" { return "doc.richtext" }
        if type.contains("zip") || type.contains("compressed") { return "doc.zipper" }
        if type.contains("spreadsheet") || type.contains("excel") || name.hasSuffix(".csv") { return "tablecells" }
        if type.contains("presentation") || type.contains("powerpoint") { return "rectangle.on.rectangle" }
        if type.hasPrefix("audio/") { return "waveform" }
        if type.hasPrefix("video/") { return "film" }
        return "doc.text"
    }
}

/// A conversation: what the inbox lists and the reading view shows.
struct MailThread: Identifiable, Hashable, Codable {
    let id: String
    var subject: String
    var messages: [Message]
    var isStarred = false
    var isUnread = false
    var isArchived = false
    var labels: Set<String> = []
    /// Whether the messages' full text has been fetched (lists only fetch headers and snippets).
    var isLoaded = true

    var latest: Message { messages.last! }
    var date: Date { latest.date }
    var snippet: String { latest.body.replacingOccurrences(of: "\n", with: " ") }
    /// Who to show in the list: the other people in the conversation.
    var correspondent: Person { messages.last(where: { !$0.isFromMe })?.from ?? latest.to.first ?? latest.from }
    /// The newest email you sent with tracking on (the inbox shows how that one's doing, as Newton does).
    /// The drop in the list: the newest email's own read tracking, when it's one of yours. Once they've written back
    /// (or yours went untracked) there's nothing to show; each email in the conversation keeps its own drop.
    var tracking: Tracking? { latest.isFromMe ? latest.tracking : nil }
    /// In Gmail's Bin or Spam: shown only there.
    var isInBin: Bool { labels.contains("TRASH") }
    var isSpam: Bool { labels.contains("SPAM") }
    /// A paperclip in the list.
    var hasAttachments: Bool { messages.contains { $0.hasAttachments || $0.attachments.contains { $0.contentID == nil } } }
}

/// The places in the sidebar.
enum Mailbox: String, CaseIterable, Identifiable {
    case inbox, starred, sent, drafts, archive, spam, trash
    var id: String { rawValue }
    var title: String { self == .trash ? "Bin" : rawValue.capitalized }
    var symbol: String {
        switch self {
        case .inbox: "tray"
        case .starred: "star"
        case .sent: "paperplane"
        case .drafts: "doc.text"
        case .archive: "archivebox"
        case .spam: "exclamationmark.octagon"
        case .trash: "trash"
        }
    }
}

/// One of your Gmail labels (the ones you made, not Gmail's own).
struct GmailLabel: Identifiable, Hashable, Codable {
    let id: String
    var name: String
    /// Gmail's search for it: spaces and slashes (nested labels) become dashes.
    var query: String { "label:" + name.lowercased().replacingOccurrences(of: " ", with: "-").replacingOccurrences(of: "/", with: "-") }
}
