namespace DewMail.Model;

/// Another Google account (a personal Gmail), signed in with Google and read through the Gmail API, like the main
/// account. Its IDs carry the account ("~<account>~<Gmail's ID>") so they never mix with the main account's; this
/// adds the mark on the way out and takes it off on the way to Gmail. Gmail's own labels (INBOX, UNREAD, STARRED…)
/// stay as they are; your labels ("Label_12") are marked like IDs. As the Mac's GoogleMailbox.swift.
public sealed class GoogleMailbox
{
    public MailAccount Account { get; }
    public GoogleAuth Auth { get; }
    readonly string prefix;
    GmailApi Gmail => new(Auth);

    public GoogleMailbox(MailAccount account)
    {
        Account = account;
        Auth = new GoogleAuth(account.Id, account.Email);
        prefix = $"~{account.Id}~";
    }

    // Marking IDs

    string Mark(string id) => prefix + id;
    string Unmark(string id) => id.StartsWith(prefix, StringComparison.Ordinal) ? id[prefix.Length..] : id;
    string MarkLabel(string label) => label.StartsWith("Label_", StringComparison.Ordinal) ? Mark(label) : label;

    IEnumerable<string> UnmarkLabels(IEnumerable<string>? labels) =>
        (labels ?? []).Select(label => label.StartsWith(prefix, StringComparison.Ordinal) ? Unmark(label)
            : label.StartsWith('~') ? null : label).OfType<string>();   // another account's label means nothing here

    MailThread Mark(MailThread thread)
    {
        thread.Id = Mark(thread.Id);
        foreach (var message in thread.Messages) Mark(message);
        thread.Labels = thread.Labels.Select(MarkLabel).ToHashSet();
        return thread;
    }

    void Mark(Message message)
    {
        message.Id = Mark(message.Id);
        foreach (var file in message.Attachments) file.MessageID = Mark(file.MessageID);
    }

    MailAttachment Mark(MailAttachment file) { file.MessageID = Mark(file.MessageID); return file; }

    DraftInfo Mark(DraftInfo info) => info with
    {
        Summary = info.Summary with { Id = Mark(info.Summary.Id), ThreadID = info.Summary.ThreadID is { } t ? Mark(t) : null },
        MessageID = Mark(info.MessageID),
    };

    DraftInfo Unmark(DraftInfo info) => info with
    {
        Summary = info.Summary with { Id = Unmark(info.Summary.Id), ThreadID = info.Summary.ThreadID is { } t ? Unmark(t) : null },
        MessageID = Unmark(info.MessageID),
    };

    // Gmail, marked

    public async Task<(List<string> Ids, string? Next)> ThreadPageAsync(string query, int max, bool binAndSpam, string? page)
    {
        var (ids, next) = await Gmail.ThreadPageAsync(query, max, binAndSpam, page);
        return (ids.Select(Mark).ToList(), next);
    }

    public async Task<MailThread> ThreadAsync(string id, bool full, ISet<string> me) => Mark(await Gmail.ThreadAsync(Unmark(id), full, me));

    public Task<byte[]> AttachmentAsync(MailAttachment file)
    {
        if (file.Data != null) return Task.FromResult(file.Data);
        return Gmail.AttachmentAsync(new MailAttachment
        {
            Id = file.Id, MessageID = Unmark(file.MessageID), Name = file.Name, Type = file.Type, Size = file.Size, ContentID = file.ContentID,
        });
    }

    public Task ModifyAsync(string threadID, IEnumerable<string>? add, IEnumerable<string>? remove) =>
        Gmail.ModifyAsync(Unmark(threadID), UnmarkLabels(add).ToList(), UnmarkLabels(remove).ToList());

    public Task TrashAsync(string threadID) => Gmail.TrashAsync(Unmark(threadID));
    public Task UntrashAsync(string threadID) => Gmail.UntrashAsync(Unmark(threadID));
    public Task DeleteForeverAsync(string threadID) => Gmail.DeleteForeverAsync(Unmark(threadID));

    public async Task<List<(string Id, string Thread)>> MessagesAsync(string query) =>
        (await Gmail.MessagesAsync(query)).Select(m => (Mark(m.Id), Mark(m.Thread))).ToList();

    public async Task<string?> ToHeaderAsync(string id) => await Gmail.ToHeaderAsync(Unmark(id));

    public async Task<(string Message, string Thread)> SendRawAsync(byte[] raw, string? threadID)
    {
        var sent = await Gmail.SendRawAsync(raw, threadID is { } t ? Unmark(t) : null);
        return (Mark(sent.Message), Mark(sent.Thread));
    }

    /// One copy per person (tracking each), through Gmail's sending server.
    public async Task SendCopiesAsync(List<(byte[] Raw, List<string> Recipients)> copies, string from) =>
        await GmailSmtp.SendAsync(copies, from, Account.Email, await Auth.TokenAsync());

    public async Task<string> CreateDraftAsync(byte[] raw, string? threadID) =>
        Mark(await Gmail.CreateDraftAsync(raw, threadID is { } t ? Unmark(t) : null));

    public Task UpdateDraftAsync(string id, byte[] raw, string? threadID) =>
        Gmail.UpdateDraftAsync(Unmark(id), raw, threadID is { } t ? Unmark(t) : null);

    public async Task<FetchedDraft> DraftAsync(string id)
    {
        var draft = await Gmail.DraftAsync(Unmark(id));
        return draft with
        {
            Id = Mark(draft.Id), ThreadID = draft.ThreadID is { } t ? Mark(t) : null,
            Attachments = draft.Attachments.Select(Mark).ToList(), Pictures = draft.Pictures.Select(Mark).ToList(),
        };
    }

    public async Task<(string Message, string Thread)> SendDraftAsync(string id)
    {
        var sent = await Gmail.SendDraftAsync(Unmark(id));
        return (Mark(sent.Message), Mark(sent.Thread));
    }

    public Task DeleteDraftAsync(string id) => Gmail.DeleteDraftAsync(Unmark(id));

    public async Task<List<DraftInfo>> DraftsAsync(Dictionary<string, DraftInfo> known)
    {
        // Only this account's drafts, as Gmail knows them (so unchanged ones aren't fetched again).
        var mine = new Dictionary<string, DraftInfo>();
        foreach (var (key, value) in known)
            if (key.StartsWith(prefix, StringComparison.Ordinal)) mine.TryAdd(Unmark(key), Unmark(value));
        return (await Gmail.DraftsAsync(mine)).Select(Mark).ToList();
    }

    public async Task<List<GmailLabel>> LabelsAsync() => (await Gmail.LabelsAsync()).Select(l => new GmailLabel(Mark(l.Id), l.Name)).ToList();

    public Task<List<Alias>> AliasesAsync() => Gmail.AliasesAsync();

    public Task<string> HistoryIDAsync() => Gmail.HistoryIDAsync();

    public async Task<(HashSet<string> Threads, string HistoryID)> ChangesAsync(string historyID)
    {
        var (threads, latest) = await Gmail.ChangesAsync(historyID);
        return (threads.Select(Mark).ToHashSet(), latest);
    }
}
