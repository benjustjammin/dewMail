using System.Text.RegularExpressions;

namespace DewMail.Model;

/// Separates what someone wrote from the earlier emails their app quoted underneath ("On … wrote:", Outlook's
/// "From: … Sent:", quote blocks), so a conversation shows each reply once, with "•••" to see the rest.
/// Forwarded emails are left whole: there, the quoted part is the point. Ported from QuoteTrimmer.swift.
public static class QuoteTrimmer
{
    /// HTML quote containers from Gmail, Apple Mail, Outlook, Yahoo and Thunderbird. Hidden with CSS while trimmed.
    public const string HiddenCSS = """
        .gmail_quote, .gmail_extra, blockquote[type="cite"], .yahoo_quoted, .moz-cite-prefix, blockquote.moz-cite,
        #appendonsend, #appendonsend ~ *, #divRplyFwdMsg, #divRplyFwdMsg ~ *, #mail-editor-reference-message-container,
        .AppleOriginalContents, #isForwardContent { display: none !important; }
        """;

    static readonly Regex HtmlMarkers = new(
        """gmail_quote|type=["']?cite|yahoo_quoted|moz-cite-prefix|appendonsend|divRplyFwdMsg|mail-editor-reference-message-container|AppleOriginalContents""",
        RegexOptions.IgnoreCase | RegexOptions.Compiled);

    static readonly Regex TextMarkers = new(
        @"\b(?:From|Von|De|Van):(?:[^<]|<(?!/?(?:div|p|table|tr|td|blockquote)\b)[^>]*>){1,400}?\b(?:Sent|Date|Gesendet|Datum|Envoy[ée]|Verzonden):"
        + @"|\bOn\s(?:[^<]|<(?!/?(?:div|p|table|tr|td|blockquote)\b)[^>]*>){5,300}?\bwrote:|-{2,}\s*Original Message\s*-{2,}",
        RegexOptions.IgnoreCase | RegexOptions.Compiled);

    static readonly Regex ForwardMarker = new("Forwarded message|Begin forwarded message", RegexOptions.IgnoreCase | RegexOptions.Compiled);
    static readonly Regex ForwardSubject = new(@"^\s*(fwd?|fw)\s*:", RegexOptions.IgnoreCase | RegexOptions.Compiled);

    static bool IsForward(string text, string? subject, int? firstQuote)
    {
        if (subject != null && ForwardSubject.IsMatch(subject)) return true;
        var forward = ForwardMarker.Match(text);
        if (!forward.Success) return false;
        return firstQuote is not { } quote || forward.Index < quote + 300;
    }

    /// Whether an HTML email has quoted history that can be tucked away.
    public static bool HasQuote(string html, string? subject = null)
    {
        var a = HtmlMarkers.Match(html);
        var b = TextMarkers.Match(html);
        int? quote = (a.Success, b.Success) switch
        {
            (true, true) => Math.Min(a.Index, b.Index),
            (true, false) => a.Index,
            (false, true) => b.Index,
            _ => null,
        };
        return quote != null && !IsForward(html, subject, quote);
    }

    /// Plain text: what they wrote, and whether anything was trimmed off the end.
    public static (string Main, bool Trimmed) Split(string text, string? subject = null)
    {
        var marker = TextMarkers.Match(text);
        if (IsForward(text, subject, marker.Success ? marker.Index : null)) return (text, false);
        var lines = text.Replace("\r\n", "\n").Split('\n');
        int? cut = null;
        for (var index = 0; index < lines.Length && cut == null; index++)
        {
            var line = lines[index].Trim();
            var next = index + 1 < lines.Length ? lines[index + 1].Trim() : "";
            // "On Tue, 3 Dec 2026 at 10:02, Sarah <sarah@…> wrote:" (sometimes wrapped onto two lines)
            if (line.StartsWith("On ") && (line.EndsWith("wrote:") || next.EndsWith("wrote:"))) cut = index;
            // Outlook: "From: …" followed by "Sent:" or "Date:"
            else if (line.StartsWith("From:") && (next.StartsWith("Sent:") || next.StartsWith("Date:"))) cut = index;
            else if (line.StartsWith("-----Original Message-----") || line.StartsWith("________________________________")) cut = index;
            // A run of "> " lines to the end.
            else if (line.StartsWith('>') && lines.Skip(index).All(l => string.IsNullOrWhiteSpace(l) || l.StartsWith('>'))) cut = index;
        }
        if (cut == null) return (text, false);
        var main = string.Join("\n", lines.Take(cut.Value)).Trim();
        return main.Length == 0 ? (text, false) : (main, true);   // never trim a reply down to nothing
    }
}
