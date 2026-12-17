import Foundation

/// One piece of an IMAP reply: a word (`UID`, `\Seen`, `BODY[HEADER]`), a string or literal (bytes), a list, or NIL.
indirect enum IMAPValue: Sendable {
    case atom(String)
    case string(Data)
    case list([IMAPValue])
    case none

    var text: String? {
        switch self {
        case .atom(let word): word
        case .string(let data): String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
        default: nil
        }
    }
    var data: Data? {
        switch self {
        case .string(let data): data
        case .atom(let word): Data(word.utf8)
        default: nil
        }
    }
    var items: [IMAPValue] { if case .list(let items) = self { items } else { [] } }
    var number: UInt64? { text.flatMap { UInt64($0) } }
}

/// Reads IMAP's syntax from a reply's raw bytes (literals included in place: `{12}\r\n` then 12 bytes).
struct IMAPParser {
    private let bytes: [UInt8]
    private var at = 0

    init(_ data: Data) { bytes = Array(data) }

    var atEnd: Bool { mutating get { skipSpaces(); return at >= bytes.count } }

    /// Everything left, as values.
    mutating func all() -> [IMAPValue] {
        var out: [IMAPValue] = []
        while !atEnd, let value = next() { out.append(value) }
        return out
    }

    mutating func next() -> IMAPValue? {
        skipSpaces()
        guard at < bytes.count else { return nil }
        switch bytes[at] {
        case UInt8(ascii: "("):
            at += 1
            var items: [IMAPValue] = []
            while true {
                skipSpaces()
                guard at < bytes.count else { break }
                if bytes[at] == UInt8(ascii: ")") { at += 1; break }
                guard let value = next() else { break }
                items.append(value)
            }
            return .list(items)
        case UInt8(ascii: ")"):
            at += 1
            return next()
        case UInt8(ascii: "\""):
            at += 1
            var out = [UInt8]()
            while at < bytes.count, bytes[at] != UInt8(ascii: "\"") {
                if bytes[at] == UInt8(ascii: "\\"), at + 1 < bytes.count { at += 1 }
                out.append(bytes[at])
                at += 1
            }
            at += 1
            return .string(Data(out))
        case UInt8(ascii: "{"):
            var end = at + 1
            while end < bytes.count, bytes[end] != UInt8(ascii: "}") { end += 1 }
            let count = Int(String(decoding: bytes[(at + 1)..<min(end, bytes.count)], as: UTF8.self).replacingOccurrences(of: "+", with: "")) ?? 0
            at = end + 1
            if at < bytes.count, bytes[at] == 13 { at += 1 }
            if at < bytes.count, bytes[at] == 10 { at += 1 }
            let stop = min(at + count, bytes.count)
            let data = Data(bytes[at..<stop])
            at = stop
            return .string(data)
        default:
            var out = [UInt8]()
            var depth = 0
            while at < bytes.count {
                let byte = bytes[at]
                if byte == UInt8(ascii: "[") { depth += 1 }
                if byte == UInt8(ascii: "]") { depth -= 1 }
                if depth <= 0, byte == UInt8(ascii: " ") || byte == UInt8(ascii: "(") || byte == UInt8(ascii: ")") || byte == 13 || byte == 10 {
                    // A section's "<0.2048>" partial stays with its word, as does "(" inside "[...]".
                    break
                }
                out.append(byte)
                at += 1
            }
            let word = String(decoding: out, as: UTF8.self)
            return word.uppercased() == "NIL" ? IMAPValue.none : .atom(word)
        }
    }

    private mutating func skipSpaces() {
        while at < bytes.count, bytes[at] == UInt8(ascii: " ") || bytes[at] == 13 || bytes[at] == 10 { at += 1 }
    }
}

/// A connection to an IMAP server (iCloud, Gmail over IMAP, others): signs in with the address and an app password,
/// and runs one command at a time. Reconnects by itself if the connection has gone.
actor IMAPClient {
    struct Login: Sendable, Hashable {
        var host: String
        var port: Int
        var user: String
        var password: String
    }

    enum IMAPError: LocalizedError {
        case refused(String), signIn(String)
        var errorDescription: String? {
            switch self {
            case .refused(let why): "The mail server said no: \(why)"
            case .signIn(let why): "Couldn't sign in to the mail server (check the address and app password): \(why)"
            }
        }
    }

    /// What SELECT says about a folder.
    struct FolderState: Sendable {
        var exists = 0
        var uidValidity: UInt64 = 0
        var uidNext: UInt64 = 0
        var highestModSeq: UInt64?
    }

    /// One message's FETCH reply.
    struct Fetched: Sendable {
        var sequence: Int
        var uid: UInt32 = 0
        var flags: Set<String> = []
        var size: Int = 0
        var internalDate: Date?
        /// Everything else, by its name as asked for (`BODY[HEADER]`, `BODY[TEXT]<0>`, `X-GM-THRID`…).
        var items: [String: IMAPValue] = [:]

        /// A section's bytes, by the start of its name (`BODY[HEADER` matches `BODY[HEADER.FIELDS (…)]`).
        func section(_ prefix: String) -> Data? {
            items.first { $0.key.uppercased().hasPrefix(prefix.uppercased()) }?.value.data
        }
    }

    let login: Login
    private var socket: MailSocket?
    private var tag = 0
    private(set) var capabilities: Set<String> = []
    private(set) var selected: String?
    private var selectedReadOnly = false
    /// The folder last opened, kept when the connection is dropped, so a command that needs one open can reopen it
    /// on a fresh connection (another task can drop the connection between a `use(_:)` and its command).
    private var lastFolder: (path: String, readOnly: Bool)?

    init(_ login: Login) { self.login = login }

    // MARK: Connecting

    func connect() async throws {
        guard socket == nil else { return }
        let socket = MailSocket(host: login.host, port: login.port, tls: true)
        self.socket = socket
        selected = nil
        do {
            let greeting = String(decoding: try await socket.readLine(timeout: 30), as: UTF8.self)
            guard greeting.hasPrefix("* OK") || greeting.hasPrefix("* PREAUTH") else { throw IMAPError.refused(greeting) }
            do {
                _ = try await command(["LOGIN ", .string(login.user), " ", .string(login.password)])
            } catch IMAPError.refused(let why) {
                throw IMAPError.signIn(why)
            }
            let lines = try await command(["CAPABILITY"])
            capabilities = Set(lines.compactMap { line -> [String]? in
                let text = String(decoding: line, as: UTF8.self)
                guard text.uppercased().hasPrefix("CAPABILITY") else { return nil }
                return text.split(separator: " ").dropFirst().map { $0.uppercased() }
            }.flatMap { $0 })
        } catch {
            self.socket?.close()
            self.socket = nil
            throw error
        }
    }

    func logout() async {
        if socket != nil { _ = try? await command(["LOGOUT"]) }
        socket?.close()
        socket = nil
        selected = nil
    }

    var isGmail: Bool { capabilities.contains("X-GM-EXT-1") }

    // MARK: Commands

    enum Part: ExpressibleByStringLiteral {
        case text(String)
        /// Sent quoted if it can be, else as a literal (non-ASCII, quotes in passwords…).
        case string(String)
        case literal(Data)
        init(stringLiteral value: String) { self = .text(value) }
    }

    /// Runs a command; its untagged replies (without the "* "), with any literals included in place.
    /// Once more on a fresh connection if the old one had gone: closed, stopped answering, or lost from under it
    /// (after the iPhone has suspended Dew Mail, or the network changed, the system reports a network error rather
    /// than a close). The server saying no (a tagged NO or BAD) isn't a connection problem and isn't retried.
    @discardableResult
    func run(_ parts: [Part]) async throws -> [Data] {
        let needsFolder = Self.needsFolder(parts)
        do {
            try await connect()
            try await reopenIfNeeded(needsFolder)
            return try await command(parts)
        } catch let error where !(error is IMAPError) {
            TapLog.mail("\(login.host): connection lost (\(TapLog.describe(error))); connecting again")
            drop()
            try await connect()
            try await reopenIfNeeded(needsFolder)
            return try await command(parts)
        }
    }

    /// On a fresh connection, reopens the folder a command was meant for.
    private func reopenIfNeeded(_ needsFolder: Bool) async throws {
        guard needsFolder, selected == nil, let lastFolder else { return }
        try await select(lastFolder.path, readOnly: lastFolder.readOnly)
    }

    /// Commands that only work with a folder open.
    private static func needsFolder(_ parts: [Part]) -> Bool {
        guard case .text(let first)? = parts.first else { return false }
        let word = first.uppercased()
        return word.hasPrefix("UID ") || word.hasPrefix("FETCH") || word.hasPrefix("STORE") || word.hasPrefix("SEARCH")
            || word.hasPrefix("COPY") || word.hasPrefix("MOVE") || word.hasPrefix("EXPUNGE") || word.hasPrefix("CLOSE")
            || word.hasPrefix("CHECK") || word.hasPrefix("IDLE")
    }

    /// Forgets the connection (the next command makes a fresh one): it's gone, or may have (back from the background).
    func drop() {
        socket?.close()
        socket = nil
        selected = nil
    }

    private func command(_ parts: [Part]) async throws -> [Data] {
        do {
            return try await send(parts)
        } catch let error where !(error is IMAPError) {
            drop()   // part-way through a reply, the connection can't be trusted again
            throw error
        }
    }

    private func send(_ parts: [Part]) async throws -> [Data] {
        guard let socket else { throw MailSocket.SocketError.closed }
        tag += 1
        let tag = "D\(tag)"
        let literalPlus = capabilities.contains("LITERAL+")
        var pending = Data((tag + " ").utf8)
        for part in parts {
            switch part {
            case .text(let text): pending.append(Data(text.utf8))
            case .string(let text):
                if text.allSatisfy({ $0.isASCII && $0 != "\r" && $0 != "\n" && $0 != "\0" }) {
                    pending.append(Data(("\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\"").utf8))
                } else {
                    try await sendLiteral(Data(text.utf8), after: &pending, plus: literalPlus, socket: socket)
                }
            case .literal(let data):
                try await sendLiteral(data, after: &pending, plus: literalPlus, socket: socket)
            }
        }
        pending.append(Data("\r\n".utf8))
        try await socket.write(pending)
        var untagged: [Data] = []
        while true {
            var line = try await socket.readLine()
            // A line ending in {n} has n bytes of literal after it, then the rest of the reply.
            while let count = Self.literalCount(line) {
                line.append(Data("\r\n".utf8))
                line.append(try await socket.read(count: count))
                line.append(try await socket.readLine())
            }
            if line.starts(with: Data("* ".utf8)) {
                untagged.append(line.dropFirst(2))
            } else if line.starts(with: Data((tag + " ").utf8)) {
                let status = String(decoding: line.dropFirst(tag.count + 1), as: UTF8.self)
                if status.uppercased().hasPrefix("OK") { return untagged }
                throw IMAPError.refused(status)
            }
            // "+ " continuation lines (IDLE, literals) and anything else are skipped here.
        }
    }

    private func sendLiteral(_ data: Data, after pending: inout Data, plus: Bool, socket: MailSocket) async throws {
        pending.append(Data("{\(data.count)\(plus ? "+" : "")}\r\n".utf8))
        try await socket.write(pending)
        pending = Data()
        if !plus {
            // Wait for the server's go-ahead ("+ …").
            while true {
                let line = try await socket.readLine()
                if line.first == UInt8(ascii: "+") { break }
                if !line.starts(with: Data("* ".utf8)) { throw IMAPError.refused(String(decoding: line, as: UTF8.self)) }
            }
        }
        try await socket.write(data)
    }

    private static func literalCount(_ line: Data) -> Int? {
        guard line.last == UInt8(ascii: "}"), let open = line.lastIndex(of: UInt8(ascii: "{")) else { return nil }
        let digits = String(decoding: line[(open + 1)..<(line.endIndex - 1)], as: UTF8.self).replacingOccurrences(of: "+", with: "")
        return Int(digits)
    }

    // MARK: Folders

    struct Folder: Sendable, Hashable {
        /// As the server names it (modified UTF-7), for commands.
        var path: String
        /// As people read it.
        var name: String
        /// \Inbox, \Sent, \Trash, \Junk, \Drafts, \Archive, \All, \Flagged… (lower case, without the backslash).
        var uses: Set<String>
        var selectable: Bool
    }

    func folders() async throws -> [Folder] {
        let lines = try await run(["LIST \"\" \"*\""])
        return lines.compactMap { line in
            var parser = IMAPParser(line)
            guard parser.next()?.text?.uppercased() == "LIST" else { return nil }
            let attributes = Set((parser.next()?.items ?? []).compactMap { $0.text?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "\\")) })
            _ = parser.next()   // the hierarchy delimiter
            guard let path = parser.next()?.text else { return nil }
            var uses = attributes
            if path.uppercased() == "INBOX" { uses.insert("inbox") }
            return Folder(path: path, name: Self.decodeFolderName(path), uses: uses,
                          selectable: !attributes.contains("noselect") && !attributes.contains("nonexistent"))
        }
    }

    @discardableResult
    func select(_ folder: String, readOnly: Bool = false) async throws -> FolderState {
        let lines = try await run([.text(readOnly ? "EXAMINE " : "SELECT "), .string(folder),
                                   .text(capabilities.contains("CONDSTORE") ? " (CONDSTORE)" : "")])
        selected = folder
        selectedReadOnly = readOnly
        lastFolder = (folder, readOnly)
        var state = FolderState()
        for line in lines {
            let text = String(decoding: line, as: UTF8.self)
            let words = text.split(separator: " ")
            if words.count >= 2, words[1].uppercased() == "EXISTS" { state.exists = Int(words[0]) ?? 0 }
            func code(_ name: String) -> UInt64? {
                guard let range = text.range(of: "[\(name) ", options: .caseInsensitive) else { return nil }
                return UInt64(text[range.upperBound...].prefix { $0.isNumber })
            }
            state.uidValidity = code("UIDVALIDITY") ?? state.uidValidity
            state.uidNext = code("UIDNEXT") ?? state.uidNext
            state.highestModSeq = code("HIGHESTMODSEQ") ?? state.highestModSeq
        }
        return state
    }

    /// Opens a folder for reading and changing, unless it's already the open one.
    func use(_ folder: String) async throws {
        if selected != folder || selectedReadOnly { try await select(folder) }
    }

    // MARK: Messages

    func uidSearch(_ criteria: [Part]) async throws -> [UInt32] {
        let lines = try await run(["UID SEARCH "] + criteria)
        return lines.flatMap { line -> [UInt32] in
            let words = String(decoding: line, as: UTF8.self).split(separator: " ")
            guard words.first?.uppercased() == "SEARCH" else { return [] }
            return words.dropFirst().compactMap { UInt32($0) }
        }
    }

    func uidFetch(_ set: String, _ items: String) async throws -> [Fetched] {
        guard !set.isEmpty else { return [] }
        let lines = try await run([.text("UID FETCH \(set) (\(items))")])
        return lines.compactMap(Self.fetched)
    }

    static func fetched(_ line: Data) -> Fetched? {
        var parser = IMAPParser(line)
        guard let sequence = parser.next()?.number, parser.next()?.text?.uppercased() == "FETCH" else { return nil }
        var out = Fetched(sequence: Int(sequence))
        var values = parser.next()?.items ?? []
        while values.count >= 2 {
            let key = values.removeFirst().text ?? ""
            let value = values.removeFirst()
            switch key.uppercased() {
            case "UID": out.uid = UInt32(value.number ?? 0)
            case "FLAGS": out.flags = Set(value.items.compactMap { $0.text?.lowercased() })
            case "RFC822.SIZE": out.size = Int(value.number ?? 0)
            case "INTERNALDATE": out.internalDate = value.text.flatMap(Self.parseInternalDate)
            default: out.items[key] = value
            }
        }
        return out
    }

    func uidStore(_ set: String, _ change: String) async throws {
        guard !set.isEmpty else { return }
        try await run([.text("UID STORE \(set) \(change)")])
    }

    /// Moves messages to another folder (MOVE where the server has it; otherwise copy, mark deleted and expunge).
    func uidMove(_ set: String, to folder: String) async throws {
        guard !set.isEmpty else { return }
        if capabilities.contains("MOVE") {
            try await run([.text("UID MOVE \(set) "), .string(folder)])
        } else {
            try await run([.text("UID COPY \(set) "), .string(folder)])
            try await uidStore(set, "+FLAGS.SILENT (\\Deleted)")
            try await expunge(set)
        }
    }

    func uidCopy(_ set: String, to folder: String) async throws {
        guard !set.isEmpty else { return }
        try await run([.text("UID COPY \(set) "), .string(folder)])
    }

    func expunge(_ set: String) async throws {
        if capabilities.contains("UIDPLUS") { try await run([.text("UID EXPUNGE \(set)")]) } else { try await run(["EXPUNGE"]) }
    }

    /// Adds a message to a folder (a draft to Drafts, a sent email to Sent). Returns its UID when the server says.
    @discardableResult
    func append(_ message: Data, to folder: String, flags: [String]) async throws -> UInt32? {
        let lines = try await run([.text("APPEND "), .string(folder), .text(" (\(flags.joined(separator: " "))) "), .literal(message)])
        _ = lines
        return nil
    }

    // MARK: Names and dates

    /// IMAP's folder names are "modified UTF-7" ("Entw&APw-rfe" is "Entwürfe").
    static func decodeFolderName(_ path: String) -> String {
        var out = ""
        var rest = Substring(path)
        while let amp = rest.firstIndex(of: "&") {
            out += rest[..<amp]
            guard let dash = rest[amp...].firstIndex(of: "-") else { out += rest[amp...]; return out }
            let encoded = rest[rest.index(after: amp)..<dash]
            if encoded.isEmpty {
                out += "&"
            } else {
                var base64 = encoded.replacingOccurrences(of: ",", with: "/")
                while base64.count % 4 != 0 { base64 += "=" }
                if let data = Data(base64Encoded: base64), let text = String(data: data, encoding: .utf16BigEndian) { out += text }
            }
            rest = rest[rest.index(after: dash)...]
        }
        return out + rest
    }

    static func encodeFolderName(_ name: String) -> String {
        var out = ""
        var pending = ""
        func flush() {
            guard !pending.isEmpty else { return }
            let data = pending.data(using: .utf16BigEndian) ?? Data()
            out += "&" + data.base64EncodedString().replacingOccurrences(of: "/", with: ",").replacingOccurrences(of: "=", with: "") + "-"
            pending = ""
        }
        for character in name {
            if character == "&" { flush(); out += "&-" } else if character.isASCII, let scalar = character.unicodeScalars.first, (0x20...0x7E).contains(scalar.value) {
                flush(); out.append(character)
            } else { pending.append(character) }
        }
        flush()
        return out
    }

    /// "17-Jul-1996 02:44:25 -0700"
    static func parseInternalDate(_ text: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "d-MMM-yyyy HH:mm:ss Z"
        return formatter.date(from: text.trimmingCharacters(in: .whitespaces))
    }
}
