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
    }

    private let cloud = NSUbiquitousKeyValueStore.default
    /// Gmail message ID → its tracking.
    private(set) var records: [String: Record] = [:]

    var host: String {
        get { cloud.string(forKey: "trackHost") ?? "dewmail.srv1707662.hstgr.cloud" }
        set { cloud.set(newValue, forKey: "trackHost") }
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
    }

    /// The email to send, as RFC 822: always HTML (your text as paragraphs, your Gmail signature, the quoted email on
    /// a reply) with a plain-text copy. With `trackID`, links are routed through the server and the 1×1 image added.
    func compose(from: Person, to: [Person], subject: String, body: String, signature: String?, quote: Quote?,
                 inReplyTo: String?, trackID: String?, links: [URL], attachments: [Attachment] = []) -> Data {
        let sender = from.name.isEmpty ? from.email : "\(Self.encodeHeader(from.name)) <\(from.email)>"
        var lines = ["From: \(sender)", "To: " + to.map(\.email).joined(separator: ", "), "Subject: " + Self.encodeHeader(subject),
                     "MIME-Version: 1.0"]
        if let inReplyTo { lines += ["In-Reply-To: \(inReplyTo)", "References: \(inReplyTo)"] }

        var plainText = body
        if let signature { plainText += "\n\n-- \n" + GmailAPI.stripHTML(signature) }
        var htmlText = htmlBody(body, trackID: trackID, links: links)
        if let signature { htmlText += "<div class=\"gmail_signature\" style=\"margin-top:14px\">\(signature)</div>" }
        if let quote {
            let when = quote.date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).year().hour().minute())
            let who = "\(quote.from.displayName) &lt;\(quote.from.email)&gt;"
            plainText += "\n\nOn \(when), \(quote.from.displayName) <\(quote.from.email)> wrote:\n"
                + quote.text.split(separator: "\n", omittingEmptySubsequences: false).map { "> " + $0 }.joined(separator: "\n")
            htmlText += "<br><div class=\"gmail_quote\"><div>On \(when), \(who) wrote:</div><blockquote class=\"gmail_quote\" "
                + "style=\"margin:0 0 0 .8ex;border-left:1px #ccc solid;padding-left:1ex\">"
                + (quote.html ?? Self.escape(quote.text).replacingOccurrences(of: "\n", with: "<br>")) + "</blockquote></div>"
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
    func register(_ trackID: String, links: [URL]) async throws {
        var request = URLRequest(url: URL(string: "https://\(host)/v1/messages")!)
        request.httpMethod = "POST"
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["id": trackID, "links": links.map(\.absoluteString)])
        let (_, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw TrackError.server }
    }

    func remember(messageID: String, trackID: String, notify: Bool) {
        records[messageID] = Record(trackID: trackID, notify: notify, tracking: Tracking(notify: notify))
        save()
    }

    enum TrackError: LocalizedError {
        case server, noKey
        var errorDescription: String? {
            self == .noKey ? "Add the tracking key in Settings to track emails." : "The tracking server didn't accept this email, so it wasn't sent. Try again, or turn Track off."
        }
    }

    // MARK: News

    /// Fetches opens and clicks since last time, updates the records and notifies where asked. Returns whether
    /// anything changed.
    @discardableResult
    func refresh() async -> Bool {
        guard !key.isEmpty, !records.isEmpty else { return false }
        let since = cloud.double(forKey: "trackSince")
        var request = URLRequest(url: URL(string: "https://\(host)/v1/events?since=\(since)")!)
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        guard let (data, response) = try? await URLSession.shared.data(for: request), (response as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let events = json["events"] as? [[String: Any]], !events.isEmpty else { return false }
        let byTrackID = Dictionary(records.map { ($0.value.trackID, $0.key) }, uniquingKeysWith: { a, _ in a })
        for event in events {
            guard let trackID = event["id"] as? String, let messageID = byTrackID[trackID], var record = records[messageID] else { continue }
            let at = Date(timeIntervalSince1970: event["at"] as? Double ?? 0)
            let before = record.tracking.status
            if let kind = TrackEvent.Kind(rawValue: event["kind"] as? String ?? "") {
                let detail = (event["detail"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                record.tracking.events = Array(((record.tracking.events ?? []) + [TrackEvent(kind: kind, at: at, detail: detail)]).suffix(30))
            }
            switch event["kind"] as? String {
            case "delivered": record.tracking.status = max(record.tracking.status, .delivered)
            case "opened":
                record.tracking.status = max(record.tracking.status, .opened)
                record.tracking.opens += 1
                if record.tracking.openedAt == nil { record.tracking.openedAt = at }
            case "clicked":
                record.tracking.status = .clicked
                record.tracking.clicked = URL(string: event["detail"] as? String ?? "")?.lastPathComponent
                if record.tracking.openedAt == nil { record.tracking.openedAt = at }
            default: break
            }
            if record.notify, before < .opened, record.tracking.status >= .opened { notify(record) }
            records[messageID] = record
        }
        cloud.set(json["now"] as? Double ?? Date().timeIntervalSince1970, forKey: "trackSince")
        save()
        return true
    }

    /// Subjects of tracked emails, for notifications (set by the store as it learns them).
    var subjects: [String: String] = [:]

    private func notify(_ record: Record) {
        let content = UNMutableNotificationContent()
        let subject = records.first { $0.value.trackID == record.trackID }.flatMap { subjects[$0.key] } ?? "your email"
        content.title = record.tracking.status == .clicked ? "Link clicked" : "Email opened"
        content.body = "“\(subject)” was just \(record.tracking.status == .clicked ? "clicked" : "opened")."
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: record.trackID, content: content, trigger: nil))
    }

    static func requestNotifications() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    /// Non-ASCII subjects encoded for the header (RFC 2047).
    static func encodeHeader(_ text: String) -> String {
        text.allSatisfy(\.isASCII) ? text : "=?utf-8?B?" + Data(text.utf8).base64EncodedString() + "?="
    }

    /// The web links in what you wrote, in order, once each.
    static func links(in text: String) -> [URL] {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return [] }
        var seen = Set<URL>()
        return detector.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap(\.url)
            .filter { ($0.scheme == "http" || $0.scheme == "https") && seen.insert($0).inserted }
    }
}
