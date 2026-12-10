using System.Globalization;
using System.Net.Http.Headers;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace DewMail.Model;

/// Read tracking. The tracking server is the shared record of tracked emails (track.py: /v1/tracked), as it is for the
/// Mac and iPhone (build 34 on): every device tells it about each tracked email it sends, and reads them all back, each
/// with its news worked out by the server (per person too). This keeps a copy on the PC (for offline, and for emails the
/// server hasn't heard about yet) and notifies you when one you asked about is opened. Ported from Tracker.swift.
public sealed class Tracker
{
    public string Host { get => Settings.Get("trackHost", DefaultHost); set => Settings.Set("trackHost", value.Trim()); }
    public const string DefaultHost = "dewmail.srv1707662.hstgr.cloud";

    /// The server's key: on the Mac it's in Settings → Account; here it's typed in (Settings).
    public string Key
    {
        get => SecretStore.Read("trackKey") ?? "";
        set { if (string.IsNullOrWhiteSpace(value)) SecretStore.Delete("trackKey"); else SecretStore.Write("trackKey", value.Trim()); }
    }

    public bool IsSetUp => Key.Length > 0 && Host.Length > 0;

    /// Notifications for opens and clicks at all (each email also says whether it wants them: Notify as it was sent).
    public bool Notify { get => Settings.Get("trackNotify", true); set => Settings.Set("trackNotify", value); }

    /// A tracked sent email, as the server has it (plus what this PC knows before the server does).
    public sealed class Record
    {
        public string TrackID { get; set; } = "";
        public bool Notify { get; set; }
        public Tracking Tracking { get; set; } = new();
        public string? Subject { get; set; }
        public string? To { get; set; }
        public bool Pushes { get; set; }
        public string? Thread { get; set; }
        public DateTimeOffset? Sent { get; set; }
        /// Tracked per person: each copy's ID, name and address (sent with the record).
        public List<Copy>? People { get; set; }
    }

    /// One person's copy of an email tracked per person.
    public sealed record Copy(string TrackID, string Name, string Email);

    /// Gmail message ID → its tracking.
    readonly Dictionary<string, Record> records = Load<Dictionary<string, Record>>("tracked.json") ?? [];
    /// Emails this PC knows about that the server hasn't been told of yet (sent offline, or found before the server kept them).
    readonly HashSet<string> unsent = Settings.Get<HashSet<string>>("trackUnsent", []);
    readonly HashSet<string> notified = Settings.Get<HashSet<string>>("trackNotified", []);

    /// Each tracked email's news, by Gmail message ID.
    public IReadOnlyDictionary<string, Tracking> ByMessage => records.ToDictionary(p => p.Key, p => p.Value.Tracking);

    // Sending

    /// Tells the server about a tracked email before it goes, so only its own links will redirect. `alert`: the wording
    /// for the iPhone's alerts (the server pushes them the moment it's first opened or a link first clicked).
    public async Task RegisterAsync(string trackID, List<string> links, Dictionary<string, string>? alert)
    {
        var body = new JsonObject { ["id"] = trackID, ["links"] = new JsonArray(links.Select(l => (JsonNode)l).ToArray()) };
        if (alert != null) body["alert"] = new JsonObject(alert.Select(p => KeyValuePair.Create(p.Key, (JsonNode?)p.Value)));
        using var response = await SendAsync(HttpMethod.Post, "/v1/messages", body);
        if (!response.IsSuccessStatusCode)
            throw new InvalidOperationException("The tracking server didn't accept this email, so it wasn't sent. Try again, or turn Track off.");
    }

    /// A tracked email Gmail has sent: kept here, and given to the server (the shared record) straight away, or on the
    /// next check if that fails.
    public void Remember(string messageID, string? thread, string trackID, bool notify, string? subject, string? to, List<Copy>? people = null)
    {
        records[messageID] = new Record
        {
            TrackID = trackID, Notify = notify, Subject = string.IsNullOrEmpty(subject) ? null : subject, To = string.IsNullOrEmpty(to) ? null : to,
            Pushes = notify, Thread = thread, Sent = DateTimeOffset.Now, People = people,
            Tracking = new Tracking
            {
                Notify = notify,
                Recipients = people?.Select(p => new RecipientTracking { TrackID = p.TrackID, Name = p.Name, Email = p.Email }).ToList(),
            },
        };
        unsent.Add(messageID);
        Save();
        _ = SendUnsentAsync();
    }

    /// Gives the server the tracked emails it hasn't heard about.
    async Task SendUnsentAsync(int perRequest = 200)
    {
        if (!IsSetUp) return;
        var waiting = unsent.Where(records.ContainsKey).ToList();
        foreach (var batch in waiting.Chunk(perRequest))
        {
            var items = new JsonArray();
            foreach (var id in batch)
            {
                var record = records[id];
                var item = new JsonObject { ["message"] = id, ["track"] = record.TrackID, ["notify"] = record.Notify };
                if (record.Thread != null) item["thread"] = record.Thread;
                if (record.Subject != null) item["subject"] = record.Subject;
                if (record.To != null) item["to"] = record.To;
                if (record.Sent is { } sent) item["sent"] = sent.ToUnixTimeMilliseconds() / 1000.0;
                if (record.People is { Count: > 0 } people)
                    item["people"] = new JsonArray(people.Select(p => (JsonNode)new JsonObject { ["track"] = p.TrackID, ["name"] = p.Name, ["email"] = p.Email }).ToArray());
                items.Add(item);
            }
            try
            {
                using var response = await SendAsync(HttpMethod.Post, "/v1/tracked", new JsonObject { ["records"] = items });
                if (!response.IsSuccessStatusCode) return;
            }
            catch { return; }
            unsent.ExceptWith(batch);
        }
        unsent.IntersectWith(records.Keys);
        Settings.Set("trackUnsent", unsent);
    }

    // News

    /// Brings the records up to date from the server: ones sent from other devices, and each one's news. Whether
    /// anything changed.
    async Task<bool> FetchSharedAsync()
    {
        var changed = false;
        for (var page = 0; page < 50; page++)
        {
            var since = Settings.Get("trackRecordsSince", 0.0);
            JsonNode? json;
            using (var response = await SendAsync(HttpMethod.Get, $"/v1/tracked?since={since.ToString(CultureInfo.InvariantCulture)}"))
            {
                if (!response.IsSuccessStatusCode) break;
                json = JsonNode.Parse(await response.Content.ReadAsStringAsync());
            }
            foreach (var item in (json?["records"] as JsonArray ?? []).OfType<JsonObject>())
            {
                if (item["message"]?.GetValue<string>() is not { } message || unsent.Contains(message)) continue;
                if (item["gone"]?.GetValue<bool>() == true)
                {
                    changed |= records.Remove(message);
                    continue;
                }
                if (item["track"]?.GetValue<string>() is not { } track || item["tracking"] is not JsonObject news) continue;
                records.TryGetValue(message, out var known);
                var notify = item["notify"]?.GetValue<bool>() ?? false;
                var tracking = ParseTracking(news, notify);
                records[message] = new Record
                {
                    TrackID = track, Notify = notify, Tracking = tracking, Subject = Text(item["subject"]), To = Text(item["to"]),
                    Pushes = item["pushes"]?.GetValue<bool>() ?? false, Thread = Text(item["thread"]) ?? known?.Thread,
                    Sent = Time(item["sent"]) ?? known?.Sent,
                    People = tracking.Recipients?.Select(r => new Copy(r.TrackID, r.Name, r.Email)).ToList(),
                };
                changed = true;
            }
            Settings.Set("trackRecordsSince", json?["next"]?.GetValue<double>() ?? since);
            if (json?["more"]?.GetValue<bool>() != true) break;
        }
        if (changed) Save();
        return changed;
    }

    /// The server's tracking object (track.py's "tracking") as the app's.
    static Tracking ParseTracking(JsonObject json, bool notify) => new()
    {
        Status = (TrackStatus)Math.Clamp(json["status"]?.GetValue<int>() ?? 0, 0, 3),
        Opens = json["opens"]?.GetValue<int>() ?? 0,
        OpenedAt = Time(json["openedAt"]),
        Clicked = Text(json["clicked"]),
        Notify = notify,
        Events = (json["events"] as JsonArray ?? []).OfType<JsonObject>().Select(e => new TrackEvent
        {
            Kind = Enum.TryParse<TrackEventKind>(Text(e["kind"]), true, out var kind) ? kind : TrackEventKind.Opened,
            At = Time(e["at"]) ?? DateTimeOffset.MinValue, Detail = Text(e["detail"]), Device = Text(e["device"]), Who = Text(e["who"]),
        }).ToList(),
        Recipients = json["recipients"] is JsonArray people
            ? people.OfType<JsonObject>().Select(p => new RecipientTracking
            {
                TrackID = Text(p["trackID"]) ?? "", Name = Text(p["name"]) ?? "", Email = Text(p["email"]) ?? "",
                Status = (TrackStatus)Math.Clamp(p["status"]?.GetValue<int>() ?? 0, 0, 3), Opens = p["opens"]?.GetValue<int>() ?? 0,
                OpenedAt = Time(p["openedAt"]),
            }).ToList()
            : null,
    };

    static string? Text(JsonNode? node) => node is JsonValue value && value.TryGetValue<string>(out var text) && text.Length > 0 ? text : null;

    static DateTimeOffset? Time(JsonNode? node) =>
        node is JsonValue value && value.TryGetValue<double>(out var seconds) ? DateTimeOffset.FromUnixTimeMilliseconds((long)(seconds * 1000)).ToLocalTime() : null;

    /// Brings the shared records up to date (giving the server any it hasn't had first), then looks at the opens and
    /// clicks since this PC last asked, to notify where asked. Returns whether anything changed, and what to announce.
    public async Task<(bool Changed, List<(string MessageID, string Kind)> Announce)> RefreshAsync()
    {
        var announce = new List<(string, string)>();
        if (!IsSetUp) return (false, announce);
        await SendUnsentAsync();
        var changed = await FetchSharedAsync();
        if (records.Count == 0) return (changed, announce);

        // First check on this PC: catch up quietly rather than notifying about old opens.
        var firstTime = !Settings.Get("trackEventsChecked", false);
        var since = firstTime ? DateTimeOffset.UtcNow.ToUnixTimeSeconds() - 3600 : Settings.Get("trackSince", 0.0);
        JsonNode? json;
        using (var response = await SendAsync(HttpMethod.Get, $"/v1/events?since={since.ToString(CultureInfo.InvariantCulture)}"))
        {
            if (!response.IsSuccessStatusCode) return (changed, announce);
            json = JsonNode.Parse(await response.Content.ReadAsStringAsync());
        }
        Settings.Set("trackSince", json?["now"]?.GetValue<double>() ?? DateTimeOffset.UtcNow.ToUnixTimeSeconds());
        Settings.Set("trackEventsChecked", true);
        if (firstTime || !Notify) return (changed, announce);

        // Each email's own image, and for ones tracked per person, each person's.
        var byTrack = new Dictionary<string, string>();
        foreach (var (message, record) in records)
        {
            byTrack.TryAdd(record.TrackID, message);
            foreach (var person in record.Tracking.Recipients ?? []) byTrack.TryAdd(person.TrackID, message);
        }
        var hourAgo = DateTimeOffset.UtcNow.ToUnixTimeSeconds() - 3600;
        foreach (var e in (json?["events"] as JsonArray ?? []).OfType<JsonObject>())
        {
            var id = Text(e["id"]);
            var kind = Text(e["kind"]);
            var at = e["at"]?.GetValue<double>() ?? 0;
            if (id == null || kind is not ("opened" or "clicked") || at < hourAgo || !byTrack.TryGetValue(id, out var message)) continue;
            // Tell this PC once per email for its first open and its first click (recent ones, and only where asked).
            if (records[message].Notify && notified.Add(id + "." + kind)) announce.Add((message, kind));
        }
        Settings.Set("trackNotified", notified.TakeLast(2000).ToHashSet());
        return (changed, announce);
    }

    /// The tracked emails this PC found before the server kept the shared record (by looking in Sent, or sent from
    /// here), for handing over once. Read from the old file, then it's gone.
    public Dictionary<string, (string TrackID, List<Copy>? People)> Legacy()
    {
        var scanned = Load<Dictionary<string, string>>("trackScan.json") ?? [];
        var copies = Load<Dictionary<string, List<Copy>>>("trackCopies.json") ?? [];
        return scanned.Where(p => p.Value.Length > 0).ToDictionary(p => p.Key, p => (p.Value, copies.GetValueOrDefault(p.Key)));
    }

    /// Hands the legacy ones to the server, but only those it doesn't have (an email the Mac already gave it keeps the
    /// Mac's fuller record, per person and all). `describe` fills in the conversation, subject and who it went to.
    public async Task HandOverAsync(Func<string, (string? Thread, string? Subject, string? To, DateTimeOffset? Sent)> describe)
    {
        if (!IsSetUp || Settings.Get("trackHandedOver", false)) return;
        var legacy = Legacy();
        if (legacy.Count > 0)
        {
            await FetchSharedAsync();   // what the server already has (since 0 the first time)
            foreach (var (message, (track, people)) in legacy.Where(p => !records.ContainsKey(p.Key)))
            {
                var (thread, subject, to, sent) = describe(message);
                records[message] = new Record
                {
                    TrackID = track, Notify = Notify, Subject = subject, To = to, Thread = thread, Sent = sent, People = people,
                    Tracking = new Tracking
                    {
                        Notify = Notify,
                        Recipients = people?.Select(p => new RecipientTracking { TrackID = p.TrackID, Name = p.Name, Email = p.Email }).ToList(),
                    },
                };
                unsent.Add(message);
            }
            Save();
            await SendUnsentAsync();
            if (unsent.Count > 0) return;   // try again next time
        }
        Settings.Set("trackHandedOver", true);
        foreach (var old in new[] { "trackScan.json", "trackCopies.json", "trackEvents.json" })
            try { File.Delete(AppPaths.File(old)); } catch { }
    }

    /// Once: records whose "to" is addresses (from before the apps sent names) get people's names, worked out from
    /// each email's own To header by the same rule as a new send, and go back to the server (at most 500 at a time),
    /// keeping their tracking IDs, Notify, people, conversation and sent time. `toHeader` reads an email's To from
    /// Gmail (null if it's gone).
    public async Task FixNamesAsync(Func<string, Task<string?>> toHeader)
    {
        if (!IsSetUp || Settings.Get("trackNamesFixed", false) || unsent.Count > 0) return;
        var fixedOnes = new List<string>();
        foreach (var (message, record) in records.Where(p => p.Value.To == null || p.Value.To.Contains('@')).ToList())
        {
            string? header;
            try { header = await toHeader(message); }
            catch (GmailApi.GmailException e) when (e.IsNotFound) { continue; }   // deleted from Gmail: leave it
            if (header == null) continue;
            var names = MailStore.Names(header);
            var to = names.Length == 0 ? null : names;
            if (to == record.To) continue;
            record.To = to;
            fixedOnes.Add(message);
        }
        foreach (var batch in fixedOnes.Chunk(500))
        {
            unsent.UnionWith(batch);
            Save();
            await SendUnsentAsync(500);
            if (unsent.Overlaps(batch)) return;   // the server didn't take them: next time
        }
        Settings.Set("trackNamesFixed", true);
        Settings.Set("trackNamesFixedCount", fixedOnes.Count);
    }

    /// Whether the server answers to this key (Settings' Check button).
    public async Task<string?> ProblemAsync()
    {
        try
        {
            using var response = await SendAsync(HttpMethod.Get, $"/v1/tracked?since={DateTimeOffset.UtcNow.ToUnixTimeSeconds()}");
            return response.StatusCode switch
            {
                System.Net.HttpStatusCode.OK => null,
                System.Net.HttpStatusCode.Unauthorized => "The server didn't accept that key.",
                System.Net.HttpStatusCode.NotFound => "The server is reachable but older: it needs the shared record (/v1/tracked).",
                _ => $"The server answered {(int)response.StatusCode}.",
            };
        }
        catch (Exception error) { return "Couldn't reach the server: " + error.Message; }
    }

    /// The alerts' wording (the same as the app's own): who opened what, when tracked per person.
    public static Dictionary<string, string> AlertText(string subject, string to, string? person = null)
    {
        var about = subject.Length == 0 ? "your email" : $"“{subject}”";
        if (!string.IsNullOrEmpty(person)) return new() { ["opened"] = $"{person} just opened {about}.", ["clicked"] = $"{person} clicked a link in {about}." };
        var what = (subject.Length == 0 ? "Your email" : $"“{subject}”") + (to.Length == 0 ? "" : $" to {to}");
        return new() { ["opened"] = $"{what} was just opened.", ["clicked"] = $"{what}: someone clicked a link." };
    }

    /// A request to the server with its answer as JSON (a GET, or a POST with a body); null if it couldn't be done.
    public async Task<JsonNode?> ServerJsonAsync(string path, JsonNode? body = null)
    {
        if (!IsSetUp) return null;
        try
        {
            using var response = await SendAsync(body == null ? HttpMethod.Get : HttpMethod.Post, path, body);
            if (!response.IsSuccessStatusCode) return null;
            var text = await response.Content.ReadAsStringAsync();
            return text.Length == 0 ? new JsonObject() : JsonNode.Parse(text) ?? new JsonObject();
        }
        catch { return null; }
    }

    async Task<HttpResponseMessage> SendAsync(HttpMethod method, string path, JsonNode? body = null)
    {
        using var request = new HttpRequestMessage(method, $"https://{Host}{path}");
        request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", Key);
        if (body != null) request.Content = new StringContent(body.ToJsonString(), System.Text.Encoding.UTF8, "application/json");
        return await Http.Client.SendAsync(request);
    }

    void Save()
    {
        // The newest 2,000 on the PC (the server keeps them all); ones not yet given to the server always stay.
        if (records.Count > 2000)
            foreach (var key in records.OrderBy(p => p.Value.Sent ?? p.Value.Tracking.OpenedAt ?? DateTimeOffset.MinValue)
                         .Take(records.Count - 2000).Select(p => p.Key).Where(k => !unsent.Contains(k)).ToList())
                records.Remove(key);
        Write("tracked.json", records);
        Settings.Set("trackUnsent", unsent);
    }

    static T? Load<T>(string name)
    {
        try { return JsonSerializer.Deserialize<T>(File.ReadAllText(AppPaths.File(name))); }
        catch { return default; }
    }

    static void Write<T>(string name, T value)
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
