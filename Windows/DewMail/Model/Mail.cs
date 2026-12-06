using System.Text.Json.Serialization;
using Windows.UI;

namespace DewMail.Model;

/// Someone an email is from or to.
public sealed record Person(string Name, string Email)
{
    [JsonIgnore] public string DisplayName => string.IsNullOrEmpty(Name) ? Email : Name;

    [JsonIgnore]
    public string Initial
    {
        get
        {
            var word = DisplayName.Split([' ', '.', '@'], StringSplitOptions.RemoveEmptyEntries).FirstOrDefault();
            return string.IsNullOrEmpty(word) ? "?" : char.ToUpperInvariant(word[0]).ToString();
        }
    }

    /// A soft, steady colour per person (the same everywhere, and the same as on the Mac), like Newton's avatars.
    [JsonIgnore]
    public Color Color
    {
        get
        {
            // Apple's system blue, indigo, purple, pink, orange, teal, green, cyan, mint, brown.
            Color[] palette =
            [
                Rgb(0, 122, 255), Rgb(88, 86, 214), Rgb(175, 82, 222), Rgb(255, 45, 85), Rgb(255, 149, 0),
                Rgb(48, 176, 199), Rgb(52, 199, 89), Rgb(50, 173, 230), Rgb(0, 199, 190), Rgb(162, 132, 94),
            ];
            long hash = 5381;
            unchecked
            {
                foreach (var rune in Email.ToLowerInvariant().EnumerateRunes()) hash = hash * 33 + rune.Value;
            }
            return palette[(int)(Math.Abs(hash) % palette.Length)];
        }
    }

    static Color Rgb(byte r, byte g, byte b) => Color.FromArgb(255, r, g, b);
}

public enum TrackStatus { Sent, Delivered, Opened, Clicked }

/// Read tracking for one email you sent (per email: only when Track was on).
public sealed class Tracking
{
    public TrackStatus Status { get; set; }
    public DateTimeOffset? OpenedAt { get; set; }
    public int Opens { get; set; }
    public string? Clicked { get; set; }
    public bool Notify { get; set; } = true;
    public List<RecipientTracking>? Recipients { get; set; }
    public List<TrackEvent>? Events { get; set; }

    [JsonIgnore] public int OpenedCount => Recipients?.Count(r => r.Status >= TrackStatus.Opened) ?? 0;
}

/// One person's copy of an email tracked per person.
public sealed class RecipientTracking
{
    public string TrackID { get; set; } = "";
    public string Name { get; set; } = "";
    public string Email { get; set; } = "";
    public TrackStatus Status { get; set; }
    public DateTimeOffset? OpenedAt { get; set; }
    public int Opens { get; set; }
    public DateTimeOffset? RepliedAt { get; set; }
    [JsonIgnore] public string DisplayName => string.IsNullOrEmpty(Name) ? Email : Name;
    [JsonIgnore] public string FirstName => DisplayName.Split(' ')[0];
}

public enum TrackEventKind { Delivered, Opened, Clicked }

/// One thing the tracking server saw.
public sealed class TrackEvent
{
    public TrackEventKind Kind { get; set; }
    public DateTimeOffset At { get; set; }
    public string? Detail { get; set; }
    public string? Device { get; set; }
    public string? Who { get; set; }
}

/// An address you can send from: your Gmail account and its "Send mail as" aliases.
public sealed record Alias(string Email, string Name, string? Signature, bool IsDefault)
{
    [JsonIgnore] public string Id => Email.ToLowerInvariant();
}

/// A file someone sent. Downloaded from Gmail when you open it; small ones arrive with the email.
public sealed class MailAttachment
{
    public string Id { get; set; } = "";
    public string MessageID { get; set; } = "";
    public string Name { get; set; } = "";
    public string Type { get; set; } = "";
    public long Size { get; set; }
    public string? ContentID { get; set; }
    public byte[]? Data { get; set; }
}

public sealed class Message
{
    public string Id { get; set; } = "";
    public Person From { get; set; } = new("", "");
    public List<Person> To { get; set; } = [];
    public List<Person>? Cc { get; set; }
    public DateTimeOffset Date { get; set; }
    public string Body { get; set; } = "";
    public bool IsFromMe { get; set; }
    public Tracking? Tracking { get; set; }
    public string? Subject { get; set; }
    public string? Html { get; set; }
    public string? MessageID { get; set; }
    public List<MailAttachment> Attachments { get; set; } = [];
    public bool HasAttachments { get; set; }
    public string? Calendar { get; set; }
    /// How to stop a mailing list's emails (its List-Unsubscribe header), known once its full text is fetched.
    public Unsubscribe? Unsubscribe { get; set; }
}

/// A mailing list's ways out, from its List-Unsubscribe headers: a one-click address Dew Mail can use by itself, a
/// web page to finish on, or an email to send.
public sealed class Unsubscribe
{
    public string? OneClick { get; set; }
    public string? Web { get; set; }
    public string? Mail { get; set; }

    /// From the headers' text ("<mailto:…>, <https://…>"); null if there's nothing usable.
    public static Unsubscribe? From(string? header, string? post)
    {
        if (header == null) return null;
        var links = header.Split(',').Select(p => p.Trim(' ', '\t', '\r', '\n', '<', '>'))
            .Where(p => Uri.TryCreate(p, UriKind.Absolute, out _)).ToList();
        var result = new Unsubscribe
        {
            Web = links.FirstOrDefault(l => l.StartsWith("https:", StringComparison.OrdinalIgnoreCase) || l.StartsWith("http:", StringComparison.OrdinalIgnoreCase)),
            Mail = links.FirstOrDefault(l => l.StartsWith("mailto:", StringComparison.OrdinalIgnoreCase)),
        };
        // RFC 8058: the sender takes a POST to its https address, no page to visit.
        if (post?.Contains("One-Click", StringComparison.OrdinalIgnoreCase) == true && result.Web?.StartsWith("https:", StringComparison.OrdinalIgnoreCase) == true)
            result.OneClick = result.Web;
        return result.Web == null && result.Mail == null ? null : result;
    }
}

/// A conversation: what the inbox lists and the reading view shows.
public sealed class MailThread
{
    public string Id { get; set; } = "";
    public string Subject { get; set; } = "";
    public List<Message> Messages { get; set; } = [];
    public bool IsStarred { get; set; }
    public bool IsUnread { get; set; }
    public bool IsArchived { get; set; }
    public HashSet<string> Labels { get; set; } = [];
    /// Whether the messages' full text has been fetched (lists only fetch headers and snippets).
    public bool IsLoaded { get; set; } = true;

    [JsonIgnore] public Message Latest => Messages[^1];
    [JsonIgnore] public DateTimeOffset Date => Latest.Date;
    [JsonIgnore] public string Snippet => Latest.Body.Replace("\r", "").Replace('\n', ' ');
    /// Who to show in the list: the other people in the conversation.
    [JsonIgnore]
    public Person Correspondent =>
        Messages.LastOrDefault(m => !m.IsFromMe)?.From ?? Latest.To.FirstOrDefault() ?? Latest.From;
    /// The drop in the list: the newest email's own read tracking, when it's one of yours.
    [JsonIgnore] public Tracking? Tracking => Latest.IsFromMe ? Latest.Tracking : null;
    [JsonIgnore] public bool IsInBin => Labels.Contains("TRASH");
    [JsonIgnore] public bool IsSpam => Labels.Contains("SPAM");
    [JsonIgnore]
    public bool HasAttachments => Messages.Any(m => m.HasAttachments || m.Attachments.Any(a => a.ContentID == null));
}

/// The mailbox tabs.
public enum Mailbox { Inbox, Starred, Sent, Drafts, Archive, Spam, Trash }

public static class MailboxInfo
{
    /// The tabs shown along the top (Spam and the Bin are reached from the labels menu on the Mac; here, the overflow).
    public static readonly Mailbox[] Tabs = [Mailbox.Inbox, Mailbox.Starred, Mailbox.Sent, Mailbox.Drafts, Mailbox.Archive];

    public static string Title(this Mailbox box) => box switch
    {
        Mailbox.Trash => "Bin",
        _ => box.ToString(),
    };

    /// Segoe Fluent Icons: outline and filled.
    public static (string Outline, string Filled) Glyph(this Mailbox box) => box switch
    {
        Mailbox.Inbox => ("", ""),
        Mailbox.Starred => ("", ""),
        Mailbox.Sent => ("", ""),
        Mailbox.Drafts => ("", ""),
        Mailbox.Archive => ("", ""),
        Mailbox.Spam => ("", ""),
        _ => ("", ""),
    };
}

/// One of your Gmail labels (the ones you made, not Gmail's own).
public sealed record GmailLabel(string Id, string Name)
{
    public string Query => "label:" + Name.ToLowerInvariant().Replace(' ', '-').Replace('/', '-');
}
