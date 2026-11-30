import Foundation
import Network

/// A small SMTP client for Gmail (smtp.gmail.com, TLS, signed in with the Google token). Used for per-person
/// tracking: each person gets their own copy (their own tracking image) while every copy shows the same To and Cc,
/// which the Gmail API can't do, as it always delivers to everyone named on the email.
final class GmailSMTP: @unchecked Sendable {
    enum SMTPError: LocalizedError {
        case connection(String), refused(String)
        var errorDescription: String? {
            switch self {
            case .connection(let why): "Couldn't reach Gmail's sending server: \(why)"
            case .refused(let reply): "Gmail's sending server said no: \(reply)"
            }
        }
    }

    private let connection: NWConnection
    private let queue = DispatchQueue(label: "dewmail.smtp")
    private var buffer = Data()

    init() {
        connection = NWConnection(host: "smtp.gmail.com", port: 465, using: .tls)
    }

    /// Signs in and sends each message to its own recipients (the envelope), then says goodbye.
    static func send(_ messages: [(raw: Data, recipients: [String])], from: String, account: String, token: String) async throws {
        let smtp = GmailSMTP()
        try await smtp.open()
        defer { smtp.connection.cancel() }
        try await smtp.expect(220)
        try await smtp.command("EHLO dewmail", 250)
        let auth = Data("user=\(account)\u{01}auth=Bearer \(token)\u{01}\u{01}".utf8).base64EncodedString()
        try await smtp.command("AUTH XOAUTH2 \(auth)", 235)
        for message in messages {
            try await smtp.command("MAIL FROM:<\(from)>", 250)
            for recipient in message.recipients { try await smtp.command("RCPT TO:<\(recipient)>", 250, 251) }
            try await smtp.command("DATA", 354)
            try await smtp.write(Self.dotStuffed(message.raw) + Data("\r\n.\r\n".utf8))
            try await smtp.expect(250)
        }
        try? await smtp.command("QUIT", 221)
    }

    /// Lines starting with "." get another, so they aren't read as the end of the message.
    private static func dotStuffed(_ raw: Data) -> Data {
        var text = String(decoding: raw, as: UTF8.self)
        if text.hasPrefix(".") { text = "." + text }
        text = text.replacingOccurrences(of: "\r\n.", with: "\r\n..")
        return Data(text.utf8)
    }

    // MARK: Plumbing

    private func open() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let once = Once()   // the handler runs on our serial queue; this just stops a second resume
            connection.stateUpdateHandler = { state in
                guard !once.done else { return }
                switch state {
                case .ready: once.done = true; continuation.resume()
                case .failed(let error), .waiting(let error):
                    once.done = true; continuation.resume(throwing: SMTPError.connection(error.localizedDescription))
                case .cancelled: once.done = true; continuation.resume(throwing: SMTPError.connection("cancelled"))
                default: break
                }
            }
            connection.start(queue: queue)
        }
    }

    private func write(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: SMTPError.connection(error.localizedDescription)) } else { continuation.resume() }
            })
        }
    }

    private func command(_ line: String, _ codes: Int...) async throws {
        try await write(Data((line + "\r\n").utf8))
        try await expect(codes)
    }

    private func expect(_ codes: Int...) async throws { try await expect(codes) }

    /// Reads one reply (all its lines: "250-…" continue, "250 …" ends) and checks its code.
    private func expect(_ codes: [Int]) async throws {
        var lines: [String] = []
        while true {
            let line = try await readLine()
            lines.append(line)
            if line.count < 4 || line[line.index(line.startIndex, offsetBy: 3)] != "-" { break }
        }
        guard let last = lines.last, let code = Int(last.prefix(3)), codes.contains(code) else {
            throw SMTPError.refused(lines.joined(separator: " "))
        }
    }

    private func readLine() async throws -> String {
        while true {
            if let range = buffer.range(of: Data("\r\n".utf8)) {
                let line = String(decoding: buffer[..<range.lowerBound], as: UTF8.self)
                buffer.removeSubrange(..<range.upperBound)
                return line
            }
            buffer += try await receive()
        }
    }

    private func receive() async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, done, error in
                if let error { continuation.resume(throwing: SMTPError.connection(error.localizedDescription)) }
                else if let data, !data.isEmpty { continuation.resume(returning: data) }
                else if done { continuation.resume(throwing: SMTPError.connection("closed")) }
                else { continuation.resume(returning: Data()) }
            }
        }
    }
}

/// A flag only touched on one serial queue.
private final class Once: @unchecked Sendable { var done = false }
