import Foundation

extension URLSession {
    /// Dew Mail's connection to Google and the tracking server. A request gives up after 20 seconds without hearing
    /// anything (not 60): on a phone just woken, a connection kept from before sleep can be dead, and waiting a minute
    /// on it is what left the app stuck. `flush` on coming back starts every next request on a fresh connection.
    static let mail: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 20
        return URLSession(configuration: configuration)
    }()

    /// `flush`, but never waiting more than a moment for it: it can fail to come back at all (just woken, or opened by
    /// a notification), and everything after it would wait with it.
    func flush(within seconds: Double) async {
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await self.flush() }
            group.addTask { try? await Task.sleep(for: .seconds(seconds)) }
            await group.next()
            group.cancelAll()
        }
    }
}

/// The bits of the Gmail API Dew Mail uses: list conversations, read one, change its labels (star, read, archive) and
/// send. Lists are fetched light (headers and Gmail's snippet); a conversation's full text comes when it's opened.
@MainActor
struct GmailAPI {
    let auth: GoogleAuth
    private static let base = "https://gmail.googleapis.com/gmail/v1/users/me/"

    /// Conversation IDs matching a Gmail search (e.g. "in:inbox").
    /// `binAndSpam`: Gmail leaves those out unless asked.
    func threadIDs(_ query: String, max: Int = 50, binAndSpam: Bool = false) async throws -> [String] {
        try await threadPage(query, max: max, binAndSpam: binAndSpam).ids
    }

    /// One page of a Gmail search, and where the next page starts (nil at the end).
    func threadPage(_ query: String, max: Int = 50, binAndSpam: Bool = false, from page: String? = nil) async throws
        -> (ids: [String], next: String?) {
        var parameters = ["q": query, "maxResults": String(max)]
        if binAndSpam { parameters["includeSpamTrash"] = "true" }
        if let page { parameters["pageToken"] = page }
        let json = try await get("threads", parameters)
        return ((json["threads"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }, json["nextPageToken"] as? String)
    }

    /// A conversation: headers and snippets only, or every message's full text.
    func thread(_ id: String, full: Bool, me: Set<String>) async throws -> MailThread {
        let query = ["format": full ? "full" : "metadata"]
        let headers: [String: [String]] = full ? [:] : ["metadataHeaders": ["From", "To", "Cc", "Subject", "Date", "Message-ID"]]
        let json = try await get("threads/\(id)", query, repeating: headers)
        // A draft reply is one of the conversation's messages in Gmail; it's shown as a draft card instead, so leave it
        // out (unless the conversation is nothing but a draft).
        let all = json["messages"] as? [[String: Any]] ?? []
        let sent = all.filter { !(($0["labelIds"] as? [String]) ?? []).contains("DRAFT") }
        let kept = sent.isEmpty ? all : sent
        let messages = kept.map { Self.message($0, full: full, me: me) }
        let labels = Set(kept.flatMap { $0["labelIds"] as? [String] ?? [] })
        return MailThread(id: id, subject: messages.first?.subject ?? "(No subject)", messages: messages,
                          isStarred: labels.contains("STARRED"), isUnread: labels.contains("UNREAD"),
                          isArchived: !labels.contains("INBOX"), labels: labels, isLoaded: full)
    }

    // MARK: Drafts (scheduled emails wait in Gmail as drafts, so every device has them, attachments and all)

    /// Saves an email as a Gmail draft. Returns the draft's ID.
    func createDraft(raw: Data, threadID: String?) async throws -> String {
        var message: [String: Any] = [:]
        if let threadID { message["threadId"] = threadID }
        let json: [String: Any]
        if raw.count < 3_000_000 {
            message["raw"] = raw.base64URL
            json = try await send("drafts", ["message": message])
        } else {
            json = try await upload("drafts", metadata: ["message": message], raw: raw)
        }
        guard let id = json["id"] as? String else { throw GoogleAuth.AuthError.google("Gmail didn't save the draft.") }
        return id
    }

    func updateDraft(_ id: String, raw: Data, threadID: String?) async throws {
        var message: [String: Any] = [:]
        if let threadID { message["threadId"] = threadID }
        if raw.count < 3_000_000 {
            message["raw"] = raw.base64URL
            var request = URLRequest(url: URL(string: Self.base + "drafts/\(id)")!)
            request.httpMethod = "PUT"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: ["id": id, "message": message])
            _ = try await perform(request)
        } else {
            _ = try await upload("drafts/\(id)", metadata: ["id": id, "message": message], raw: raw, method: "PUT")
        }
    }

    /// Your drafts, newest first: who they're to, the subject, a line of each, and Dew Mail's settings (a scheduled
    /// one says when it goes). Drafts unchanged since `known` (keyed by their message) aren't fetched again, so this
    /// is one light request when nothing's changed.
    func drafts(known: [String: DraftInfo]) async throws -> [DraftInfo] {
        let list = try await get("drafts", ["maxResults": "100"])["drafts"] as? [[String: Any]] ?? []
        var found: [DraftInfo] = []
        var missing: [String] = []
        for item in list {
            guard let id = item["id"] as? String else { continue }
            let messageID = (item["message"] as? [String: Any])?["id"] as? String ?? ""
            if let cached = known[messageID], cached.summary.id == id { found.append(cached) } else { missing.append(id) }
        }
        for chunk in stride(from: 0, to: missing.count, by: 5).map({ Array(missing[$0..<min($0 + 5, missing.count)]) }) {
            try await withThrowingTaskGroup(of: DraftInfo.self) { group in
                for id in chunk {
                    group.addTask { @MainActor in
                        let json = try await self.get("drafts/\(id)", ["format": "metadata"],
                                                      repeating: ["metadataHeaders": ["To", "Subject", "X-DewMail-Draft"]])
                        let message = json["message"] as? [String: Any] ?? [:]
                        let headers = Self.headers(message["payload"] as? [String: Any] ?? [:])
                        let summary = DraftSummary(id: id, threadID: message["threadId"] as? String, to: headers["to"] ?? "",
                                                   subject: headers["subject"] ?? "",
                                                   snippet: Self.decodeSnippet(message["snippet"] as? String ?? ""),
                                                   date: Date(timeIntervalSince1970: (Double(message["internalDate"] as? String ?? "") ?? 0) / 1000))
                        return DraftInfo(summary: summary, messageID: message["id"] as? String ?? "",
                                         settings: Self.settings(headers["x-dewmail-draft"]))
                    }
                }
                for try await info in group { found.append(info) }
            }
        }
        return found.sorted { $0.summary.date > $1.summary.date }
    }

    /// "track=1; notify=1; sendAt=…" → a dictionary.
    static func settings(_ header: String?) -> [String: String] {
        Dictionary((header ?? "").split(separator: ";").compactMap { pair -> (String, String)? in
            let parts = pair.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            return parts.count == 2 ? (parts[0], parts[1]) : nil
        }, uniquingKeysWith: { a, _ in a })
    }

    /// One draft in full, to carry on writing it.
    func draft(_ id: String) async throws -> FetchedDraft {
        let json = try await get("drafts/\(id)", ["format": "full"])
        let message = json["message"] as? [String: Any] ?? [:]
        let payload = message["payload"] as? [String: Any] ?? [:]
        let headers = Self.headers(payload)
        let html = Self.findPart(payload, "text/html")
        var body: String?
        if let html, let start = html.range(of: "<!--dew-body-->"), let end = html.range(of: "<!--/dew-body-->", range: start.upperBound..<html.endIndex) {
            body = String(html[start.upperBound..<end.lowerBound])
        }
        let settings = Self.settings(headers["x-dewmail-draft"])
        let messageID = message["id"] as? String ?? ""
        return FetchedDraft(id: id, threadID: message["threadId"] as? String, to: headers["to"] ?? "", cc: headers["cc"] ?? "",
                            bcc: headers["bcc"] ?? "", subject: headers["subject"] ?? "",
                            bodyHTML: body, text: Self.bodyText(payload) ?? "", settings: settings, from: headers["from"] ?? "",
                            attachments: Self.attachments(in: payload, messageID: messageID).filter { $0.contentID == nil },
                            pictures: Self.attachments(in: payload, messageID: messageID).filter { $0.contentID != nil })
    }

    private static func headers(_ payload: [String: Any]) -> [String: String] {
        Dictionary((payload["headers"] as? [[String: String]] ?? []).compactMap { header -> (String, String)? in
            guard let name = header["name"]?.lowercased(), let value = header["value"] else { return nil }
            return (name, value)
        }, uniquingKeysWith: { a, _ in a })
    }

    /// Sends a saved draft. Throws "not found" if it's gone (sent from another device, or deleted in Gmail).
    func sendDraft(_ id: String) async throws -> (message: String, thread: String) {
        let json = try await send("drafts/send", ["id": id])
        return (json["id"] as? String ?? "", json["threadId"] as? String ?? "")
    }

    func deleteDraft(_ id: String) async throws {
        var request = URLRequest(url: URL(string: Self.base + "drafts/\(id)")!)
        request.httpMethod = "DELETE"
        _ = try await perform(request)
    }

    /// Gmail's upload endpoint (up to 35 MB), for emails with big attachments.
    private func upload(_ path: String, metadata: [String: Any], raw: Data, method: String = "POST") async throws -> [String: Any] {
        let boundary = "dew-" + GoogleAuth.randomString(12)
        var request = URLRequest(url: URL(string: "https://gmail.googleapis.com/upload/gmail/v1/users/me/\(path)?uploadType=multipart")!)
        request.httpMethod = method
        request.setValue("multipart/related; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        var body = Data("--\(boundary)\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n".utf8)
        body += try JSONSerialization.data(withJSONObject: metadata)
        body += Data("\r\n--\(boundary)\r\nContent-Type: message/rfc822\r\n\r\n".utf8)
        body += raw
        body += Data("\r\n--\(boundary)--\r\n".utf8)
        request.httpBody = body
        request.timeoutInterval = 300
        return try await perform(request)
    }

    /// Messages matching a search (e.g. "rfc822msgid:<…>"): their IDs and conversations.
    func messages(_ query: String) async throws -> [(id: String, thread: String)] {
        let list = try await get("messages", ["q": query, "maxResults": "5"])["messages"] as? [[String: Any]] ?? []
        return list.compactMap { item in
            guard let id = item["id"] as? String, let thread = item["threadId"] as? String else { return nil }
            return (id, thread)
        }
    }

    /// The conversation a message is in.
    func threadID(ofMessage id: String) async throws -> String? {
        try await get("messages/\(id)", ["format": "minimal"])["threadId"] as? String
    }

    /// Moves a conversation to Gmail's Bin (it stays there for 30 days).
    func trash(_ threadID: String) async throws {
        _ = try await send("threads/\(threadID)/trash", [:])
    }

    /// Out of the Bin, back where it was.
    func untrash(_ threadID: String) async throws {
        _ = try await send("threads/\(threadID)/untrash", [:])
    }

    /// Gone for good (from the Bin or Spam).
    func deleteForever(_ threadID: String) async throws {
        var request = URLRequest(url: URL(string: Self.base + "threads/\(threadID)")!)
        request.httpMethod = "DELETE"
        _ = try await perform(request)
    }

    /// Adds and removes labels on every message in a conversation (STARRED, UNREAD, INBOX…).
    func modify(_ threadID: String, add: [String] = [], remove: [String] = []) async throws {
        _ = try await send("threads/\(threadID)/modify", ["addLabelIds": add, "removeLabelIds": remove])
    }

    /// Sends an RFC 822 message, in its conversation if it's a reply. Returns the new message's and conversation's IDs.
    /// Large emails (attachments) go through Gmail's upload endpoint, which takes up to 35 MB.
    func send(raw: Data, threadID: String?) async throws -> (message: String, thread: String) {
        let json: [String: Any]
        if raw.count < 3_000_000 {
            var body: [String: Any] = ["raw": raw.base64URL]
            if let threadID { body["threadId"] = threadID }
            json = try await send("messages/send", body)
        } else {
            json = try await upload("messages/send", metadata: threadID.map { ["threadId": $0] } ?? [:], raw: raw)
        }
        return (json["id"] as? String ?? "", json["threadId"] as? String ?? threadID ?? "")
    }

    /// The addresses you can send from (your account and its "Send mail as" aliases), each with its signature.
    func aliases() async throws -> [Alias] {
        let list = try await get("settings/sendAs", [:])["sendAs"] as? [[String: Any]] ?? []
        return list.compactMap { item in
            guard let email = item["sendAsEmail"] as? String,
                  item["verificationStatus"] as? String ?? "accepted" == "accepted" || item["isPrimary"] as? Bool == true else { return nil }
            let signature = item["signature"] as? String
            return Alias(email: email, name: item["displayName"] as? String ?? "",
                         signature: signature?.isEmpty == false ? signature : nil, isDefault: item["isDefault"] as? Bool == true)
        }
    }

    /// Your labels (the ones you made), by name.
    func labels() async throws -> [GmailLabel] {
        let list = try await get("labels", [:])["labels"] as? [[String: Any]] ?? []
        return list.compactMap { item -> GmailLabel? in
            guard item["type"] as? String == "user", let id = item["id"] as? String, let name = item["name"] as? String else { return nil }
            return GmailLabel(id: id, name: name)
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Where Gmail's change history is now (a cheap marker to ask "what changed since?" from).
    func historyID() async throws -> String {
        try await get("profile", [:])["historyId"] as? String ?? ""
    }

    /// The conversations that changed since `historyID` (new mail, read, starred, archived…), and the new marker.
    /// Throws `historyExpired` if Gmail no longer has that far back (then do a full load).
    func changes(since historyID: String) async throws -> (threads: Set<String>, historyID: String) {
        var changed = Set<String>()
        var page: String?
        var latest = historyID
        repeat {
            var query = ["startHistoryId": historyID, "maxResults": "500"]
            if let page { query["pageToken"] = page }
            let json = try await get("history", query)
            for record in json["history"] as? [[String: Any]] ?? [] {
                for key in ["messages", "messagesAdded", "messagesDeleted", "labelsAdded", "labelsRemoved"] {
                    for item in record[key] as? [[String: Any]] ?? [] {
                        let message = (item["message"] as? [String: Any]) ?? item
                        if let thread = message["threadId"] as? String { changed.insert(thread) }
                    }
                }
            }
            latest = json["historyId"] as? String ?? latest
            page = json["nextPageToken"] as? String
        } while page != nil && changed.count < 200
        return (changed, latest)
    }

    enum GmailError: LocalizedError {
        case busy, historyExpired
        var errorDescription: String? { self == .busy ? "Gmail asked Dew Mail to slow down for a minute." : "History expired." }
    }

    // MARK: Requests

    private func get(_ path: String, _ query: [String: String], repeating: [String: [String]] = [:]) async throws -> [String: Any] {
        var parts = URLComponents(string: Self.base + path)!
        parts.queryItems = query.filter { repeating[$0.key] == nil }.map { URLQueryItem(name: $0.key, value: $0.value) }
            + repeating.flatMap { key, values in values.map { URLQueryItem(name: key, value: $0) } }
        return try await perform(URLRequest(url: parts.url!))
    }

    private func send(_ path: String, _ body: [String: Any]) async throws -> [String: Any] {
        var request = URLRequest(url: URL(string: Self.base + path)!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return try await perform(request)
    }

    private func perform(_ request: URLRequest) async throws -> [String: Any] {
        var request = request
        request.setValue("Bearer " + (try await auth.token()), forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.mail.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        guard (200..<300).contains(status) else {
            let message = ((json["error"] as? [String: Any])?["message"] as? String) ?? "Gmail error \(status)"
            if status == 429 || (status == 403 && message.localizedCaseInsensitiveContains("quota")) { throw GmailError.busy }
            if status == 404 && request.url?.path().hasSuffix("/history") == true { throw GmailError.historyExpired }
            throw GoogleAuth.AuthError.google(message)
        }
        return json
    }

    // MARK: Parsing

    private static func message(_ json: [String: Any], full: Bool, me: Set<String>) -> Message {
        let payload = json["payload"] as? [String: Any] ?? [:]
        let headers = Dictionary((payload["headers"] as? [[String: String]] ?? []).compactMap { header -> (String, String)? in
            guard let name = header["name"]?.lowercased(), let value = header["value"] else { return nil }
            return (name, value)
        }, uniquingKeysWith: { a, _ in a })
        let labels = json["labelIds"] as? [String] ?? []
        let from = person(headers["from"] ?? "")
        let millis = Double(json["internalDate"] as? String ?? "") ?? 0
        let snippet = decodeSnippet(json["snippet"] as? String ?? "")
        // Outlook's smileys: ":)" becomes a "J" in the Wingdings font, which only Windows draws as a face.
        let (html, smileys) = outlookSmileys(fixEmoji(full ? findPart(payload, "text/html") : nil))
        let id = json["id"] as? String ?? UUID().uuidString
        return Message(id: id, from: from,
                       to: (headers["to"] ?? "").split(separator: ",").map { person(String($0)) },
                       cc: headers["cc"].map { $0.split(separator: ",").map { person(String($0)) } },
                       date: Date(timeIntervalSince1970: millis / 1000),
                       body: full ? outlookSmileys(inText: bodyText(payload) ?? snippet, smileys) : snippet,
                       isFromMe: labels.contains("SENT") || me.contains(from.email.lowercased()),
                       subject: headers["subject"], html: html, messageID: headers["message-id"],
                       attachments: full ? attachments(in: payload, messageID: id) : [],
                       hasAttachments: (payload["mimeType"] as? String)?.lowercased() == "multipart/mixed",
                       calendar: full ? findPart(payload, "text/calendar") : nil,
                       unsubscribe: Unsubscribe(header: headers["list-unsubscribe"], post: headers["list-unsubscribe-post"]))
    }

    /// "Name <address>" or a bare address.
    static func person(_ text: String) -> Person {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if let open = trimmed.lastIndex(of: "<"), let close = trimmed.lastIndex(of: ">"), open < close {
            let name = trimmed[..<open].trimmingCharacters(in: CharacterSet(charactersIn: " \""))
            return Person(name: name, email: String(trimmed[trimmed.index(after: open)..<close]))
        }
        return Person(name: "", email: trimmed)
    }

    /// Every file in a message: parts with a file name, or pictures referenced by Content-ID.
    private static func attachments(in part: [String: Any], messageID: String) -> [MailAttachment] {
        var found: [MailAttachment] = []
        let body = part["body"] as? [String: Any] ?? [:]
        let name = part["filename"] as? String ?? ""
        let headers = (part["headers"] as? [[String: String]] ?? [])
        let contentID = headers.first { $0["name"]?.lowercased() == "content-id" }?["value"]?
            .trimmingCharacters(in: CharacterSet(charactersIn: "<> "))
        let attachmentID = body["attachmentId"] as? String
        let inline = (body["data"] as? String).flatMap(decodeData)
        if !name.isEmpty || (contentID != nil && (attachmentID != nil || inline != nil)), attachmentID != nil || inline != nil {
            found.append(MailAttachment(id: attachmentID ?? UUID().uuidString, messageID: messageID,
                                        name: name.isEmpty ? (contentID ?? "image") : name,
                                        type: (part["mimeType"] as? String ?? "application/octet-stream").lowercased(),
                                        size: body["size"] as? Int ?? inline?.count ?? 0, contentID: contentID, data: inline))
        }
        for child in part["parts"] as? [[String: Any]] ?? [] { found += attachments(in: child, messageID: messageID) }
        return found
    }

    /// A file's contents.
    func attachment(_ file: MailAttachment) async throws -> Data {
        if let data = file.data { return data }
        let json = try await get("messages/\(file.messageID)/attachments/\(file.id)", [:])
        guard let data = (json["data"] as? String).flatMap(Self.decodeData) else { throw GoogleAuth.AuthError.google("Couldn't download \(file.name).") }
        return data
    }

    private static func findPart(_ part: [String: Any], _ type: String) -> String? {
        if (part["mimeType"] as? String) == type, (part["filename"] as? String ?? "").isEmpty,   // not an attached .txt/.html
           let data = (part["body"] as? [String: Any])?["data"] as? String {
            return decode(data)
        }
        for child in part["parts"] as? [[String: Any]] ?? [] { if let text = findPart(child, type) { return text } }
        return nil
    }

    /// The readable text of a message: its plain-text part, else its HTML part with the markup taken out.
    private static func bodyText(_ part: [String: Any]) -> String? {
        if let plain = findPart(part, "text/plain"), !plain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            // Some programs leave HTML's codes in the plain text ("&nbsp;", "&#128522;" for 😊).
            return decodeEntities(plain)
        }
        return findPart(part, "text/html").map(stripHTML)
    }

    private static func decode(_ base64URL: String) -> String? {
        decodeData(base64URL).flatMap { String(data: $0, encoding: .utf8) ?? String(data: $0, encoding: .isoLatin1) }
    }

    private static func decodeData(_ base64URL: String) -> Data? {
        var text = base64URL.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while text.count % 4 != 0 { text += "=" }
        return Data(base64Encoded: text)
    }

    nonisolated static func stripHTML(_ html: String) -> String {
        var text = html.replacingOccurrences(of: "(?is)<(style|script|head)[^>]*>.*?</\\1>", with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: "(?i)<br\\s*/?>|</p>|</div>|</tr>|</h[1-6]>|</li>", with: "\n", options: .regularExpression)
        text = text.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        text = decodeEntities(text)
        text = text.replacingOccurrences(of: "[ \\t]+", with: " ", options: .regularExpression)
        return text.replacingOccurrences(of: "\\n\\s*\\n\\s*\\n+", with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// HTML's character codes turned back into characters, in one pass (so "&amp;lt;" is "&lt;", not "<"): named
    /// ones ("&nbsp;", "&rsquo;"…) and numbered ones, which is how many email programs write emoji ("&#128522;",
    /// "&#x1F60A;", or as two halves, "&#55357;&#56842;"). Codes it doesn't know are left as they are.
    nonisolated static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        let source = text as NSString
        var out = "", last = 0
        var pendingHigh: UInt32?   // the first half of an emoji written in two halves
        func flushHigh() {
            if pendingHigh != nil { out += "\u{FFFD}"; pendingHigh = nil }
        }
        for match in entityPattern.matches(in: text, range: NSRange(location: 0, length: source.length)) {
            let between = source.substring(with: NSRange(location: last, length: match.range.location - last))
            if !between.isEmpty { flushHigh(); out += between }
            last = match.range.location + match.range.length
            let code = source.substring(with: match.range(at: 1))
            if code.hasPrefix("#") {
                let digits = code.dropFirst()
                let value = digits.first == "x" || digits.first == "X" ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits)
                guard let value else { flushHigh(); out += source.substring(with: match.range); continue }
                if (0xD800...0xDBFF).contains(value) {
                    flushHigh()
                    pendingHigh = value
                } else if (0xDC00...0xDFFF).contains(value) {
                    if let high = pendingHigh, let scalar = Unicode.Scalar(0x10000 + ((high - 0xD800) << 10) + (value - 0xDC00)) {
                        out.unicodeScalars.append(scalar)
                    } else {
                        out += "\u{FFFD}"
                    }
                    pendingHigh = nil
                } else {
                    flushHigh()
                    // Windows-1252's codes for curly quotes and dashes, which some programs write as numbers.
                    let fixed = (0x80...0x9F).contains(value) ? cp1252[value] ?? value : value
                    if fixed == 0 { out += "\u{FFFD}" } else if let scalar = Unicode.Scalar(fixed) { out.unicodeScalars.append(scalar) } else { out += "\u{FFFD}" }
                }
            } else {
                flushHigh()
                out += namedEntities[code] ?? namedEntities[code.lowercased()].flatMap { code.count > 2 ? $0 : nil } ?? source.substring(with: match.range)
            }
        }
        flushHigh()
        if last < source.length { out += source.substring(from: last) }
        return out
    }

    nonisolated private static let entityPattern = try! NSRegularExpression(pattern: "&(#[0-9]{1,7}|#[xX][0-9A-Fa-f]{1,6}|[A-Za-z][A-Za-z0-9]{1,31});")

    nonisolated private static let cp1252: [UInt32: UInt32] = [0x80: 0x20AC, 0x82: 0x201A, 0x83: 0x0192, 0x84: 0x201E, 0x85: 0x2026, 0x86: 0x2020,
        0x87: 0x2021, 0x88: 0x02C6, 0x89: 0x2030, 0x8A: 0x0160, 0x8B: 0x2039, 0x8C: 0x0152, 0x8E: 0x017D, 0x91: 0x2018, 0x92: 0x2019,
        0x93: 0x201C, 0x94: 0x201D, 0x95: 0x2022, 0x96: 0x2013, 0x97: 0x2014, 0x98: 0x02DC, 0x99: 0x2122, 0x9A: 0x0161, 0x9B: 0x203A,
        0x9C: 0x0153, 0x9E: 0x017E, 0x9F: 0x0178]

    nonisolated private static let namedEntities: [String: String] = [
        "nbsp": " ", "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'",
        "rsquo": "’", "lsquo": "‘", "rdquo": "”", "ldquo": "“", "sbquo": "‚", "bdquo": "„", "prime": "′", "Prime": "″",
        "ndash": "–", "mdash": "—", "hellip": "…", "bull": "•", "middot": "·", "laquo": "«", "raquo": "»", "lsaquo": "‹", "rsaquo": "›",
        "pound": "£", "euro": "€", "cent": "¢", "yen": "¥", "dollar": "$", "copy": "©", "reg": "®", "trade": "™", "deg": "°",
        "times": "×", "divide": "÷", "plusmn": "±", "frac12": "½", "frac14": "¼", "frac34": "¾", "sup2": "²", "sup3": "³",
        "micro": "µ", "para": "¶", "sect": "§", "dagger": "†", "Dagger": "‡", "permil": "‰", "iexcl": "¡", "iquest": "¿",
        "larr": "←", "rarr": "→", "uarr": "↑", "darr": "↓", "harr": "↔", "check": "✓", "hearts": "♥", "star": "☆", "starf": "★",
        "zwj": "\u{200D}", "zwnj": "\u{200C}", "shy": "\u{00AD}", "ensp": "\u{2002}", "emsp": "\u{2003}", "thinsp": "\u{2009}",
        "lrm": "\u{200E}", "rlm": "\u{200F}",
        "agrave": "à", "aacute": "á", "acirc": "â", "atilde": "ã", "auml": "ä", "aring": "å", "aelig": "æ", "ccedil": "ç",
        "egrave": "è", "eacute": "é", "ecirc": "ê", "euml": "ë", "igrave": "ì", "iacute": "í", "icirc": "î", "iuml": "ï",
        "ntilde": "ñ", "ograve": "ò", "oacute": "ó", "ocirc": "ô", "otilde": "õ", "ouml": "ö", "oslash": "ø", "ugrave": "ù",
        "uacute": "ú", "ucirc": "û", "uuml": "ü", "yacute": "ý", "yuml": "ÿ", "szlig": "ß",
        "Agrave": "À", "Aacute": "Á", "Acirc": "Â", "Atilde": "Ã", "Auml": "Ä", "Aring": "Å", "AElig": "Æ", "Ccedil": "Ç",
        "Egrave": "È", "Eacute": "É", "Ecirc": "Ê", "Euml": "Ë", "Igrave": "Ì", "Iacute": "Í", "Icirc": "Î", "Iuml": "Ï",
        "Ntilde": "Ñ", "Ograve": "Ò", "Oacute": "Ó", "Ocirc": "Ô", "Otilde": "Õ", "Ouml": "Ö", "Oslash": "Ø", "Ugrave": "Ù",
        "Uacute": "Ú", "Ucirc": "Û", "Uuml": "Ü", "Yacute": "Ý"]

    /// Emoji in an HTML email, ready to show (as Dew Mail for Windows does): Outlook's written in two halves joined into
    /// one, and Gmail's sent as pictures turned back into the emoji.
    nonisolated static func fixEmoji(_ html: String?) -> String? {
        guard var html else { return nil }
        if html.contains("&#") { html = joinHalves(html) }
        if html.range(of: "<img", options: .caseInsensitive) != nil { html = emojiFromImages(html) }
        return html
    }

    /// Outlook writes an emoji in HTML as the two halves of the character in separate codes ("&#55357;&#56911;"),
    /// which a browser can't show one at a time (each becomes �): joined into one code, as Gmail does.
    nonisolated private static func joinHalves(_ html: String) -> String {
        replacing(surrogatePairPattern, in: html) { html, match in
            func value(_ i: Int) -> UInt32? {
                let code = html.substring(with: match.range(at: i))
                return code.lowercased().hasPrefix("x") ? UInt32(code.dropFirst(), radix: 16) : UInt32(code)
            }
            guard let high = value(1), let low = value(2), (0xD800...0xDBFF).contains(high), (0xDC00...0xDFFF).contains(low) else { return nil }
            return String(format: "&#x%X;", 0x10000 + ((high - 0xD800) << 10) + (low - 0xDC00))
        }
    }

    /// Gmail (and Yahoo and others) put an emoji in an HTML email as a little picture from their servers, with the
    /// emoji as its alt text. Remote pictures can wait until you allow them, and the emoji would vanish with them, so
    /// each becomes the emoji character again: it shows straight away, in Apple's emoji, and nothing is fetched.
    nonisolated private static func emojiFromImages(_ html: String) -> String {
        replacing(imageTagPattern, in: html) { html, match in
            let tag = html.substring(with: match.range)
            var emoji = attribute(tag, "data-emoji")
            if emoji == nil {
                // No data-emoji: only an emoji site's picture whose alt text is itself an emoji.
                guard attribute(tag, "src")?.range(of: "emoji", options: .caseInsensitive) != nil else { return nil }
                emoji = attribute(tag, "alt")
            }
            guard let emoji, looksLikeEmoji(emoji) else { return nil }
            return "<span class=\"dm-emoji\">" + escapeHTML(emoji) + "</span>"
        }
    }

    nonisolated private static func attribute(_ tag: String, _ name: String) -> String? {
        let pattern = "\\s" + NSRegularExpression.escapedPattern(for: name) + #"\s*=\s*("([^"]*)"|'([^']*)'|([^\s>]+))"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
              let match = regex.firstMatch(in: tag, range: NSRange(location: 0, length: (tag as NSString).length)) else { return nil }
        for group in 2...4 where match.range(at: group).location != NSNotFound {
            return decodeEntities((tag as NSString).substring(with: match.range(at: group))).trimmingCharacters(in: .whitespaces)
        }
        return nil
    }

    /// A few characters, none of them letters or digits (so a picture's ordinary alt text is never shown instead).
    nonisolated private static func looksLikeEmoji(_ text: String) -> Bool {
        let units = text.utf16
        return (1...16).contains(units.count) && !text.unicodeScalars.contains { CharacterSet.alphanumerics.contains($0) }
            && units.contains { UTF16.isLeadSurrogate($0) || $0 > 0x2000 }
    }

    nonisolated private static func escapeHTML(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }

    /// Each match replaced by what `with` gives (nil leaves it as it was).
    nonisolated private static func replacing(_ regex: NSRegularExpression, in text: String,
                                              with: (NSString, NSTextCheckingResult) -> String?) -> String {
        let source = text as NSString
        var out = "", last = 0
        for match in regex.matches(in: text, range: NSRange(location: 0, length: source.length)) {
            guard let replacement = with(source, match) else { continue }
            out += source.substring(with: NSRange(location: last, length: match.range.location - last)) + replacement
            last = match.range.location + match.range.length
        }
        return last == 0 ? text : out + source.substring(from: last)
    }

    nonisolated private static let surrogatePairPattern = try! NSRegularExpression(pattern: "&#(x[0-9a-f]{4}|[0-9]{5});&#(x[0-9a-f]{4}|[0-9]{5});", options: .caseInsensitive)
    nonisolated private static let imageTagPattern = try! NSRegularExpression(pattern: "<img\\b[^>]*>", options: .caseInsensitive)

    /// Outlook writes ":)", ":|" and ":(" as "J", "K" and "L" in the Wingdings font (Windows draws them as faces;
    /// everything else shows the letters). The HTML with those turned into ☺, 😐 and ☹, and the ones it found, in order.
    nonisolated static func outlookSmileys(_ html: String?) -> (String?, [Character]) {
        guard let html, html.range(of: "wingdings", options: .caseInsensitive) != nil else { return (html, []) }
        let source = html as NSString
        var out = "", last = 0, found: [Character] = []
        for match in wingdingsPattern.matches(in: html, range: NSRange(location: 0, length: source.length)) {
            let letter = source.substring(with: match.range(at: 2))
            guard let face = wingdingsFace(letter) else { continue }
            out += source.substring(with: NSRange(location: last, length: match.range.location - last))
            out += source.substring(with: match.range(at: 1)).replacingOccurrences(of: "wingdings", with: "inherit", options: .caseInsensitive)
                + String(face) + source.substring(with: match.range(at: 3))
            last = match.range.location + match.range.length
            found.append(face)
        }
        return (out + source.substring(from: last), found)
    }

    /// The same smileys in the plain-text copy, where Outlook leaves a bare "J": only as many as the HTML had, and
    /// only a J, K or L standing on its own.
    nonisolated static func outlookSmileys(inText text: String, _ smileys: [Character]) -> String {
        guard !smileys.isEmpty else { return text }
        var remaining = smileys[...], out = text
        let source = text as NSString
        var replacements: [(NSRange, String)] = []
        for match in loneLetterPattern.matches(in: text, range: NSRange(location: 0, length: source.length)) {
            guard let next = remaining.first, wingdingsFace(source.substring(with: match.range)) == next else { continue }
            replacements.append((match.range, String(next)))
            remaining = remaining.dropFirst()
        }
        for (range, face) in replacements.reversed() { out = (out as NSString).replacingCharacters(in: range, with: face) }
        return out
    }

    nonisolated private static func wingdingsFace(_ letter: String) -> Character? {
        switch letter {
        case "J", "&#74;", "&#x4A;", "&#x4a;": "☺"
        case "K", "&#75;", "&#x4B;", "&#x4b;": "😐"
        case "L", "&#76;", "&#x4C;", "&#x4c;": "☹"
        default: nil
        }
    }

    /// A span or font tag in Wingdings holding just J, K or L: `<span style="font-family:Wingdings">J</span>`.
    nonisolated private static let wingdingsPattern = try! NSRegularExpression(
        pattern: #"(<(?:span|font)\b[^>]*wingdings[^>]*>)\s*(J|K|L|&#7[4-6];|&#x4[ABCabc];)\s*(</(?:span|font)>)"#,
        options: [.caseInsensitive])
    nonisolated private static let loneLetterPattern = try! NSRegularExpression(pattern: #"(?<![\p{L}\p{N}.'’-])[JKL](?![\p{L}\p{N}'’-])"#)

    /// Gmail's preview line: HTML-escaped, sometimes twice ("&amp;#128522;"), so undone until it stops changing.
    nonisolated static func decodeSnippet(_ text: String) -> String {
        var out = text
        for _ in 0..<2 {
            let next = decodeEntities(out)
            if next == out { break }
            out = next
        }
        return out
    }
}
