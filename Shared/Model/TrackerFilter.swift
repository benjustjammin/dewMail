import Foundation

/// Takes read-tracking out of emails you receive, so loading images doesn't tell senders you've opened them: tiny
/// or hidden images, images from known tracking services, and images whose address looks like an "opened" beacon.
/// Ordinary pictures and logos stay. Dew Mail's own tracking image is always removed, so reading what you sent
/// never counts as the other person opening it.
enum TrackerFilter {
    /// Hosts of mail-tracking and email-marketing open beacons (matched on the end of the host name).
    static let hosts = [
        "mailtrack.io", "getnotify.com", "t.yesware.com", "track.mixmax.com", "r.superhuman.com", "mailfoogae.appspot.com",
        "bananatag.com", "t.signaux.com", "t.sidekickopen.com", "t.senaluno.com", "track.hubspot.com", "t.hubspotemail.net",
        "t.hubspotfree.net", "tr.cloudmagic.com", "pixel.mailchimp.com", "open.convertkit-mail.com", "pstmrk.it",
        "trk.klaviyomail.com", "ct.sendgrid.net", "emltrk.com", "mltrk.io", "trackcmp.net", "mailstat.us", "replyify.com",
        "cirrusinsight.com", "track.salesloft.com", "app.outreach.io", "t.outreach.io", "polymail.io",
        // host and path: these services' other images (logos, product shots) are fine
        "list-manage.com/track", "mandrillapp.com/track", "sendgrid.net/wf/open", "mailgun.org/o/",
    ]

    /// Paths that are almost always an "opened" beacon.
    private static let beaconPath = try! NSRegularExpression(
        pattern: #"(/open(\.php|\.aspx|\.gif|\.jpg|\.png)?([/?]|$)|/track(ing)?/open|/wf/open|/e/o/|/o\.gif|/oo/|/ss/o/|/emimp/|/beacon|/pixel(\.gif|\.png)?([/?]|$)|/imp\?|[?&](open|tracking)=)"#,
        options: [.caseInsensitive])

    private static let imgTag = try! NSRegularExpression(pattern: #"<img\b[^>]*>"#, options: [.caseInsensitive])

    /// The email with trackers removed, and how many were. `ownHost` is the Dew Mail tracking server.
    static func clean(_ html: String, blockTrackers: Bool, ownHost: String) -> (html: String, removed: Int) {
        var out = html
        var removed = 0
        let range = NSRange(html.startIndex..., in: html)
        for match in imgTag.matches(in: html, range: range).reversed() {
            guard let tagRange = Range(match.range, in: html) else { continue }
            let tag = String(html[tagRange])
            let src = attribute("src", in: tag) ?? ""
            let own = !ownHost.isEmpty && src.localizedCaseInsensitiveContains(ownHost)
            guard own || (blockTrackers && isTracker(tag: tag, src: src)) else { continue }
            out.replaceSubrange(Range(match.range, in: out)!, with: "")
            if !own { removed += 1 }
        }
        return (out, removed)
    }

    private static func isTracker(tag: String, src: String) -> Bool {
        guard src.lowercased().hasPrefix("http") || src.hasPrefix("//") else { return false }   // attached pictures are fine
        // Tiny or hidden.
        func tiny(_ value: String?) -> Bool { value.flatMap { Double($0.replacingOccurrences(of: "px", with: "")) }.map { $0 <= 3 } ?? false }
        if tiny(attribute("width", in: tag)) || tiny(attribute("height", in: tag)) { return true }
        let style = (attribute("style", in: tag) ?? "").replacingOccurrences(of: " ", with: "").lowercased()
        if style.contains("display:none") || style.contains("visibility:hidden") || style.contains("opacity:0")
            || style.range(of: #"(^|;)(width|height|max-width|max-height):[0-3](px)?(;|$)"#, options: .regularExpression) != nil { return true }
        // Known services, and beacon-looking addresses.
        let lower = src.lowercased()
        let host = URL(string: lower.hasPrefix("//") ? "https:" + lower : lower)?.host() ?? ""
        if hosts.contains(where: { $0.contains("/") ? lower.contains($0) : (host == $0 || host.hasSuffix("." + $0)) }) { return true }
        return beaconPath.firstMatch(in: lower, range: NSRange(lower.startIndex..., in: lower)) != nil
    }

    private static func attribute(_ name: String, in tag: String) -> String? {
        let pattern = "\\b\(name)\\s*=\\s*(\"([^\"]*)\"|'([^']*)'|([^\\s>]+))"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
              let match = regex.firstMatch(in: tag, range: NSRange(tag.startIndex..., in: tag)) else { return nil }
        for group in 2...4 { if let range = Range(match.range(at: group), in: tag) { return String(tag[range]) } }
        return nil
    }
}
