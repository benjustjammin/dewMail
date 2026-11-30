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

    private static func isForward(_ text: String) -> Bool {
        text.range(of: #"Forwarded message|Begin forwarded message"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Whether an HTML email has quoted history that can be tucked away.
    static func hasQuote(html: String) -> Bool {
        !isForward(html) && htmlMarkers.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)) != nil
    }

    /// Plain text: what they wrote, and whether anything was trimmed off the end.
    static func split(text: String) -> (main: String, trimmed: Bool) {
        guard !isForward(text) else { return (text, false) }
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
