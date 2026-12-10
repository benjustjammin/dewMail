using System.Globalization;
using System.Net;
using System.Net.Http.Headers;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;

namespace DewMail.Model;

/// The bits of the Gmail API Dew Mail uses: list conversations, read one, change its labels (star, read, archive).
/// Lists are fetched light (headers and Gmail's snippet); a conversation's full text comes when it's opened.
/// A line-for-line port of the Mac's GmailAPI.swift.
public sealed class GmailApi(GoogleAuth auth)
{
    // Older names' character sets (windows-1252 and the like), for decoding encoded names.
    static GmailApi() => Encoding.RegisterProvider(CodePagesEncodingProvider.Instance);

    const string Base = "https://gmail.googleapis.com/gmail/v1/users/me/";

    public sealed class BusyException() : Exception("Gmail asked Dew Mail to slow down for a minute.");
    public sealed class HistoryExpiredException() : Exception("History expired.");
    public sealed class GmailException(string message, HttpStatusCode status) : Exception(message)
    {
        public HttpStatusCode Status { get; } = status;
        public bool IsNotFound => Status == HttpStatusCode.NotFound || Message.Contains("not found", StringComparison.OrdinalIgnoreCase);
    }

    /// One page of a Gmail search, and where the next page starts (null at the end).
    public async Task<(List<string> Ids, string? Next)> ThreadPageAsync(string query, int max = 50, bool binAndSpam = false, string? page = null)
    {
        var parameters = new List<(string, string)> { ("q", query), ("maxResults", max.ToString()) };
        if (binAndSpam) parameters.Add(("includeSpamTrash", "true"));
        if (page != null) parameters.Add(("pageToken", page));
        var json = await GetAsync("threads", parameters);
        var ids = (json["threads"] as JsonArray ?? []).Select(t => t?["id"]?.GetValue<string>()).OfType<string>().ToList();
        return (ids, json["nextPageToken"]?.GetValue<string>());
    }

    /// A conversation: its headers (light), or everything.
    public async Task<MailThread> ThreadAsync(string id, bool full, ISet<string> me)
    {
        var parameters = new List<(string, string)> { ("format", full ? "full" : "metadata") };
        if (!full)
            foreach (var header in new[] { "From", "To", "Cc", "Subject", "Date", "Message-ID" }) parameters.Add(("metadataHeaders", header));
        var json = await GetAsync($"threads/{id}", parameters);
        // A draft reply is one of the conversation's messages in Gmail; it's left out (unless it's all there is).
        var all = (json["messages"] as JsonArray ?? []).OfType<JsonObject>().ToList();
        var sent = all.Where(m => !LabelIds(m).Contains("DRAFT")).ToList();
        var kept = sent.Count == 0 ? all : sent;
        var messages = kept.Select(m => ParseMessage(m, full, me)).ToList();
        var labels = kept.SelectMany(LabelIds).ToHashSet();
        return new MailThread
        {
            Id = id, Subject = messages.FirstOrDefault()?.Subject ?? "(No subject)", Messages = messages,
            IsStarred = labels.Contains("STARRED"), IsUnread = labels.Contains("UNREAD"), IsArchived = !labels.Contains("INBOX"),
            Labels = labels, IsLoaded = full,
        };
    }

    public Task TrashAsync(string threadID) => PostAsync($"threads/{threadID}/trash", new JsonObject());
    public Task UntrashAsync(string threadID) => PostAsync($"threads/{threadID}/untrash", new JsonObject());
    public Task DeleteForeverAsync(string threadID) => SendAsync(new HttpRequestMessage(HttpMethod.Delete, Base + $"threads/{threadID}"));

    /// Adds and removes labels on every message in a conversation (STARRED, UNREAD, INBOX…).
    public Task ModifyAsync(string threadID, IEnumerable<string>? add = null, IEnumerable<string>? remove = null) =>
        PostAsync($"threads/{threadID}/modify", new JsonObject
        {
            ["addLabelIds"] = new JsonArray((add ?? []).Select(l => (JsonNode)l).ToArray()),
            ["removeLabelIds"] = new JsonArray((remove ?? []).Select(l => (JsonNode)l).ToArray()),
        });

    // Drafts (scheduled emails wait in Gmail as drafts, so every device has them, attachments and all)

    /// Saves an email as a Gmail draft. Returns the draft's ID.
    public async Task<string> CreateDraftAsync(byte[] raw, string? threadID)
    {
        var message = new JsonObject();
        if (threadID != null) message["threadId"] = threadID;
        JsonObject json;
        if (raw.Length < 3_000_000)
        {
            message["raw"] = GoogleAuth.Base64Url(raw);
            json = await PostAsync("drafts", new JsonObject { ["message"] = message });
        }
        else json = await UploadAsync("drafts", new JsonObject { ["message"] = message }, raw);
        return json["id"]?.GetValue<string>() ?? throw new GmailException("Gmail didn't save the draft.", HttpStatusCode.OK);
    }

    public async Task UpdateDraftAsync(string id, byte[] raw, string? threadID)
    {
        var message = new JsonObject();
        if (threadID != null) message["threadId"] = threadID;
        if (raw.Length < 3_000_000)
        {
            message["raw"] = GoogleAuth.Base64Url(raw);
            await SendAsync(new HttpRequestMessage(HttpMethod.Put, Base + $"drafts/{id}")
            {
                Content = new StringContent(new JsonObject { ["id"] = id, ["message"] = message }.ToJsonString(), Encoding.UTF8, "application/json"),
            });
        }
        else await UploadAsync($"drafts/{id}", new JsonObject { ["id"] = id, ["message"] = message }, raw, HttpMethod.Put);
    }

    /// Your drafts, newest first: who they're to, the subject, a line of each, and Dew Mail's settings (a scheduled one
    /// says when it goes). Drafts unchanged since `known` (keyed by their message) aren't fetched again.
    public async Task<List<DraftInfo>> DraftsAsync(Dictionary<string, DraftInfo> known)
    {
        var list = (await GetAsync("drafts", [("maxResults", "100")]))["drafts"] as JsonArray ?? [];
        var found = new List<DraftInfo>();
        var missing = new List<string>();
        foreach (var item in list.OfType<JsonObject>())
        {
            if (item["id"]?.GetValue<string>() is not { } id) continue;
            var messageID = item["message"]?["id"]?.GetValue<string>() ?? "";
            if (known.TryGetValue(messageID, out var cached) && cached.Summary.Id == id) found.Add(cached); else missing.Add(id);
        }
        foreach (var chunk in missing.Chunk(5))
        {
            found.AddRange(await Task.WhenAll(chunk.Select(async id =>
            {
                var json = await GetAsync($"drafts/{id}", [("format", "metadata"), ("metadataHeaders", "To"), ("metadataHeaders", "Subject"),
                    ("metadataHeaders", "X-DewMail-Draft")]);
                var message = json["message"] as JsonObject ?? [];
                var headers = Headers(message["payload"] as JsonObject);
                var millis = double.TryParse(message["internalDate"]?.GetValue<string>(), out var ms) ? ms : 0;
                var summary = new DraftSummary(id, message["threadId"]?.GetValue<string>(), headers.GetValueOrDefault("to") ?? "",
                    headers.GetValueOrDefault("subject") ?? "", DecodeEntities(message["snippet"]?.GetValue<string>() ?? ""),
                    DateTimeOffset.FromUnixTimeMilliseconds((long)millis).ToLocalTime());
                return new DraftInfo(summary, message["id"]?.GetValue<string>() ?? "", DraftSettings(headers.GetValueOrDefault("x-dewmail-draft")));
            })));
        }
        return found.OrderByDescending(d => d.Summary.Date).ToList();
    }

    /// "track=1; notify=1; sendAt=…" → a dictionary.
    public static Dictionary<string, string> DraftSettings(string? header)
    {
        var result = new Dictionary<string, string>();
        foreach (var pair in (header ?? "").Split(';'))
        {
            var parts = pair.Split('=', 2);
            if (parts.Length == 2) result.TryAdd(parts[0].Trim(), parts[1].Trim());
        }
        return result;
    }

    /// One draft in full, to carry on writing it.
    public async Task<FetchedDraft> DraftAsync(string id)
    {
        var json = await GetAsync($"drafts/{id}", [("format", "full")]);
        var message = json["message"] as JsonObject ?? [];
        var payload = message["payload"] as JsonObject ?? [];
        var headers = Headers(payload);
        var html = FindPart(payload, "text/html");
        string? body = null;
        if (html != null && html.IndexOf("<!--dew-body-->", StringComparison.Ordinal) is var start and >= 0
            && html.IndexOf("<!--/dew-body-->", start, StringComparison.Ordinal) is var end and >= 0)
            body = html[(start + "<!--dew-body-->".Length)..end];
        var messageID = message["id"]?.GetValue<string>() ?? "";
        return new FetchedDraft(id, message["threadId"]?.GetValue<string>(), headers.GetValueOrDefault("to") ?? "",
            headers.GetValueOrDefault("cc") ?? "", headers.GetValueOrDefault("bcc") ?? "", headers.GetValueOrDefault("subject") ?? "",
            body, BodyText(payload) ?? "", DraftSettings(headers.GetValueOrDefault("x-dewmail-draft")), headers.GetValueOrDefault("from") ?? "",
            Attachments(payload, messageID).Where(a => a.ContentID == null).ToList(),
            // Pictures in what you wrote (the ones the body shows with cid:).
            Attachments(payload, messageID).Where(a => a.ContentID != null && body != null
                && body.Contains("cid:" + a.ContentID, StringComparison.OrdinalIgnoreCase)).ToList());
    }

    /// Sends a saved draft. Throws "not found" if it's gone (sent from another device, or deleted in Gmail).
    public async Task<(string Message, string Thread)> SendDraftAsync(string id)
    {
        var json = await PostAsync("drafts/send", new JsonObject { ["id"] = id });
        return (json["id"]?.GetValue<string>() ?? "", json["threadId"]?.GetValue<string>() ?? "");
    }

    public Task DeleteDraftAsync(string id) => SendAsync(new HttpRequestMessage(HttpMethod.Delete, Base + $"drafts/{id}"));

    /// Sends an RFC 822 message, in its conversation if it's a reply. Large emails (attachments) go through Gmail's
    /// upload endpoint, which takes up to 35 MB.
    public async Task<(string Message, string Thread)> SendRawAsync(byte[] raw, string? threadID)
    {
        JsonObject json;
        if (raw.Length < 3_000_000)
        {
            var body = new JsonObject { ["raw"] = GoogleAuth.Base64Url(raw) };
            if (threadID != null) body["threadId"] = threadID;
            json = await PostAsync("messages/send", body);
        }
        else json = await UploadAsync("messages/send", threadID != null ? new JsonObject { ["threadId"] = threadID } : [], raw);
        return (json["id"]?.GetValue<string>() ?? "", json["threadId"]?.GetValue<string>() ?? threadID ?? "");
    }

    /// Messages matching a search (e.g. "rfc822msgid:<…>"): their IDs and conversations.
    public async Task<List<(string Id, string Thread)>> MessagesAsync(string query)
    {
        var list = (await GetAsync("messages", [("q", query), ("maxResults", "5")]))["messages"] as JsonArray ?? [];
        return list.OfType<JsonObject>()
            .Where(m => m["id"] != null && m["threadId"] != null)
            .Select(m => (m["id"]!.GetValue<string>(), m["threadId"]!.GetValue<string>())).ToList();
    }

    /// Gmail's upload endpoint (up to 35 MB), for emails with big attachments.
    async Task<JsonObject> UploadAsync(string path, JsonObject metadata, byte[] raw, HttpMethod? method = null)
    {
        var boundary = "dew-" + GoogleAuth.RandomString(12);
        var body = new MemoryStream();
        void Write(string text) => body.Write(Encoding.UTF8.GetBytes(text));
        Write($"--{boundary}\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n");
        Write(metadata.ToJsonString());
        Write($"\r\n--{boundary}\r\nContent-Type: message/rfc822\r\n\r\n");
        body.Write(raw);
        Write($"\r\n--{boundary}--\r\n");
        var content = new ByteArrayContent(body.ToArray());
        content.Headers.ContentType = MediaTypeHeaderValue.Parse($"multipart/related; boundary={boundary}");
        return await SendAsync(new HttpRequestMessage(method ?? HttpMethod.Post,
            $"https://gmail.googleapis.com/upload/gmail/v1/users/me/{path}?uploadType=multipart") { Content = content }, Http.Uploads);
    }

    /// Sends an RFC 822 message (small ones: answers to invitations, unsubscribe emails), in its conversation if given.
    public async Task<(string Message, string Thread)> SendRawAsync(string raw, string? threadID = null)
    {
        var body = new JsonObject { ["raw"] = GoogleAuth.Base64Url(Encoding.UTF8.GetBytes(raw)) };
        if (threadID != null) body["threadId"] = threadID;
        var json = await PostAsync("messages/send", body);
        return (json["id"]?.GetValue<string>() ?? "", json["threadId"]?.GetValue<string>() ?? threadID ?? "");
    }

    /// Non-ASCII names and subjects encoded for a header (RFC 2047).
    public static string EncodeHeader(string text) =>
        text.All(c => c < 128) ? text : "=?utf-8?B?" + Convert.ToBase64String(Encoding.UTF8.GetBytes(text)) + "?=";

    /// The addresses you can send from (your account and its "Send mail as" aliases), each with its signature.
    public async Task<List<Alias>> AliasesAsync()
    {
        var list = (await GetAsync("settings/sendAs", []))["sendAs"] as JsonArray ?? [];
        return list.OfType<JsonObject>()
            .Where(item => (item["verificationStatus"]?.GetValue<string>() ?? "accepted") == "accepted" || item["isPrimary"]?.GetValue<bool>() == true)
            .Select(item =>
            {
                var signature = item["signature"]?.GetValue<string>();
                return new Alias(item["sendAsEmail"]!.GetValue<string>(), item["displayName"]?.GetValue<string>() ?? "",
                    string.IsNullOrEmpty(signature) ? null : signature, item["isDefault"]?.GetValue<bool>() == true);
            })
            .ToList();
    }

    /// Your labels (the ones you made), by name.
    public async Task<List<GmailLabel>> LabelsAsync()
    {
        var list = (await GetAsync("labels", []))["labels"] as JsonArray ?? [];
        return list.OfType<JsonObject>()
            .Where(item => item["type"]?.GetValue<string>() == "user")
            .Select(item => new GmailLabel(item["id"]!.GetValue<string>(), item["name"]!.GetValue<string>()))
            .OrderBy(l => l.Name, StringComparer.CurrentCultureIgnoreCase)
            .ToList();
    }

    /// Where Gmail's change history is now (a cheap marker to ask "what changed since?" from).
    public async Task<string> HistoryIDAsync() => (await GetAsync("profile", []))["historyId"]?.ToString() ?? "";

    /// The conversations that changed since `historyID`, and the new marker. Throws HistoryExpiredException if Gmail
    /// no longer has that far back (then do a full load).
    public async Task<(HashSet<string> Threads, string HistoryID)> ChangesAsync(string historyID)
    {
        var changed = new HashSet<string>();
        string? page = null;
        var latest = historyID;
        do
        {
            var query = new List<(string, string)> { ("startHistoryId", historyID), ("maxResults", "500") };
            if (page != null) query.Add(("pageToken", page));
            var json = await GetAsync("history", query);
            foreach (var record in (json["history"] as JsonArray ?? []).OfType<JsonObject>())
                foreach (var key in new[] { "messages", "messagesAdded", "messagesDeleted", "labelsAdded", "labelsRemoved" })
                    foreach (var item in (record[key] as JsonArray ?? []).OfType<JsonObject>())
                        if ((item["message"] ?? item)["threadId"]?.GetValue<string>() is { } thread) changed.Add(thread);
            latest = json["historyId"]?.ToString() ?? latest;
            page = json["nextPageToken"]?.GetValue<string>();
        } while (page != null && changed.Count < 200);
        return (changed, latest);
    }

    /// One message's To header as it is (null if it has none).
    public async Task<string?> ToHeaderAsync(string id)
    {
        var json = await GetAsync($"messages/{id}", [("format", "metadata"), ("metadataHeaders", "To")]);
        return Headers(json["payload"] as JsonObject).GetValueOrDefault("to");
    }

    /// One message's HTML (null for plain text), to see whether it carries a tracking image.
    public async Task<string?> MessageHtmlAsync(string id)
    {
        var json = await GetAsync($"messages/{id}", [("format", "full")]);
        return json["payload"] is JsonObject payload ? FindPart(payload, "text/html") : null;
    }

    /// A file's contents.
    public async Task<byte[]> AttachmentAsync(MailAttachment file)
    {
        if (file.Data != null) return file.Data;
        var json = await GetAsync($"messages/{file.MessageID}/attachments/{file.Id}", []);
        return json["data"]?.GetValue<string>() is { } data ? GoogleAuth.Base64UrlDecode(data)
            : throw new GmailException($"Couldn't download {file.Name}.", HttpStatusCode.OK);
    }

    // Requests

    async Task<JsonObject> GetAsync(string path, List<(string Key, string Value)> query)
    {
        var url = Base + path + (query.Count == 0 ? "" : "?" + string.Join("&", query.Select(q => Uri.EscapeDataString(q.Key) + "=" + Uri.EscapeDataString(q.Value))));
        return await SendAsync(new HttpRequestMessage(HttpMethod.Get, url));
    }

    Task<JsonObject> PostAsync(string path, JsonObject body) =>
        SendAsync(new HttpRequestMessage(HttpMethod.Post, Base + path)
        {
            Content = new StringContent(body.ToJsonString(), Encoding.UTF8, "application/json"),
        });

    async Task<JsonObject> SendAsync(HttpRequestMessage request, HttpClient? client = null)
    {
        request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", await auth.TokenAsync());
        using var response = await (client ?? Http.Client).SendAsync(request);
        var text = await response.Content.ReadAsStringAsync();
        JsonObject json;
        try { json = string.IsNullOrWhiteSpace(text) ? [] : JsonNode.Parse(text) as JsonObject ?? []; }
        catch (JsonException) { json = []; }
        if (response.IsSuccessStatusCode) return json;
        var status = (int)response.StatusCode;
        var message = json["error"]?["message"]?.GetValue<string>() ?? $"Gmail error {status}";
        if (status == 429 || (status == 403 && message.Contains("quota", StringComparison.OrdinalIgnoreCase))) throw new BusyException();
        if (status == 404 && request.RequestUri!.AbsolutePath.EndsWith("/history")) throw new HistoryExpiredException();
        throw new GmailException(message, response.StatusCode);
    }

    // Parsing

    static IEnumerable<string> LabelIds(JsonObject message) =>
        (message["labelIds"] as JsonArray ?? []).Select(l => l?.GetValue<string>()).OfType<string>();

    static Dictionary<string, string> Headers(JsonObject? payload)
    {
        var result = new Dictionary<string, string>();
        foreach (var header in (payload?["headers"] as JsonArray ?? []).OfType<JsonObject>())
        {
            var name = header["name"]?.GetValue<string>()?.ToLowerInvariant();
            var value = header["value"]?.GetValue<string>();
            if (name != null && value != null) result.TryAdd(name, value);
        }
        return result;
    }

    static Message ParseMessage(JsonObject json, bool full, ISet<string> me)
    {
        var payload = json["payload"] as JsonObject ?? [];
        var headers = Headers(payload);
        var labels = LabelIds(json).ToList();
        var from = Person(headers.GetValueOrDefault("from") ?? "");
        var millis = double.TryParse(json["internalDate"]?.GetValue<string>(), out var ms) ? ms : 0;
        var snippet = DecodeEntities(json["snippet"]?.GetValue<string>() ?? "");
        var id = json["id"]?.GetValue<string>() ?? Guid.NewGuid().ToString();
        return new Message
        {
            Id = id, From = from,
            To = People(headers.GetValueOrDefault("to")),
            Cc = headers.TryGetValue("cc", out var cc) ? People(cc) : null,
            Date = DateTimeOffset.FromUnixTimeMilliseconds((long)millis).ToLocalTime(),
            Body = full ? BodyText(payload) ?? snippet : snippet,
            IsFromMe = labels.Contains("SENT") || me.Contains(from.Email.ToLowerInvariant()),
            Subject = headers.GetValueOrDefault("subject"),
            Html = full ? FindPart(payload, "text/html") : null,
            MessageID = headers.GetValueOrDefault("message-id"),
            Attachments = full ? Attachments(payload, id) : [],
            HasAttachments = string.Equals(payload["mimeType"]?.GetValue<string>(), "multipart/mixed", StringComparison.OrdinalIgnoreCase),
            Calendar = full ? FindPart(payload, "text/calendar") : null,
            Unsubscribe = Unsubscribe.From(headers.GetValueOrDefault("list-unsubscribe"), headers.GetValueOrDefault("list-unsubscribe-post")),
        };
    }

    /// "Name <a@b>, c@d" → people. Commas inside quoted names don't split.
    public static List<Person> People(string? text)
    {
        if (string.IsNullOrWhiteSpace(text)) return [];
        var parts = new List<string>();
        var current = new StringBuilder();
        var quoted = false;
        foreach (var c in text)
        {
            if (c == '"') quoted = !quoted;
            if (c == ',' && !quoted) { parts.Add(current.ToString()); current.Clear(); } else current.Append(c);
        }
        parts.Add(current.ToString());
        return parts.Where(p => !string.IsNullOrWhiteSpace(p)).Select(Person).ToList();
    }

    /// "Name <address>" or a bare address.
    public static Person Person(string text)
    {
        var trimmed = text.Trim();
        int open = trimmed.LastIndexOf('<'), close = trimmed.LastIndexOf('>');
        if (open >= 0 && close > open)
            return new Person(DecodeWords(trimmed[..open].Trim()).Trim().Trim('"').Trim(), trimmed[(open + 1)..close].Trim());
        return new Person("", trimmed);
    }

    /// "Name <address>" (the name in quotes if it has a comma, quote or angle bracket, so it reads back as one person),
    /// or just the address.
    public static string AddressText(Person person)
    {
        if (person.Name.Length == 0) return person.Email;
        var name = person.Name.Replace("\"", "");
        return name.IndexOfAny([',', '<', '>', ';']) >= 0 ? $"\"{name}\" <{person.Email}>" : $"{name} <{person.Email}>";
    }

    static readonly Regex EncodedWord = new(@"=\?([^?]+)\?([BbQq])\?([^?]*)\?=", RegexOptions.Compiled);

    /// Decodes RFC 2047 encoded words in a header ("=?utf-8?B?…?=", "=?iso-8859-1?Q?…?="); whitespace between two
    /// encoded words is dropped, as the standard says.
    public static string DecodeWords(string text)
    {
        if (!text.Contains("=?")) return text;
        var joined = Regex.Replace(text, @"(\?=)\s+(=\?)", "$1$2");
        return EncodedWord.Replace(joined, match =>
        {
            try
            {
                var encoding = Encoding.GetEncoding(match.Groups[1].Value.Split('*')[0]);
                var payload = match.Groups[3].Value;
                if (match.Groups[2].Value is "B" or "b") return encoding.GetString(Convert.FromBase64String(payload));
                // Q: underscores are spaces, =XX is a byte.
                var bytes = new List<byte>();
                for (var i = 0; i < payload.Length; i++)
                {
                    if (payload[i] == '_') bytes.Add((byte)' ');
                    else if (payload[i] == '=' && i + 2 < payload.Length && byte.TryParse(payload.AsSpan(i + 1, 2), NumberStyles.HexNumber, null, out var b))
                    { bytes.Add(b); i += 2; }
                    else bytes.AddRange(Encoding.ASCII.GetBytes(payload[i].ToString()));
                }
                return encoding.GetString(bytes.ToArray());
            }
            catch { return match.Value; }
        });
    }

    /// Every file in a message: parts with a file name, or pictures referenced by Content-ID.
    static List<MailAttachment> Attachments(JsonObject part, string messageID)
    {
        var found = new List<MailAttachment>();
        var body = part["body"] as JsonObject ?? [];
        var name = part["filename"]?.GetValue<string>() ?? "";
        var contentID = Headers(part).GetValueOrDefault("content-id")?.Trim('<', '>', ' ');
        var attachmentID = body["attachmentId"]?.GetValue<string>();
        var inline = body["data"]?.GetValue<string>() is { } data ? GoogleAuth.Base64UrlDecode(data) : null;
        if ((name.Length > 0 || contentID != null) && (attachmentID != null || inline != null))
        {
            found.Add(new MailAttachment
            {
                Id = attachmentID ?? Guid.NewGuid().ToString(), MessageID = messageID,
                Name = name.Length > 0 ? name : contentID ?? "image",
                Type = (part["mimeType"]?.GetValue<string>() ?? "application/octet-stream").ToLowerInvariant(),
                Size = body["size"]?.GetValue<long>() ?? inline?.Length ?? 0, ContentID = contentID, Data = inline,
            });
        }
        foreach (var child in (part["parts"] as JsonArray ?? []).OfType<JsonObject>()) found.AddRange(Attachments(child, messageID));
        return found;
    }

    static string? FindPart(JsonObject part, string type)
    {
        if (part["mimeType"]?.GetValue<string>() == type && string.IsNullOrEmpty(part["filename"]?.GetValue<string>())
            && part["body"]?["data"]?.GetValue<string>() is { } data)
            return Decode(data);
        foreach (var child in (part["parts"] as JsonArray ?? []).OfType<JsonObject>())
            if (FindPart(child, type) is { } text) return text;
        return null;
    }

    /// The readable text of a message: its plain-text part, else its HTML part with the markup taken out.
    static string? BodyText(JsonObject part)
    {
        if (FindPart(part, "text/plain") is { } plain && !string.IsNullOrWhiteSpace(plain)) return plain.Replace("\r\n", "\n");
        return FindPart(part, "text/html") is { } html ? StripHTML(html) : null;
    }

    static string Decode(string base64Url)
    {
        var bytes = GoogleAuth.Base64UrlDecode(base64Url);
        try { return new UTF8Encoding(false, true).GetString(bytes); }
        catch (DecoderFallbackException) { return Encoding.Latin1.GetString(bytes); }
    }

    public static string StripHTML(string html)
    {
        html = html.Replace("\r\n", "\n").Replace('\r', '\n');   // Windows line breaks, as plain ones
        var text = Regex.Replace(html, @"(?is)<(style|script|head)[^>]*>.*?</\1>", "");
        text = Regex.Replace(text, @"(?i)<br\s*/?>|</p>|</div>|</tr>|</h[1-6]>|</li>", "\n");
        text = Regex.Replace(text, "<[^>]+>", "");
        text = DecodeEntities(text);
        text = Regex.Replace(text, @"[ \t]+", " ");
        return Regex.Replace(text, @"\n\s*\n\s*\n+", "\n\n").Trim();
    }

    public static string DecodeEntities(string text) => WebUtility.HtmlDecode(text);
}
