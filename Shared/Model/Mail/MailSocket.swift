import Foundation

/// A connection to a mail server (IMAP or SMTP) that reads lines and exact byte counts: encrypted from the start
/// (IMAP on 993, Gmail's SMTP on 465), or upgraded part-way with STARTTLS (iCloud's SMTP on 587).
/// One user at a time: the IMAP and SMTP clients wrap it in an actor.
final class MailSocket: @unchecked Sendable {
    enum SocketError: LocalizedError {
        case closed, timedOut, tooLong
        var errorDescription: String? {
            switch self {
            case .closed: "The mail server closed the connection."
            case .timedOut: "The mail server stopped answering."
            case .tooLong: "The mail server sent a line that was far too long."
            }
        }
    }

    /// Its own session: the app's 20-second request limit is for web requests, not a mailbox kept open.
    private static let session = URLSession(configuration: .default)
    private let task: URLSessionStreamTask
    private var buffer = Data()
    let host: String

    /// `tls`: encrypted from the first byte. Otherwise call `startTLS()` once the server agrees to STARTTLS.
    init(host: String, port: Int, tls: Bool) {
        self.host = host
        task = Self.session.streamTask(withHostName: host, port: port)
        task.resume()
        if tls { task.startSecureConnection() }
    }

    /// STARTTLS: everything from here on is encrypted.
    func startTLS() {
        buffer.removeAll()
        task.startSecureConnection()
    }

    func close() {
        task.closeWrite()
        task.cancel()
    }

    func write(_ data: Data) async throws {
        try await task.write(data, timeout: 60)
    }

    func write(_ text: String) async throws { try await write(Data(text.utf8)) }

    /// The next line, without its CRLF.
    func readLine(timeout: TimeInterval = 60) async throws -> Data {
        while true {
            if let end = buffer.firstRange(of: Data("\r\n".utf8)) {
                let line = buffer[buffer.startIndex..<end.lowerBound]
                buffer.removeSubrange(buffer.startIndex..<end.upperBound)
                return Data(line)
            }
            guard buffer.count < 50_000_000 else { throw SocketError.tooLong }
            try await fill(timeout: timeout)
        }
    }

    /// Exactly `count` bytes (an IMAP literal).
    func read(count: Int, timeout: TimeInterval = 120) async throws -> Data {
        while buffer.count < count { try await fill(timeout: timeout) }
        let chunk = buffer.prefix(count)
        buffer.removeFirst(count)
        return Data(chunk)
    }

    private func fill(timeout: TimeInterval) async throws {
        let (data, atEnd) = try await task.readData(ofMinLength: 1, maxLength: 1 << 20, timeout: timeout)
        if let data, !data.isEmpty { buffer.append(data); return }
        throw atEnd ? SocketError.closed : SocketError.timedOut
    }
}
