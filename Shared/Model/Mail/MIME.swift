import Foundation

/// One part of an email as it arrives over IMAP: its headers, and either its body or the parts inside it.
struct MIMEPart: Sendable {
    /// Unfolded, still encoded (`=?utf-8?B?…?=`), names as written.
    var headers: [(name: String, value: String)] = []
    /// Still transfer-encoded (base64, quoted-printable).
    var body = Data()
    var parts: [MIMEPart] = []

    func header(_ name: String) -> String? {
        headers.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value
    }
    /// Read as text, with any `=?…?=` words decoded.
    func decodedHeader(_ name: String) -> String? { header(name).map(MIME.decodeHeader) }

    /// "text/html", lower case; "text/plain" when there's none.
    var type: String {
        MIME.value(header("Content-Type") ?? "").lowercased().ifEmpty("text/plain")
    }
    var typeParameters: [String: String] { MIME.parameters(header("Content-Type") ?? "") }
    var dispositionParameters: [String: String] { MIME.parameters(header("Content-Disposition") ?? "") }
    var isAttachmentDisposition: Bool { MIME.value(header("Content-Disposition") ?? "").lowercased() == "attachment" }
    var fileName: String? {
        (dispositionParameters["filename"] ?? typeParameters["name"]).map(MIME.decodeHeader).flatMap { $0.isEmpty ? nil : $0 }
    }
    var contentID: String? {
        header("Content-ID")?.trimmingCharacters(in: CharacterSet(charactersIn: "<> \t"))
    }

    /// The body with its transfer encoding undone.
    var decoded: Data {
        switch MIME.value(header("Content-Transfer-Encoding") ?? "").lowercased() {
        case "base64": MIME.base64(body)
        case "quoted-printable": MIME.quotedPrintable(body)
        default: body
        }
    }

    /// The body as text, in its character set.
    var text: String { MIME.string(decoded, charset: typeParameters["charset"]) }

    /// Every part, this one first, depth first.
    var all: [MIMEPart] { [self] + parts.flatMap(\.all) }
}

enum MIME {
    // MARK: Parsing

    /// A whole email (or as much of it as arrived: a cut-off one still gives what it has).
    static func parse(_ data: Data) -> MIMEPart {
        let bytes = [UInt8](data)
        let (headerEnd, bodyStart) = headerBoundary(bytes)
        var part = MIMEPart()
        part.headers = headers(Data(bytes[0..<headerEnd]))
        part.body = bodyStart < bytes.count ? Data(bytes[bodyStart...]) : Data()
        if part.type.hasPrefix("multipart/"), let boundary = part.typeParameters["boundary"], !boundary.isEmpty {
            part.parts = split(part.body, boundary: boundary).map(parse)
        } else if part.type == "message/rfc822", !part.isAttachmentDisposition {
            part.parts = [parse(part.decoded)]
        }
        return part
    }

    /// Just the headers (a reply to `BODY.PEEK[HEADER]`).
    static func headers(_ data: Data) -> [(name: String, value: String)] {
        let text = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
        var out: [(name: String, value: String)] = []
        for line in text.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" || $0 == "\r\n" }) {
            let line = line.hasSuffix("\r") ? line.dropLast() : line
            if let first = line.first, first == " " || first == "\t" {
                // A folded line carries on the one before.
                if !out.isEmpty { out[out.count - 1].value += " " + line.trimmingCharacters(in: .whitespaces) }
            } else if let colon = line.firstIndex(of: ":") {
                out.append((String(line[..<colon]).trimmingCharacters(in: .whitespaces),
                            String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)))
            }
        }
        return out
    }

    /// Where the headers end and the body starts (after the first blank line).
    private static func headerBoundary(_ bytes: [UInt8]) -> (Int, Int) {
        var i = 0
        while i < bytes.count {
            if bytes[i] == 10 {
                if i + 1 < bytes.count, bytes[i + 1] == 10 { return (i, i + 2) }
                if i + 2 < bytes.count, bytes[i + 1] == 13, bytes[i + 2] == 10 { return (i, i + 3) }
            }
            i += 1
        }
        return (bytes.count, bytes.count)
    }

    /// A multipart body's parts, between its "--boundary" lines.
    private static func split(_ body: Data, boundary: String) -> [Data] {
        let bytes = [UInt8](body)
        let marker = [UInt8](("--" + boundary).utf8)
        var parts: [Data] = []
        var start: Int?
        var lineStart = 0
        while lineStart <= bytes.count {
            var lineEnd = lineStart
            while lineEnd < bytes.count, bytes[lineEnd] != 10 { lineEnd += 1 }
            let isMarker = lineEnd - lineStart >= marker.count && Array(bytes[lineStart..<(lineStart + marker.count)]) == marker
            if isMarker {
                if let start {
                    // The line break before the marker belongs to the marker.
                    var end = lineStart
                    if end > start, bytes[end - 1] == 10 { end -= 1 }
                    if end > start, bytes[end - 1] == 13 { end -= 1 }
                    parts.append(Data(bytes[start..<max(start, end)]))
                }
                let rest = bytes[(lineStart + marker.count)..<lineEnd]
                if rest.starts(with: [45, 45]) { return parts }   // "--boundary--": the end
                start = min(lineEnd + 1, bytes.count)
            }
            if lineEnd >= bytes.count { break }
            lineStart = lineEnd + 1
        }
        // Cut off before the closing marker: keep what there is.
        if let start, start < bytes.count { parts.append(Data(bytes[start...])) }
        return parts
    }

    // MARK: Header values

    /// "text/html; charset=utf-8" → "text/html".
    static func value(_ header: String) -> String {
        String(header.prefix { $0 != ";" }).trimmingCharacters(in: .whitespaces)
    }

    /// A header's `; name=value` parameters, names in lower case; RFC 2231's `name*=utf-8''…` and
    /// `name*0*=…; name*1*=…` put back together and decoded.
    static func parameters(_ header: String) -> [String: String] {
        var plain: [String: String] = [:]
        var pieces: [String: [(Int, String, Bool)]] = [:]
        var rest = Substring(header)
        guard let semicolon = rest.firstIndex(of: ";") else { return [:] }
        rest = rest[rest.index(after: semicolon)...]
        while !rest.isEmpty {
            rest = rest.drop { $0 == " " || $0 == "\t" || $0 == ";" }
            guard let equals = rest.firstIndex(of: "=") else { break }
            let name = rest[..<equals].trimmingCharacters(in: .whitespaces).lowercased()
            rest = rest[rest.index(after: equals)...].drop { $0 == " " }
            var value = ""
            if rest.first == "\"" {
                rest = rest.dropFirst()
                while let character = rest.first, character != "\"" {
                    if character == "\\", rest.count > 1 { rest = rest.dropFirst() }
                    value.append(rest.first!)
                    rest = rest.dropFirst()
                }
                rest = rest.dropFirst()
            } else {
                value = String(rest.prefix { $0 != ";" }).trimmingCharacters(in: .whitespaces)
                rest = rest.drop { $0 != ";" }
            }
            if let star = name.firstIndex(of: "*") {
                let base = String(name[..<star])
                let tail = name[name.index(after: star)...]
                let encoded = tail.hasSuffix("*") || tail.isEmpty
                let index = Int(tail.trimmingCharacters(in: CharacterSet(charactersIn: "*"))) ?? 0
                pieces[base, default: []].append((index, value, encoded))
            } else {
                plain[name] = value
            }
        }
        for (name, parts) in pieces {
            let sorted = parts.sorted { $0.0 < $1.0 }
            var charset = "utf-8"
            var bytes = Data()
            for (position, (_, value, encoded)) in sorted.enumerated() {
                var value = value
                if encoded, position == 0 {
                    // charset'language'text
                    let fields = value.split(separator: "'", maxSplits: 2, omittingEmptySubsequences: false)
                    if fields.count == 3 { charset = String(fields[0]).ifEmpty("utf-8"); value = String(fields[2]) }
                }
                bytes.append(encoded ? percentDecoded(value) : Data(value.utf8))
            }
            plain[name] = string(bytes, charset: charset)
        }
        return plain
    }

    private static func percentDecoded(_ text: String) -> Data {
        var out = Data()
        var bytes = text.utf8.makeIterator()
        while let byte = bytes.next() {
            if byte == UInt8(ascii: "%"), let high = bytes.next(), let low = bytes.next(),
               let value = UInt8(String(decoding: [high, low], as: UTF8.self), radix: 16) {
                out.append(value)
            } else { out.append(byte) }
        }
        return out
    }

    /// RFC 2047: `=?utf-8?B?8J+Yig==?=` and `=?iso-8859-1?Q?caf=E9?=` back into text. Spaces between two encoded
    /// words don't count, and an emoji split across two words is joined before it's read.
    static func decodeHeader(_ text: String) -> String {
        guard text.contains("=?") else { return text }
        let pattern = encodedWordPattern
        let ns = text as NSString
        let matches = pattern.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return text }
        var out = ""
        var cursor = 0
        var pending: (charset: String, bytes: Data)?
        func flush() {
            if let pending { out += string(pending.bytes, charset: pending.charset) }
            pending = nil
        }
        for match in matches {
            let between = ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            if !(pending != nil && between.allSatisfy(\.isWhitespace)) {
                flush()
                out += between
            }
            let charset = ns.substring(with: match.range(at: 1)).split(separator: "*").first.map(String.init) ?? "utf-8"
            let encoding = ns.substring(with: match.range(at: 2)).uppercased()
            let payload = ns.substring(with: match.range(at: 3))
            let bytes = encoding == "B" ? base64(Data(payload.utf8))
                : quotedPrintable(Data(payload.replacingOccurrences(of: "_", with: " ").utf8))
            if let current = pending, current.charset.lowercased() == charset.lowercased() {
                pending?.bytes.append(bytes)
            } else {
                flush()
                pending = (charset, bytes)
            }
            cursor = match.range.location + match.range.length
        }
        flush()
        out += ns.substring(from: cursor)
        return out
    }

    nonisolated private static let encodedWordPattern = try! NSRegularExpression(pattern: "=\\?([^?\\s]+)\\?([BbQq])\\?([^?\\s]*)\\?=")

    /// "Name <a@b.com>, "Smith, Jo" <c@d.com>, e@f.com" → people. Commas inside quotes or angle brackets don't split.
    static func addresses(_ header: String?) -> [Person] {
        guard let header, !header.trimmingCharacters(in: .whitespaces).isEmpty else { return [] }
        var people: [Person] = []
        var current = ""
        var quoted = false
        var angle = false
        var escaped = false
        for character in header {
            if escaped { current.append(character); escaped = false; continue }
            switch character {
            case "\\" where quoted: escaped = true; continue
            case "\"": quoted.toggle()
            case "<" where !quoted: angle = true
            case ">" where !quoted: angle = false
            case ",", ";":
                if !quoted && !angle {
                    if let person = person(current) { people.append(person) }
                    current = ""
                    continue
                }
            default: break
            }
            current.append(character)
        }
        if let person = person(current) { people.append(person) }
        return people
    }

    static func person(_ text: String) -> Person? {
        var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Group syntax ("undisclosed-recipients:;") has no one in it.
        if let colon = trimmed.firstIndex(of: ":"), !trimmed.contains("<"), !trimmed.contains("@") || trimmed.hasSuffix(":") {
            trimmed = String(trimmed[trimmed.index(after: colon)...])
        }
        guard !trimmed.isEmpty else { return nil }
        if let open = trimmed.lastIndex(of: "<"), let close = trimmed.lastIndex(of: ">"), open < close {
            let name = decodeHeader(String(trimmed[..<open]).trimmingCharacters(in: CharacterSet(charactersIn: " \t\"")))
            let email = String(trimmed[trimmed.index(after: open)..<close]).trimmingCharacters(in: .whitespaces)
            return email.isEmpty ? nil : Person(name: name.replacingOccurrences(of: "\\\"", with: "\""), email: email)
        }
        // "a@b.com (Name)", the old way.
        if let open = trimmed.firstIndex(of: "("), trimmed.hasSuffix(")") {
            let email = trimmed[..<open].trimmingCharacters(in: .whitespaces)
            let name = decodeHeader(String(trimmed[trimmed.index(after: open)..<trimmed.index(before: trimmed.endIndex)]))
            return Person(name: name, email: email)
        }
        guard trimmed.contains("@") else { return nil }
        return Person(name: "", email: trimmed)
    }

    /// A Date header ("Tue, 10 Dec 2026 09:41:00 +0000", with or without the day name, seconds, or a "(GMT)" after).
    static func date(_ header: String?) -> Date? {
        guard var text = header?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return nil }
        if let paren = text.firstIndex(of: "(") { text = String(text[..<paren]).trimmingCharacters(in: .whitespaces) }
        if let comma = text.firstIndex(of: ",") { text = String(text[text.index(after: comma)...]).trimmingCharacters(in: .whitespaces) }
        text = text.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        for formatter in dateFormatters {
            if let date = formatter.date(from: text) { return date }
        }
        return nil
    }

    /// One formatter per format, never changed once made, so dates can be read from any thread at once.
    private static let dateFormatters: [DateFormatter] =
        ["d MMM yyyy HH:mm:ss Z", "d MMM yyyy HH:mm Z", "d MMM yy HH:mm:ss Z", "d MMM yyyy HH:mm:ss z", "d MMM yyyy HH:mm z"].map { format in
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(identifier: "UTC")
            formatter.dateFormat = format
            return formatter
        }

    /// Message-ID-style lists ("<a@b> <c@d>") → the IDs, with their angle brackets.
    static func messageIDs(_ header: String?) -> [String] {
        guard let header else { return [] }
        var ids: [String] = []
        var rest = Substring(header)
        while let open = rest.firstIndex(of: "<"), let close = rest[open...].firstIndex(of: ">") {
            ids.append(String(rest[open...close]))
            rest = rest[rest.index(after: close)...]
        }
        return ids
    }

    // MARK: Encodings

    static func base64(_ data: Data) -> Data {
        Data(base64Encoded: data, options: .ignoreUnknownCharacters)
            ?? Data(base64Encoded: trimmedToQuads(data), options: .ignoreUnknownCharacters) ?? Data()
    }

    /// A cut-off base64 body: whole groups of four only.
    private static func trimmedToQuads(_ data: Data) -> Data {
        let clean = data.filter { byte in
            (65...90).contains(byte) || (97...122).contains(byte) || (48...57).contains(byte) || byte == 43 || byte == 47 || byte == 61
        }
        return Data(clean.prefix(clean.count / 4 * 4))
    }

    static func quotedPrintable(_ data: Data) -> Data {
        let bytes = [UInt8](data)
        var out = Data(capacity: bytes.count)
        var i = 0
        func hex(_ byte: UInt8) -> UInt8? {
            switch byte {
            case 48...57: byte - 48
            case 65...70: byte - 55
            case 97...102: byte - 87
            default: nil
            }
        }
        while i < bytes.count {
            let byte = bytes[i]
            if byte == UInt8(ascii: "=") {
                if i + 1 < bytes.count, bytes[i + 1] == 10 { i += 2; continue }                  // soft break
                if i + 2 < bytes.count, bytes[i + 1] == 13, bytes[i + 2] == 10 { i += 3; continue }
                if i + 2 < bytes.count, let high = hex(bytes[i + 1]), let low = hex(bytes[i + 2]) {
                    out.append(high << 4 | low)
                    i += 3
                    continue
                }
            }
            out.append(byte)
            i += 1
        }
        return out
    }

    /// Bytes as text in the named character set (UTF-8 if it's unknown or wrong, then Latin-1, which can't fail).
    static func string(_ data: Data, charset: String?) -> String {
        if let charset {
            let name = charset.trimmingCharacters(in: CharacterSet(charactersIn: "\" ")).lowercased()
            let cf = CFStringConvertIANACharSetNameToEncoding(name as CFString)
            if cf != kCFStringEncodingInvalidId {
                var encoding = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
                // Emails that say Latin-1 are nearly always really Windows-1252 (curly quotes, €).
                if encoding == .isoLatin1 || name == "us-ascii" || name == "ascii" { encoding = .windowsCP1252 }
                if encoding != .windowsCP1252 || String(data: data, encoding: .utf8) == nil,
                   let text = String(data: data, encoding: encoding) { return text }
            }
        }
        return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .windowsCP1252)
            ?? String(decoding: data, as: UTF8.self)
    }

    // MARK: Into Dew Mail's messages

    /// The parts that make up what you read, and the files.
    struct Contents {
        var plain: String?
        var html: String?
        var calendar: String?
        var attachments: [MailAttachment] = []
    }

    static func contents(_ root: MIMEPart, messageID: String) -> Contents {
        var out = Contents()
        var index = 0
        func walk(_ part: MIMEPart, inAlternative: Bool) {
            index += 1
            let type = part.type
            if type.hasPrefix("multipart/") {
                for child in part.parts { walk(child, inAlternative: type == "multipart/alternative") }
                return
            }
            if type == "message/rfc822", let inner = part.parts.first, !part.isAttachmentDisposition {
                walk(inner, inAlternative: false)
                return
            }
            let name = part.fileName
            let isFile = part.isAttachmentDisposition || (name != nil && !(type == "text/plain" || type == "text/html"))
                || (part.contentID != nil && !type.hasPrefix("text/"))
            if !isFile {
                if type == "text/plain", out.plain == nil { out.plain = part.text; return }
                if type == "text/html", out.html == nil { out.html = part.text; return }
                if type == "text/calendar", out.calendar == nil { out.calendar = part.text; return }
            }
            guard isFile || type.hasPrefix("image/") || type.hasPrefix("application/") else { return }
            let data = part.decoded
            out.attachments.append(MailAttachment(id: "\(messageID)#\(index)", messageID: messageID,
                                                  name: name ?? part.contentID ?? "Attachment",
                                                  type: type, size: data.count, contentID: part.contentID, data: data))
        }
        walk(root, inAlternative: false)
        return out
    }

    /// A Dew Mail message from a whole email (or only its headers and the start of its text, for the list).
    static func message(_ root: MIMEPart, id: String, full: Bool, me: Set<String>, isSent: Bool, fallbackDate: Date?) -> Message {
        let from = addresses(root.header("From")).first ?? Person(name: "", email: "")
        let contents = Self.contents(root, messageID: id)
        let (html, smileys) = GmailAPI.outlookSmileys(GmailAPI.fixEmoji(contents.html))
        let readable: String = {
            if let plain = contents.plain, !plain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return GmailAPI.decodeEntities(plain)
            }
            // A preview can stop part-way through the page's styles: what's left of them isn't text.
            let html = full ? contents.html : contents.html?.replacingOccurrences(of: "(?is)<(style|script|head)\\b(?!.*</\\1>).*", with: "",
                                                                                  options: .regularExpression)
            return html.map(GmailAPI.stripHTML) ?? ""
        }()
        let body = full ? GmailAPI.outlookSmileys(inText: readable, smileys) : snippet(readable)
        return Message(id: id, from: from,
                       to: addresses(root.header("To")),
                       cc: root.header("Cc").map { addresses($0) },
                       date: date(root.header("Date")) ?? fallbackDate ?? .now,
                       body: body,
                       isFromMe: isSent || me.contains(from.email.lowercased()),
                       subject: root.decodedHeader("Subject"),
                       html: full ? html : nil,
                       messageID: root.header("Message-ID")?.trimmingCharacters(in: .whitespaces),
                       attachments: full ? contents.attachments : [],
                       hasAttachments: root.type == "multipart/mixed" || contents.attachments.contains { $0.contentID == nil },
                       calendar: full ? contents.calendar : nil,
                       unsubscribe: Unsubscribe(header: root.header("List-Unsubscribe"), post: root.header("List-Unsubscribe-Post")))
    }

    /// The start of an email's text, on one line, as the list shows it.
    static func snippet(_ text: String) -> String {
        let lines = text.split(whereSeparator: \.isNewline).filter { !$0.hasPrefix(">") }
        let joined = lines.joined(separator: " ").replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        return String(joined.trimmingCharacters(in: .whitespaces).prefix(200))
    }
}

extension String {
    fileprivate func ifEmpty(_ fallback: String) -> String { isEmpty ? fallback : self }
}
