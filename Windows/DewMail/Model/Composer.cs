using System.Globalization;
using System.Text;

namespace DewMail.Model;

/// Builds the email to send, as RFC 822: always HTML (what you wrote, your signature, the quoted email on a reply) with
/// a plain-text copy. With a tracking ID, links go through the server and the 1×1 image is added. A port of the Mac's
/// Tracker.compose, so emails from Windows look exactly like the Mac's.
public static class Composer
{
    /// What a reply quotes, Gmail-style ("On … wrote:"), or a forward's "Forwarded message" block.
    public sealed record Quote(DateTimeOffset Date, Person From, string? Html, string Text, bool Forwarded = false, string Subject = "",
        List<Person>? To = null);

    public static byte[] Compose(Person from, List<Person> to, List<Person> cc, List<Person> bcc, string subject, string bodyHtml,
        string bodyText, string? signature, Quote? quote, string? inReplyTo, string? trackID, List<string> links, string host,
        List<OutgoingFile> attachments, IEnumerable<string>? extraHeaders = null, string? messageID = null,
        IEnumerable<InlinePicture>? pictures = null)
    {
        var sender = from.Name.Length == 0 ? from.Email : $"{GmailApi.EncodeHeader(from.Name)} <{from.Email}>";
        var lines = new List<string>
        {
            $"From: {sender}", "To: " + string.Join(", ", to.Select(p => p.Email)), "Subject: " + GmailApi.EncodeHeader(subject),
            "MIME-Version: 1.0",
        };
        if (cc.Count > 0) lines.Add("Cc: " + string.Join(", ", cc.Select(p => p.Email)));
        // Bcc: Gmail delivers to these and takes the line out of the copies everyone else gets.
        if (bcc.Count > 0) lines.Add("Bcc: " + string.Join(", ", bcc.Select(p => p.Email)));
        if (inReplyTo != null) lines.AddRange([$"In-Reply-To: {inReplyTo}", $"References: {inReplyTo}"]);
        lines.AddRange(extraHeaders ?? []);
        if (messageID != null) lines.Add($"Message-ID: {messageID}");   // the same on every per-person copy

        var plainText = bodyText;
        if (signature != null) plainText += "\n\n-- \n" + GmailApi.StripHTML(signature);
        // Marked, so a draft can be reopened as just what you wrote (without the signature and quote).
        var htmlText = "<!--dew-body-->" + RouteLinks(bodyHtml, trackID, links, host) + "<!--/dew-body-->";
        if (signature != null) htmlText += $"<div class=\"gmail_signature\" style=\"margin-top:14px\">{signature}</div>";
        if (quote != null)
        {
            var when = quote.Date.LocalDateTime.ToString("ddd, d MMM yyyy", CultureInfo.CurrentCulture) + " at " +
                       quote.Date.LocalDateTime.ToString("t", CultureInfo.CurrentCulture);
            // Our own tracking images come out of what's quoted, so they don't travel on and register false opens.
            var original = quote.Html != null ? TrackerFilter.Clean(Emoji.Fix(quote.Html), false, host).Html : Escape(quote.Text).Replace("\n", "<br>");
            if (quote.Forwarded)
            {
                var toList = string.Join(", ", (quote.To ?? []).Select(p => $"{p.DisplayName} <{p.Email}>"));
                plainText += $"\n\n---------- Forwarded message ---------\nFrom: {quote.From.DisplayName} <{quote.From.Email}>\nDate: {when}\n" +
                             $"Subject: {quote.Subject}\nTo: {toList}\n\n" + quote.Text;
                htmlText += "<br><div class=\"gmail_quote\"><div>---------- Forwarded message ---------<br>" +
                            $"From: <b>{Escape(quote.From.DisplayName)}</b> &lt;{Escape(quote.From.Email)}&gt;<br>" +
                            $"Date: {when}<br>Subject: {Escape(quote.Subject)}<br>To: {Escape(toList)}<br></div><br>" + original + "</div>";
            }
            else
            {
                var who = $"{quote.From.DisplayName} &lt;{quote.From.Email}&gt;";
                plainText += $"\n\nOn {when}, {quote.From.DisplayName} <{quote.From.Email}> wrote:\n" +
                             string.Join("\n", quote.Text.Split('\n').Select(l => "> " + l));
                htmlText += $"<br><div class=\"gmail_quote\"><div>On {when}, {who} wrote:</div><blockquote class=\"gmail_quote\" " +
                            "style=\"margin:0 0 0 .8ex;border-left:1px #ccc solid;padding-left:1ex\">" + original + "</blockquote></div>";
            }
        }
        if (trackID != null) htmlText += $"<img src=\"https://{host}/o/{trackID}.gif\" width=\"1\" height=\"1\" alt=\"\" style=\"border:0\">";

        var boundary = "dew-" + GoogleAuth.RandomString(12);
        var htmlPart = new List<string>
        {
            "Content-Type: text/html; charset=utf-8", "Content-Transfer-Encoding: base64", "",
            Base64Lines(Encoding.UTF8.GetBytes("<div dir=\"ltr\">" + htmlText + "</div>")),
        };
        // Pictures in what you wrote: the HTML and the pictures it shows travel together (multipart/related). Only the
        // ones still in it, once each.
        var shown = (pictures ?? []).Where(p => bodyHtml.Contains("cid:" + p.Id, StringComparison.Ordinal)).DistinctBy(p => p.Id).ToList();
        if (shown.Count > 0)
        {
            var related = "dew-" + GoogleAuth.RandomString(12);
            var part = new List<string> { $"Content-Type: multipart/related; boundary=\"{related}\"", "", $"--{related}" };
            part.AddRange(htmlPart);
            foreach (var picture in shown)
            {
                var name = GmailApi.EncodeHeader(picture.FileName).Replace("\"", "'");
                part.AddRange([$"--{related}", $"Content-Type: {picture.MimeType}; name=\"{name}\"", "Content-Transfer-Encoding: base64",
                    $"Content-ID: <{picture.Id}>", $"Content-Disposition: inline; filename=\"{name}\"", "", Base64Lines(picture.Data)]);
            }
            part.Add($"--{related}--");
            htmlPart = part;
        }
        var alternative = new List<string>
        {
            $"Content-Type: multipart/alternative; boundary=\"{boundary}\"", "",
            $"--{boundary}", "Content-Type: text/plain; charset=utf-8", "Content-Transfer-Encoding: base64", "", Base64Lines(Encoding.UTF8.GetBytes(plainText)),
            $"--{boundary}",
        };
        alternative.AddRange(htmlPart);
        alternative.Add($"--{boundary}--");
        if (attachments.Count == 0) lines.AddRange(alternative);
        else
        {
            // Text and HTML first, then each file.
            var mixed = "dew-" + GoogleAuth.RandomString(12);
            lines.AddRange([$"Content-Type: multipart/mixed; boundary=\"{mixed}\"", "", $"--{mixed}"]);
            lines.AddRange(alternative);
            foreach (var file in attachments)
            {
                var name = GmailApi.EncodeHeader(file.Name).Replace("\"", "'");
                lines.AddRange([$"--{mixed}", $"Content-Type: {file.Type}; name=\"{name}\"", $"Content-Disposition: attachment; filename=\"{name}\"",
                    "Content-Transfer-Encoding: base64", "", Base64Lines(file.Data)]);
            }
            lines.Add($"--{mixed}--");
        }
        return Encoding.UTF8.GetBytes(string.Join("\r\n", lines));
    }

    /// Tracked: each link points through the server (/c/<id>/<n>), which counts the click and sends them on.
    static string RouteLinks(string html, string? trackID, List<string> links, string host)
    {
        if (trackID == null) return html;
        for (var i = 0; i < links.Count; i++)
            html = html.Replace($"href=\"{AttributeEscape(links[i])}\"", $"href=\"https://{host}/c/{trackID}/{i}\"");
        return html;
    }

    public static string Escape(string text) => text.Replace("&", "&amp;").Replace("<", "&lt;").Replace(">", "&gt;");
    static string AttributeEscape(string text) => Escape(text).Replace("\"", "&quot;");

    static string Base64Lines(byte[] data)
    {
        var text = Convert.ToBase64String(data);
        var builder = new StringBuilder(text.Length + text.Length / 76 * 2);
        for (var i = 0; i < text.Length; i += 76)
        {
            if (i > 0) builder.Append("\r\n");
            builder.Append(text, i, Math.Min(76, text.Length - i));
        }
        return builder.ToString();
    }
}
