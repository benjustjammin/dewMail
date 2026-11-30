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

    /// The email to send, as RFC 822. With `trackID`, an HTML part carries the image and the tracked links.
    func compose(from: String, to: [Person], subject: String, body: String, inReplyTo: String?, trackID: String?, links: [URL]) -> Data {
        var lines = ["From: \(from)", "To: " + to.map(\.email).joined(separator: ", "), "Subject: " + Self.encodeHeader(subject),
                     "MIME-Version: 1.0"]
        if let inReplyTo { lines += ["In-Reply-To: \(inReplyTo)", "References: \(inReplyTo)"] }
        let plain = Data(body.utf8).base64EncodedString(options: .lineLength76Characters)
        guard let trackID else {
            lines += ["Content-Type: text/plain; charset=utf-8", "Content-Transfer-Encoding: base64", "", plain]
            return Data(lines.joined(separator: "\r\n").utf8)
        }
        let boundary = "dew-" + GoogleAuth.randomString(12)
        let html = Data(htmlBody(body, trackID: trackID, links: links).utf8).base64EncodedString(options: .lineLength76Characters)
        lines += ["Content-Type: multipart/alternative; boundary=\"\(boundary)\"", "",
                  "--\(boundary)", "Content-Type: text/plain; charset=utf-8", "Content-Transfer-Encoding: base64", "", plain,
                  "--\(boundary)", "Content-Type: text/html; charset=utf-8", "Content-Transfer-Encoding: base64", "", html,
                  "--\(boundary)--"]
        return Data(lines.joined(separator: "\r\n").utf8)
    }

    /// Plain paragraphs as simple HTML, links routed through /c/<id>/<n>, and the 1×1 image last.
    private func htmlBody(_ text: String, trackID: String, links: [URL]) -> String {
        var escaped = text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
        for (index, link) in links.enumerated() {
            let shown = link.absoluteString.replacingOccurrences(of: "&", with: "&amp;")
            escaped = escaped.replacingOccurrences(of: shown, with: "<a href=\"https://\(host)/c/\(trackID)/\(index)\">\(shown)</a>")
        }
        let paragraphs = escaped.components(separatedBy: "\n\n").map { "<p>" + $0.replacingOccurrences(of: "\n", with: "<br>") + "</p>" }
        return "<div style=\"font-family:-apple-system,Helvetica,Arial,sans-serif;font-size:14px\">" + paragraphs.joined()
            + "<img src=\"https://\(host)/o/\(trackID).gif\" width=\"1\" height=\"1\" alt=\"\" style=\"border:0\"></div>"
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
    private static func encodeHeader(_ text: String) -> String {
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
