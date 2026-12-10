import Foundation

/// Sends email through an ordinary SMTP server signed in with an address and app password: iCloud
/// (smtp.mail.me.com:587, STARTTLS) or Gmail for personal accounts (smtp.gmail.com:465, encrypted from the start).
actor MailSMTP {
    struct Login: Sendable, Hashable {
        var host: String
        var port: Int
        var user: String
        var password: String
        /// Port 465 is encrypted from the first byte; the others start plain and upgrade with STARTTLS.
        var implicitTLS: Bool { port == 465 }
    }

    enum SMTPError: LocalizedError {
        case refused(String), noTLS
        var errorDescription: String? {
            switch self {
            case .refused(let reply): "The sending server said no: \(reply)"
            case .noTLS: "The sending server wouldn't encrypt the connection, so nothing was sent."
            }
        }
    }

    /// Signs in and sends each message to its own recipients (its envelope), then says goodbye.
    static func send(_ messages: [(raw: Data, recipients: [String])], from: String, login: Login) async throws {
        let socket = MailSocket(host: login.host, port: login.port, tls: login.implicitTLS)
        defer { socket.close() }
        _ = try await reply(socket, 220, timeout: 30)
        var features = try await command(socket, "EHLO dewmail.app", 250)
        if !login.implicitTLS {
            guard features.contains(where: { $0.uppercased().hasPrefix("STARTTLS") }) else { throw SMTPError.noTLS }
            _ = try await command(socket, "STARTTLS", 220)
            socket.startTLS()
            features = try await command(socket, "EHLO dewmail.app", 250)
        }
        let auth = features.first { $0.uppercased().hasPrefix("AUTH") }?.uppercased() ?? "AUTH PLAIN LOGIN"
        if auth.contains("PLAIN") {
            let token = Data("\u{0}\(login.user)\u{0}\(login.password)".utf8).base64EncodedString()
            _ = try await command(socket, "AUTH PLAIN \(token)", 235)
        } else {
            _ = try await command(socket, "AUTH LOGIN", 334)
            _ = try await command(socket, Data(login.user.utf8).base64EncodedString(), 334)
            _ = try await command(socket, Data(login.password.utf8).base64EncodedString(), 235)
        }
        for message in messages {
            _ = try await command(socket, "MAIL FROM:<\(from)>", 250)
            for recipient in message.recipients { _ = try await command(socket, "RCPT TO:<\(recipient)>", 250, 251) }
            _ = try await command(socket, "DATA", 354)
            try await socket.write(dotStuffed(message.raw) + Data("\r\n.\r\n".utf8))
            _ = try await reply(socket, 250, timeout: 120)
        }
        _ = try? await command(socket, "QUIT", 221)
    }

    /// Checks that the address and password sign in, without sending anything.
    static func check(_ login: Login) async throws {
        let socket = MailSocket(host: login.host, port: login.port, tls: login.implicitTLS)
        defer { socket.close() }
        _ = try await reply(socket, 220, timeout: 30)
        var features = try await command(socket, "EHLO dewmail.app", 250)
        if !login.implicitTLS {
            _ = try await command(socket, "STARTTLS", 220)
            socket.startTLS()
            features = try await command(socket, "EHLO dewmail.app", 250)
        }
        _ = features
        let token = Data("\u{0}\(login.user)\u{0}\(login.password)".utf8).base64EncodedString()
        _ = try await command(socket, "AUTH PLAIN \(token)", 235)
        _ = try? await command(socket, "QUIT", 221)
    }

    /// Lines starting with "." get another, so they aren't read as the end of the message.
    static func dotStuffed(_ raw: Data) -> Data {
        var out = Data(capacity: raw.count + 64)
        var atLineStart = true
        for byte in raw {
            if atLineStart, byte == UInt8(ascii: ".") { out.append(UInt8(ascii: ".")) }
            out.append(byte)
            atLineStart = byte == 10
        }
        return out
    }

    private static func command(_ socket: MailSocket, _ line: String, _ codes: Int...) async throws -> [String] {
        try await socket.write(line + "\r\n")
        return try await reply(socket, codes, timeout: 60)
    }

    private static func reply(_ socket: MailSocket, _ codes: Int..., timeout: TimeInterval) async throws -> [String] {
        try await reply(socket, codes, timeout: timeout)
    }

    /// One reply (every line: "250-…" carries on, "250 …" ends), checked against the codes wanted. Returns the lines'
    /// text after the code (EHLO's features).
    private static func reply(_ socket: MailSocket, _ codes: [Int], timeout: TimeInterval) async throws -> [String] {
        var lines: [String] = []
        while true {
            let line = String(decoding: try await socket.readLine(timeout: timeout), as: UTF8.self)
            lines.append(line)
            if line.count < 4 || line[line.index(line.startIndex, offsetBy: 3)] != "-" { break }
        }
        guard let last = lines.last, let code = Int(last.prefix(3)), codes.contains(code) else {
            throw SMTPError.refused(lines.joined(separator: " "))
        }
        return lines.map { String($0.dropFirst(4)) }
    }
}
