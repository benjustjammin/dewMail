import Foundation
import UserNotifications

/// Read tracking, per email: when Track is on, the email goes out as HTML with an invisible image and its links routed
/// through the tracking server, which records opens and clicks. This keeps which sent emails are tracked, and their
/// news, in iCloud (key-value storage), so the Mac and iPhone show the same thing, and notifies you when one you asked
/// about is opened.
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
        guard let request, let (_, response) = try? await URLSession.shared.data(for: request) else { return false }
        return (response as? HTTPURLResponse)?.statusCode == 200
    }

    /// The server's key: entered once in Settings, then synced to your other devices.
    var key: String {
        get { cloud.string(forKey: "trackKey") ?? "" }
        set { cloud.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "trackKey") }
    }

    init() {
        cloud.synchronize()
        load()
    }

    func load() {
        if let data = cloud.data(forKey: "tracked"), let saved = try? JSONDecoder().decode([String: Record].self, from: data) {
            records = saved
        }
    }

    private func save() {
        // Newest 2,000 (key-value storage allows 1 MB).
        if records.count > 2000 {
            for key in records.sorted(by: { ($0.value.tracking.openedAt ?? .distantPast) < ($1.value.tracking.openedAt ?? .distantPast) })
                .prefix(records.count - 2000).map(\.key) { records[key] = nil }
        }
        cloud.set(try? JSONEncoder().encode(records), forKey: "tracked")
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
        let alternative = ["Content-Type: multipart/alternative; boundary=\"\(boundary)\"", "",
                  "--\(boundary)", "Content-Type: text/plain; charset=utf-8", "Content-Transfer-Encoding: base64", "", plain,
                  "--\(boundary)", "Content-Type: text/html; charset=utf-8", "Content-Transfer-Encoding: base64", "", html,
                  "--\(boundary)--"]
        if attachments.isEmpty {
            lines += alternative
        } else {
            // Text and HTML first, then each file.
            let mixed = "dew-" + GoogleAuth.randomString(12)
            lines += ["Content-Type: multipart/mixed; boundary=\"\(mixed)\"", "", "--\(mixed)"] + alternative
            for file in attachments {
                let name = Self.encodeHeader(file.name).replacingOccurrences(of: "\"", with: "'")
                lines += ["--\(mixed)", "Content-Type: \(file.type); name=\"\(name)\"",
                          "Content-Disposition: attachment; filename=\"\(name)\"", "Content-Transfer-Encoding: base64", "",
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

    func remember(messageID: String, trackID: String, notify: Bool, subject: String? = nil, to: String? = nil,
                  recipients: [RecipientTracking]? = nil) {
        records[messageID] = Record(trackID: trackID, notify: notify, tracking: Tracking(notify: notify, recipients: recipients),
                                    subject: subject.flatMap { $0.isEmpty ? nil : $0 }, to: to.flatMap { $0.isEmpty ? nil : $0 },
                                    pushes: notify)
        save()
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

    /// Fetches opens and clicks since this device last asked, updates the (shared) records and notifies where asked.
    /// Each device keeps its own place and its own "already told you" list, so the iPhone notifies even when the Mac
    /// saw the open first; the records themselves are shared, and the same event is never counted twice.
    @discardableResult
    func refresh() async -> Bool {
        guard !key.isEmpty, !records.isEmpty else { return false }
        let local = UserDefaults.standard
        let firstTime = local.object(forKey: "trackSince") == nil
        // First check on this device: catch up on history quietly rather than notifying about old opens.
        let since = firstTime ? 0 : local.double(forKey: "trackSince")
        guard let request = Self.serverRequest(host: host, key: key, "/v1/events?since=\(since)"),
              let (data, response) = try? await URLSession.shared.data(for: request), (response as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let events = json["events"] as? [[String: Any]] else { return false }
        local.set(json["now"] as? Double ?? Date().timeIntervalSince1970, forKey: "trackSince")
        guard !events.isEmpty else { return false }
        var notified = Set(local.stringArray(forKey: "trackNotified") ?? [])
        // Each email's own image, and for ones tracked per person, each person's.
        var byTrackID = Dictionary(records.map { ($0.value.trackID, $0.key) }, uniquingKeysWith: { a, _ in a })
        for (messageID, record) in records {
            for person in record.tracking.recipients ?? [] { byTrackID[person.trackID] = messageID }
        }
        var changed = false
        let legacy = Set(records.filter { $0.value.tracking.events == nil && $0.value.tracking.status > .sent }.map(\.key))
        for event in events {
            guard let trackID = event["id"] as? String, let messageID = byTrackID[trackID], var record = records[messageID],
                  let kind = TrackEvent.Kind(rawValue: event["kind"] as? String ?? "") else { continue }
            let at = Date(timeIntervalSince1970: event["at"] as? Double ?? 0)
            let detail = (event["detail"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let personIndex = record.tracking.recipients?.firstIndex { $0.trackID == trackID }
            let who = personIndex.map { record.tracking.recipients![$0].email }
            let entry = TrackEvent(kind: kind, at: at, detail: detail, device: event["device"] as? String, who: who)
            // Another device may already have recorded it.
            if !(record.tracking.events ?? []).contains(where: { $0.kind == kind && $0.who == who && abs($0.at.timeIntervalSince(at)) < 0.01 }) {
                if let personIndex {
                    var person = record.tracking.recipients![personIndex]
                    switch kind {
                    case .delivered: person.status = max(person.status, .delivered)
                    case .opened:
                        person.status = max(person.status, .opened)
                        person.opens += 1
                        person.openedAt = min(person.openedAt ?? at, at)
                    case .clicked:
                        person.status = .clicked
                        person.openedAt = min(person.openedAt ?? at, at)
                    }
                    record.tracking.recipients![personIndex] = person
                }
                // Emails tracked before the history existed already have their counts: only fill in the history.
                let countedAlready = firstTime && legacy.contains(messageID)
                record.tracking.events = Array(((record.tracking.events ?? []) + [entry]).suffix(30))
                if !countedAlready { switch kind {
                case .delivered: record.tracking.status = max(record.tracking.status, .delivered)
                case .opened:
                    record.tracking.status = max(record.tracking.status, .opened)
                    record.tracking.opens += 1
                    record.tracking.openedAt = min(record.tracking.openedAt ?? at, at)
                case .clicked:
                    record.tracking.status = .clicked
                    record.tracking.clicked = URL(string: detail ?? "")?.lastPathComponent
                    record.tracking.openedAt = min(record.tracking.openedAt ?? at, at)
                } }
                records[messageID] = record
                changed = true
            }
            // Tell this device once per email for its first open and its first click (recent ones only).
            let tag = trackID + "." + kind.rawValue
            if record.notify, kind != .delivered, !firstTime, at > Date().addingTimeInterval(-3600), !notified.contains(tag) {
                notified.insert(tag)
                notify(record, kind: kind, person: personIndex.map { record.tracking.recipients![$0] })
            }
        }
        local.set(Array(notified.suffix(2000)), forKey: "trackNotified")
        if changed { save() }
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
            .setNotificationCategories([UNNotificationCategory(identifier: mailCategory, actions: actions, intentIdentifiers: [])])
    }

    /// Non-ASCII subjects encoded for the header (RFC 2047).
    static func encodeHeader(_ text: String) -> String {
        text.allSatisfy(\.isASCII) ? text : "=?utf-8?B?" + Data(text.utf8).base64EncodedString() + "?="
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
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async
        -> UNNotificationPresentationOptions { [.banner, .list, .sound] }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        TapLog.note("tap \(response.actionIdentifier) id=\(response.notification.request.identifier) thread=\(info["thread"] as? String ?? "-") message=\(info["message"] as? String ?? "-") track=\(info["track"] as? String ?? "-")")
        // A button (Archive, Mark as Read, Reply): done without opening Dew Mail.
        if let button = MailStore.NotificationButton(rawValue: response.actionIdentifier), let thread = info["thread"] as? String {
            let text = (response as? UNTextInputNotificationResponse)?.userText
            // Opened in the background just for this, the store may still be starting.
            for _ in 0..<50 where await MainActor.run(body: { MailStore.current == nil }) { try? await Task.sleep(for: .milliseconds(100)) }
            await MailStore.current?.handle(button, thread: thread, reply: text)
            return
        }
        var keys: [String: String] = [:]
        if let thread = info["thread"] as? String { keys["thread"] = thread }
        if let message = info["message"] as? String { keys["message"] = message }
        if let track = info["track"] as? String { keys["track"] = track }   // pushed by the tracking server
        guard !keys.isEmpty else { return }
        let found = keys   // a constant, so it can go to the main thread safely
        await MainActor.run {
            NotificationPresenter.waiting = found   // kept until the store takes it (it may not be listening yet)
            NotificationCenter.default.post(name: .dewMailOpenThread, object: nil, userInfo: found)
        }
    }
}

extension Notification.Name {
    static let dewMailOpenThread = Notification.Name("DewMailOpenThread")
}
