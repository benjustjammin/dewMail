using System.Globalization;
using System.Text;
using System.Text.RegularExpressions;

namespace DewMail.Model.Mail;

/// One part of an email as it arrives over IMAP: its headers, and either its body or the parts inside it.
public sealed class MimePart
{
    /// Unfolded, still encoded (`=?utf-8?B?…?=`), names as written.
    public List<(string Name, string Value)> Headers { get; set; } = [];
    /// Still transfer-encoded (base64, quoted-printable).
    public byte[] Body { get; set; } = [];
    public List<MimePart> Parts { get; set; } = [];

    public string? Header(string name)
    {
        foreach (var header in Headers)
            if (header.Name.Equals(name, StringComparison.OrdinalIgnoreCase)) return header.Value;
        return null;
    }

    /// Read as text, with any `=?…?=` words decoded.
    public string? DecodedHeader(string name) => Header(name) is { } value ? Mime.DecodeHeader(value) : null;

    /// "text/html", lower case; "text/plain" when there's none.
    public string Type
    {
        get
        {
            var type = Mime.Value(Header("Content-Type") ?? "").ToLowerInvariant();
            return type.Length == 0 ? "text/plain" : type;
        }
    }

    public Dictionary<string, string> TypeParameters => Mime.Parameters(Header("Content-Type") ?? "");
    public Dictionary<string, string> DispositionParameters => Mime.Parameters(Header("Content-Disposition") ?? "");
    public bool IsAttachmentDisposition => Mime.Value(Header("Content-Disposition") ?? "").ToLowerInvariant() == "attachment";

    public string? FileName
    {
        get
        {
            var raw = DispositionParameters.GetValueOrDefault("filename") ?? TypeParameters.GetValueOrDefault("name");
            if (raw == null) return null;
            var name = Mime.DecodeHeader(raw);
            return name.Length == 0 ? null : name;
        }
    }

    public string? ContentID => Header("Content-ID")?.Trim('<', '>', ' ', '\t');

    /// The body with its transfer encoding undone.
    public byte[] Decoded => Mime.Value(Header("Content-Transfer-Encoding") ?? "").ToLowerInvariant() switch
    {
        "base64" => Mime.Base64(Body),
        "quoted-printable" => Mime.QuotedPrintable(Body),
        _ => Body,
    };

    /// The body as text, in its character set.
    public string Text => Mime.String(Decoded, TypeParameters.GetValueOrDefault("charset"));

    /// Every part, this one first, depth first.
    public List<MimePart> All
    {
        get
        {
            var all = new List<MimePart> { this };
            foreach (var part in Parts) all.AddRange(part.All);
            return all;
        }
    }
}

/// The parts that make up what you read, and the files.
public sealed class MimeContents
{
    public string? Plain { get; set; }
    public string? Html { get; set; }
    public string? Calendar { get; set; }
    public List<MailAttachment> Attachments { get; set; } = [];
}

/// Reading emails fetched over IMAP: their parts, header values, encodings, and Dew Mail's messages from them.
public static class Mime
{
    // Older names' character sets (windows-1252, iso-2022-jp and the like).
    static Mime() => Encoding.RegisterProvider(CodePagesEncodingProvider.Instance);

    // Parsing

    /// A whole email (or as much of it as arrived: a cut-off one still gives what it has).
    public static MimePart Parse(byte[] data)
    {
        var (headerEnd, bodyStart) = HeaderBoundary(data);
        var part = new MimePart
        {
            Headers = Headers(data[..headerEnd]),
            Body = bodyStart < data.Length ? data[bodyStart..] : [],
        };
        var type = part.Type;
        if (type.StartsWith("multipart/", StringComparison.Ordinal)
            && part.TypeParameters.GetValueOrDefault("boundary") is { Length: > 0 } boundary)
            part.Parts = Split(part.Body, boundary).Select(Parse).ToList();
        else if (type == "message/rfc822" && !part.IsAttachmentDisposition)
            part.Parts = [Parse(part.Decoded)];
        return part;
    }

    /// Just the headers (a reply to `BODY.PEEK[HEADER]`).
    public static List<(string Name, string Value)> Headers(byte[] data)
    {
        var text = Encoding.UTF8.GetString(data);
        var output = new List<(string Name, string Value)>();
        foreach (var raw in text.Split('\n'))
        {
            var line = raw.EndsWith('\r') ? raw[..^1] : raw;
            if (line.Length > 0 && (line[0] == ' ' || line[0] == '\t'))
            {
                // A folded line carries on the one before.
                if (output.Count > 0) output[^1] = (output[^1].Name, output[^1].Value + " " + line.Trim(' ', '\t'));
            }
            else if (line.IndexOf(':') is var colon and >= 0)
            {
                output.Add((line[..colon].Trim(' ', '\t'), line[(colon + 1)..].Trim(' ', '\t')));
            }
        }
        return output;
    }

    /// Where the headers end and the body starts (after the first blank line).
    static (int, int) HeaderBoundary(byte[] bytes)
    {
        for (var i = 0; i < bytes.Length; i++)
        {
            if (bytes[i] != 10) continue;
            if (i + 1 < bytes.Length && bytes[i + 1] == 10) return (i, i + 2);
            if (i + 2 < bytes.Length && bytes[i + 1] == 13 && bytes[i + 2] == 10) return (i, i + 3);
        }
        return (bytes.Length, bytes.Length);
    }

    /// A multipart body's parts, between its "--boundary" lines.
    static List<byte[]> Split(byte[] bytes, string boundary)
    {
        var marker = Encoding.UTF8.GetBytes("--" + boundary);
        var parts = new List<byte[]>();
        int? start = null;
        var lineStart = 0;
        while (lineStart <= bytes.Length)
        {
            var lineEnd = lineStart;
            while (lineEnd < bytes.Length && bytes[lineEnd] != 10) lineEnd++;
            var isMarker = lineEnd - lineStart >= marker.Length && bytes.AsSpan(lineStart, marker.Length).SequenceEqual(marker);
            if (isMarker)
            {
                if (start is { } from)
                {
                    // The line break before the marker belongs to the marker.
                    var end = lineStart;
                    if (end > from && bytes[end - 1] == 10) end--;
                    if (end > from && bytes[end - 1] == 13) end--;
                    parts.Add(bytes[from..Math.Max(from, end)]);
                }
                var rest = bytes.AsSpan((lineStart + marker.Length)..lineEnd);
                if (rest.StartsWith("--"u8)) return parts;   // "--boundary--": the end
                start = Math.Min(lineEnd + 1, bytes.Length);
            }
            if (lineEnd >= bytes.Length) break;
            lineStart = lineEnd + 1;
        }
        // Cut off before the closing marker: keep what there is.
        if (start is { } last && last < bytes.Length) parts.Add(bytes[last..]);
        return parts;
    }

    // Header values

    /// "text/html; charset=utf-8" → "text/html".
    public static string Value(string header)
    {
        var semicolon = header.IndexOf(';');
        return (semicolon < 0 ? header : header[..semicolon]).Trim(' ', '\t');
    }

    /// A header's `; name=value` parameters, names in lower case; RFC 2231's `name*=utf-8''…` and
    /// `name*0*=…; name*1*=…` put back together and decoded.
    public static Dictionary<string, string> Parameters(string header)
    {
        var plain = new Dictionary<string, string>();
        var pieces = new Dictionary<string, List<(int Index, string Value, bool Encoded)>>();
        var semicolon = header.IndexOf(';');
        if (semicolon < 0) return plain;
        var at = semicolon + 1;
        while (at < header.Length)
        {
            while (at < header.Length && header[at] is ' ' or '\t' or ';') at++;
            var equals = header.IndexOf('=', at);
            if (equals < 0) break;
            var name = header[at..equals].Trim(' ', '\t').ToLowerInvariant();
            at = equals + 1;
            while (at < header.Length && header[at] == ' ') at++;
            var value = new StringBuilder();
            if (at < header.Length && header[at] == '"')
            {
                at++;
                while (at < header.Length && header[at] != '"')
                {
                    if (header[at] == '\\' && header.Length - at > 1) at++;
                    value.Append(header[at]);
                    at++;
                }
                at++;
            }
            else
            {
                var stop = header.IndexOf(';', at);
                if (stop < 0) stop = header.Length;
                value.Append(header[at..stop].Trim(' ', '\t'));
                at = stop;
            }
            var star = name.IndexOf('*');
            if (star >= 0)
            {
                var stem = name[..star];
                var tail = name[(star + 1)..];
                var encoded = tail.EndsWith('*') || tail.Length == 0;
                var index = int.TryParse(tail.Trim('*'), out var n) ? n : 0;
                if (!pieces.TryGetValue(stem, out var list)) pieces[stem] = list = [];
                list.Add((index, value.ToString(), encoded));
            }
            else
            {
                plain[name] = value.ToString();
            }
        }
        foreach (var (name, parts) in pieces)
        {
            var charset = "utf-8";
            var bytes = new List<byte>();
            var position = 0;
            foreach (var (_, raw, encoded) in parts.OrderBy(p => p.Index))
            {
                var value = raw;
                if (encoded && position == 0)
                {
                    // charset'language'text
                    var fields = value.Split('\'', 3);
                    if (fields.Length == 3) { charset = fields[0].Length == 0 ? "utf-8" : fields[0]; value = fields[2]; }
                }
                bytes.AddRange(encoded ? PercentDecoded(value) : Encoding.UTF8.GetBytes(value));
                position++;
            }
            plain[name] = String(bytes.ToArray(), charset);
        }
        return plain;
    }

    static byte[] PercentDecoded(string text)
    {
        var input = Encoding.UTF8.GetBytes(text);
        var output = new List<byte>(input.Length);
        for (var i = 0; i < input.Length; i++)
        {
            // A "%" that isn't followed by two hex digits is kept as it is, with what follows it.
            if (input[i] == '%' && i + 2 < input.Length && Hex(input[i + 1]) is { } high && Hex(input[i + 2]) is { } low)
            {
                output.Add((byte)(high << 4 | low));
                i += 2;
                continue;
            }
            output.Add(input[i]);
        }
        return output.ToArray();
    }

    /// RFC 2047: `=?utf-8?B?8J+Yig==?=` and `=?iso-8859-1?Q?caf=E9?=` back into text. Spaces between two encoded
    /// words don't count, and an emoji split across two words is joined before it's read.
    public static string DecodeHeader(string text)
    {
        if (!text.Contains("=?")) return text;
        var matches = EncodedWord.Matches(text);
        if (matches.Count == 0) return text;
        var output = new StringBuilder();
        var cursor = 0;
        (string Charset, List<byte> Bytes)? pending = null;
        void Flush()
        {
            if (pending is { } current) output.Append(String(current.Bytes.ToArray(), current.Charset));
            pending = null;
        }
        foreach (Match match in matches)
        {
            var between = text[cursor..match.Index];
            if (!(pending != null && between.All(char.IsWhiteSpace)))
            {
                Flush();
                output.Append(between);
            }
            var charset = match.Groups[1].Value.Split('*', StringSplitOptions.RemoveEmptyEntries).FirstOrDefault() ?? "utf-8";
            var encoding = match.Groups[2].Value.ToUpperInvariant();
            var payload = match.Groups[3].Value;
            var bytes = encoding == "B" ? Base64(Encoding.UTF8.GetBytes(payload))
                : QuotedPrintable(Encoding.UTF8.GetBytes(payload.Replace('_', ' ')));
            if (pending is { } same && same.Charset.Equals(charset, StringComparison.OrdinalIgnoreCase))
            {
                same.Bytes.AddRange(bytes);
            }
            else
            {
                Flush();
                pending = (charset, new List<byte>(bytes));
            }
            cursor = match.Index + match.Length;
        }
        Flush();
        output.Append(text[cursor..]);
        return output.ToString();
    }

    static readonly Regex EncodedWord = new(@"=\?([^?\s]+)\?([BbQq])\?([^?\s]*)\?=", RegexOptions.Compiled);

    /// "Name <a@b.com>, "Smith, Jo" <c@d.com>, e@f.com" → people. Commas inside quotes or angle brackets don't split.
    public static List<Person> Addresses(string? header)
    {
        if (string.IsNullOrWhiteSpace(header)) return [];
        var people = new List<Person>();
        var current = new StringBuilder();
        bool quoted = false, angle = false, escaped = false;
        foreach (var character in header)
        {
            if (escaped) { current.Append(character); escaped = false; continue; }
            switch (character)
            {
                case '\\' when quoted: escaped = true; continue;
                case '"': quoted = !quoted; break;
                case '<' when !quoted: angle = true; break;
                case '>' when !quoted: angle = false; break;
                case ',' or ';':
                    if (!quoted && !angle)
                    {
                        if (Person(current.ToString()) is { } person) people.Add(person);
                        current.Clear();
                        continue;
                    }
                    break;
            }
            current.Append(character);
        }
        if (Person(current.ToString()) is { } last) people.Add(last);
        return people;
    }

    public static Person? Person(string text)
    {
        var trimmed = text.Trim();
        // Group syntax ("undisclosed-recipients:;") has no one in it.
        var colon = trimmed.IndexOf(':');
        if (colon >= 0 && !trimmed.Contains('<') && (!trimmed.Contains('@') || trimmed.EndsWith(':')))
            trimmed = trimmed[(colon + 1)..];
        if (trimmed.Length == 0) return null;
        int open = trimmed.LastIndexOf('<'), close = trimmed.LastIndexOf('>');
        if (open >= 0 && close > open)
        {
            var name = DecodeHeader(trimmed[..open].Trim(' ', '\t', '"'));
            var email = trimmed[(open + 1)..close].Trim(' ', '\t');
            return email.Length == 0 ? null : new Person(name.Replace("\\\"", "\""), email);
        }
        // "a@b.com (Name)", the old way.
        var paren = trimmed.IndexOf('(');
        if (paren >= 0 && trimmed.EndsWith(')') && paren < trimmed.Length - 1)
        {
            var email = trimmed[..paren].Trim(' ', '\t');
            var name = DecodeHeader(trimmed[(paren + 1)..^1]);
            return new Person(name, email);
        }
        return trimmed.Contains('@') ? new Person("", trimmed) : null;
    }

    /// A Date header ("Tue, 10 Dec 2026 09:41:00 +0000", with or without the day name, seconds, or a "(GMT)" after).
    public static DateTimeOffset? Date(string? header)
    {
        var text = header?.Trim(' ', '\t');
        if (string.IsNullOrEmpty(text)) return null;
        var paren = text.IndexOf('(');
        if (paren >= 0) text = text[..paren].Trim(' ', '\t');
        var comma = text.IndexOf(',');
        if (comma >= 0) text = text[(comma + 1)..].Trim(' ', '\t');
        var words = Regex.Replace(text, @"\s+", " ").Split(' ', StringSplitOptions.RemoveEmptyEntries);
        return words.Length == 5 ? DateFromParts(words[0], words[1], words[2], words[3], words[4]) : null;
    }

    static readonly string[] Months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"];

    /// Zone names a Date header may use instead of "+0000" (the Mac's formatters know these).
    static readonly Dictionary<string, int> ZoneHours = new(StringComparer.OrdinalIgnoreCase)
    {
        ["UT"] = 0, ["UTC"] = 0, ["GMT"] = 0, ["Z"] = 0,
        ["EST"] = -5, ["EDT"] = -4, ["CST"] = -6, ["CDT"] = -5, ["MST"] = -7, ["MDT"] = -6, ["PST"] = -8, ["PDT"] = -7,
        ["BST"] = 1, ["CET"] = 1, ["CEST"] = 2, ["EET"] = 2, ["EEST"] = 3,
    };

    /// "10", "Dec", "2026" (or "26"), "09:41" or "09:41:00", and "+0000" or a zone's name: the date, or null.
    /// Shared with IMAP's INTERNALDATE ("17-Jul-1996 02:44:25 -0700").
    internal static DateTimeOffset? DateFromParts(string day, string month, string year, string time, string zone)
    {
        if (!int.TryParse(day, NumberStyles.None, CultureInfo.InvariantCulture, out var d)) return null;
        var m = month.Length >= 3 ? Array.IndexOf(Months, month[..3].ToLowerInvariant()) + 1 : 0;
        if (m == 0 || !int.TryParse(year, NumberStyles.None, CultureInfo.InvariantCulture, out var y)) return null;
        if (year.Length == 2) y += y < 50 ? 2000 : 1900;
        var clock = time.Split(':');
        if (clock.Length is not (2 or 3)) return null;
        var numbers = new int[3];
        for (var i = 0; i < clock.Length; i++)
            if (!int.TryParse(clock[i], NumberStyles.None, CultureInfo.InvariantCulture, out numbers[i])) return null;
        TimeSpan offset;
        if (zone.Length >= 5 && zone[0] is '+' or '-')
        {
            var digits = zone[1..].Replace(":", "");
            if (digits.Length != 4 || !int.TryParse(digits, NumberStyles.None, CultureInfo.InvariantCulture, out var hhmm)) return null;
            offset = new TimeSpan(hhmm / 100, hhmm % 100, 0);
            if (zone[0] == '-') offset = -offset;
        }
        else if (ZoneHours.TryGetValue(zone, out var hours)) offset = TimeSpan.FromHours(hours);
        else return null;
        try { return new DateTimeOffset(y, m, d, numbers[0], numbers[1], numbers[2], offset); }
        catch (ArgumentException) { return null; }
    }

    /// Message-ID-style lists ("<a@b> <c@d>") → the IDs, with their angle brackets.
    public static List<string> MessageIDs(string? header)
    {
        var ids = new List<string>();
        if (header == null) return ids;
        var at = 0;
        while (header.IndexOf('<', at) is var open and >= 0 && header.IndexOf('>', open) is var close and >= 0)
        {
            ids.Add(header[open..(close + 1)]);
            at = close + 1;
        }
        return ids;
    }

    // Encodings

    public static byte[] Base64(byte[] data)
    {
        // Anything that isn't base64 (line breaks, spaces) is left out, as the Mac's ignoreUnknownCharacters does.
        var clean = data.Where(IsBase64).Select(b => (char)b).ToArray();
        var output = new byte[clean.Length];
        if (Convert.TryFromBase64Chars(clean, output, out var written)) return output[..written];
        // A cut-off base64 body: whole groups of four only.
        var quads = clean[..(clean.Length / 4 * 4)];
        return Convert.TryFromBase64Chars(quads, output, out written) ? output[..written] : [];
    }

    static bool IsBase64(byte b) => b is >= 65 and <= 90 or >= 97 and <= 122 or >= 48 and <= 57 or 43 or 47 or 61;

    static int? Hex(byte b) => b switch
    {
        >= 48 and <= 57 => b - 48,
        >= 65 and <= 70 => b - 55,
        >= 97 and <= 102 => b - 87,
        _ => null,
    };

    public static byte[] QuotedPrintable(byte[] bytes)
    {
        var output = new List<byte>(bytes.Length);
        var i = 0;
        while (i < bytes.Length)
        {
            var b = bytes[i];
            if (b == '=')
            {
                if (i + 1 < bytes.Length && bytes[i + 1] == 10) { i += 2; continue; }                          // soft break
                if (i + 2 < bytes.Length && bytes[i + 1] == 13 && bytes[i + 2] == 10) { i += 3; continue; }
                if (i + 2 < bytes.Length && Hex(bytes[i + 1]) is { } high && Hex(bytes[i + 2]) is { } low)
                {
                    output.Add((byte)(high << 4 | low));
                    i += 3;
                    continue;
                }
            }
            output.Add(b);
            i++;
        }
        return output.ToArray();
    }

    static readonly UTF8Encoding StrictUtf8 = new(false, true);

    /// Bytes as text in the named character set (UTF-8 if it's unknown or wrong, then Windows-1252, which can't fail).
    public static string String(byte[] data, string? charset)
    {
        if (charset != null)
        {
            var name = charset.Trim('"', ' ').ToLowerInvariant();
            if (Lookup(name) is { } encoding)
            {
                // Emails that say Latin-1 are nearly always really Windows-1252 (curly quotes, €).
                if (encoding.CodePage == 28591 || name is "us-ascii" or "ascii") encoding = Lookup("windows-1252")!;
                if ((encoding.CodePage != 1252 || TryDecode(StrictUtf8, data) == null) && TryDecode(encoding, data) is { } text)
                    return text;
            }
        }
        return TryDecode(StrictUtf8, data) ?? Encoding.GetEncoding(1252).GetString(data);
    }

    /// The character set by its IANA name, failing (rather than guessing) on bytes it can't read; null if unknown.
    static Encoding? Lookup(string name)
    {
        name = name switch
        {
            "utf8" => "utf-8",
            "cp1252" or "win-1252" => "windows-1252",
            "latin1" or "latin-1" => "iso-8859-1",
            _ => name,
        };
        if (name.Length == 0) return null;
        try { return Encoding.GetEncoding(name, EncoderFallback.ExceptionFallback, DecoderFallback.ExceptionFallback); }
        catch (ArgumentException) { return null; }
        catch (NotSupportedException) { return null; }
    }

    static string? TryDecode(Encoding encoding, byte[] data)
    {
        try { return encoding.GetString(data); }
        catch (DecoderFallbackException) { return null; }
    }

    // Into Dew Mail's messages

    public static MimeContents Contents(MimePart root, string messageID)
    {
        var output = new MimeContents();
        var index = 0;
        void Walk(MimePart part)
        {
            index++;
            var type = part.Type;
            if (type.StartsWith("multipart/", StringComparison.Ordinal))
            {
                foreach (var child in part.Parts) Walk(child);
                return;
            }
            if (type == "message/rfc822" && part.Parts.Count > 0 && !part.IsAttachmentDisposition)
            {
                Walk(part.Parts[0]);
                return;
            }
            var name = part.FileName;
            var contentID = part.ContentID;
            var isFile = part.IsAttachmentDisposition || (name != null && !(type == "text/plain" || type == "text/html"))
                         || (contentID != null && !type.StartsWith("text/", StringComparison.Ordinal));
            if (!isFile)
            {
                if (type == "text/plain" && output.Plain == null) { output.Plain = part.Text; return; }
                if (type == "text/html" && output.Html == null) { output.Html = part.Text; return; }
                if (type == "text/calendar" && output.Calendar == null) { output.Calendar = part.Text; return; }
            }
            if (!(isFile || type.StartsWith("image/", StringComparison.Ordinal) || type.StartsWith("application/", StringComparison.Ordinal))) return;
            var data = part.Decoded;
            output.Attachments.Add(new MailAttachment
            {
                Id = $"{messageID}#{index}", MessageID = messageID, Name = name ?? contentID ?? "Attachment",
                Type = type, Size = data.Length, ContentID = contentID, Data = data,
            });
        }
        Walk(root);
        return output;
    }

    /// A Dew Mail message from a whole email (or only its headers and the start of its text, for the list).
    public static Message Message(MimePart root, string id, bool full, ISet<string> me, bool isSent, DateTimeOffset? fallbackDate)
    {
        var from = Addresses(root.Header("From")).FirstOrDefault() ?? new Person("", "");
        var contents = Contents(root, id);
        // The HTML as it came: on Windows, Emoji.Fix runs when it's shown (as for Gmail's), and Windows draws
        // Outlook's Wingdings smileys itself, so the Mac's outlookSmileys isn't needed.
        string readable;
        if (contents.Plain is { } plain && !string.IsNullOrWhiteSpace(plain))
        {
            readable = GmailApi.DecodeEntities(plain).Replace("\r\n", "\n");
        }
        else
        {
            // A preview can stop part-way through the page's styles: what's left of them isn't text.
            var html = full || contents.Html == null ? contents.Html : UnclosedStyles.Replace(contents.Html, "");
            readable = html != null ? GmailApi.StripHTML(html) : "";
        }
        return new Message
        {
            Id = id, From = from,
            To = Addresses(root.Header("To")),
            Cc = root.Header("Cc") is { } cc ? Addresses(cc) : null,
            Date = (Date(root.Header("Date")) ?? fallbackDate ?? DateTimeOffset.Now).ToLocalTime(),
            Body = full ? readable : Snippet(readable),
            IsFromMe = isSent || me.Contains(from.Email.ToLowerInvariant()),
            Subject = root.DecodedHeader("Subject"),
            Html = full ? contents.Html : null,
            MessageID = root.Header("Message-ID")?.Trim(' ', '\t'),
            Attachments = full ? contents.Attachments : [],
            HasAttachments = root.Type == "multipart/mixed" || contents.Attachments.Any(a => a.ContentID == null),
            Calendar = full ? contents.Calendar : null,
            Unsubscribe = Unsubscribe.From(root.Header("List-Unsubscribe"), root.Header("List-Unsubscribe-Post")),
        };
    }

    static readonly Regex UnclosedStyles = new(@"(?is)<(style|script|head)\b(?!.*</\1>).*", RegexOptions.Compiled);

    /// The start of an email's text, on one line, as the list shows it.
    public static string Snippet(string text)
    {
        var lines = text.Split(['\n', '\r', (char)0x2028, (char)0x2029, '\u0085', '\u000B', '\u000C'], StringSplitOptions.RemoveEmptyEntries)
            .Where(line => !line.StartsWith('>'));
        var joined = Regex.Replace(string.Join(" ", lines), @"\s+", " ").Trim();
        if (joined.Length <= 200) return joined;
        // Not through the middle of an emoji.
        var cut = char.IsHighSurrogate(joined[199]) ? 199 : 200;
        return joined[..cut];
    }
}
