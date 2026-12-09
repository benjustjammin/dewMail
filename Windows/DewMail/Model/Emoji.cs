using System.Net;
using System.Text.RegularExpressions;

namespace DewMail.Model;

/// Emoji sent as pictures. Gmail (and Yahoo and others) put an emoji in an HTML email as a little image from their
/// servers, with the emoji itself as its alt text. Remote pictures wait until you allow them, and those emoji would
/// vanish with them, so each becomes the emoji character again: it shows straight away, in Windows' own emoji font,
/// and nothing is fetched.
public static partial class Emoji
{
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

    [GeneratedRegex(@"<img\b[^>]*>", RegexOptions.IgnoreCase)]
    private static partial Regex ImageTag();

    [GeneratedRegex(@"emoji", RegexOptions.IgnoreCase)]
    private static partial Regex EmojiSource();
}
