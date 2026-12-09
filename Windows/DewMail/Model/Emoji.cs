using System.Net;
using System.Text.RegularExpressions;

namespace DewMail.Model;

/// Emoji sent as pictures. Gmail (and Yahoo and others) put an emoji in an HTML email as a little image from their
/// servers, with the emoji itself as its alt text. Remote pictures wait until you allow them, and those emoji would
/// vanish with them, so each becomes the emoji character again: it shows straight away, in Windows' own emoji font,
/// and nothing is fetched.
public static partial class Emoji
{
    /// Emoji the way Outlook writes them in HTML: as the two halves of the character in separate codes
    /// (&amp;#55357;&amp;#56911;), which a browser can't show one at a time (each becomes �). Joined into one, as Gmail
    /// does.
    public static string JoinHalves(string html)
    {
        if (html.IndexOf("&#", StringComparison.Ordinal) < 0) return html;
        return SurrogatePair().Replace(html, pair =>
        {
            static int Value(Group g) => g.Value.StartsWith('x') || g.Value.StartsWith('X')
                ? Convert.ToInt32(g.Value[1..], 16) : int.Parse(g.Value);
            var high = Value(pair.Groups[1]);
            var low = Value(pair.Groups[2]);
            if (high is < 0xD800 or > 0xDBFF || low is < 0xDC00 or > 0xDFFF) return pair.Value;
            return $"&#x{char.ConvertToUtf32((char)high, (char)low):X};";
        });
    }

    /// Both of the above: the emoji in an HTML email, ready to show.
    public static string Fix(string html) => FromImages(JoinHalves(html));

    public static string FromImages(string html)
    {
        if (html.IndexOf("<img", StringComparison.OrdinalIgnoreCase) < 0) return html;
        return ImageTag().Replace(html, tag =>
        {
            var text = tag.Value;
            var emoji = Attribute(text, "data-emoji");
            if (emoji == null)
            {
                // No data-emoji: only an emoji site's picture whose alt text is itself an emoji.
                var src = Attribute(text, "src") ?? "";
                if (!EmojiSource().IsMatch(src)) return text;
                emoji = Attribute(text, "alt");
            }
            if (emoji == null || !LooksLikeEmoji(emoji)) return text;
            return $"<span class=\"dm-emoji\">{WebUtility.HtmlEncode(emoji)}</span>";
        });
    }

    static string? Attribute(string tag, string name)
    {
        var match = Regex.Match(tag, $@"\s{Regex.Escape(name)}\s*=\s*(""([^""]*)""|'([^']*)'|([^\s>]+))", RegexOptions.IgnoreCase);
        if (!match.Success) return null;
        var value = match.Groups[2].Success ? match.Groups[2].Value : match.Groups[3].Success ? match.Groups[3].Value : match.Groups[4].Value;
        return WebUtility.HtmlDecode(value).Trim();
    }

    /// A few characters, none of them letters or digits (so a picture's ordinary alt text is never shown instead).
    static bool LooksLikeEmoji(string text) =>
        text.Length is > 0 and <= 16 && !text.Any(char.IsLetterOrDigit) && text.Any(c => char.IsSurrogate(c) || c > 0x2000);

    [GeneratedRegex(@"&#(x[0-9a-f]{4}|\d{5});&#(x[0-9a-f]{4}|\d{5});", RegexOptions.IgnoreCase)]
    private static partial Regex SurrogatePair();

    [GeneratedRegex(@"<img\b[^>]*>", RegexOptions.IgnoreCase)]
    private static partial Regex ImageTag();

    [GeneratedRegex(@"emoji", RegexOptions.IgnoreCase)]
    private static partial Regex EmojiSource();
}
