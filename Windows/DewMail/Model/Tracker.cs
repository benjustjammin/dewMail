using System.Net.Http.Headers;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;

namespace DewMail.Model;

/// Read tracking on Windows. The Mac keeps which sent emails are tracked in iCloud, which Windows can't read, so here
/// they're found in Gmail instead: a tracked email carries its tracking image (https://<server>/o/<id>.gif), so each
/// recent sent email is looked at once and the answer remembered. The server's opens and clicks are kept on this PC
/// (all of them, so an email found later still gets its whole history) and folded into each email's drop the same way
/// the Mac does it.
///
/// One difference from the Mac: an email tracked per person went as one copy each, but Gmail keeps only one copy in
/// Sent, so Windows sees the opens of that one person.
public sealed class Tracker
{
    /// One thing the server saw.
    public sealed record ServerEvent(string Id, string Kind, double At, string? Detail, string? Device);

    public string Host { get => Settings.Get("trackHost", DefaultHost); set => Settings.Set("trackHost", value.Trim()); }
    public const string DefaultHost = "dewmail.srv1707662.hstgr.cloud";

    /// The server's key: on the Mac it's entered once and synced through iCloud; here it's typed in (Settings).
    public string Key
    {
        get => SecretStore.Read("trackKey") ?? "";
        set { if (string.IsNullOrWhiteSpace(value)) SecretStore.Delete("trackKey"); else SecretStore.Write("trackKey", value.Trim()); }
    }

    public bool IsSetUp => Key.Length > 0 && Host.Length > 0;

    /// Tell me when a tracked email is first opened or a link first clicked (the Mac asks per email; Windows can't
    /// see that choice, so it's one setting here).
    public bool Notify { get => Settings.Get("trackNotify", true); set => Settings.Set("trackNotify", value); }

    /// Gmail message ID → its tracking ID ("" when it isn't tracked). Each sent email is looked at once.
    readonly Dictionary<string, string> scanned = Load<Dictionary<string, string>>("trackScan.json") ?? [];
    readonly List<ServerEvent> events = Load<List<ServerEvent>>("trackEvents.json") ?? [];
    readonly HashSet<string> notified = Settings.Get<HashSet<string>>("trackNotified", []);
    double since = Settings.Get("trackSince", 0.0);
    Dictionary<string, Tracking>? folded;

    static readonly Regex Image = new(@"/o/([A-Za-z0-9_-]{16,64})\.gif", RegexOptions.Compiled);

    public bool IsScanned(string messageID) => scanned.ContainsKey(messageID);

    /// The tracking ID in an email you sent, if it has Dew Mail's image from your server.
    public string? TrackIDIn(string html)
    {
        foreach (Match match in Image.Matches(html))
        {
            var before = html[Math.Max(0, match.Index - Host.Length - 12)..match.Index];
            if (before.Contains(Host, StringComparison.OrdinalIgnoreCase)) return match.Groups[1].Value;
        }
        return null;
    }

    /// Records what a sent email's HTML says (null HTML: a plain-text email, so not tracked).
    public void Learn(string messageID, string? html)
    {
        var id = html != null ? TrackIDIn(html) ?? "" : "";
        if (scanned.TryGetValue(messageID, out var known) && known == id) return;
        scanned[messageID] = id;
        folded = null;
        Save("trackScan.json", scanned);
    }

    /// Each tracked email's news, by Gmail message ID.
    public IReadOnlyDictionary<string, Tracking> ByMessage => folded ??= Fold();

    Dictionary<string, Tracking> Fold()
    {
        var byTrack = events.GroupBy(e => e.Id).ToDictionary(g => g.Key, g => g.OrderBy(e => e.At).ToList());
        var result = new Dictionary<string, Tracking>();
        foreach (var (messageID, trackID) in scanned)
        {
            if (trackID.Length == 0) continue;
            var tracking = new Tracking { Status = TrackStatus.Sent, Events = [] };
            // Sent from here per person: each person's copy has its own ID, and their opens show separately.
            var people = (copies.GetValueOrDefault(messageID) ?? []).Select(c => new RecipientTracking
            {
                TrackID = c.TrackID, Name = c.Name, Email = c.Email,
            }).ToList();
            var ids = people.Count > 0 ? people.Select(p => p.TrackID).ToList() : [trackID];
            var all = ids.SelectMany(id => (byTrack.GetValueOrDefault(id) ?? []).Select(e => (id, e))).OrderBy(p => p.e.At);
            foreach (var (id, e) in all)
            {
                var at = DateTimeOffset.FromUnixTimeMilliseconds((long)(e.At * 1000)).ToLocalTime();
                if (!Enum.TryParse<TrackEventKind>(e.Kind, true, out var kind)) continue;
                var person = people.FirstOrDefault(p => p.TrackID == id);
                Count(kind, at, e.Detail,
                    status => tracking.Status = status, () => tracking.Status, () => tracking.Opens++, when => tracking.OpenedAt = Earliest(tracking.OpenedAt, when));
                if (kind == TrackEventKind.Clicked) tracking.Clicked = LastPart(e.Detail);
                if (person != null)
                    Count(kind, at, e.Detail,
                        status => person.Status = status, () => person.Status, () => person.Opens++, when => person.OpenedAt = Earliest(person.OpenedAt, when));
                tracking.Events.Add(new TrackEvent
                {
                    Kind = kind, At = at, Detail = string.IsNullOrEmpty(e.Detail) ? null : e.Detail, Device = e.Device, Who = person?.Email,
                });
            }
            if (tracking.Events.Count > 30) tracking.Events = tracking.Events[^30..];
            if (people.Count > 0) tracking.Recipients = people;
            result[messageID] = tracking;
        }
        return result;
    }

    /// One event's effect on an email's (or one person's) status, the same way the Mac counts them.
    static void Count(TrackEventKind kind, DateTimeOffset at, string? detail, Action<TrackStatus> set, Func<TrackStatus> get, Action opened,
        Action<DateTimeOffset> first)
    {
        switch (kind)
        {
            case TrackEventKind.Delivered:
                if (get() < TrackStatus.Delivered) set(TrackStatus.Delivered);
                break;
            case TrackEventKind.Opened:
                if (get() < TrackStatus.Opened) set(TrackStatus.Opened);
                opened();
                first(at);
                break;
            case TrackEventKind.Clicked:
                set(TrackStatus.Clicked);
                first(at);
                break;
        }
    }

    static DateTimeOffset Earliest(DateTimeOffset? a, DateTimeOffset b) => a is { } x && x < b ? x : b;

    // Sending from Windows

    /// One person's copy of an email tracked per person (sent from this PC).
    public sealed record Copy(string TrackID, string Name, string Email);
    readonly Dictionary<string, List<Copy>> copies = Load<Dictionary<string, List<Copy>>>("trackCopies.json") ?? [];

    /// Tells the server about a tracked email before it goes, so only its own links will redirect. `alert`: the wording
    /// for the iPhone's alerts (the server pushes them the moment it's first opened or a link first clicked).
    public async Task RegisterAsync(string trackID, List<string> links, Dictionary<string, string>? alert)
    {
        var body = new JsonObject { ["id"] = trackID, ["links"] = new JsonArray(links.Select(l => (JsonNode)l).ToArray()) };
        if (alert != null) body["alert"] = new JsonObject(alert.Select(p => KeyValuePair.Create(p.Key, (JsonNode?)p.Value)));
        using var request = new HttpRequestMessage(HttpMethod.Post, $"https://{Host}/v1/messages")
        {
            Content = new StringContent(body.ToJsonString(), System.Text.Encoding.UTF8, "application/json"),
        };
        request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", Key);
        using var response = await Http.Client.SendAsync(request);
        if (!response.IsSuccessStatusCode)
            throw new InvalidOperationException("The tracking server didn't accept this email, so it wasn't sent. Try again, or turn Track off.");
    }

    /// A tracked email just sent from here: no need to look for it in Gmail.
    public void Remember(string messageID, string trackID, List<Copy>? people = null)
    {
        scanned[messageID] = trackID;
        Save("trackScan.json", scanned);
        if (people != null)
        {
            copies[messageID] = people;
            Save("trackCopies.json", copies);
        }
        folded = null;
    }

    /// The alerts' wording (the same as the app's own): who opened what, when tracked per person.
    public static Dictionary<string, string> AlertText(string subject, string to, string? person = null)
    {
        var about = subject.Length == 0 ? "your email" : $"“{subject}”";
        if (!string.IsNullOrEmpty(person)) return new() { ["opened"] = $"{person} just opened {about}.", ["clicked"] = $"{person} clicked a link in {about}." };
        var what = (subject.Length == 0 ? "Your email" : $"“{subject}”") + (to.Length == 0 ? "" : $" to {to}");
        return new() { ["opened"] = $"{what} was just opened.", ["clicked"] = $"{what}: someone clicked a link." };
    }

    static string? LastPart(string? link) =>
        Uri.TryCreate(link, UriKind.Absolute, out var uri) && uri.Segments.LastOrDefault()?.Trim('/') is { Length: > 0 } last
            ? Uri.UnescapeDataString(last) : link;

    /// Fetches what the server has seen since last time. Returns the events that are new to this PC.
    public async Task<List<ServerEvent>> RefreshAsync()
    {
        if (!IsSetUp) return [];
        var fresh = new List<ServerEvent>();
        var known = events.Select(e => (e.Id, e.Kind, e.At)).ToHashSet();
        while (true)
        {
            var json = await RequestAsync($"/v1/events?since={since.ToString(System.Globalization.CultureInfo.InvariantCulture)}");
            var list = (json?["events"] as JsonArray ?? []).OfType<JsonObject>().Select(e => new ServerEvent(
                e["id"]?.GetValue<string>() ?? "", e["kind"]?.GetValue<string>() ?? "", e["at"]?.GetValue<double>() ?? 0,
                e["detail"]?.GetValue<string>(), e["device"]?.GetValue<string>())).ToList();
            foreach (var e in list.Where(e => known.Add((e.Id, e.Kind, e.At)))) fresh.Add(e);
            // The server gives at most 1,000 at a time, oldest first: carry on from the last one.
            if (list.Count >= 1000) { since = list[^1].At; continue; }
            since = json?["now"]?.GetValue<double>() ?? since;
            break;
        }
        Settings.Set("trackSince", since);
        if (fresh.Count > 0)
        {
            events.AddRange(fresh);
            if (events.Count > 50_000) events.RemoveRange(0, events.Count - 50_000);
            folded = null;
            Save("trackEvents.json", events);
        }
        return fresh;
    }

    /// Whether the server answers to this key (Settings' Check button).
    public async Task<string?> ProblemAsync()
    {
        try
        {
            using var request = new HttpRequestMessage(HttpMethod.Get, $"https://{Host}/v1/events?since={DateTimeOffset.UtcNow.ToUnixTimeSeconds()}");
            request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", Key);
            using var response = await Http.Client.SendAsync(request);
            return response.StatusCode switch
            {
                System.Net.HttpStatusCode.OK => null,
                System.Net.HttpStatusCode.Unauthorized => "The server didn't accept that key.",
                _ => $"The server answered {(int)response.StatusCode}.",
            };
        }
        catch (Exception error) { return "Couldn't reach the server: " + error.Message; }
    }

    async Task<JsonNode?> RequestAsync(string path)
    {
        using var request = new HttpRequestMessage(HttpMethod.Get, $"https://{Host}{path}");
        request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", Key);
        using var response = await Http.Client.SendAsync(request);
        response.EnsureSuccessStatusCode();
        return JsonNode.Parse(await response.Content.ReadAsStringAsync());
    }

    /// Which of the new events to tell you about: the first open and first click of each email, recent ones only
    /// (not history caught up on), once each.
    public List<(string MessageID, ServerEvent Event)> ToAnnounce(List<ServerEvent> fresh, bool firstCheck)
    {
        var result = new List<(string, ServerEvent)>();
        if (!Notify || firstCheck) { foreach (var e in fresh) notified.Add(e.Id + "." + e.Kind); }
        else
        {
            var byTrack = scanned.Where(p => p.Value.Length > 0).GroupBy(p => p.Value).ToDictionary(g => g.Key, g => g.First().Key);
            foreach (var (messageID, people) in copies) foreach (var copy in people) byTrack[copy.TrackID] = messageID;
            var hourAgo = DateTimeOffset.UtcNow.AddHours(-1).ToUnixTimeSeconds();
            foreach (var e in fresh)
            {
                if (e.Kind == "delivered" || e.At < hourAgo || !byTrack.TryGetValue(e.Id, out var messageID)) continue;
                if (notified.Add(e.Id + "." + e.Kind)) result.Add((messageID, e));
            }
        }
        Settings.Set("trackNotified", notified.TakeLast(2000).ToHashSet());
        return result;
    }

    public bool HasCheckedBefore => Settings.Get("trackChecked", false);
    public void MarkChecked() => Settings.Set("trackChecked", true);

    static T? Load<T>(string name)
    {
        try { return JsonSerializer.Deserialize<T>(File.ReadAllText(AppPaths.File(name))); }
        catch { return default; }
    }

    static void Save<T>(string name, T value)
    {
        try
        {
            var path = AppPaths.File(name);
            File.WriteAllText(path + ".tmp", JsonSerializer.Serialize(value));
            File.Move(path + ".tmp", path, overwrite: true);
        }
        catch { }
    }
}
