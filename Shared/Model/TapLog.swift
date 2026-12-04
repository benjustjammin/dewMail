import Foundation

/// A short record of notification taps (what iOS handed over, and how far opening the email got), kept in the app's
/// own folder on the device, newest last, so a tap that goes nowhere can be traced. Nothing leaves the device.
enum TapLog {
    private static let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("tap-log.txt")

    static func note(_ line: String) {
        let stamp = Date.now.formatted(.iso8601.time(includingFractionalSeconds: true))
        let entry = "\(stamp) \(line)\n"
        let old = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        let kept = old.split(separator: "\n", omittingEmptySubsequences: false).suffix(300).joined(separator: "\n")
        try? (kept + entry).write(to: url, atomically: true, encoding: .utf8)
    }
}
