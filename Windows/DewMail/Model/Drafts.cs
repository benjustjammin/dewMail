using System.Text.Json;

namespace DewMail.Model;

/// An email being written.
public sealed class Draft
{
    public MailThread? ReplyTo { get; set; }
    /// The email in the conversation it answers (one picked further up); null: the newest.
    public string? ReplyMessageID { get; set; }
    /// That email: its sender and recipients are who the reply goes to, and it's the one quoted underneath.
    public Message? Answering => ReplyTo == null ? null
        : ReplyMessageID != null ? ReplyTo.Messages.FirstOrDefault(m => m.Id == ReplyMessageID) ?? ReplyTo.Latest : ReplyTo.Latest;
    /// Forwarding this conversation's newest email (its text and attachments come along).
    public MailThread? ForwardOf { get; set; }
    public string To { get; set; } = "";
    public string Cc { get; set; } = "";
    public string Bcc { get; set; } = "";
    public string Subject { get; set; } = "";
    /// What you've written, as the editor's tidy HTML (div per line, lists, b, i, u, a).
    public string BodyHtml { get; set; } = "";
    /// The same as plain text (links written out after their words).
    public string Text { get; set; } = "";
    /// The web links in it, in order, once each: what read tracking routes through the server.
    public List<string> Links { get; set; } = [];
    public string? From { get; set; }
    public Guid? SignatureID { get; set; }
    public bool Track { get; set; }
    public bool Notify { get; set; } = true;
    public List<OutgoingFile> Attachments { get; set; } = [];
    /// Pictures placed in what you've written (by Content-ID; the ones still in BodyHtml go out with it).
    public Dictionary<string, InlinePicture> Pictures { get; set; } = [];
    /// The Gmail draft it's saved as (autosaved while you write, so it's on your other devices too).
    public string? GmailDraftID { get; set; }

    public bool IsEmpty => To.Trim().Length == 0 && Subject.Length == 0 && Text.Trim().Length == 0 && Attachments.Count == 0
        && !BodyHtml.Contains("cid:", StringComparison.Ordinal);
}

/// A file going out with an email.
public sealed class OutgoingFile
{
    public Guid Id { get; } = Guid.NewGuid();
    public required string Name { get; init; }
    public required string Type { get; init; }
    public required byte[] Data { get; init; }
    public string Size => Format.Size(Data.Length);

    /// A file's MIME type, from what Windows knows about its extension.
    public static string TypeFor(string name)
    {
        var ext = Path.GetExtension(name).ToLowerInvariant();
        try
        {
            if (Microsoft.Win32.Registry.ClassesRoot.OpenSubKey(ext)?.GetValue("Content Type") is string known) return known;
        }
        catch { }
        return ext switch
        {
            ".pdf" => "application/pdf", ".jpg" or ".jpeg" => "image/jpeg", ".png" => "image/png", ".gif" => "image/gif",
            ".txt" => "text/plain", ".csv" => "text/csv", ".zip" => "application/zip", ".heic" => "image/heic",
            ".docx" => "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
            ".xlsx" => "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
            _ => "application/octet-stream",
        };
    }
}

/// A Gmail draft, as listed in Drafts.
public sealed record DraftSummary(string Id, string? ThreadID, string To, string Subject, string Snippet, DateTimeOffset Date);

/// A draft as listed, with Dew Mail's settings from its header (for scheduled ones, when it goes).
public sealed record DraftInfo(DraftSummary Summary, string MessageID, Dictionary<string, string> Settings);

/// A draft fetched to carry on writing.
public sealed record FetchedDraft(string Id, string? ThreadID, string To, string Cc, string Bcc, string Subject, string? BodyHtml,
    string Text, Dictionary<string, string> Settings, string From, List<MailAttachment> Attachments, List<MailAttachment> Pictures);

/// An email waiting to go at a set time. The email itself is a Gmail draft (so every device has it); its header says
/// when it goes, and whichever device is running then sends it.
public sealed record ScheduledEmail(string Id, DateTimeOffset SendAt, string To, string Subject, string? ThreadID, string? TrackID, bool Notify);

/// One signature. Ones you write are plain text (kept as `Text`, sent as simple HTML); one imported from Gmail keeps
/// Gmail's HTML (links, formatting, logos) exactly.
public sealed class Signature
{
    public Guid Id { get; set; } = Guid.NewGuid();
    public string Name { get; set; } = "";
    public string Html { get; set; } = "";
    public string? Text { get; set; }
    public bool FromGmail { get; set; }
    public string? Email { get; set; }

    public static string HtmlFrom(string text) =>
        text.Replace("&", "&amp;").Replace("<", "&lt;").Replace(">", "&gt;").Replace("\r\n", "\n").Replace("\n", "<br>");
}

/// Your signatures and which one is the default. On the Mac they're synced through iCloud; here they're kept on this
/// PC. Gmail's signatures are imported once each; after that they're yours to keep or delete.
public sealed class SignatureBook
{
    public List<Signature> All { get; private set; } = Settings.Get<List<Signature>>("signatures", []);
    public Guid? DefaultID { get; private set; } = Settings.Get<Guid?>("defaultSignature", null);

    public Signature? Find(Guid? id) => All.FirstOrDefault(s => s.Id == id);

    /// Other accounts' defaults, by their address ("none" for no signature).
    public Dictionary<string, string> AccountDefaults { get; private set; } = Settings.Get<Dictionary<string, string>>("accountSignatures", []);

    /// An account's signatures: ones made for its address (or imported from it). The main account also has the ones
    /// made before accounts had their own.
    public List<Signature> SignaturesFor(ISet<string> addresses, bool isMain) =>
        All.Where(s => s.Email is { } email ? addresses.Contains(email.ToLowerInvariant()) : isMain).ToList();

    /// Another account's default signature: the one you picked, else its own imported one.
    public Guid? DefaultIDForAccount(string email)
    {
        if (AccountDefaults.TryGetValue(email.ToLowerInvariant(), out var chosen)) return Guid.TryParse(chosen, out var id) ? id : null;   // "none" → null
        return ForAddress(email)?.Id;
    }

    public void MakeDefault(Guid? id, string forAccount)
    {
        AccountDefaults[forAccount.ToLowerInvariant()] = id?.ToString() ?? "none";
        Store();
    }


    public void Save(Signature signature)
    {
        var index = All.FindIndex(s => s.Id == signature.Id);
        if (index >= 0) All[index] = signature; else All.Add(signature);
        DefaultID ??= signature.Id;
        Store();
    }

    public void Delete(Guid id)
    {
        All.RemoveAll(s => s.Id == id);
        if (DefaultID == id) DefaultID = All.FirstOrDefault()?.Id;
        Store();
    }

    /// null means no signature by default.
    public void MakeDefault(Guid? id)
    {
        DefaultID = id;
        Settings.Set("signatureDefaultChosen", true);
        Store();
    }

    /// Adds each Gmail address's signature the first time it's seen (the main address's as the default if you don't
    /// have one). `force` refreshes the imported copies from Gmail.
    public void ImportFromGmail(List<Alias> aliases, bool force = false)
    {
        var imported = Settings.Get<HashSet<string>>("gmailSignaturesImported", []);
        var main = aliases.FirstOrDefault(a => a.IsDefault) ?? aliases.FirstOrDefault();
        foreach (var alias in aliases)
        {
            if (alias.Signature is not { } html) continue;
            var existing = All.FirstOrDefault(s => s.FromGmail && (s.Email ?? main?.Email)?.ToLowerInvariant() == alias.Id);
            if (existing != null)
            {
                if (!force) continue;
                existing.Html = html;
                existing.Text = null;
            }
            else if (force || !imported.Contains(alias.Id))   // once: deleting it later means you didn't want it
            {
                All.Add(new Signature { Name = aliases.Count > 1 ? alias.Email : "Gmail", Html = html, FromGmail = true, Email = alias.Email });
            }
            imported.Add(alias.Id);
        }
        if (DefaultID == null && !Settings.Get("signatureDefaultChosen", false))
            DefaultID = (main != null ? ForAddress(main.Email) : null)?.Id ?? All.FirstOrDefault()?.Id;
        Settings.Set("gmailSignaturesImported", imported);
        Store();
    }

    /// The signature imported for an address, to switch to when you change who an email is from.
    public Signature? ForAddress(string email) =>
        All.FirstOrDefault(s => s.FromGmail && string.Equals(s.Email, email, StringComparison.OrdinalIgnoreCase));

    void Store()
    {
        Settings.Set("signatures", All);
        Settings.Set("defaultSignature", DefaultID);
        Settings.Set("accountSignatures", AccountDefaults);
    }
}

/// The people you might be writing to, suggested as you type in To, Cc and Bcc: everyone in your email (the people you
/// write to first, then those who write to you, the recent before the long ago). No-reply addresses are left out.
/// Kept on this PC only. Ported from People.swift (without Contacts).
public sealed class People
{
    sealed class Entry
    {
        public string Name { get; set; } = "";
        public string Email { get; set; } = "";
        public double Score { get; set; }
        public DateTimeOffset Last { get; set; }
    }

    sealed class Saved
    {
        public Dictionary<string, Entry> Entries { get; set; } = [];
        public List<string> Counted { get; set; } = [];
    }

    readonly Dictionary<string, Entry> entries;
    readonly HashSet<string> counted;
    readonly List<string> countedOrder;
    readonly bool keeps;
    CancellationTokenSource? saving;
    static string FilePath => AppPaths.File("people.json");

    public People(bool keeps)
    {
        this.keeps = keeps;
        Saved? saved = null;
        if (keeps) try { saved = JsonSerializer.Deserialize<Saved>(File.ReadAllText(FilePath)); } catch { }
        entries = saved?.Entries ?? [];
        countedOrder = saved?.Counted ?? [];
        counted = [.. countedOrder];
    }

    /// Counts the people in these conversations: who you wrote to (more), and who wrote to you.
    public void Learn(IEnumerable<MailThread> threads, ISet<string> me)
    {
        var changed = false;
        foreach (var message in threads.SelectMany(t => t.Messages))
        {
            if (!counted.Add(message.Id)) continue;
            countedOrder.Add(message.Id);
            changed = true;
            if (message.IsFromMe || me.Contains(message.From.Email.ToLowerInvariant()))
                foreach (var person in message.To.Concat(message.Cc ?? [])) Note(person, 3, message.Date, me);
            else Note(message.From, 1, message.Date, me);
        }
        if (changed) Save();
    }

    /// Someone you've just written to.
    public void WroteTo(IEnumerable<Person> people, ISet<string> me)
    {
        foreach (var person in people) Note(person, 3, DateTimeOffset.Now, me);
        Save();
    }

    void Note(Person person, double weight, DateTimeOffset date, ISet<string> me)
    {
        var key = person.Email.ToLowerInvariant();
        if (!key.Contains('@') || me.Contains(key) || IsNoReply(key)) return;
        if (!entries.TryGetValue(key, out var entry)) entries[key] = entry = new Entry { Email = person.Email, Last = DateTimeOffset.MinValue };
        entry.Score += weight;
        if (date >= entry.Last)
        {
            entry.Last = date;
            if (person.Name.Length > 0 && !person.Name.Contains('@')) entry.Name = person.Name;
        }
        else if (entry.Name.Length == 0 && !person.Name.Contains('@')) entry.Name = person.Name;
    }

    static bool IsNoReply(string email)
    {
        var local = email.Split('@')[0];
        return new[] { "noreply", "no-reply", "no_reply", "donotreply", "do-not-reply", "mailer-daemon", "bounce", "notifications",
            "notification", "postmaster" }.Any(local.Contains);
    }

    /// The best matches for what you've typed (the start of a name, any word in it, or the address), best first.
    public List<Person> Suggestions(string typed, ISet<string> excluding, int limit = 5)
    {
        var query = typed.Trim().ToLowerInvariant();
        if (query.Length == 0) return [];
        bool Matches(string name, string email)
        {
            name = name.ToLowerInvariant();
            email = email.ToLowerInvariant();
            return email.StartsWith(query) || name.StartsWith(query) || name.Split(' ').Any(w => w.StartsWith(query))
                   || (email.Split('@').LastOrDefault()?.StartsWith(query) ?? false);
        }
        return entries.Values.Where(e => Matches(e.Name, e.Email) && !excluding.Contains(e.Email.ToLowerInvariant()))
            .Select(e => (person: new Person(e.Name, e.Email), score: e.Score / (1 + Math.Max((DateTimeOffset.Now - e.Last).TotalDays, 0) / 60)))
            .OrderByDescending(p => p.score).ThenBy(p => p.person.DisplayName)
            .Take(limit).Select(p => p.person).ToList();
    }

    void Save()
    {
        if (!keeps) return;
        saving?.Cancel();
        var cancel = saving = new CancellationTokenSource();
        _ = Later();

        async Task Later()
        {
            try { await Task.Delay(2000, cancel.Token); } catch (TaskCanceledException) { return; }
            // Keep it small: the 3,000 people you deal with most, and the last 20,000 emails counted.
            var kept = entries.Count > 3000
                ? entries.OrderByDescending(p => p.Value.Score).Take(3000).ToDictionary(p => p.Key, p => p.Value) : new Dictionary<string, Entry>(entries);
            var json = JsonSerializer.Serialize(new Saved { Entries = kept, Counted = countedOrder.TakeLast(20_000).ToList() });
            await Task.Run(() => { try { File.WriteAllText(FilePath, json); } catch { } });
        }
    }
}
