import Foundation
import UserNotifications

/// Read tracking, per email: when Track is on, the email goes out as HTML with an invisible image and its links routed
/// through the tracking server, which records opens and clicks. The server is also the shared record of which sent
/// emails are tracked (and works out their news), so the Mac, the iPhone and Windows all show the same thing; this
/// keeps a copy on the device (for offline, and for emails the server hasn't heard about yet) and notifies you when one
/// you asked about is opened.
@MainActor
final class Tracker {
    struct Record: Codable {
        var trackID: String
        var notify: Bool
        var tracking: Tracking
        /// For the notification: what it was and who it went to (optional: records from before these were kept).
        var subject: String?
        var to: String?
        /// The server pushes this one's alerts to the iPhone itself (sent with a version that gives it the wording).
        var pushes: Bool?
        /// Its conversation, and when it went (optional: older records).
        var thread: String?
        var sent: Date?
    }

    private let cloud = NSUbiquitousKeyValueStore.default
    /// Gmail message ID → its tracking.
    private(set) var records: [String: Record] = [:]

    var host: String {
        get { cloud.string(forKey: "trackHost") ?? Self.defaultHost }
        set { cloud.set(newValue, forKey: "trackHost") }
    }
    static let defaultHost = "dewmail.srv1707662.hstgr.cloud"

    /// A request to the tracking server, with the key (JSON body when there is one).
    nonisolated private static func serverRequest(host: String, key: String, _ path: String, body: [String: Any]? = nil) -> URLRequest? {
        guard let url = URL(string: "https://\(host)\(path)") else { return nil }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        if let body {
            request.httpMethod = "POST"
            request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        }
        return request
    }

    /// Sends it, and whether the server said yes.
    nonisolated private static func accepted(_ request: URLRequest?) async -> Bool {
        guard let request, let (_, response) = try? await URLSession.mail.data(for: request) else { return false }
        return (response as? HTTPURLResponse)?.statusCode == 200
    }

    /// A call to Dew's server (the key with it): its JSON answer, or nil if there's no key or it didn't answer yes.
    func serverJSON(_ path: String, body: [String: Any]? = nil) async -> [String: Any]? {
        guard !key.isEmpty, let request = Self.serverRequest(host: host, key: key, path, body: body),
              let (data, response) = try? await URLSession.mail.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    /// The server's key: entered once in Settings, then synced to your other devices.
    var key: String {
        get { cloud.string(forKey: "trackKey") ?? "" }
        set { cloud.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "trackKey") }
    }

    /// Emails this device knows about that the server hasn't been told of yet (sent offline, or kept in iCloud by an
    /// earlier version).
    private var unsent: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: "trackUnsent") ?? []) }
        set { UserDefaults.standard.set(Array(newValue), forKey: "trackUnsent") }
    }

    nonisolated private static var file: URL { URL.applicationSupportDirectory.appending(path: "tracked.json") }

    init() {
        cloud.synchronize()
        if let data = try? Data(contentsOf: Self.file), let saved = try? JSONDecoder().decode([String: Record].self, from: data) {
            records = saved
        }
        load()
    }

    /// Takes in any tracked emails an earlier version kept in iCloud (once each), to be given to the server.
    func load() {
        guard let data = cloud.data(forKey: "tracked"), let saved = try? JSONDecoder().decode([String: Record].self, from: data) else { return }
        let new = saved.filter { records[$0.key] == nil && !gone.contains($0.key) }
        guard !new.isEmpty else { return }
        records.merge(new) { mine, _ in mine }
        unsent.formUnion(new.keys)
        save()
    }

    /// Ones the server said were forgotten, so iCloud's old copy doesn't bring them back.
    private var gone: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: "trackGone") ?? []) }
        set { UserDefaults.standard.set(Array(newValue.suffix(2000)), forKey: "trackGone") }
    }

    private func save() {
        // The newest 2,000 on the device (the server keeps them all).
        if records.count > 2000 {
            let unsent = unsent
            for key in records.sorted(by: { ($0.value.sent ?? $0.value.tracking.openedAt ?? .distantPast) < ($1.value.sent ?? $1.value.tracking.openedAt ?? .distantPast) })
                .prefix(records.count - 2000).map(\.key) where !unsent.contains(key) { records[key] = nil }
        }
        try? FileManager.default.createDirectory(at: URL.applicationSupportDirectory, withIntermediateDirectories: true)
        try? JSONEncoder().encode(records).write(to: Self.file, options: .atomic)
    }

    // MARK: Sending

    /// What a reply quotes, Gmail-style ("On … wrote:").
    struct Quote {
        var date: Date
        var from: Person
        var html: String?
        var text: String
        /// Forwarding: Gmail's "Forwarded message" block (with who it was to and the subject) instead of "wrote:".
        var forwarded = false
        var subject = ""
        var to: [Person] = []
    }

    /// The email to send, as RFC 822: always HTML (your text as paragraphs, your Gmail signature, the quoted email on
    /// a reply) with a plain-text copy. With `trackID`, links are routed through the server and the 1×1 image added.
    func compose(from: Person, to: [Person], cc: [Person] = [], bcc: [Person] = [], subject: String, body: String, signature: String?, quote: Quote?,
                 inReplyTo: String?, trackID: String?, links: [URL], attachments: [Attachment] = [],
                 richBody: NSAttributedString? = nil, extraHeaders: [String] = [], messageID: String? = nil) -> Data {
        let sender = from.name.isEmpty ? from.email : "\(Self.encodeHeader(from.name)) <\(from.email)>"
        var lines = ["From: \(sender)", "To: " + to.map(\.email).joined(separator: ", "), "Subject: " + Self.encodeHeader(subject),
                     "MIME-Version: 1.0"]
        if !cc.isEmpty { lines.append("Cc: " + cc.map(\.email).joined(separator: ", ")) }
        // Bcc: Gmail delivers to these and takes the line out of the copies everyone else gets.
        if !bcc.isEmpty { lines.append("Bcc: " + bcc.map(\.email).joined(separator: ", ")) }
        if let inReplyTo { lines += ["In-Reply-To: \(inReplyTo)", "References: \(inReplyTo)"] }
        lines += extraHeaders
        if let messageID { lines.append("Message-ID: \(messageID)") }   // the same on every per-person copy

        var plainText = body
        if let signature { plainText += "\n\n-- \n" + GmailAPI.stripHTML(signature) }
        var htmlText: String
        if let richBody {
            // Formatted: links (added or typed) point through the server when tracked.
            // Marked, so a draft can be reopened as just what you wrote (without the signature and quote).
            htmlText = "<!--dew-body-->" + RichText.html(richBody) { url in
                guard let trackID, let index = links.firstIndex(of: url) else { return url.absoluteString }
                return "https://\(self.host)/c/\(trackID)/\(index)"
            } + "<!--/dew-body-->"
        } else {
            htmlText = htmlBody(body, trackID: trackID, links: links)
        }
        if let signature { htmlText += "<div class=\"gmail_signature\" style=\"margin-top:14px\">\(signature)</div>" }
        if let quote, quote.forwarded {
            let when = quote.date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).year().hour().minute())
            let original = quote.html.map { TrackerFilter.clean($0, blockTrackers: false, ownHost: host).html }
                ?? Self.escape(quote.text).replacingOccurrences(of: "\n", with: "<br>")
            let toList = quote.to.map { "\($0.displayName) <\($0.email)>" }.joined(separator: ", ")
            plainText += "\n\n---------- Forwarded message ---------\nFrom: \(quote.from.displayName) <\(quote.from.email)>\nDate: \(when)\n"
                + "Subject: \(quote.subject)\nTo: \(toList)\n\n" + quote.text
            htmlText += "<br><div class=\"gmail_quote\"><div>---------- Forwarded message ---------<br>"
                + "From: <b>\(Self.escape(quote.from.displayName))</b> &lt;\(Self.escape(quote.from.email))&gt;<br>"
                + "Date: \(when)<br>Subject: \(Self.escape(quote.subject))<br>To: \(Self.escape(toList))<br></div><br>"
                + original + "</div>"
        } else if let quote {
            let when = quote.date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).year().hour().minute())
            let who = "\(quote.from.displayName) &lt;\(quote.from.email)&gt;"
            plainText += "\n\nOn \(when), \(quote.from.displayName) <\(quote.from.email)> wrote:\n"
                + quote.text.split(separator: "\n", omittingEmptySubsequences: false).map { "> " + $0 }.joined(separator: "\n")
            htmlText += "<br><div class=\"gmail_quote\"><div>On \(when), \(who) wrote:</div><blockquote class=\"gmail_quote\" "
                + "style=\"margin:0 0 0 .8ex;border-left:1px #ccc solid;padding-left:1ex\">"
                // Our own tracking images come out of what's quoted, so they don't travel on and register false opens.
                + (quote.html.map { TrackerFilter.clean($0, blockTrackers: false, ownHost: host).html }
                   ?? Self.escape(quote.text).replacingOccurrences(of: "\n", with: "<br>")) + "</blockquote></div>"
        }
        if let trackID { htmlText += "<img src=\"https://\(host)/o/\(trackID).gif\" width=\"1\" height=\"1\" alt=\"\" style=\"border:0\">" }

        let boundary = "dew-" + GoogleAuth.randomString(12)
        let plain = Data(plainText.utf8).base64EncodedString(options: .lineLength76Characters)
        let html = Data(("<div dir=\"ltr\">" + htmlText + "</div>").utf8).base64EncodedString(options: .lineLength76Characters)
        var htmlPart = ["Content-Type: text/html; charset=utf-8", "Content-Transfer-Encoding: base64", "", html]
        // Pictures in what you wrote: the HTML and the pictures it shows travel together (multipart/related).
        let pictures = richBody.map(RichText.pictures(in:)) ?? []
        if !pictures.isEmpty {
            let related = "dew-" + GoogleAuth.randomString(12)
            var part = ["Content-Type: multipart/related; boundary=\"\(related)\"", "", "--\(related)"] + htmlPart
            for picture in pictures {
                part += ["--\(related)", "Content-Type: \(picture.mimeType); " + Self.fileNameParameters(picture.fileName, "name"),
                         "Content-Transfer-Encoding: base64", "Content-ID: <\(picture.pictureID)>",
                         "Content-Disposition: inline; " + Self.fileNameParameters(picture.fileName, "filename"), "",
                         picture.pictureData.base64EncodedString(options: .lineLength76Characters)]
            }
            htmlPart = part + ["--\(related)--"]
        }
        let alternative = ["Content-Type: multipart/alternative; boundary=\"\(boundary)\"", "",
                  "--\(boundary)", "Content-Type: text/plain; charset=utf-8", "Content-Transfer-Encoding: base64", "", plain,
                  "--\(boundary)"] + htmlPart + ["--\(boundary)--"]
        if attachments.isEmpty {
            lines += alternative
        } else {
            // Text and HTML first, then each file.
            let mixed = "dew-" + GoogleAuth.randomString(12)
            lines += ["Content-Type: multipart/mixed; boundary=\"\(mixed)\"", "", "--\(mixed)"] + alternative
            for file in attachments {
                lines += ["--\(mixed)", "Content-Type: \(file.type); " + Self.fileNameParameters(file.name, "name"),
                          "Content-Disposition: attachment; " + Self.fileNameParameters(file.name, "filename"),
                          "Content-Transfer-Encoding: base64", "",
                          file.data.base64EncodedString(options: .lineLength76Characters)]
            }
            lines.append("--\(mixed)--")
        }
        return Data(lines.joined(separator: "\r\n").utf8)
    }

    private static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }

    /// Your text as paragraphs; links clickable, and routed through /c/<id>/<n> when tracked.
    private func htmlBody(_ text: String, trackID: String?, links: [URL]) -> String {
        var escaped = Self.escape(text)
        for (index, link) in links.enumerated() {
            let shown = link.absoluteString.replacingOccurrences(of: "&", with: "&amp;")
            let target = trackID.map { "https://\(host)/c/\($0)/\(index)" } ?? shown
            escaped = escaped.replacingOccurrences(of: shown, with: "<a href=\"\(target)\">\(shown)</a>")
        }
        return escaped.components(separatedBy: "\n\n").map { "<p style=\"margin:0 0 12px\">" + $0.replacingOccurrences(of: "\n", with: "<br>") + "</p>" }
            .joined()
    }

    /// Tells the server about a tracked email before it goes, so only its own links will redirect.
    /// `alert`: the wording for the iPhone's alerts (only when you asked to be told), which the server pushes the
    /// moment the email is first opened or a link first clicked.
    func register(_ trackID: String, links: [URL], alert: [String: String]? = nil) async throws {
        var body: [String: Any] = ["id": trackID, "links": links.map(\.absoluteString)]
        if let alert { body["alert"] = alert }
        guard await Self.accepted(Self.serverRequest(host: host, key: key, "/v1/messages", body: body)) else { throw TrackError.server }
    }

    /// A tracked email Gmail has sent: kept here, and given to the server (the shared record) straight away, or on
    /// the next check if that fails.
    func remember(messageID: String, thread: String?, trackID: String, notify: Bool, subject: String? = nil, to: String? = nil,
                  recipients: [RecipientTracking]? = nil) {
        records[messageID] = Record(trackID: trackID, notify: notify, tracking: Tracking(notify: notify, recipients: recipients),
                                    subject: subject.flatMap { $0.isEmpty ? nil : $0 }, to: to.flatMap { $0.isEmpty ? nil : $0 },
                                    pushes: notify, thread: thread, sent: .now)
        unsent.insert(messageID)
        save()
        Task { await sendUnsent() }
    }

    /// Gives the server the tracked emails it hasn't heard about.
    private func sendUnsent() async {
        guard !key.isEmpty else { return }
        let waiting = unsent.compactMap { id in records[id].map { (id, $0) } }
        for batch in stride(from: 0, to: waiting.count, by: 200).map({ Array(waiting[$0..<min($0 + 200, waiting.count)]) }) {
            let body: [String: Any] = ["records": batch.map { id, record -> [String: Any] in
                var item: [String: Any] = ["message": id, "track": record.trackID, "notify": record.notify]
                if let thread = record.thread { item["thread"] = thread }
                if let subject = record.subject { item["subject"] = subject }
                if let to = record.to { item["to"] = to }
                if let sent = record.sent { item["sent"] = sent.timeIntervalSince1970 }
                if let people = record.tracking.recipients {
                    item["people"] = people.map { ["track": $0.trackID, "name": $0.name, "email": $0.email] }
                }
                return item
            }]
            guard await Self.accepted(Self.serverRequest(host: host, key: key, "/v1/tracked", body: body)) else { return }
            unsent.subtract(batch.map(\.0))
        }
        unsent = unsent.filter { records[$0] != nil }
    }

    /// A tracked email as the server has it (see track.py).
    private struct ServerRecord: Decodable {
        var message: String
        var gone: Bool?
        var thread: String?
        var track: String?
        var subject: String?
        var to: String?
        var notify: Bool?
        var pushes: Bool?
        var sent: Date?
        var tracking: Tracking?
    }

    private struct SharedPage: Decodable {
        var records: [ServerRecord]
        var next: Double
        var more: Bool
    }

    /// Brings the records up to date from the server: ones sent from other devices, and each one's news. Whether
    /// anything changed.
    private func fetchShared() async -> Bool {
        let local = UserDefaults.standard
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        var changed = false
        for _ in 0..<50 {
            let since = local.double(forKey: "trackRecordsSince")
            guard let request = Self.serverRequest(host: host, key: key, "/v1/tracked?since=\(since)"),
                  let (data, response) = try? await URLSession.mail.data(for: request), (response as? HTTPURLResponse)?.statusCode == 200,
                  let page = try? decoder.decode(SharedPage.self, from: data) else { break }
            for item in page.records where !unsent.contains(item.message) {
                if item.gone == true {
                    if records.removeValue(forKey: item.message) != nil { changed = true }
                    gone.insert(item.message)
                    continue
                }
                guard let track = item.track, var tracking = item.tracking else { continue }
                tracking.notify = item.notify ?? tracking.notify
                let record = Record(trackID: track, notify: item.notify ?? false, tracking: tracking, subject: item.subject, to: item.to,
                                    pushes: item.pushes, thread: item.thread ?? records[item.message]?.thread,
                                    sent: item.sent ?? records[item.message]?.sent)
                if records[item.message]?.tracking != record.tracking || records[item.message]?.trackID != track
                    || records[item.message]?.subject != record.subject || records[item.message]?.notify != record.notify {
                    changed = true
                }
                records[item.message] = record
            }
            local.set(page.next, forKey: "trackRecordsSince")
            if !page.more { break }
        }
        if changed { save() }
        return changed
    }

    /// The alerts' wording (the same as the app's own): who opened what, when tracked per person.
    static func alertText(subject: String, to: String, person: String? = nil) -> [String: String] {
        let about = subject.isEmpty ? "your email" : "“\(subject)”"
        if let person, !person.isEmpty {
            return ["opened": "\(person) just opened \(about).", "clicked": "\(person) clicked a link in \(about)."]
        }
        let what = (subject.isEmpty ? "Your email" : "“\(subject)”") + (to.isEmpty ? "" : " to \(to)")
        return ["opened": "\(what) was just opened.", "clicked": "\(what): someone clicked a link."]
    }

    /// The sent email a tracking ID belongs to (its own, or one person's copy).
    func messageID(forTrack trackID: String) -> String? {
        records.first { $0.value.trackID == trackID || ($0.value.tracking.recipients ?? []).contains { $0.trackID == trackID } }?.key
    }

    // MARK: Push (iPhone)

    /// Turns the server's new-mail alerts on (with a header-only Gmail grant and your addresses, so your own emails
    /// don't alert you) or off.
    func setMailAlerts(grant: String?, me: [String]) async throws {
        let body: [String: Any] = grant.map { ["refresh": $0, "client": GoogleAuth.clientID, "me": me] } ?? [:]
        guard await Self.accepted(Self.serverRequest(host: host, key: key, "/v1/gmail", body: body)) else { throw TrackError.server }
    }

    /// Gives the server your other accounts to watch for new mail (each one given replaces what it had), and stops it
    /// watching any not given or in `keep`.
    func setWatches(_ accounts: [[String: Any]], keep: [String]) async throws {
        let body: [String: Any] = ["accounts": accounts, "keep": keep]
        guard await Self.accepted(Self.serverRequest(host: host, key: key, "/v1/watch", body: body)) else { throw TrackError.server }
    }

    /// Gives the tracking server this iPhone's push address, so alerts arrive at once (locked, Dew Mail closed).
    static func registerDevice(_ token: Data) async {
        let cloud = NSUbiquitousKeyValueStore.default
        guard let key = cloud.string(forKey: "trackKey"), !key.isEmpty else { return }
        #if DEBUG
        let env = "sandbox"       // run from Xcode
        #else
        let env = "production"
        #endif
        let body = ["token": token.map { String(format: "%02x", $0) }.joined(), "env": env]
        let ok = await accepted(serverRequest(host: cloud.string(forKey: "trackHost") ?? defaultHost, key: key, "/v1/devices", body: body))
        UserDefaults.standard.set(ok, forKey: "pushRegistered")
    }

    enum TrackError: LocalizedError {
        case server, noKey
        var errorDescription: String? {
            self == .noKey ? "Add the tracking key in Settings to track emails." : "The tracking server didn't accept this email, so it wasn't sent. Try again, or turn Track off."
        }
    }

    // MARK: News

    /// Brings the shared records up to date (giving the server any it hasn't had first), then looks at the opens and
    /// clicks since this device last asked, to notify where asked. Each device keeps its own place and its own
    /// "already told you" list, so the iPhone notifies even when the Mac saw the open first. Whether anything changed.
    @discardableResult
    func refresh() async -> Bool {
        guard !key.isEmpty else { return false }
        await sendUnsent()
        let changed = await fetchShared()
        guard !records.isEmpty else { return changed }
        let local = UserDefaults.standard
        let firstTime = local.object(forKey: "trackSince") == nil
        // First check on this device: catch up quietly rather than notifying about old opens.
        let since = firstTime ? Date().timeIntervalSince1970 - 3600 : local.double(forKey: "trackSince")
        guard let request = Self.serverRequest(host: host, key: key, "/v1/events?since=\(since)"),
              let (data, response) = try? await URLSession.mail.data(for: request), (response as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let events = json["events"] as? [[String: Any]] else { return changed }
        local.set(json["now"] as? Double ?? Date().timeIntervalSince1970, forKey: "trackSince")
        guard !firstTime, !events.isEmpty else { return changed }
        var notified = Set(local.stringArray(forKey: "trackNotified") ?? [])
        // Each email's own image, and for ones tracked per person, each person's.
        var byTrackID = Dictionary(records.map { ($0.value.trackID, $0.key) }, uniquingKeysWith: { a, _ in a })
        for (messageID, record) in records {
            for person in record.tracking.recipients ?? [] { byTrackID[person.trackID] = messageID }
        }
        for event in events {
            guard let trackID = event["id"] as? String, let messageID = byTrackID[trackID], let record = records[messageID],
                  let kind = TrackEvent.Kind(rawValue: event["kind"] as? String ?? ""), kind != .delivered else { continue }
            let at = Date(timeIntervalSince1970: event["at"] as? Double ?? 0)
            // Tell this device once per email for its first open and its first click (recent ones only).
            let tag = trackID + "." + kind.rawValue
            if record.notify, at > Date().addingTimeInterval(-3600), !notified.contains(tag) {
                notified.insert(tag)
                notify(record, kind: kind, person: record.tracking.recipients?.first { $0.trackID == trackID })
            }
        }
        local.set(Array(notified.suffix(2000)), forKey: "trackNotified")
        return changed
    }

    /// Subjects of tracked emails, for notifications (set by the store as it learns them).
    var subjects: [String: String] = [:]

    private func notify(_ record: Record, kind: TrackEvent.Kind, person: RecipientTracking? = nil) {
        #if os(iOS)
        // The server already pushed this one the moment it happened.
        if record.pushes == true, UserDefaults.standard.bool(forKey: "pushRegistered") { return }
        #endif
        let content = UNMutableNotificationContent()
        let subject = record.subject ?? records.first { $0.value.trackID == record.trackID }.flatMap { subjects[$0.key] }
        // “Quote for the rewire” to Sarah Mitchell was just opened. (Or "Your email to Sarah…" with no subject.)
        let what = [subject.map { "“\($0)”" } ?? "Your email", record.to.map { "to \($0)" }].compactMap { $0 }.joined(separator: " ")
        content.title = kind == .clicked ? "Link clicked" : "Email read"
        if let person {
            // Tracked per person: say who.
            let about = subject.map { "“\($0)”" } ?? "your email"
            content.body = kind == .clicked ? "\(person.displayName) clicked a link in \(about)." : "\(person.displayName) just opened \(about)."
        } else {
            content.body = kind == .clicked ? "\(what): someone clicked a link." : "\(what) was just opened."
        }
        content.sound = .default
        if let messageID = records.first(where: { $0.value.trackID == record.trackID })?.key { content.userInfo = ["message": messageID] }
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: record.trackID + "." + kind.rawValue, content: content, trigger: nil))
    }

    /// A notification (new mail; grouped by conversation).
    static func notify(id: String, title: String, subtitle: String? = nil, body: String, thread: String? = nil, message: String? = nil) {
        let content = UNMutableNotificationContent()
        content.title = title
        if let subtitle { content.subtitle = subtitle }
        content.body = String(body.prefix(180))
        content.sound = .default
        if let thread {
            content.threadIdentifier = thread
            content.userInfo = message.map { ["thread": thread, "message": $0] } ?? ["thread": thread]
            content.categoryIdentifier = mailCategory   // Archive, Mark as Read, Reply
            content.filterCriteria = MailAccount.focusKey(of: thread)   // a Focus can quieten some accounts
        }
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }

    /// New-mail notifications' buttons (the tracking server's pushes name it too).
    nonisolated static let mailCategory = "mail"

    static func requestNotifications() {
        let center = UNUserNotificationCenter.current()
        center.delegate = NotificationPresenter.shared
        center.requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
        setUpAlertButtons()
    }

    /// New-mail alerts' buttons: the ones chosen in Settings → Notifications (Delete in red).
    nonisolated static func setUpAlertButtons() {
        let actions: [UNNotificationAction] = MailStore.NotificationButton.chosen.map { button in
            let icon = UNNotificationActionIcon(systemImageName: button.symbol)
            switch button {
            case .reply:
                return UNTextInputNotificationAction(identifier: button.rawValue, title: button.title, icon: icon,
                                                     textInputButtonTitle: "Send", textInputPlaceholder: "Reply")
            case .delete:
                return UNNotificationAction(identifier: button.rawValue, title: button.title, options: [.destructive], icon: icon)
            default:
                return UNNotificationAction(identifier: button.rawValue, title: button.title, icon: icon)
            }
        }
        UNUserNotificationCenter.current()
            .setNotificationCategories(categories(mail: UNNotificationCategory(identifier: mailCategory, actions: actions, intentIdentifiers: [])))
    }

    /// Every kind of notification's buttons: new mail's, and on the Mac, an update's (Restart Now).
    nonisolated private static func categories(mail: UNNotificationCategory) -> Set<UNNotificationCategory> {
        #if os(macOS)
        let restart = UNNotificationAction(identifier: "update.restart", title: "Restart Now",
                                           icon: UNNotificationActionIcon(systemImageName: "arrow.clockwise"))
        return [mail, UNNotificationCategory(identifier: "update", actions: [restart], intentIdentifiers: [])]
        #else
        return [mail]
        #endif
    }

    /// Non-ASCII subjects and names encoded for the header (RFC 2047): in pieces of at most 75 characters, never
    /// splitting a character (an emoji with its skin tone or joins stays whole), on folded lines, so every mail
    /// program puts them back together. `folded: false` keeps it on one line (inside a quoted parameter).
    static func encodeHeader(_ text: String, folded: Bool = true) -> String {
        if text.allSatisfy(\.isASCII) { return text }
        var words: [String] = [], piece = Data()
        for character in text {
            let bytes = Data(String(character).utf8)
            // 45 bytes is 60 in base64: with "=?utf-8?B?" and "?=", 72 characters.
            if !piece.isEmpty, piece.count + bytes.count > 45 {
                words.append("=?utf-8?B?" + piece.base64EncodedString() + "?=")
                piece = Data()
            }
            piece += bytes
        }
        if !piece.isEmpty { words.append("=?utf-8?B?" + piece.base64EncodedString() + "?=") }
        return words.joined(separator: folded ? "\r\n " : " ")
    }

    /// A file name for an attachment's headers: plain if it's plain, else encoded both ways (RFC 2231 for the
    /// programs that follow it, the RFC 2047 form that Gmail and Outlook themselves write for the rest).
    static func fileNameParameters(_ name: String, _ parameter: String) -> String {
        let plain = name.replacingOccurrences(of: "\"", with: "'").replacingOccurrences(of: "\\", with: "-")
        if plain.allSatisfy({ $0.isASCII && !$0.isNewline }) { return "\(parameter)=\"\(plain)\"" }
        var allowed = CharacterSet.alphanumerics.intersection(CharacterSet(charactersIn: Unicode.Scalar(0)..<Unicode.Scalar(128)))
        allowed.insert(charactersIn: "!#$&+-.^_`|~")
        let encoded = plain.addingPercentEncoding(withAllowedCharacters: allowed) ?? plain
        return "\(parameter)=\"\(encodeHeader(plain, folded: false))\"; \(parameter)*=UTF-8''\(encoded)"
    }

    /// The web links in what you wrote, in order, once each.
    nonisolated static func links(in text: String) -> [URL] {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return [] }
        var seen = Set<URL>()
        return detector.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap(\.url)
            .filter { ($0.scheme == "http" || $0.scheme == "https") && seen.insert($0).inserted }
    }
}

/// Shows Dew Mail's notifications even while the app is in front (otherwise the system keeps them quiet), and opens
/// the conversation when you tap one about an email.
final class NotificationPresenter: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationPresenter()
    /// A tapped notification not yet shown (Dew Mail was opened by it and is still starting).
    @MainActor static var waiting: [String: String]?
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        DispatchQueue.main.async { completionHandler([.banner, .list, .sound]) }
    }

    /// A notification tapped, or one of its buttons. iOS must be told it's handled on the main thread: told from
    /// anywhere else (which the async form of this does), UIKit's screen snapshot that follows can freeze the app or
    /// stop it with an assertion. So the work goes to the main thread and iOS is told from there.
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let info = response.notification.request.content.userInfo
        let action = response.actionIdentifier
        TapLog.note("tap \(action) id=\(response.notification.request.identifier) thread=\(info["thread"] as? String ?? "-") message=\(info["message"] as? String ?? "-") track=\(info["track"] as? String ?? "-")")
        let done = { DispatchQueue.main.async { completionHandler() } }
        // The Mac's "update ready" notification: Restart Now installs it (a plain click just brings Dew Mail forward).
        if info["update"] != nil {
            DispatchQueue.main.async {
                if action == "update.restart" { NotificationCenter.default.post(name: .dewMailRestartToUpdate, object: nil) }
                completionHandler()
            }
            return
        }
        // A button (Archive, Mark as Read, Reply): done without opening Dew Mail, then iOS is told.
        if let button = MailStore.NotificationButton(rawValue: action), let thread = info["thread"] as? String {
            let text = (response as? UNTextInputNotificationResponse)?.userText
            Task { @MainActor in
                // Opened in the background just for this, the store may still be starting.
                for _ in 0..<50 where MailStore.current == nil { try? await Task.sleep(for: .milliseconds(100)) }
                await MailStore.current?.handle(button, thread: thread, reply: text)
                TapLog.note("button \(action) done")
                completionHandler()
            }
            return
        }
        var keys: [String: String] = [:]
        if let thread = info["thread"] as? String { keys["thread"] = thread }
        if let message = info["message"] as? String { keys["message"] = message }
        if let track = info["track"] as? String { keys["track"] = track }   // pushed by the tracking server
        guard !keys.isEmpty else { return done() }
        let found = keys
        DispatchQueue.main.async {
            // Kept until the store takes it (it may not be listening yet), then iOS is told straight away; the
            // email opens as the store gets to it.
            NotificationPresenter.waiting = found
            completionHandler()
            NotificationCenter.default.post(name: .dewMailOpenThread, object: nil, userInfo: found)
        }
    }
}

extension Notification.Name {
    static let dewMailOpenThread = Notification.Name("DewMailOpenThread")
    /// "Restart Now" on the Mac's update notification.
    static let dewMailRestartToUpdate = Notification.Name("DewMailRestartToUpdate")
}
