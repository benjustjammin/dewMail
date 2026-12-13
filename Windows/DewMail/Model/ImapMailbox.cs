using System.Text;
using System.Text.Json;
using DewMail.Model.Mail;

namespace DewMail.Model;

/// One IMAP account (iCloud, a personal Gmail, others), speaking the same language as `GmailApi` so MailStore doesn't
/// need to know the difference: conversations by ID, Gmail's label names (INBOX, UNREAD, STARRED, SENT, SPAM, TRASH)
/// for where they are and what's set on them, and Gmail's search words for lists.
///
/// IMAP has folders and per-message flags, not conversations or labels, so this keeps an index of the recent emails
/// in the account's main folders (in %LOCALAPPDATA%\DewMail\Accounts): which folder each is in, its flags, its
/// headers and a line of it, and which conversation it belongs to (by its References and In-Reply-To headers; Gmail's
/// own thread IDs on Gmail). Lists come straight from the index; a conversation's full text is fetched when it's
/// opened. A port of the Mac's IMAPMailbox.swift.
public sealed class ImapMailbox
{
    public MailAccount Account { get; }
    readonly ImapClient client;
    readonly SemaphoreSlim gate = new(1, 1);
    Index index;
    /// The account's folders, by what they're for.
    Dictionary<Role, string> roles = [];
    List<ImapClient.Folder> userFolders = [];
    DateTimeOffset? foldersLoaded;

    public enum Role { Inbox, Sent, Archive, Junk, Trash, Drafts }

    /// Gmail's label for a folder's role.
    static string? LabelOf(Role role) => role switch
    {
        Role.Inbox => "INBOX",
        Role.Sent => "SENT",
        Role.Junk => "SPAM",
        Role.Trash => "TRASH",
        Role.Drafts => "DRAFT",
        _ => null,
    };

    /// The folders kept up to date in the index (Drafts are listed separately).
    static readonly Role[] Synced = [Role.Inbox, Role.Sent, Role.Archive, Role.Junk, Role.Trash];
    /// How many of each folder's newest emails are kept in the index at first (older ones load as you scroll).
    const int Window = 60;

    public ImapMailbox(MailAccount account)
    {
        Account = account;
        Password = account.Password ?? "";
        client = new ImapClient(new ImapLogin(account.ImapHost, account.ImapPort, account.Login, Password));
        index = Index.Load(account.Id);
    }

    /// What it signs in with (to notice the password changed).
    public string Password { get; }

    public sealed class MailboxException(string message) : Exception(message)
    {
        public static MailboxException NotFound => new("Not found.");
        public static MailboxException NoFolder(string what) => new($"This account has no {what} folder.");
    }

    async Task<T> Locked<T>(Func<Task<T>> body)
    {
        await gate.WaitAsync();
        try { return await body(); }
        finally { gate.Release(); }
    }

    Task Locked(Func<Task> body) => Locked(async () => { await body(); return true; });

    // IDs

    /// "~ab12cd~t~<conversation>", "~ab12cd~m~<email>", "~ab12cd~d~<draft>", "~ab12cd~f~<folder>".
    string Id(string kind, string value) => $"~{Account.Id}~{kind}~{value}";

    static string ValueOf(string id)
    {
        var parts = id.Split('~', 4, StringSplitOptions.None);   // "", account, kind, value
        return parts.Length == 4 && parts[0].Length == 0 ? parts[3] : id;
    }

    public string ThreadID(string key) => Id("t", key);
    public string MessageID(string header) => Id("m", Hash(header));
    public string LabelID(string path) => Id("f", path);

    /// FNV-1a 64-bit in lower-case base 36: short, and the same on every device (as the Mac's).
    public static string Hash(string text)
    {
        var value = 0xcbf29ce484222325UL;
        foreach (var b in Encoding.UTF8.GetBytes(text)) value = unchecked((value ^ b) * 0x100000001b3UL);
        if (value == 0) return "0";
        var digits = new StringBuilder();
        while (value > 0)
        {
            digits.Insert(0, "0123456789abcdefghijklmnopqrstuvwxyz"[(int)(value % 36)]);
            value /= 36;
        }
        return digits.ToString();
    }

    // The index

    public sealed class Entry
    {
        public string Folder { get; set; } = "";
        /// 0: just moved here, its new UID not known until the folder is next looked at.
        public uint Uid { get; set; }
        public string MessageID { get; set; } = "";
        public string Thread { get; set; } = "";
        public DateTimeOffset Date { get; set; }
        public HashSet<string> Flags { get; set; } = [];
        /// The email as listed (headers and a line of text).
        public Message Message { get; set; } = new();
        /// Where it was before it went to the Bin (so Restore puts it back).
        public string? Origin { get; set; }
        /// When we moved it (while its UID in the new folder isn't known yet).
        public DateTimeOffset? MovedAt { get; set; }

        public Entry Copy() => (Entry)MemberwiseClone();
    }

    public sealed class FolderState
    {
        public ulong UidValidity { get; set; }
        public ulong UidNext { get; set; }
        public ulong? ModSeq { get; set; }
        /// The oldest UID fetched (older ones are fetched when you scroll down).
        public uint Oldest { get; set; }
        public bool Complete { get; set; }
    }

    public sealed class Index
    {
        public List<Entry> Entries { get; set; } = [];
        public Dictionary<string, FolderState> Folders { get; set; } = [];
        /// Message-ID → conversation, for every email seen (so a reply joins its conversation).
        public Dictionary<string, string> ThreadOf { get; set; } = [];
        public int Changes { get; set; }

        static string PathOf(string id)
        {
            var folder = Path.Combine(AppPaths.Folder, MailStore.SampleOnly ? "Accounts-sample" : "Accounts");
            Directory.CreateDirectory(folder);
            return Path.Combine(folder, id + ".json");
        }

        public static Index Load(string id)
        {
            try { return JsonSerializer.Deserialize<Index>(File.ReadAllText(PathOf(id))) ?? new(); }
            catch { return new(); }
        }

        public void Save(string id)
        {
            string json;
            try { json = JsonSerializer.Serialize(this); }
            catch { return; }
            _ = Task.Run(() =>
            {
                try
                {
                    var path = PathOf(id);
                    File.WriteAllText(path + ".tmp", json);
                    File.Move(path + ".tmp", path, overwrite: true);
                }
                catch { /* kept in memory; saved next time */ }
            });
        }

        public static void Forget(string id)
        {
            try { File.Delete(PathOf(id)); } catch { }
        }
    }

    /// Takes away what's kept on this PC (the account was removed).
    public static void Forget(string id) => Index.Forget(id);

    List<Entry> EntriesOf(string thread) => index.Entries.Where(e => e.Thread == thread).ToList();

    // Folders

    async Task LoadFoldersAsync()
    {
        if (foldersLoaded is { } loaded && DateTimeOffset.Now - loaded < TimeSpan.FromMinutes(10) && roles.Count > 0) return;
        var folders = await client.FoldersAsync();
        var found = new Dictionary<Role, string>();
        // Marked for what they are (RFC 6154), else by the usual names (iCloud marks only Sent and Deleted Messages).
        var names = new Dictionary<Role, string[]>
        {
            [Role.Sent] = ["sent messages", "sent items", "sent", "[gmail]/sent mail", "sent mail"],
            [Role.Archive] = ["archive", "archives", "[gmail]/all mail", "all mail"],
            [Role.Junk] = ["junk", "spam", "[gmail]/spam", "junk e-mail", "bulk mail"],
            [Role.Trash] = ["deleted messages", "trash", "[gmail]/bin", "[gmail]/trash", "deleted items", "bin"],
            [Role.Drafts] = ["drafts", "[gmail]/drafts", "draft"],
        };
        var uses = new Dictionary<Role, string[]>
        {
            [Role.Sent] = ["sent"], [Role.Archive] = ["archive", "all"], [Role.Junk] = ["junk"], [Role.Trash] = ["trash"], [Role.Drafts] = ["drafts"],
        };
        foreach (var role in Enum.GetValues<Role>())
        {
            if (role == Role.Inbox) { found[role] = folders.FirstOrDefault(f => f.Uses.Contains("inbox"))?.Path ?? "INBOX"; continue; }
            var byUse = uses[role].Select(use => folders.FirstOrDefault(f => f.Selectable && f.Uses.Contains(use))).FirstOrDefault(f => f != null);
            var byName = names[role].Select(name => folders.FirstOrDefault(f => f.Selectable && f.Name.ToLowerInvariant() == name)).FirstOrDefault(f => f != null);
            if ((byUse ?? byName) is { } folder) found[role] = folder.Path;
        }
        roles = found;
        var special = found.Values.ToHashSet();
        special.Add("INBOX");
        userFolders = folders.Where(f => f.Selectable && !special.Contains(f.Path) && !f.Path.StartsWith("[GMAIL]", StringComparison.OrdinalIgnoreCase)
                                         && !f.Uses.Contains("all") && !f.Uses.Contains("flagged") && !f.Uses.Contains("important")
                                         && f.Name.ToLowerInvariant() != "notes").ToList();
        foldersLoaded = DateTimeOffset.Now;
    }

    Role? RoleOf(string folder) => roles.FirstOrDefault(r => r.Value == folder) is { Value: not null } pair ? pair.Key : null;

    // Keeping up to date

    /// Brings the index up to date with the server: new emails, flags changed, emails gone. Returns the conversations
    /// that changed.
    public Task<HashSet<string>> SyncAsync(IEnumerable<string>? folders = null) => Locked(async () =>
    {
        await LoadFoldersAsync();
        var changed = new HashSet<string>();
        var targets = folders?.ToList() ?? Synced.Select(r => roles.GetValueOrDefault(r)).OfType<string>().ToList();
        foreach (var folder in targets) changed.UnionWith(await SyncFolderAsync(folder));
        if (changed.Count > 0) index.Changes++;
        index.Save(Account.Id);
        return changed.Select(ThreadID).ToHashSet();
    });

    async Task<HashSet<string>> SyncFolderAsync(string folder)
    {
        var state = await client.SelectAsync(folder);
        var saved = index.Folders.GetValueOrDefault(folder) ?? new FolderState();
        var changed = new HashSet<string>();
        if (saved.UidValidity != state.UidValidity)
        {
            // The folder's UIDs were renumbered (or it's new to us): start it again.
            changed.UnionWith(index.Entries.Where(e => e.Folder == folder).Select(e => e.Thread));
            index.Entries.RemoveAll(e => e.Folder == folder && e.Uid != 0);
            saved = new FolderState { UidValidity = state.UidValidity };
        }
        // New since last time (on the first look, the newest few).
        List<uint> fresh;
        if (saved.UidNext == 0)
        {
            var all = await client.UidSearchAsync("ALL");
            fresh = all.TakeLast(Window).ToList();
            saved.Oldest = fresh.FirstOrDefault();
            saved.Complete = all.Count <= Window;
        }
        else if (state.UidNext > saved.UidNext || state.UidNext == 0)
        {
            var from = saved.UidNext;
            fresh = (await client.UidSearchAsync($"UID {from}:*")).Where(uid => uid >= from).ToList();
        }
        else fresh = [];
        if (fresh.Count > 0) changed.UnionWith(await FetchHeadersAsync(fresh, folder));

        // Flags (read, starred) on what's already known; with CONDSTORE only what changed.
        var freshSet = fresh.ToHashSet();
        var known = index.Entries.Where(e => e.Folder == folder && e.Uid != 0 && !freshSet.Contains(e.Uid)).ToList();
        if (known.Count > 0)
        {
            var range = $"{known.Min(e => e.Uid)}:{known.Max(e => e.Uid)}";
            string flagItems;
            if (saved.ModSeq is { } modSeq && state.HighestModSeq is { } now)
                flagItems = now == modSeq ? "" : $"UID FLAGS) (CHANGEDSINCE {modSeq}";
            else flagItems = "UID FLAGS";
            if (flagItems.Length > 0)
            {
                foreach (var item in await client.UidFetchAsync(range, flagItems))
                {
                    var entry = index.Entries.FirstOrDefault(e => e.Folder == folder && e.Uid == item.Uid);
                    if (entry == null || entry.Flags.SetEquals(item.Flags)) continue;
                    entry.Flags = item.Flags;
                    changed.Add(entry.Thread);
                }
            }
            // Gone (deleted, or moved elsewhere): what the server no longer has in the range we know.
            var present = (await client.UidSearchAsync($"UID {range}")).ToHashSet();
            var gone = index.Entries.Where(e => e.Folder == folder && e.Uid != 0 && !present.Contains(e.Uid) && !freshSet.Contains(e.Uid)).ToList();
            if (gone.Count > 0)
            {
                changed.UnionWith(gone.Select(e => e.Thread));
                index.Entries.RemoveAll(gone.Contains);
            }
        }
        // Moved here by us: once the folder has it under a UID (Gmail's All Mail already did), or a while has gone by
        // without it showing up, the stand-in goes.
        var here = index.Entries.Where(e => e.Folder == folder && e.Uid != 0).Select(e => e.MessageID).ToHashSet();
        var tooOld = DateTimeOffset.Now.AddSeconds(-600);
        index.Entries.RemoveAll(e => e.Folder == folder && e.Uid == 0 && (here.Contains(e.MessageID) || (e.MovedAt ?? DateTimeOffset.MinValue) < tooOld));
        saved.UidNext = state.UidNext;
        saved.ModSeq = state.HighestModSeq;
        index.Folders[folder] = saved;
        return changed;
    }

    /// Fetches emails' headers and the start of their text into the index. Returns their conversations.
    async Task<HashSet<string>> FetchHeadersAsync(List<uint> uids, string folder)
    {
        var changed = new HashSet<string>();
        var items = $"UID FLAGS INTERNALDATE RFC822.SIZE{(client.IsGmail ? " X-GM-THRID" : "")} BODY.PEEK[HEADER] BODY.PEEK[TEXT]<0.2000>";
        var me = new HashSet<string> { Account.Email.ToLowerInvariant() };
        var isSent = RoleOf(folder) == Role.Sent;
        foreach (var chunk in uids.Chunk(50))
        {
            foreach (var item in await client.UidFetchAsync(Set(chunk), items))
            {
                if (item.Section("BODY[HEADER]") is not { } header) continue;
                var raw = Join(header, item.Section("BODY[TEXT]"));
                var root = Mime.Parse(raw);
                var headerID = root.Header("Message-ID")?.Trim()
                               ?? $"<{folder}/{index.Folders.GetValueOrDefault(folder)?.UidValidity ?? 0}/{item.Uid}@{Account.Id}>";
                var thread = ThreadKey(root, headerID, item.Items.GetValueOrDefault("X-GM-THRID")?.Text);
                var message = Mime.Message(root, MessageID(headerID), false, me, isSent, item.InternalDate);
                if (!message.HasAttachments && item.Size > 200_000 && root.Type == "multipart/mixed") message.HasAttachments = true;
                var entry = new Entry
                {
                    Folder = folder, Uid = item.Uid, MessageID = headerID, Thread = thread, Date = message.Date, Flags = item.Flags, Message = message,
                };
                // Something we moved here, now with its UID; or the same email fetched again.
                var i = index.Entries.FindIndex(e => e.Folder == folder && (e.Uid == item.Uid || (e.Uid == 0 && e.MessageID == headerID)));
                if (i >= 0)
                {
                    entry.Origin = index.Entries[i].Origin;
                    index.Entries[i] = entry;
                }
                else index.Entries.Add(entry);
                changed.Add(thread);
            }
        }
        return changed;
    }

    static byte[] Join(byte[] header, byte[]? text)
    {
        var raw = new byte[header.Length + 2 + (text?.Length ?? 0)];
        header.CopyTo(raw, 0);
        raw[header.Length] = 13;
        raw[header.Length + 1] = 10;
        text?.CopyTo(raw, header.Length + 2);
        return raw;
    }

    /// Which conversation an email belongs to: Gmail's own thread; else whichever conversation an email it answers is
    /// in; else one named after the first email of the chain (so everyone in a chain lands together, in any order).
    string ThreadKey(MimePart root, string headerID, string? gmailThread)
    {
        if (gmailThread != null) { index.ThreadOf[headerID] = gmailThread; return gmailThread; }
        if (index.ThreadOf.TryGetValue(headerID, out var known)) return known;
        var references = Mime.MessageIDs(root.Header("References")).Concat(Mime.MessageIDs(root.Header("In-Reply-To"))).ToList();
        var key = references.Select(r => index.ThreadOf.GetValueOrDefault(r)).FirstOrDefault(k => k != null)
                  ?? Hash(references.FirstOrDefault() ?? headerID);
        index.ThreadOf[headerID] = key;
        return key;
    }

    /// "4,7,9:12"
    public static string Set(IEnumerable<uint> uids)
    {
        var sorted = uids.Order().ToList();
        var parts = new List<string>();
        var i = 0;
        while (i < sorted.Count)
        {
            var j = i;
            while (j + 1 < sorted.Count && sorted[j + 1] == sorted[j] + 1) j++;
            parts.Add(i == j ? $"{sorted[i]}" : $"{sorted[i]}:{sorted[j]}");
            i = j + 1;
        }
        return string.Join(",", parts);
    }

    // Conversations

    /// A conversation's labels, Gmail-style, from where its emails are and how they're flagged.
    HashSet<string> Labels(List<Entry> entries)
    {
        var labels = new HashSet<string>();
        foreach (var entry in entries)
        {
            var role = RoleOf(entry.Folder);
            if (role is { } r) { if (LabelOf(r) is { } label) labels.Add(label); }
            else labels.Add(LabelID(entry.Folder));
            if (!entry.Flags.Contains("\\seen") && role != Role.Sent) labels.Add("UNREAD");
            if (entry.Flags.Contains("\\flagged")) labels.Add("STARRED");
        }
        return labels;
    }

    /// One email per Message-ID (Gmail has the same one in Inbox and All Mail), preferring the non-archive copy.
    List<Entry> Distinct(IEnumerable<Entry> entries)
    {
        var byID = new Dictionary<string, Entry>();
        foreach (var entry in entries)
        {
            if (byID.TryGetValue(entry.MessageID, out var existing) && (RoleOf(existing.Folder) != Role.Archive || RoleOf(entry.Folder) == Role.Archive)) continue;
            byID[entry.MessageID] = entry;
        }
        return byID.Values.OrderBy(e => e.Date).ToList();
    }

    public async Task<MailThread> ThreadAsync(string id, bool full, ISet<string> me)
    {
        var key = ValueOf(id);
        var all = EntriesOf(key);
        if (all.Count == 0 && full)
        {
            try { await SyncAsync(); } catch { }
            all = EntriesOf(key);
        }
        if (all.Count == 0) throw MailboxException.NotFound;
        var labels = Labels(all);
        var shown = Distinct(all.Where(e => RoleOf(e.Folder) != Role.Drafts));
        var messages = shown.Select(entry =>
        {
            var message = Clone(entry.Message);
            message.IsFromMe = RoleOf(entry.Folder) == Role.Sent || me.Contains(message.From.Email.ToLowerInvariant());
            return message;
        }).ToList();
        if (full)
        {
            // One request per folder for the whole conversation.
            messages = await Locked(async () =>
            {
                var raws = new Dictionary<string, byte[]>();
                foreach (var group in shown.Where(e => e.Uid != 0).GroupBy(e => e.Folder))
                {
                    await client.UseAsync(group.Key);
                    foreach (var item in await client.UidFetchAsync(Set(group.Select(e => e.Uid)), "UID BODY.PEEK[]"))
                        if (item.Section("BODY[]") is { } raw) raws[$"{group.Key}/{item.Uid}"] = raw;
                }
                return shown.Select((entry, n) =>
                {
                    if (!raws.TryGetValue($"{entry.Folder}/{entry.Uid}", out var raw)) return messages[n];   // just moved: as listed
                    var isSent = RoleOf(entry.Folder) == Role.Sent;
                    var message = Mime.Message(Mime.Parse(raw), entry.Message.Id, true, me, isSent, entry.Date);
                    message.Date = entry.Date;
                    message.IsFromMe = message.IsFromMe || isSent;
                    return message;
                }).ToList();
            });
        }
        return new MailThread
        {
            Id = id, Subject = messages.FirstOrDefault()?.Subject ?? "(No subject)", Messages = messages,
            IsStarred = labels.Contains("STARRED"), IsUnread = labels.Contains("UNREAD"), IsArchived = !labels.Contains("INBOX"),
            Labels = labels, IsLoaded = full,
        };
    }

    /// A copy of a listed email (so the index's own isn't changed by what the screen does with it).
    static Message Clone(Message message) =>
        JsonSerializer.Deserialize<Message>(JsonSerializer.Serialize(message)) ?? message;

    async Task<byte[]?> RawMessageAsync(Entry entry)
    {
        await client.UseAsync(entry.Folder);
        return (await client.UidFetchAsync(entry.Uid.ToString(), "UID BODY.PEEK[]")).FirstOrDefault()?.Section("BODY[]");
    }

    public string? ThreadIDOfMessage(string id) =>
        index.Entries.FirstOrDefault(e => e.Message.Id == id) is { } entry ? ThreadID(entry.Thread) : null;

    /// Emails by Message-ID ("rfc822msgid:…" searches).
    public async Task<List<(string Id, string Thread)>> MessagesAsync(string query)
    {
        if (!query.StartsWith("rfc822msgid:")) return [];
        var header = "<" + query["rfc822msgid:".Length..].Trim('<', '>', ' ') + ">";
        if (!index.Entries.Any(e => e.MessageID == header) && roles.GetValueOrDefault(Role.Sent) is { } sent) await SyncAsync([sent]);
        return index.Entries.Where(e => e.MessageID == header).Select(e => (e.Message.Id, ThreadID(e.Thread))).ToList();
    }

    /// A file's contents (fetched again: files aren't kept in the index).
    public async Task<byte[]> AttachmentAsync(MailAttachment file)
    {
        if (file.Data != null) return file.Data;
        var entry = index.Entries.FirstOrDefault(e => e.Message.Id == file.MessageID && e.Uid != 0) ?? throw MailboxException.NotFound;
        var raw = await Locked(() => RawMessageAsync(entry)) ?? throw MailboxException.NotFound;
        var message = Mime.Message(Mime.Parse(raw), entry.Message.Id, true, new HashSet<string>(), false, entry.Date);
        return message.Attachments.FirstOrDefault(a => a.Id == file.Id || (a.Name == file.Name && a.ContentID == file.ContentID))?.Data
               ?? throw MailboxException.NotFound;
    }

    // Lists

    /// A page of conversations matching one of Gmail's searches, from the index (newest first): "in:inbox",
    /// "is:starred", "in:sent", "in:spam", "in:trash", the Archive's "-in:inbox -in:sent…", "label:…", or words,
    /// which the server searches for. `page` is where the last page ended.
    public async Task<(List<string> Ids, string? Next)> ThreadPageAsync(string query, int max, string? page)
    {
        await Locked(LoadFoldersAsync);
        if (index.Folders.Count == 0) await SyncAsync();   // never looked at yet (just added): its mail first
        var trimmed = query.Trim();
        var offset = int.TryParse(page, out var o) ? o : 0;
        List<string> keys;
        string? folderForMore = null;
        switch (trimmed)
        {
            case "in:inbox": keys = ThreadsIn(Role.Inbox); folderForMore = roles.GetValueOrDefault(Role.Inbox); break;
            case "in:sent": keys = ThreadsIn(Role.Sent); folderForMore = roles.GetValueOrDefault(Role.Sent); break;
            case "in:spam": keys = ThreadsIn(Role.Junk); folderForMore = roles.GetValueOrDefault(Role.Junk); break;
            case "in:trash": keys = ThreadsIn(Role.Trash); folderForMore = roles.GetValueOrDefault(Role.Trash); break;
            case "is:starred":
                keys = SortedThreads(e => e.Flags.Contains("\\flagged") && RoleOf(e.Folder) is not (Role.Trash or Role.Junk));
                break;
            case var q when IsArchiveQuery(q):
                keys = SortedThreads(_ => true).Where(key =>
                {
                    var entries = EntriesOf(key);
                    var labels = Labels(entries);
                    return !labels.Contains("INBOX") && !labels.Contains("TRASH") && !labels.Contains("SPAM")
                           && entries.Any(e => RoleOf(e.Folder) is Role.Archive or null);
                }).ToList();
                folderForMore = roles.GetValueOrDefault(Role.Archive);
                break;
            default:
                if (trimmed.StartsWith("label:"))
                {
                    var wanted = trimmed[6..].Trim('"');
                    if (userFolders.FirstOrDefault(f => LabelQuery(f.Name) == wanted || LabelID(f.Path) == wanted) is not { } folder) return ([], null);
                    if (!index.Folders.ContainsKey(folder.Path)) await SyncAsync([folder.Path]);
                    keys = SortedThreads(e => e.Folder == folder.Path);
                    folderForMore = folder.Path;
                }
                else keys = await SearchAsync(trimmed);
                break;
        }
        // Past what's in the index: older emails from the server.
        if (offset + max > keys.Count && folderForMore != null && index.Folders.GetValueOrDefault(folderForMore)?.Complete == false && offset > 0)
        {
            if (await LoadOlderAsync(folderForMore)) return await ThreadPageAsync(query, max, page);
        }
        var slice = keys.Skip(offset).Take(max).ToList();
        var more = offset + max < keys.Count || (folderForMore != null && index.Folders.GetValueOrDefault(folderForMore)?.Complete == false);
        return (slice.Select(ThreadID).ToList(), more && slice.Count > 0 ? (offset + slice.Count).ToString() : null);
    }

    /// The Archive's search (Windows writes it as Gmail does: everything not in the Inbox, Sent, Spam or Bin).
    static bool IsArchiveQuery(string query) =>
        query.Contains("-in:inbox") && query.Contains("-in:sent") && query.Contains("-in:spam") && query.Contains("-in:trash");

    public static string LabelQuery(string name) => name.ToLowerInvariant().Replace(' ', '-').Replace('/', '-');

    List<string> ThreadsIn(Role role) => roles.GetValueOrDefault(role) is { } folder ? SortedThreads(e => e.Folder == folder) : [];

    /// Conversations with an email matching, newest first (by their newest email).
    List<string> SortedThreads(Func<Entry, bool> matching)
    {
        var newest = new Dictionary<string, DateTimeOffset>();
        foreach (var entry in index.Entries)
            if (matching(entry) && RoleOf(entry.Folder) != Role.Drafts)
                newest[entry.Thread] = newest.TryGetValue(entry.Thread, out var d) && d > entry.Date ? d : entry.Date;
        foreach (var entry in index.Entries)
            if (newest.TryGetValue(entry.Thread, out var d) && entry.Date > d) newest[entry.Thread] = entry.Date;
        return newest.OrderByDescending(p => p.Value).Select(p => p.Key).ToList();
    }

    /// Fetches the next older batch of a folder. False when there was nothing more.
    Task<bool> LoadOlderAsync(string folder) => Locked(async () =>
    {
        if (index.Folders.GetValueOrDefault(folder) is not { Complete: false } state) return false;
        if (state.Oldest <= 1) { state.Complete = true; return false; }
        await client.SelectAsync(folder);
        var older = await client.UidSearchAsync($"UID 1:{state.Oldest - 1}");
        var batch = older.Where(uid => uid < state.Oldest).TakeLast(100).ToList();
        state.Oldest = batch.Count > 0 ? batch[0] : state.Oldest;
        state.Complete = older.Count <= 100;
        await FetchHeadersAsync(batch, folder);
        index.Save(Account.Id);
        return batch.Count > 0;
    });

    /// The server's search (words in the headers or text) across Inbox, Sent and Archive.
    Task<List<string>> SearchAsync(string words) => Locked(async () =>
    {
        var text = words.Replace("\"", "");
        await LoadFoldersAsync();
        var keys = new HashSet<string>();
        foreach (var role in new[] { Role.Inbox, Role.Sent, Role.Archive })
        {
            if (roles.GetValueOrDefault(role) is not { } folder) continue;
            await client.SelectAsync(folder);
            var criteria = new List<ImapClient.Part>();
            if (!text.All(char.IsAscii)) criteria.Add("CHARSET UTF-8 ");
            criteria.Add("TEXT ");
            criteria.Add(ImapClient.Part.String(text));
            List<uint> found;
            try { found = await client.UidSearchAsync([.. criteria]); } catch { found = []; }
            var newest = found.TakeLast(40).ToList();
            var missing = newest.Where(uid => !index.Entries.Any(e => e.Folder == folder && e.Uid == uid)).ToList();
            if (missing.Count > 0) await FetchHeadersAsync(missing, folder);
            foreach (var uid in newest)
                if (index.Entries.FirstOrDefault(e => e.Folder == folder && e.Uid == uid) is { } entry) keys.Add(entry.Thread);
        }
        index.Save(Account.Id);
        return SortedThreads(e => keys.Contains(e.Thread));
    });

    // Changes (Gmail's labels, done with folders and flags)

    /// Stars, reads, archives, files: Gmail's label changes, made with IMAP's flags and folders.
    public Task ModifyAsync(string threadID, List<string> add, List<string> remove)
    {
        var key = ValueOf(threadID);
        return Locked(async () =>
        {
            await LoadFoldersAsync();
            var all = EntriesOf(key);
            if (remove.Contains("UNREAD")) await StoreAsync(all, "+FLAGS.SILENT (\\Seen)");
            if (add.Contains("UNREAD") && all.Where(e => RoleOf(e.Folder) != Role.Sent).MaxBy(e => e.Date) is { } lastIn)
                await StoreAsync([lastIn], "-FLAGS.SILENT (\\Seen)");
            if (add.Contains("STARRED") && all.MaxBy(e => e.Date) is { } last) await StoreAsync([last], "+FLAGS.SILENT (\\Flagged)");
            if (remove.Contains("STARRED")) await StoreAsync(all.Where(e => e.Flags.Contains("\\flagged")).ToList(), "-FLAGS.SILENT (\\Flagged)");

            var inbox = roles.GetValueOrDefault(Role.Inbox) ?? "INBOX";
            if (add.Contains("SPAM") && roles.GetValueOrDefault(Role.Junk) is { } junk)
                await MoveAsync(all.Where(e => RoleOf(e.Folder) is Role.Inbox or Role.Archive or null).ToList(), junk);
            else if (remove.Contains("SPAM"))
                await MoveAsync(EntriesOf(key).Where(e => RoleOf(e.Folder) == Role.Junk).ToList(), inbox);
            if (remove.Contains("INBOX"))
            {
                var archive = roles.GetValueOrDefault(Role.Archive) ?? throw MailboxException.NoFolder("Archive");
                await MoveAsync(EntriesOf(key).Where(e => e.Folder == inbox).ToList(), archive);
            }
            else if (add.Contains("INBOX"))
            {
                var filed = EntriesOf(key).Where(e => RoleOf(e.Folder) is Role.Archive or null).ToList();
                if (filed.Count > 0 && RoleOf(filed[0].Folder) == Role.Archive && Account.Kind == MailAccount.AccountKind.Gmail)
                    await CopyAsync(filed, inbox);   // Gmail: All Mail keeps everything; copying adds the Inbox label
                else await MoveAsync(filed, inbox);
            }
            // Your own folders, as labels.
            foreach (var label in add.Where(l => l.StartsWith('~')))
            {
                var folder = ValueOf(label);
                if (EntriesOf(key).Where(e => e.Folder != folder).MaxBy(e => e.Date) is { } newest) await CopyAsync([newest], folder);
            }
            foreach (var label in remove.Where(l => l.StartsWith('~')))
            {
                var folder = ValueOf(label);
                await DeleteAsync(EntriesOf(key).Where(e => e.Folder == folder).ToList());
            }
            index.Save(Account.Id);
        });
    }

    public Task TrashAsync(string threadID)
    {
        var key = ValueOf(threadID);
        return Locked(async () =>
        {
            await LoadFoldersAsync();
            var trash = roles.GetValueOrDefault(Role.Trash) ?? throw MailboxException.NoFolder("Deleted");
            await MoveAsync(EntriesOf(key).Where(e => e.Folder != trash && RoleOf(e.Folder) != Role.Drafts).ToList(), trash, rememberOrigin: true);
            index.Save(Account.Id);
        });
    }

    public Task UntrashAsync(string threadID)
    {
        var key = ValueOf(threadID);
        return Locked(async () =>
        {
            await LoadFoldersAsync();
            var binned = EntriesOf(key).Where(e => RoleOf(e.Folder) == Role.Trash);
            foreach (var group in binned.GroupBy(e => e.Origin ?? (e.Message.IsFromMe ? roles.GetValueOrDefault(Role.Sent) : null)
                                                      ?? roles.GetValueOrDefault(Role.Inbox) ?? "INBOX"))
                await MoveAsync(group.ToList(), group.Key);
            index.Save(Account.Id);
        });
    }

    public Task DeleteForeverAsync(string threadID)
    {
        var key = ValueOf(threadID);
        return Locked(async () =>
        {
            await LoadFoldersAsync();
            await DeleteAsync(EntriesOf(key).Where(e => RoleOf(e.Folder) is Role.Trash or Role.Junk).ToList());
            index.Save(Account.Id);
        });
    }

    // Inside the lock:

    async Task StoreAsync(List<Entry> entries, string change)
    {
        foreach (var group in entries.Where(e => e.Uid != 0).GroupBy(e => e.Folder))
        {
            await client.UseAsync(group.Key);
            await client.UidStoreAsync(Set(group.Select(e => e.Uid)), change);
            var flag = change.Contains("Seen") ? "\\seen" : "\\flagged";
            foreach (var entry in group)
                if (change.StartsWith('+')) entry.Flags.Add(flag); else entry.Flags.Remove(flag);
        }
    }

    async Task MoveAsync(List<Entry> entries, string destination, bool rememberOrigin = false)
    {
        foreach (var group in entries.Where(e => e.Uid != 0 && e.Folder != destination).GroupBy(e => e.Folder))
        {
            await client.UseAsync(group.Key);
            await client.UidMoveAsync(Set(group.Select(e => e.Uid)), destination);
            foreach (var entry in group)
            {
                // Kept, in its new folder, until the folder's next look finds its new UID.
                entry.Folder = destination;
                entry.Uid = 0;
                entry.MovedAt = DateTimeOffset.Now;
                if (rememberOrigin) entry.Origin = group.Key;
                else if (RoleOf(destination) != Role.Trash) entry.Origin = null;
            }
        }
    }

    async Task CopyAsync(List<Entry> entries, string destination)
    {
        foreach (var group in entries.Where(e => e.Uid != 0).GroupBy(e => e.Folder))
        {
            await client.UseAsync(group.Key);
            await client.UidCopyAsync(Set(group.Select(e => e.Uid)), destination);
            foreach (var entry in group)
            {
                var copy = entry.Copy();
                copy.Folder = destination;
                copy.Uid = 0;
                copy.MovedAt = DateTimeOffset.Now;
                copy.Flags = [.. entry.Flags];
                index.Entries.Add(copy);
            }
        }
    }

    async Task DeleteAsync(List<Entry> entries)
    {
        foreach (var group in entries.Where(e => e.Uid != 0).GroupBy(e => e.Folder))
        {
            await client.UseAsync(group.Key);
            var set = Set(group.Select(e => e.Uid));
            await client.UidStoreAsync(set, "+FLAGS.SILENT (\\Deleted)");
            await client.ExpungeAsync(set);
            var gone = group.ToHashSet();
            index.Entries.RemoveAll(gone.Contains);
        }
    }

    // Labels and addresses

    public async Task<List<GmailLabel>> LabelsAsync()
    {
        await Locked(LoadFoldersAsync);
        return userFolders.Select(f => new GmailLabel(LabelID(f.Path), f.Name)).ToList();
    }

    public Alias Alias => new(Account.Email, Account.Name, null, false);

    /// A marker that moves on whenever the index changes.
    public string HistoryID => index.Changes.ToString();

    // Sending

    SmtpLogin SmtpLogin => new(Account.SmtpHost, Account.SmtpPort, Account.Login, Password);

    /// Sends an email (SMTP), then files a copy in Sent (unless the server does). Returns its message and
    /// conversation IDs.
    public async Task<(string Message, string Thread)> SendRawAsync(byte[] raw)
    {
        var (prepared, headerID, recipients) = PrepareForSending(raw, Account.Email);
        var clean = MimeStrip.RemoveHeaders(["Bcc"], prepared);
        await MailSmtp.SendAsync([(clean, recipients)], Account.Email, SmtpLogin);
        await FileSentAsync(clean);
        var key = RecordSent(clean, headerID);
        return (MessageID(headerID), ThreadID(key));
    }

    /// Several copies (one per person, for tracking each): sent, and one filed in Sent.
    public async Task SendCopiesAsync(List<(byte[] Raw, List<string> Recipients)> copies)
    {
        if (copies.Count == 0) return;
        var prepared = copies.Select(c => (MimeStrip.RemoveHeaders(["Bcc"], PrepareForSending(c.Raw, Account.Email).Raw), c.Recipients)).ToList();
        await MailSmtp.SendAsync(prepared, Account.Email, SmtpLogin);
        await FileSentAsync(prepared[0].Item1);
        try { if (roles.GetValueOrDefault(Role.Sent) is { } sent) await SyncAsync([sent]); } catch { }
    }

    Task FileSentAsync(byte[] raw)
    {
        if (Account.ServerSavesSent) return Task.CompletedTask;
        return Locked(async () =>
        {
            await LoadFoldersAsync();
            if (roles.GetValueOrDefault(Role.Sent) is not { } sent) return;
            await client.AppendAsync(raw, sent, ["\\Seen"]);
        });
    }

    /// Puts what was just sent in the index straight away (Sent's next look gives it its UID).
    string RecordSent(byte[] raw, string headerID)
    {
        var root = Mime.Parse(raw);
        var key = ThreadKey(root, headerID, null);
        if (roles.GetValueOrDefault(Role.Sent) is { } sent)
        {
            var message = Mime.Message(root, MessageID(headerID), false, new HashSet<string> { Account.Email.ToLowerInvariant() }, true, DateTimeOffset.Now);
            index.Entries.Add(new Entry
            {
                Folder = sent, Uid = 0, MessageID = headerID, Thread = key, Date = DateTimeOffset.Now, Flags = ["\\seen"], Message = message,
                MovedAt = DateTimeOffset.Now,
            });
            index.Changes++;
            index.Save(Account.Id);
        }
        return key;
    }

    /// Adds what Gmail would (Date, Message-ID), and works out who it goes to (To, Cc and Bcc).
    public static (byte[] Raw, string HeaderID, List<string> Recipients) PrepareForSending(byte[] raw, string from)
    {
        var root = Mime.Parse(raw);
        var extra = new StringBuilder();
        var headerID = root.Header("Message-ID")?.Trim() ?? "";
        if (headerID.Length == 0)
        {
            var domain = from.Split('@').LastOrDefault() is { Length: > 0 } d ? d : "dewmail";
            headerID = $"<dew.{Guid.NewGuid().ToString().ToLowerInvariant()}@{domain}>";
            extra.Append($"Message-ID: {headerID}\r\n");
        }
        if (root.Header("Date") == null)
            extra.Append("Date: " + DateTimeOffset.Now.ToString("ddd, d MMM yyyy HH:mm:ss ", System.Globalization.CultureInfo.InvariantCulture)
                                  + DateTimeOffset.Now.ToString("zzz").Replace(":", "") + "\r\n");
        var full = Encoding.UTF8.GetBytes(extra.ToString()).Concat(raw).ToArray();
        var recipients = Mime.Addresses(root.Header("To")).Concat(Mime.Addresses(root.Header("Cc"))).Concat(Mime.Addresses(root.Header("Bcc")))
            .Select(p => p.Email).Distinct().ToList();
        return (full, headerID, recipients);
    }

    // Drafts (in the account's Drafts folder, each with a key that stays the same as it's saved again)

    const string DraftKeyHeader = "X-DewMail-Draft-Key";

    public async Task<string> CreateDraftAsync(byte[] raw)
    {
        var key = Guid.NewGuid().ToString().ToLowerInvariant();
        await SaveDraftAsync(raw, key);
        return Id("d", key);
    }

    public Task UpdateDraftAsync(string id, byte[] raw) => SaveDraftAsync(raw, ValueOf(id));

    Task SaveDraftAsync(byte[] raw, string key)
    {
        var stamped = Encoding.UTF8.GetBytes($"{DraftKeyHeader}: {key}\r\n").Concat(MimeStrip.RemoveHeaders([DraftKeyHeader], raw)).ToArray();
        return Locked(async () =>
        {
            await LoadFoldersAsync();
            var drafts = roles.GetValueOrDefault(Role.Drafts) ?? throw MailboxException.NoFolder("Drafts");
            var old = await DraftUIDsAsync(key, drafts);
            await client.AppendAsync(stamped, drafts, ["\\Draft", "\\Seen"]);
            if (old.Count > 0)
            {
                await client.UseAsync(drafts);
                await client.UidStoreAsync(Set(old), "+FLAGS.SILENT (\\Deleted)");
                await client.ExpungeAsync(Set(old));
            }
        });
    }

    /// The draft's copies in Drafts (normally one). Read from each draft's own header rather than searched for:
    /// iCloud can't search a header it doesn't know ("NO [UNAVAILABLE] Unexpected exception").
    async Task<List<uint>> DraftUIDsAsync(string key, string drafts)
    {
        await client.SelectAsync(drafts);
        var uids = await client.UidSearchAsync("NOT DELETED");
        if (uids.Count == 0) return [];
        var fetched = await client.UidFetchAsync(Set(uids.TakeLast(500)), $"UID BODY.PEEK[HEADER.FIELDS ({DraftKeyHeader})]");
        return fetched.Where(item => item.Section("BODY[HEADER") is { } header
                                     && Mime.Parse(header).Header(DraftKeyHeader)?.Trim() == key).Select(item => item.Uid).ToList();
    }

    public Task<List<DraftInfo>> DraftsAsync(Dictionary<string, DraftInfo> known) => Locked(async () =>
    {
        await LoadFoldersAsync();
        if (roles.GetValueOrDefault(Role.Drafts) is not { } drafts) return new List<DraftInfo>();
        await client.SelectAsync(drafts);
        var uids = (await client.UidSearchAsync("NOT DELETED")).TakeLast(100).ToList();
        if (uids.Count == 0) return [];
        var fetched = await client.UidFetchAsync(Set(uids), "UID INTERNALDATE BODY.PEEK[HEADER] BODY.PEEK[TEXT]<0.2000>");
        var found = new List<DraftInfo>();
        foreach (var item in fetched)
        {
            if (item.Section("BODY[HEADER]") is not { } header) continue;
            var root = Mime.Parse(Join(header, item.Section("BODY[TEXT]")));
            // Drafts made elsewhere (Apple Mail) have no key: their UID stands in (it changes if they're saved again).
            var key = root.Header(DraftKeyHeader)?.Trim() ?? $"uid{item.Uid}";
            var references = Mime.MessageIDs(root.Header("In-Reply-To")).Concat(Mime.MessageIDs(root.Header("References")));
            var thread = references.Select(r => index.ThreadOf.GetValueOrDefault(r)).FirstOrDefault(t => t != null) is { } t ? ThreadID(t) : null;
            var settings = GmailApi.DraftSettings(root.Header("X-DewMail-Draft"));
            var message = Mime.Message(root, "", false, new HashSet<string>(), true, item.InternalDate);
            var summary = new DraftSummary(Id("d", key), settings.GetValueOrDefault("reply") ?? thread, root.DecodedHeader("To") ?? "",
                root.DecodedHeader("Subject") ?? "", message.Body, item.InternalDate ?? message.Date);
            found.Add(new DraftInfo(summary, Id("d", key) + $"#{item.Uid}", settings));
        }
        return found.OrderByDescending(d => d.Summary.Date).ToList();
    });

    /// One draft in full, to carry on writing.
    public async Task<FetchedDraft> DraftAsync(string id)
    {
        var (raw, _) = await DraftRawAsync(id);
        var root = Mime.Parse(raw);
        var contents = Mime.Contents(root, id);
        string? body = null;
        if (contents.Html is { } html && html.IndexOf("<!--dew-body-->", StringComparison.Ordinal) is var start and >= 0
            && html.IndexOf("<!--/dew-body-->", start, StringComparison.Ordinal) is var end and >= 0)
            body = html[(start + "<!--dew-body-->".Length)..end];
        var settings = GmailApi.DraftSettings(root.Header("X-DewMail-Draft"));
        var thread = settings.GetValueOrDefault("reply")
                     ?? (Mime.MessageIDs(root.Header("In-Reply-To")).Select(r => index.ThreadOf.GetValueOrDefault(r)).FirstOrDefault(t => t != null) is { } t
                         ? ThreadID(t) : null);
        var text = contents.Plain ?? (contents.Html is { } h ? GmailApi.StripHTML(h) : "");
        return new FetchedDraft(id, thread, root.DecodedHeader("To") ?? "", root.DecodedHeader("Cc") ?? "", root.DecodedHeader("Bcc") ?? "",
            root.DecodedHeader("Subject") ?? "", body, text, settings, root.DecodedHeader("From") ?? "",
            contents.Attachments.Where(a => a.ContentID == null).ToList(), contents.Attachments.Where(a => a.ContentID != null).ToList());
    }

    Task<(byte[] Raw, uint Uid)> DraftRawAsync(string id)
    {
        var key = ValueOf(id);
        return Locked(async () =>
        {
            await LoadFoldersAsync();
            var drafts = roles.GetValueOrDefault(Role.Drafts) ?? throw MailboxException.NotFound;
            var uids = key.StartsWith("uid") ? [uint.TryParse(key[3..], out var u) ? u : 0] : await DraftUIDsAsync(key, drafts);
            await client.SelectAsync(drafts);
            if (uids.Count == 0) throw MailboxException.NotFound;
            var uid = uids[^1];
            var raw = (await client.UidFetchAsync(uid.ToString(), "UID BODY.PEEK[]")).FirstOrDefault()?.Section("BODY[]")
                      ?? throw MailboxException.NotFound;
            return (raw, uid);
        });
    }

    /// Sends a saved draft (a scheduled email): it goes, and the draft goes.
    /// The draft is taken out of Drafts first, so if another device is sending it too, only one gets it (the other
    /// finds it gone); if sending fails, it goes back.
    public async Task<(string Message, string Thread)> SendDraftAsync(string id)
    {
        var (raw, uid) = await DraftRawAsync(id);
        var claimed = await Locked(async () =>
        {
            if (roles.GetValueOrDefault(Role.Drafts) is not { } drafts) return false;
            await client.UseAsync(drafts);
            if (!(await client.UidSearchAsync($"UID {uid} NOT DELETED")).Contains(uid)) return false;
            await client.UidStoreAsync(uid.ToString(), "+FLAGS.SILENT (\\Deleted)");
            await client.ExpungeAsync(uid.ToString());
            return true;
        });
        if (!claimed) throw MailboxException.NotFound;
        var clean = MimeStrip.RemoveHeaders([DraftKeyHeader, "X-DewMail-Draft"], raw);
        try { return await SendRawAsync(clean); }
        catch
        {
            try
            {
                await Locked(async () =>
                {
                    if (roles.GetValueOrDefault(Role.Drafts) is { } drafts) await client.AppendAsync(raw, drafts, ["\\Draft", "\\Seen"]);
                });
            }
            catch { }
            throw;
        }
    }

    public Task DeleteDraftAsync(string id)
    {
        var key = ValueOf(id);
        return Locked(async () =>
        {
            await LoadFoldersAsync();
            if (roles.GetValueOrDefault(Role.Drafts) is not { } drafts) return;
            var uids = key.StartsWith("uid") ? [uint.TryParse(key[3..], out var u) ? u : 0] : await DraftUIDsAsync(key, drafts);
            if (uids.Count == 0) return;
            await client.UseAsync(drafts);
            await client.UidStoreAsync(Set(uids), "+FLAGS.SILENT (\\Deleted)");
            await client.ExpungeAsync(Set(uids));
        });
    }

    /// Checks the address and password work (both reading and sending) before the account is added.
    public static async Task CheckAsync(MailAccount account, string password)
    {
        var client = new ImapClient(new ImapLogin(account.ImapHost, account.ImapPort, account.Login, password));
        await client.ConnectAsync();
        await client.LogoutAsync();
        await MailSmtp.CheckAsync(new SmtpLogin(account.SmtpHost, account.SmtpPort, account.Login, password));
    }

    public Task DisconnectAsync() => client.LogoutAsync();

    /// Lets go of the connection without a word (it may already be dead): the next call connects afresh.
    public Task DropConnectionAsync()
    {
        client.Drop();
        return Task.CompletedTask;
    }
}

/// Taking headers out of a raw email (Bcc before it's filed; Dew Mail's draft headers before it's sent).
public static class MimeStrip
{
    public static byte[] RemoveHeaders(IEnumerable<string> names, byte[] bytes)
    {
        // The headers end at the first blank line.
        var end = bytes.Length;
        for (var i = 0; i + 1 < bytes.Length; i++)
        {
            if (bytes[i] == 10 && bytes[i + 1] == 10) { end = i + 1; break; }
            if (bytes[i] == 10 && i + 2 < bytes.Length && bytes[i + 1] == 13 && bytes[i + 2] == 10) { end = i + 1; break; }
        }
        var lowered = names.Select(n => n.ToLowerInvariant()).ToHashSet();
        var output = new MemoryStream();
        var skipping = false;
        var lineStart = 0;
        while (lineStart < end)
        {
            var lineEnd = lineStart;
            while (lineEnd < end && bytes[lineEnd] != 10) lineEnd++;
            var length = Math.Min(lineEnd + 1, bytes.Length) - lineStart;
            var first = bytes[lineStart];
            if (first is 32 or 9)
            {
                if (!skipping) output.Write(bytes, lineStart, length);
            }
            else
            {
                var colon = Array.IndexOf(bytes, (byte)':', lineStart, lineEnd - lineStart);
                var name = Encoding.UTF8.GetString(bytes, lineStart, (colon < 0 ? lineEnd : colon) - lineStart).ToLowerInvariant();
                skipping = lowered.Contains(name);
                if (!skipping) output.Write(bytes, lineStart, length);
            }
            lineStart = lineEnd + 1;
        }
        if (end < bytes.Length) output.Write(bytes, end, bytes.Length - end);
        return output.ToArray();
    }
}
