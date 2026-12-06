using System.Text.RegularExpressions;

namespace DewMail.Model;

/// Takes read-tracking out of emails you receive, so loading images doesn't tell senders you've opened them: tiny or
/// hidden images, images from known tracking services, and images whose address looks like an "opened" beacon.
/// Ordinary pictures and logos stay. Dew Mail's own tracking image is always removed, so reading what you sent never
/// counts as the other person opening it. Ported from TrackerFilter.swift.
public static class TrackerFilter
{
    /// Hosts of mail-tracking and email-marketing open beacons (matched on the end of the host name).
    static readonly string[] Hosts =
    [
        "mailtrack.io", "getnotify.com", "t.yesware.com", "track.mixmax.com", "r.superhuman.com", "mailfoogae.appspot.com",
        "bananatag.com", "t.signaux.com", "t.sidekickopen.com", "t.senaluno.com", "track.hubspot.com", "t.hubspotemail.net",
        "t.hubspotfree.net", "tr.cloudmagic.com", "pixel.mailchimp.com", "open.convertkit-mail.com", "pstmrk.it",
        "trk.klaviyomail.com", "ct.sendgrid.net", "emltrk.com", "mltrk.io", "trackcmp.net", "mailstat.us", "replyify.com",
        "cirrusinsight.com", "track.salesloft.com", "app.outreach.io", "t.outreach.io", "polymail.io",
        // host and path: these services' other images (logos, product shots) are fine
        "list-manage.com/track", "mandrillapp.com/track", "sendgrid.net/wf/open", "mailgun.org/o/",
    ];

    /// Paths that are almost always an "opened" beacon.
    static readonly Regex BeaconPath = new(
        @"(/open(\.php|\.aspx|\.gif|\.jpg|\.png)?([/?]|$)|/track(ing)?/open|/wf/open|/e/o/|/o\.gif|/oo/|/ss/o/|/emimp/|/beacon|/pixel(\.gif|\.png)?([/?]|$)|/imp\?|[?&](open|tracking)=)",
        RegexOptions.IgnoreCase | RegexOptions.Compiled);

    static readonly Regex ImgTag = new(@"<img\b[^>]*>", RegexOptions.IgnoreCase | RegexOptions.Compiled);
    static readonly Regex SmallStyle = new(@"(^|;)(width|height|max-width|max-height):[0-3](px)?(;|$)", RegexOptions.Compiled);

    /// The email with trackers removed, and how many were. `ownHost` is the Dew Mail tracking server.
    public static (string Html, int Removed) Clean(string html, bool blockTrackers, string ownHost)
    {
        var removed = 0;
        var output = ImgTag.Replace(html, match =>
        {
            var tag = match.Value;
            var src = Attribute("src", tag) ?? "";
            var own = ownHost.Length > 0 && src.Contains(ownHost, StringComparison.OrdinalIgnoreCase);
            if (!own && !(blockTrackers && IsTracker(tag, src))) return tag;
            if (!own) removed++;
            return "";
        });
        return (output, removed);
    }

    static bool IsTracker(string tag, string src)
    {
        if (!src.StartsWith("http", StringComparison.OrdinalIgnoreCase) && !src.StartsWith("//")) return false;   // attached pictures are fine
        // Tiny or hidden.
        static bool Tiny(string? value) => value != null && double.TryParse(value.Replace("px", ""), out var n) && n <= 3;
        if (Tiny(Attribute("width", tag)) || Tiny(Attribute("height", tag))) return true;
        var style = (Attribute("style", tag) ?? "").Replace(" ", "").ToLowerInvariant();
        if (style.Contains("display:none") || style.Contains("visibility:hidden") || style.Contains("opacity:0") || SmallStyle.IsMatch(style))
            return true;
        // Known services, and beacon-looking addresses.
        var lower = src.ToLowerInvariant();
        var host = Uri.TryCreate(lower.StartsWith("//") ? "https:" + lower : lower, UriKind.Absolute, out var uri) ? uri.Host : "";
        if (Hosts.Any(h => h.Contains('/') ? lower.Contains(h) : host == h || host.EndsWith("." + h))) return true;
        return BeaconPath.IsMatch(lower);
    }

    static string? Attribute(string name, string tag)
    {
        var match = Regex.Match(tag, $@"\b{name}\s*=\s*(""([^""]*)""|'([^']*)'|([^\s>]+))", RegexOptions.IgnoreCase);
        if (!match.Success) return null;
        for (var group = 2; group <= 4; group++) if (match.Groups[group].Success) return match.Groups[group].Value;
        return null;
    }
}
