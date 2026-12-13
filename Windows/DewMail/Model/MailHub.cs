using System.Text.Json;

namespace DewMail.Model;

/// Every account at once, behind the same calls as `GmailApi`: lists and changes are gathered from each account and
/// merged; anything about one conversation, email or draft goes to the account its ID belongs to (other accounts'
/// IDs start "~<account>~"; the main Google account's are Gmail's own). So the rest of the app works the same with
/// one account or several. As the Mac's MailHub.swift.
public sealed class MailHub
{
    readonly GoogleAuth auth;
    public List<MailAccount> Accounts { get; private set; } = [];
    /// iCloud and other IMAP accounts.
    readonly Dictionary<string, ImapMailbox> mailboxes = [];
    /// Other Google accounts (personal Gmail), through the Gmail API.
    readonly Dictionary<string, GoogleMailbox> googles = [];
    /// Accounts that couldn't be reached on the last list (their conversations are kept, not dropped), and why.
    public Dictionary<string, string> Problems { get; private set; } = [];

    public MailHub(GoogleAuth auth)
    {
        this.auth = auth;
        Reload();
    }

    GmailApi Gmail => new(auth);
    bool HasGmail => auth.IsSignedIn;

    /// One account's mailbox, whichever kind: null for the main Google account.
    abstract record Box;
    sealed record Primary : Box;
    sealed record Imap(ImapMailbox Mailbox) : Box;
    sealed record Google(GoogleMailbox Mailbox) : Box;
    static readonly Box Main = new Primary();

    public sealed class AccountGoneException() : Exception("That account isn't in Dew Mail any more.");

    /// Picks up the accounts list (added, removed or changed).
    public void Reload()
    {
        Accounts = AccountList.Load();
        foreach (var account in Accounts)
        {
            if (account.Kind == MailAccount.AccountKind.Google)
            {
                if (googles.GetValueOrDefault(account.Id)?.Account != account) googles[account.Id] = new GoogleMailbox(account);
            }
            else if (mailboxes.GetValueOrDefault(account.Id) is not { } box || box.Account != account
                     || (account.Password is { } password && password != box.Password))
            {
                // New, changed, or its password changed.
                if (mailboxes.GetValueOrDefault(account.Id) is { } old) _ = old.DisconnectAsync();
                mailboxes[account.Id] = new ImapMailbox(account);
            }
        }
        foreach (var key in mailboxes.Keys.ToList())
            if (!Accounts.Any(a => a.Id == key && a.Kind != MailAccount.AccountKind.Google))
            {
                _ = mailboxes[key].DisconnectAsync();
                mailboxes.Remove(key);
            }
        foreach (var key in googles.Keys.ToList())
            if (!Accounts.Any(a => a.Id == key && a.Kind == MailAccount.AccountKind.Google)) googles.Remove(key);
    }

    /// Back from sleep: the mail servers' connections kept from before may be dead, so each makes a fresh one.
    public async Task DropConnectionsAsync()
    {
        foreach (var box in mailboxes.Values) await box.DropConnectionAsync();
    }

    /// Every account, the main Google one first.
    List<(string Key, Box Box)> Boxes
    {
        get
        {
            var all = new List<(string, Box)>();
            if (HasGmail) all.Add(("", Main));
            foreach (var account in Accounts)
            {
                if (googles.TryGetValue(account.Id, out var google)) all.Add((account.Id, new Google(google)));
                else if (mailboxes.TryGetValue(account.Id, out var imap)) all.Add((account.Id, new Imap(imap)));
            }
            return all;
        }
    }

    public bool IsEmpty => Boxes.Count == 0;

    /// The account an ID belongs to.
    Box BoxOf(string id)
    {
        var key = MailAccount.Key(id);
        if (key.Length == 0) return Main;
        if (googles.TryGetValue(key, out var google)) return new Google(google);
        if (mailboxes.TryGetValue(key, out var imap)) return new Imap(imap);
        throw new AccountGoneException();
    }

    /// The account that sends from an address (null: the main one, being none of the others').
    Box? Sender(string? from)
    {
        if (from == null) return null;
        if (googles.Values.FirstOrDefault(g => g.Account.Email.Equals(from, StringComparison.OrdinalIgnoreCase)) is { } google) return new Google(google);
        if (mailboxes.Values.FirstOrDefault(m => m.Account.Email.Equals(from, StringComparison.OrdinalIgnoreCase)) is { } imap) return new Imap(imap);
        return null;
    }

    static string KeyOf(Box box) => box switch
    {
        Google g => g.Mailbox.Account.Id,
        Imap i => i.Mailbox.Account.Id,
        _ => "",
    };

    static bool SameAccount(string id, Box box) => MailAccount.Key(id) == KeyOf(box);

    // Lists, merged

    /// Every account's part of a list, newest first within each. The page marker carries each account's own.
    public async Task<(List<string> Ids, string? Next)> ThreadPageAsync(string query, int max = 50, bool binAndSpam = false, string? page = null)
    {
        var pages = page != null ? Decode(page) : [];
        var ids = new List<string>();
        var next = new Dictionary<string, string>();
        Exception? failure = null;
        var all = Boxes;
        foreach (var (key, box) in all)
        {
            if (page != null && !pages.ContainsKey(key)) continue;
            try
            {
                var result = box switch
                {
                    Google g => await g.Mailbox.ThreadPageAsync(query, max, binAndSpam, pages.GetValueOrDefault(key)),
                    Imap i => await i.Mailbox.ThreadPageAsync(query, max, pages.GetValueOrDefault(key)),
                    _ => await Gmail.ThreadPageAsync(query, max, binAndSpam, pages.GetValueOrDefault(key)),
                };
                ids.AddRange(result.Ids);
                if (result.Next != null) next[key] = result.Next;
                Problems.Remove(key);
            }
            catch (Exception error)
            {
                if (all.Count == 1) throw;
                failure = error;
                Problems[key] = error.Message;
            }
        }
        if (ids.Count == 0 && failure != null && Problems.Count >= all.Count) throw failure;
        return (ids, next.Count == 0 ? null : Encode(next));
    }

    /// Whether an account's conversations should be kept though they weren't listed (it couldn't be reached).
    public bool Unreachable(string threadID) => Problems.ContainsKey(MailAccount.Key(threadID));

    /// Where each account's changes are up to.
    public async Task<string> HistoryIDAsync()
    {
        var marks = new Dictionary<string, string>();
        foreach (var (key, box) in Boxes)
        {
            switch (box)
            {
                case Google g: try { marks[key] = await g.Mailbox.HistoryIDAsync(); } catch { } break;
                case Imap i: marks[key] = i.Mailbox.HistoryID; break;
                default: marks[key] = await Gmail.HistoryIDAsync(); break;
            }
        }
        return Encode(marks);
    }

    /// What changed in each account since the marker. An old single-account marker is Gmail's.
    public async Task<(HashSet<string> Threads, string HistoryID)> ChangesAsync(string marker)
    {
        var marks = marker.StartsWith('{') ? Decode(marker) : new Dictionary<string, string> { [""] = marker };
        var changed = new HashSet<string>();
        var all = Boxes;
        foreach (var (key, box) in all)
        {
            switch (box)
            {
                case Google g:
                    try
                    {
                        if (marks.TryGetValue(key, out var since))
                        {
                            var (threads, latest) = await g.Mailbox.ChangesAsync(since);
                            changed.UnionWith(threads);
                            marks[key] = latest;
                        }
                        else
                        {
                            // New here: its inbox to start with.
                            changed.UnionWith((await g.Mailbox.ThreadPageAsync("in:inbox", 50, false, null)).Ids);
                            marks[key] = await g.Mailbox.HistoryIDAsync();
                        }
                        Problems.Remove(key);
                    }
                    catch (GmailApi.HistoryExpiredException) { throw; }
                    catch (Exception error) { Problems[key] = error.Message; }
                    break;
                case Imap i:
                    try
                    {
                        changed.UnionWith(await i.Mailbox.SyncAsync());
                        marks[key] = i.Mailbox.HistoryID;
                        Problems.Remove(key);
                    }
                    catch (Exception error) { Problems[key] = error.Message; }
                    break;
                default:
                    if (marks.TryGetValue(key, out var gmailSince))
                    {
                        var (threads, latest) = await Gmail.ChangesAsync(gmailSince);   // history gone: MailStore lists everything again
                        changed.UnionWith(threads);
                        marks[key] = latest;
                    }
                    else marks[key] = await Gmail.HistoryIDAsync();
                    break;
            }
        }
        var keys = all.Select(b => b.Key).ToHashSet();
        marks = marks.Where(m => keys.Contains(m.Key)).ToDictionary();
        Problems = Problems.Where(p => keys.Contains(p.Key)).ToDictionary();
        return (changed, Encode(marks));
    }

    public async Task<List<GmailLabel>> LabelsAsync()
    {
        var found = new List<GmailLabel>();
        foreach (var (_, box) in Boxes)
        {
            switch (box)
            {
                case Google g: try { found.AddRange(await g.Mailbox.LabelsAsync()); } catch { } break;
                case Imap i: try { found.AddRange(await i.Mailbox.LabelsAsync()); } catch { } break;
                default: found.AddRange(await Gmail.LabelsAsync()); break;
            }
        }
        return found;
    }

    /// The addresses you can send from: the main Google account's (and its aliases), then each other account's.
    public async Task<List<Alias>> AliasesAsync()
    {
        var found = new List<Alias>();
        foreach (var (_, box) in Boxes)
        {
            switch (box)
            {
                case Google g:
                    List<Alias> theirs = [];
                    try { theirs = await g.Mailbox.AliasesAsync(); } catch { }
                    if (theirs.Count == 0) found.Add(new Alias(g.Mailbox.Account.Email, g.Mailbox.Account.Name, null, false));
                    else found.AddRange(theirs.Select(a => a with { IsDefault = false }));
                    break;
                case Imap i: found.Add(i.Mailbox.Alias); break;
                default: found.AddRange(await Gmail.AliasesAsync()); break;
            }
        }
        return found;
    }

    public async Task<List<DraftInfo>> DraftsAsync(Dictionary<string, DraftInfo> known)
    {
        var found = new List<DraftInfo>();
        foreach (var (_, box) in Boxes)
        {
            switch (box)
            {
                case Google g: try { found.AddRange(await g.Mailbox.DraftsAsync(known)); } catch { } break;
                case Imap i: try { found.AddRange(await i.Mailbox.DraftsAsync(known)); } catch { } break;
                default: found.AddRange(await Gmail.DraftsAsync(known.Where(k => MailAccount.Key(k.Key).Length == 0).ToDictionary())); break;
            }
        }
        return found.OrderByDescending(d => d.Summary.Date).ToList();
    }

    // One conversation, email or draft

    public Task<MailThread> ThreadAsync(string id, bool full, ISet<string> me) => BoxOf(id) switch
    {
        Google g => g.Mailbox.ThreadAsync(id, full, me),
        Imap i => i.Mailbox.ThreadAsync(id, full, me),
        _ => Gmail.ThreadAsync(id, full, me),
    };

    public Task<byte[]> AttachmentAsync(MailAttachment file)
    {
        if (file.Data != null) return Task.FromResult(file.Data);
        return BoxOf(file.MessageID) switch
        {
            Google g => g.Mailbox.AttachmentAsync(file),
            Imap i => i.Mailbox.AttachmentAsync(file),
            _ => Gmail.AttachmentAsync(file),
        };
    }

    public Task ModifyAsync(string threadID, IEnumerable<string>? add = null, IEnumerable<string>? remove = null) => BoxOf(threadID) switch
    {
        Google g => g.Mailbox.ModifyAsync(threadID, add, remove),
        Imap i => i.Mailbox.ModifyAsync(threadID, add?.ToList() ?? [], remove?.ToList() ?? []),
        _ => Gmail.ModifyAsync(threadID, (add ?? []).Where(l => !l.StartsWith('~')).ToList(), (remove ?? []).Where(l => !l.StartsWith('~')).ToList()),
    };

    public Task TrashAsync(string threadID) => BoxOf(threadID) switch
    {
        Google g => g.Mailbox.TrashAsync(threadID),
        Imap i => i.Mailbox.TrashAsync(threadID),
        _ => Gmail.TrashAsync(threadID),
    };

    public Task UntrashAsync(string threadID) => BoxOf(threadID) switch
    {
        Google g => g.Mailbox.UntrashAsync(threadID),
        Imap i => i.Mailbox.UntrashAsync(threadID),
        _ => Gmail.UntrashAsync(threadID),
    };

    public Task DeleteForeverAsync(string threadID) => BoxOf(threadID) switch
    {
        Google g => g.Mailbox.DeleteForeverAsync(threadID),
        Imap i => i.Mailbox.DeleteForeverAsync(threadID),
        _ => Gmail.DeleteForeverAsync(threadID),
    };

    /// Emails by search, in the account that sent from `from` (for finding a just-sent email).
    public Task<List<(string Id, string Thread)>> MessagesAsync(string query, string? from = null) => Sender(from) switch
    {
        Google g => g.Mailbox.MessagesAsync(query),
        Imap i => i.Mailbox.MessagesAsync(query),
        _ => Gmail.MessagesAsync(query),
    };

    /// One email's To header (for older tracking records), in the main account or another Google one.
    public Task<string?> ToHeaderAsync(string id) => BoxOf(id) switch
    {
        Google g => g.Mailbox.ToHeaderAsync(id),
        Imap => Task.FromResult<string?>(null),
        _ => Gmail.ToHeaderAsync(id),
    };

    // Sending and drafts

    /// Sends from the account that has the From address (else the account the conversation is in).
    public async Task<(string Message, string Thread)> SendRawAsync(byte[] raw, string? threadID, string? from = null)
    {
        var target = Sender(from) ?? (threadID != null ? BoxOf(threadID) : Main);
        // A conversation in another account can't be continued from this one: it starts a new one.
        var thread = threadID != null && SameAccount(threadID, target) ? threadID : null;
        return target switch
        {
            Google g => await g.Mailbox.SendRawAsync(raw, thread),
            Imap i => await i.Mailbox.SendRawAsync(raw),
            _ => await Gmail.SendRawAsync(raw, thread),
        };
    }

    /// Small emails (answers to invitations, unsubscribe emails) from the account a conversation is in.
    public Task<(string Message, string Thread)> SendRawAsync(string raw, string? threadID = null, string? from = null) =>
        SendRawAsync(System.Text.Encoding.UTF8.GetBytes(raw), threadID, from);

    /// Whether this address sends through another account (which sends each person their own copy itself).
    public bool SendsFromOtherAccount(string? from) => Sender(from) != null;

    /// One copy per person (each tracked), from another account's sending server.
    public Task SendCopiesAsync(List<(byte[] Raw, List<string> Recipients)> copies, string from) => Sender(from) switch
    {
        Google g => g.Mailbox.SendCopiesAsync(copies, from),
        Imap i => i.Mailbox.SendCopiesAsync(copies),
        _ => Task.CompletedTask,
    };

    public async Task<string> CreateDraftAsync(byte[] raw, string? threadID, string? from = null)
    {
        var target = Sender(from) ?? Main;
        var thread = threadID != null && SameAccount(threadID, target) ? threadID : null;
        return target switch
        {
            Google g => await g.Mailbox.CreateDraftAsync(raw, thread),
            Imap i => await i.Mailbox.CreateDraftAsync(raw),
            _ => await Gmail.CreateDraftAsync(raw, thread),
        };
    }

    /// Saves over a draft. A draft moved to another account (its From changed) is made again there; returns its ID.
    public async Task<string> UpdateDraftAsync(string id, byte[] raw, string? threadID, string? from = null)
    {
        var target = Sender(from) ?? Main;
        if (!SameAccount(id, target))
        {
            var created = await CreateDraftAsync(raw, threadID, from);
            try { await DeleteDraftAsync(id); } catch { }
            return created;
        }
        var thread = threadID != null && SameAccount(threadID, target) ? threadID : null;
        switch (target)
        {
            case Google g: await g.Mailbox.UpdateDraftAsync(id, raw, thread); break;
            case Imap i: await i.Mailbox.UpdateDraftAsync(id, raw); break;
            default: await Gmail.UpdateDraftAsync(id, raw, thread); break;
        }
        return id;
    }

    public Task<FetchedDraft> DraftAsync(string id) => BoxOf(id) switch
    {
        Google g => g.Mailbox.DraftAsync(id),
        Imap i => i.Mailbox.DraftAsync(id),
        _ => Gmail.DraftAsync(id),
    };

    public Task<(string Message, string Thread)> SendDraftAsync(string id) => BoxOf(id) switch
    {
        Google g => g.Mailbox.SendDraftAsync(id),
        Imap i => i.Mailbox.SendDraftAsync(id),
        _ => Gmail.SendDraftAsync(id),
    };

    public Task DeleteDraftAsync(string id) => BoxOf(id) switch
    {
        Google g => g.Mailbox.DeleteDraftAsync(id),
        Imap i => i.Mailbox.DeleteDraftAsync(id),
        _ => Gmail.DeleteDraftAsync(id),
    };

    // Markers

    static string Encode(Dictionary<string, string> marks) => JsonSerializer.Serialize(marks);

    static Dictionary<string, string> Decode(string text)
    {
        if (!text.StartsWith('{')) return new() { [""] = text };
        try { return JsonSerializer.Deserialize<Dictionary<string, string>>(text) ?? []; }
        catch { return []; }
    }
}
