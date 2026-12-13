import Foundation

/// A short record of notification taps (what iOS handed over, and how far opening the email got), kept in the app's
/// own folder on the device, newest last, so a tap that goes nowhere can be traced. Nothing leaves the device.
enum TapLog {
    private static let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("tap-log.txt")

    static func note(_ line: String) {
        append(line, to: url, stamp: Date.now.formatted(.iso8601.time(includingFractionalSeconds: true)))
    }

    /// The other accounts' troubles (connections lost, changes that couldn't be made), in mail-log.txt beside it.
    private static let mailURL = url.deletingLastPathComponent().appendingPathComponent("mail-log.txt")
    private static let lock = NSLock()

    static func mail(_ line: String) {
        append(line, to: mailURL, stamp: Date.now.formatted(.iso8601))
    }

    /// An error as it came (its domain and code too), to tell a lost connection from a refusal.
    static func describe(_ error: Error) -> String {
        let ns = error as NSError
        return "\(error.localizedDescription) [\(ns.domain) \(ns.code)]"
    }

    private static func append(_ line: String, to url: URL, stamp: String) {
        lock.lock()
        defer { lock.unlock() }
        let old = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        let kept = old.split(separator: "\n", omittingEmptySubsequences: false).suffix(400).joined(separator: "\n")
        try? (kept + "\(stamp) \(line)\n").write(to: url, atomically: true, encoding: .utf8)
    }
}
