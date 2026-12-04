import Foundation

/// Separates what someone wrote from the earlier emails their app quoted underneath ("On … wrote:", Outlook's
/// "From: … Sent:", Apple Mail's and Gmail's quote blocks), so a conversation shows each reply once, with "•••" to
/// see the rest, like Gmail. Forwarded emails are left whole: there, the quoted part is the point.
enum QuoteTrimmer {
    /// HTML quote containers from Gmail, Apple Mail, Outlook, Yahoo and Thunderbird. Hidden with CSS while trimmed.
    static let hiddenCSS = """
    .gmail_quote, .gmail_extra, blockquote[type="cite"], .yahoo_quoted, .moz-cite-prefix, blockquote.moz-cite,
    #appendonsend, #appendonsend ~ *, #divRplyFwdMsg, #divRplyFwdMsg ~ *, #mail-editor-reference-message-container,
    .AppleOriginalContents, #isForwardContent { display: none !important; }
    """

    private static let htmlMarkers = try! NSRegularExpression(
        pattern: #"gmail_quote|type=["']?cite|yahoo_quoted|moz-cite-prefix|appendonsend|divRplyFwdMsg|mail-editor-reference-message-container|AppleOriginalContents"#,
        options: .caseInsensitive)

    /// The start of quoted history written out as text, for apps that don't wrap it in anything recognisable (Outlook
    /// on Windows: "From: … Sent: …"; "On … wrote:"; "-----Original Message-----"). Tags in between are allowed,
    /// block-level ones aren't (the header is a few lines, not the whole email).
    private static let textMarkers = try! NSRegularExpression(
        pattern: #"\b(?:From|Von|De|Van):(?:[^<]|<(?!/?(?:div|p|table|tr|td|blockquote)\b)[^>]*>){1,400}?\b(?:Sent|Date|Gesendet|Datum|Envoy[ée]|Verzonden):"#
            + #"|\bOn\s(?:[^<]|<(?!/?(?:div|p|table|tr|td|blockquote)\b)[^>]*>){5,300}?\bwrote:|-{2,}\s*Original Message\s*-{2,}"#,
        options: .caseInsensitive)

    private static let forwardMarker = try! NSRegularExpression(pattern: #"Forwarded message|Begin forwarded message"#, options: .caseInsensitive)

    /// Whether the email is itself a forward (then the quoted part is the point, and it stays): its subject says so,
    /// or "Forwarded message" comes before any quoted reply. A reply with an old forward far down its history isn't.
    private static func isForward(_ text: String, subject: String?, firstQuote: Int?) -> Bool {
        if let subject, subject.range(of: #"^\s*(fwd?|fw)\s*:"#, options: [.regularExpression, .caseInsensitive]) != nil { return true }
        guard let forward = forwardMarker.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))?.range.location else { return false }
        return firstQuote.map { forward < $0 + 300 } ?? true   // just inside the first quote (Gmail's) counts too
    }

    /// Whether an HTML email has quoted history that can be tucked away.
    static func hasQuote(html: String, subject: String? = nil) -> Bool {
        let whole = NSRange(html.startIndex..., in: html)
        let quote = [htmlMarkers.firstMatch(in: html, range: whole), textMarkers.firstMatch(in: html, range: whole)]
            .compactMap { $0?.range.location }.min()
        guard let quote else { return false }
        return !isForward(html, subject: subject, firstQuote: quote)
    }

    /// Plain text: what they wrote, and whether anything was trimmed off the end.
    static func split(text: String, subject: String? = nil) -> (main: String, trimmed: Bool) {
        let quote = textMarkers.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))?.range.location
        guard !isForward(text, subject: subject, firstQuote: quote) else { return (text, false) }
        let lines = text.components(separatedBy: "\n")
        var cut: Int?
        for (index, raw) in lines.enumerated() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            // "On Tue, 3 Dec 2026 at 10:02, Sarah <sarah@…> wrote:" (sometimes wrapped onto two lines)
            if line.hasPrefix("On "), line.hasSuffix("wrote:") || (index + 1 < lines.count && lines[index + 1].trimmingCharacters(in: .whitespaces).hasSuffix("wrote:")) {
                cut = index; break
            }
            // Outlook: "From: …" followed by "Sent:" or "Date:"
            if line.hasPrefix("From:"), index + 1 < lines.count,
               ["Sent:", "Date:"].contains(where: { lines[index + 1].trimmingCharacters(in: .whitespaces).hasPrefix($0) }) {
                cut = index; break
            }
            if line.hasPrefix("-----Original Message-----") || line.hasPrefix("________________________________") { cut = index; break }
            // A run of "> " lines to the end.
            if line.hasPrefix(">"), lines[index...].allSatisfy({ $0.trimmingCharacters(in: .whitespaces).isEmpty || $0.hasPrefix(">") }) {
                cut = index; break
            }
        }
        guard let cut else { return (text, false) }
        let main = lines[..<cut].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return main.isEmpty ? (text, false) : (main, true)   // never trim a reply down to nothing
    }
}
