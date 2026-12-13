namespace DewMail.Model;

/// Writing: new emails, replies and forwards; drafts saved to Gmail as you type (so they're on every device); Send with
/// undo; per-person tracking; and Send Later. A port of the Mac's MailStore (its compose, drafts, send and scheduled
/// parts).
public sealed partial class MailStore
{
    /// The email being written (kept here, so a reply can pop out of the conversation pane without losing a word).
    public Draft? Draft { get; private set; }
    /// In its own window; otherwise (replies) at the bottom of the conversation pane.
    public bool IsComposing { get; private set; }
    /// The window should bring the compose window forward (it was asked for again).
    public event Action? ComposeRequested;

    public readonly SignatureBook Signatures = new();
    People? people;
    People PeopleBook => people ??= new People(keeps: !SampleOnly);

    public List<DraftSummary> DraftList { get; private set; } = [];
    public List<ScheduledEmail> Scheduled { get; private set; } = [];
    Dictionary<string, DraftInfo> draftCache = [];

    /// Settings: Track starts on for new emails.
    public bool TrackByDefault { get => Settings.Get("trackByDefault", false); set => Settings.Set("trackByDefault", value); }
    /// Settings: a "Draft" marker on inbox emails that have a draft reply waiting.
    public bool ShowDraftsInList { get => Settings.Get("showDraftsInList", true); set { Settings.Set("showDraftsInList", value); Notify(); } }

    void SampleDrafts()
    {
        DraftList = [new DraftSummary("d1", "t3", "tom@hughes-electrical.example", "Re: Cable for Thursday",
            "Yes please, grab the RCBOs too. I'll settle up with you on", DateTimeOffset.Now.AddMinutes(-10))];
        Scheduled = [new ScheduledEmail("s0", NextMorning(), "Sarah Mitchell <sarah@northfield-build.example>",
            "Re: Signed quote: Grafton Underwood rewire", "t1", null, true)];
    }

    static DateTimeOffset NextMorning() => new(DateTime.Today.AddDays(1).AddHours(8));

    public List<Person> SuggestPeople(string typed, ISet<string> excluding)
    {
        PeopleBook.Learn(Threads, MyAddresses);
        return PeopleBook.Suggestions(typed, excluding);
    }

    // Starting

    /// Starts an email. A reply goes to whoever you're talking to, from the address they wrote to, with that address's
    /// signature; it opens at the bottom of the conversation, and new emails in their own window. `all`: Reply All.
    public void Compose(MailThread? replyTo = null, bool all = false, Message? message = null)
    {
        // A reply already started in this conversation: carry on with it rather than starting a second.
        if (replyTo != null && !all && message == null && DraftsIn(replyTo.Id).FirstOrDefault() is { } existing)
        {
            if (Draft?.ReplyTo?.Id == replyTo.Id) return;   // it's already open
            _ = OpenDraftAsync(existing);
            return;
        }
        if (Draft is { IsEmpty: false } && Draft.ReplyTo?.Id != replyTo?.Id) CloseDraft();   // the one open is kept in Drafts
        Draft = NewDraft(replyTo, all, message);
        IsComposing = replyTo == null;
        if (replyTo != null && SelectedID != replyTo.Id) Open(replyTo);
        Notify();
        if (IsComposing) ComposeRequested?.Invoke();
    }

    Draft NewDraft(MailThread? thread, bool all, Message? message)
    {
        // A new email starts from the account you're looking at; a reply goes from its conversation's account.
        var draft = new Draft { Track = TrackByDefault, From = NewEmailAlias?.Id };
        if (thread != null)
        {
            draft.ReplyTo = thread;
            if (message != null && message.Id != thread.Latest.Id)
            {
                // An email further up: back to whoever sent it (or, one of yours, to whoever it went to).
                draft.ReplyMessageID = message.Id;
                draft.To = string.Join(", ", (message.IsFromMe ? message.To : [message.From]).Select(GmailApi.AddressText));
            }
            else
            {
                var other = thread.Messages.LastOrDefault(m => !m.IsFromMe);
                draft.To = string.Join(", ", (other != null ? [other.From] : thread.Latest.To).Select(GmailApi.AddressText));
            }
            if (all)
            {
                var (to, cc) = ReplyAllPeople(thread, message);
                draft.To = string.Join(", ", to.Select(GmailApi.AddressText));
                draft.Cc = string.Join(", ", cc.Select(GmailApi.AddressText));
            }
            draft.Subject = thread.Subject.StartsWith("re:", StringComparison.OrdinalIgnoreCase) ? thread.Subject : "Re: " + thread.Subject;
            draft.From = ReplyAlias(thread, message)?.Id ?? draft.From;
        }
        // The address's account's default signature (an alias's own imported one from that alias).
        draft.SignatureID = DefaultSignature(draft.From);
        return draft;
    }

    /// Everyone on the email you're answering, less you: its sender and To in To, its Cc in Cc (each person once).
    public (List<Person> To, List<Person> Cc) ReplyAllPeople(MailThread thread, Message? message = null)
    {
        var me = MyAddresses.Union(thread.Messages.Where(m => m.IsFromMe).Select(m => m.From.Email.ToLowerInvariant())).ToHashSet();
        if (!IsSignedIn) me.Add(SampleMail.Me.Email);
        var seen = new HashSet<string>();
        List<Person> Keep(IEnumerable<Person> people) =>
            people.Where(p => p.Email.Length > 0 && !me.Contains(p.Email.ToLowerInvariant()) && seen.Add(p.Email.ToLowerInvariant())).ToList();
        var answering = message ?? thread.Messages.LastOrDefault(m => !m.IsFromMe) ?? thread.Latest;
        var to = Keep((answering.IsFromMe ? [] : new List<Person> { answering.From }).Concat(answering.To));
        return (to, Keep(answering.Cc ?? []));
    }

    /// Whether Reply All would reach more than one person.
    public bool CanReplyAll(MailThread thread, Message? message = null)
    {
        var (to, cc) = ReplyAllPeople(thread, message);
        return to.Count + cc.Count > 1;
    }

    /// Forwards a conversation's newest email: its full text (fetched if needed) and its attachments come along.
    public async Task ForwardAsync(MailThread thread)
    {
        if (!thread.IsLoaded) await LoadAsync(thread.Id);
        var current = Find(thread.Id) ?? thread;
        if (Draft is { IsEmpty: false }) CloseDraft();
        var draft = new Draft { Track = TrackByDefault, ForwardOf = current, From = ReplyAlias(current, null)?.Id ?? NewEmailAlias?.Id };
        draft.SignatureID = DefaultSignature(draft.From);
        draft.Subject = current.Subject.StartsWith("fwd:", StringComparison.OrdinalIgnoreCase) ? current.Subject : "Fwd: " + current.Subject;
        foreach (var file in current.Latest.Attachments.Where(a => a.ContentID == null))
        {
            var data = file.Data;
            if (data == null && IsSignedIn) try { data = await Gmail.AttachmentAsync(file); } catch { }
            if (data != null) draft.Attachments.Add(new OutgoingFile { Name = file.Name, Type = file.Type, Data = data });
        }
        Draft = draft;
        IsComposing = true;   // its own window: there's a recipient to choose
        Notify();
        ComposeRequested?.Invoke();
    }

    /// Moves the reply out of the conversation into its own window.
    public void PopOutDraft()
    {
        IsComposing = true;
        Notify();
        ComposeRequested?.Invoke();
    }

    /// Closes the draft and, once the undo time is up, deletes it from Gmail. Undo brings it back.
    public void DiscardDraft()
    {
        if (Draft is not { } discarded) { FinishCompose(); return; }
        saving?.Cancel();
        FinishCompose();
        Queue("Draft discarded", async () =>
        {
            if (saveTask != null) await saveTask;   // a save already under way finishes first, so it can be deleted too
            if ((discarded.GmailDraftID ?? lastSavedDraftID) is not { } id || !IsSignedIn) return;
            lastSavedDraftID = null;
            try { await Gmail.DeleteDraftAsync(id); } catch { }
            DraftList.RemoveAll(d => d.Id == id);
        }, () => Restore(discarded));
        Notify();
    }

    /// Closes it but keeps the draft (saved to Gmail's Drafts now).
    public void CloseDraft()
    {
        if (Draft is not { } draft) { FinishCompose(); return; }
        saving?.Cancel();
        FinishCompose();
        if (draft.IsEmpty || !IsSignedIn) return;
        _ = Keep();

        async Task Keep()
        {
            await SaveDraftNowAsync(draft);
            await LoadDraftsAsync();   // shows up in Drafts and its conversation
        }
    }

    void FinishCompose()
    {
        IsComposing = false;
        Draft = null;
        Notify();
    }

    /// Puts a draft back where you were writing it (a reply at the bottom of its conversation).
    void Restore(Draft draft)
    {
        Draft = draft;
        if (draft.ReplyTo != null && Find(draft.ReplyTo.Id) is { } thread)
        {
            Open(thread);
            IsComposing = false;
        }
        else
        {
            IsComposing = true;
            ComposeRequested?.Invoke();
        }
        Notify();
    }

    // Drafts (Gmail's, so they sync everywhere)

    CancellationTokenSource? saving;
    Task? saveTask;
    /// The draft most recently saved for the open window (in case its window closed before the ID came back).
    string? lastSavedDraftID;

    /// What you wrote changed: saved to Gmail a couple of seconds after you stop typing.
    public void DraftEdited()
    {
        if (!IsSignedIn || Draft is not { IsEmpty: false } draft) return;
        saving?.Cancel();
        var cancel = saving = new CancellationTokenSource();
        var previous = saveTask;
        saveTask = Later();

        async Task Later()
        {
            try { await Task.Delay(2500, cancel.Token); } catch (TaskCanceledException) { return; }
            // One save at a time: a save still waiting on Gmail finishes first, so this one updates the draft it made.
            if (previous != null) await previous;
            if (cancel.IsCancellationRequested || Draft != draft) return;
            await SaveDraftNowAsync(draft);
        }
    }

    /// Writes a draft to Gmail (creating it the first time). The email is complete (signature, quote, attachments) so it
    /// looks right in Gmail too; a header keeps Dew Mail's settings for it.
    async Task<string?> SaveDraftNowAsync(Draft draft)
    {
        try
        {
            var (raw, _) = await PrepareAsync(draft, forDraft: true);
            if ((draft.GmailDraftID ?? lastSavedDraftID) is { } id)
            {
                // A draft whose From moved to another account is made again there (a new ID).
                var saved = await Gmail.UpdateDraftAsync(id, raw, draft.ReplyTo?.Id, draft.From);
                if (saved != id)
                {
                    DraftList.RemoveAll(d => d.Id == id);
                    if (lastSavedDraftID == id) lastSavedDraftID = saved;
                    draft.GmailDraftID = saved;
                }
                return saved;
            }
            var created = await Gmail.CreateDraftAsync(raw, draft.ReplyTo?.Id, draft.From);
            lastSavedDraftID = created;
            draft.GmailDraftID = created;
            return created;
        }
        catch (Exception error)
        {
            Status = $"Couldn't save the draft to {AccountTitle(AccountKeyOfAlias(draft.From))}: " + error.Message;
            Notify();
            return null;
        }
    }

    /// Reads Gmail's drafts: the scheduled ones (their header says when) and the rest.
    public async Task LoadDraftsAsync()
    {
        if (!IsSignedIn) return;
        try
        {
            var infos = await Gmail.DraftsAsync(draftCache);
            draftCache = infos.GroupBy(i => i.MessageID).ToDictionary(g => g.Key, g => g.First());
            Scheduled = infos.Where(i => i.Settings.ContainsKey("sendAt") && double.TryParse(i.Settings["sendAt"], out _))
                .Select(i => new ScheduledEmail(i.Summary.Id, DateTimeOffset.FromUnixTimeSeconds((long)double.Parse(i.Settings["sendAt"])).ToLocalTime(),
                    i.Summary.To, i.Summary.Subject, i.Summary.ThreadID, i.Settings.GetValueOrDefault("trackID"), i.Settings.GetValueOrDefault("notify") != "0"))
                .OrderBy(s => s.SendAt).ToList();
            DraftList = infos.Where(i => !i.Settings.ContainsKey("sendAt")).Select(i => i.Summary).ToList();
            Notify();
        }
        catch (Exception error) when (IsConnectionProblem(error)) { }
        catch (Exception error) { Status = "Couldn't load drafts: " + error.Message; Notify(); }
    }

    /// Opens a draft to carry on writing: what you wrote with its formatting, attachments and settings.
    public async Task OpenDraftAsync(DraftSummary summary)
    {
        if (!IsSignedIn)
        {
            // Sample mode: the made-up reply.
            if (Find(summary.ThreadID ?? "") is { } sampleThread)
            {
                Draft = new Draft { ReplyTo = sampleThread, To = summary.To, Subject = summary.Subject, BodyHtml = $"<div>{Composer.Escape(summary.Snippet)}</div>",
                    Text = summary.Snippet, From = DefaultAlias?.Id, GmailDraftID = summary.Id };
                Restore(Draft);
            }
            return;
        }
        try
        {
            var fetched = await Gmail.DraftAsync(summary.Id);
            var settings = fetched.Settings;
            var draft = new Draft
            {
                GmailDraftID = fetched.Id, To = fetched.To, Cc = fetched.Cc, Bcc = fetched.Bcc, Subject = fetched.Subject,
                BodyHtml = fetched.BodyHtml ?? string.Join("", fetched.Text.Replace("\r\n", "\n").Split('\n')
                    .Select(l => l.Length == 0 ? "<div><br></div>" : $"<div>{Composer.Escape(l)}</div>")),
                Text = fetched.Text,
                Track = settings.GetValueOrDefault("track") == "1",
                Notify = settings.GetValueOrDefault("notify") != "0",
                SignatureID = Guid.TryParse(settings.GetValueOrDefault("signature"), out var signature) ? signature : null,
            };
            var fromEmail = (settings.GetValueOrDefault("from") ?? GmailApi.Person(fetched.From).Email).ToLowerInvariant();
            var key = MailAccount.Key(fetched.Id);
            draft.From = Aliases.FirstOrDefault(a => a.Id == fromEmail)?.Id
                         ?? Aliases.FirstOrDefault(a => AccountKeyOfAlias(a.Id) == key && key.Length > 0)?.Id ?? DefaultAlias?.Id;
            // A reply (Dew Mail says so, or it's a draft in a conversation that has emails of its own).
            if (fetched.ThreadID is { } threadID)
            {
                if (Find(threadID) == null) try { await FetchAsync([threadID]); } catch { }
                if (Find(threadID) is { } thread && (settings.GetValueOrDefault("reply") == threadID
                    || thread.Messages.Any(m => !m.IsFromMe || m.Date < summary.Date.AddSeconds(-1))))
                    draft.ReplyTo = thread;
            }
            foreach (var file in fetched.Attachments)
            {
                try { draft.Attachments.Add(new OutgoingFile { Name = file.Name, Type = file.Type, Data = await Gmail.AttachmentAsync(file) }); }
                catch { }
            }
            // Pictures in what you wrote, back where they were (the body refers to each by its Content-ID).
            foreach (var file in fetched.Pictures)
            {
                try
                {
                    var data = file.Data ?? await Gmail.AttachmentAsync(file);
                    if (await InlinePicture.ReopenedAsync(data, file.Type, file.ContentID!) is { } picture) draft.Pictures[picture.Id] = picture;
                }
                catch { }
            }
            Restore(draft);
        }
        catch (Exception error)
        {
            Error = "Couldn't open the draft: " + error.Message;
            Notify();
        }
    }

    /// Drafts waiting in a conversation (shown at its top, with a pencil to carry on writing).
    public List<DraftSummary> DraftsIn(string threadID) => DraftList.Where(d => d.ThreadID == threadID).ToList();

    /// Replies scheduled in a conversation (shown at its top, in blue, with when they go).
    public List<ScheduledEmail> ScheduledIn(string threadID) => Scheduled.Where(s => s.ThreadID == threadID).ToList();

    public void DeleteGmailDraft(string id)
    {
        DraftList.RemoveAll(d => d.Id == id);
        Remote(new Change("deleteDraft", id));
        Notify();
    }

    /// After sending or scheduling: the draft's work is done (scheduling reuses it).
    async Task FinishedWithDraftAsync(Draft draft, string? keep = null)
    {
        if (saveTask != null) await saveTask;
        var id = draft.GmailDraftID ?? lastSavedDraftID;
        lastSavedDraftID = null;
        // Left-over copies of this reply in the conversation go too (it's been sent or scheduled).
        var others = draft.ReplyTo != null ? DraftsIn(draft.ReplyTo.Id).Select(d => d.Id) : [];
        foreach (var old in others.Append(id).OfType<string>().Distinct().Where(o => o != keep))
        {
            try { await Gmail.DeleteDraftAsync(old); } catch { }
            DraftList.RemoveAll(d => d.Id == old);
        }
    }

    // Sending

    /// Sends the draft. With undo on, it closes and "Sending… Undo" shows for a few seconds before Gmail is told; Undo
    /// brings the draft back. Returns an error to show, or null.
    public async Task<string?> SendAsync(Draft draft)
    {
        PeopleBook.WroteTo(PeopleIn(draft.To).Concat(PeopleIn(draft.Cc)).Concat(PeopleIn(draft.Bcc)), MyAddresses);
        if (!IsSignedIn)
        {
            // Debug: DEWMAIL_DUMP=<file> writes the email that would have gone (checking what Windows sends).
            if (Environment.GetEnvironmentVariable("DEWMAIL_DUMP") is { Length: > 0 } dump)
                await File.WriteAllBytesAsync(dump, (await PrepareAsync(draft)).Raw);
            // Sample mode: just add it.
            var message = new Message
            {
                Id = Guid.NewGuid().ToString(), From = SampleMail.Me, To = PeopleIn(draft.To), Date = DateTimeOffset.Now, Body = draft.Text,
                IsFromMe = true, Tracking = draft.Track ? new Tracking { Notify = draft.Notify } : null,
            };
            if (draft.ReplyTo != null && Find(draft.ReplyTo.Id) is { } thread) thread.Messages.Add(message);
            else Threads.Add(new MailThread { Id = Guid.NewGuid().ToString(), Subject = draft.Subject.Length == 0 ? "(No subject)" : draft.Subject, Messages = [message] });
            FinishCompose();
            return null;
        }
        if (draft.Track && !Tracker.IsSetUp) return "Add the tracking key (Settings → Read tracking) to track emails.";
        saving?.Cancel();   // it's going now; no more saving
        draft.GmailDraftID ??= lastSavedDraftID;
        if (UndoSeconds <= 0)
        {
            var problem = await DeliverAsync(draft);
            if (problem == null) FinishCompose();
            return problem;
        }
        FinishCompose();
        Queue("Sending", async () =>
        {
            if (await DeliverAsync(draft) is not { } problem) return;
            Restore(draft);   // nothing's lost: the draft comes back with the reason
            Error = problem;
            Notify();
        }, () => Restore(draft));
        Notify();
        return null;
    }

    /// Addresses typed in a To, Cc or Bcc field.
    public static List<Person> PeopleIn(string text) => GmailApi.People(text).Where(p => p.Email.Length > 0).ToList();

    /// "Sarah Mitchell, Tom" from "Sarah Mitchell <sarah@…>, tom@…".
    /// The To recipients as people read them (the same rule as the Mac and iPhone, for the tracking server's "to" and
    /// its alerts): each in order, its name if it has one (quotes taken off, encoded names decoded), else its address;
    /// entries with no address are left out. "" when there's nobody.
    public static string Names(string to) =>
        string.Join(", ", GmailApi.People(to).Where(p => p.Email.Contains('@')).Select(p => p.Name.Length > 0 ? p.Name : p.Email));

    Person FromPerson(Draft draft) =>
        Aliases.FirstOrDefault(a => a.Id == draft.From) is { } alias ? new Person(alias.Name, alias.Email) : new Person("", Auth.Email ?? "");

    /// Builds the email (tracking registered, signature, quote, attachments) ready for Gmail.
    async Task<(byte[] Raw, string? TrackID)> PrepareAsync(Draft draft, bool forDraft = false, DateTimeOffset? sendAt = null,
        string? fixedTrackID = null, string? messageID = null, bool includeBcc = true)
    {
        var trackID = fixedTrackID;   // per-person copies come with theirs already registered
        if (draft.Track && !forDraft && trackID == null)   // drafts get their tracking when they're sent
        {
            if (!Tracker.IsSetUp) throw new InvalidOperationException("Add the tracking key (Settings → Read tracking) to track emails.");
            trackID = GoogleAuth.RandomString(16);
            await Tracker.RegisterAsync(trackID, draft.Links, draft.Notify ? Tracker.AlertText(draft.Subject, Names(draft.To)) : null);
        }
        Composer.Quote? quote = null;
        if (draft.Answering is { } answered) quote = new Composer.Quote(answered.Date, answered.From, answered.Html, answered.Body);
        else if (draft.ForwardOf is { } forwarded)
            quote = new Composer.Quote(forwarded.Latest.Date, forwarded.Latest.From, forwarded.Latest.Html, forwarded.Latest.Body, true,
                forwarded.Subject, [.. forwarded.Latest.To, .. forwarded.Latest.Cc ?? []]);
        var raw = Composer.Compose(FromPerson(draft), PeopleIn(draft.To), PeopleIn(draft.Cc), includeBcc ? PeopleIn(draft.Bcc) : [],
            draft.Subject, draft.BodyHtml, draft.Text, Signatures.Find(draft.SignatureID)?.Html, quote, draft.Answering?.MessageID, trackID,
            draft.Links, Tracker.Host, draft.Attachments,
            forDraft || sendAt != null ? [DraftSettingsHeader(draft, sendAt, trackID)] : null, messageID, draft.Pictures.Values);
        if (raw.Length > 34_000_000) throw new InvalidOperationException("Attachments are too big for Gmail (25 MB in all). Try fewer, or share a link instead.");
        return (raw, trackID);
    }

    /// Dew Mail's settings for a draft, kept with it in Gmail (so any device reopens it the same way). The same header
    /// as the Mac's, so drafts move freely between them.
    static string DraftSettingsHeader(Draft draft, DateTimeOffset? sendAt, string? trackID)
    {
        var parts = new List<string> { $"track={(draft.Track ? 1 : 0)}", $"notify={(draft.Notify ? 1 : 0)}" };
        if (sendAt is { } at) parts.Add($"sendAt={at.ToUnixTimeSeconds()}");
        if (trackID != null) parts.Add($"trackID={trackID}");
        if (draft.SignatureID is { } signature) parts.Add($"signature={signature.ToString().ToUpperInvariant()}");
        if (draft.From != null) parts.Add($"from={draft.From}");
        if (draft.ReplyTo?.Id is { } reply) parts.Add($"reply={reply}");
        return "X-DewMail-Draft: " + string.Join("; ", parts);
    }

    /// Sends it to Gmail now. Returns an error, or null when it went.
    async Task<string?> DeliverAsync(Draft draft)
    {
        try
        {
            if (TracksEachPerson(draft)) return await DeliverPerPersonAsync(draft);
            var (raw, trackID) = await PrepareAsync(draft);
            var sent = await Gmail.SendRawAsync(raw, draft.ReplyTo?.Id, draft.From);
            if (trackID != null) Tracker.Remember(sent.Message, sent.Thread, trackID, draft.Notify, draft.Subject, Names(draft.To));
            await FinishedWithDraftAsync(draft);
            await ArrivedAsync(sent.Thread);
            return null;
        }
        catch (Exception error) { return HasSeveralAccounts ? $"Couldn't send from {AccountTitle(AccountKeyOfAlias(draft.From))}: {error.Message}" : error.Message; }
    }

    // Tracking each person

    /// Whether this sign-in includes Gmail's full access (needed for SMTP). Older sign-ins don't, until you sign in again.
    public bool HasFullMailAccess => Settings.Get<string?>("grantedScope", null)?.Contains("https://mail.google.com/") == true;

    /// A tracked email to more than one person goes as one copy each (same To, Cc and Message-ID; each with its own
    /// tracking image) so each person's opens show separately.
    public bool TracksEachPerson(Draft draft) =>
        draft.Track && IsSignedIn && (HasFullMailAccess || Gmail.SendsFromOtherAccount(draft.From)) && PeopleIn(draft.To).Count + PeopleIn(draft.Cc).Count > 1;

    /// Whether a tracked group email could be tracked per person if you signed in again (for a hint in compose).
    public bool CouldTrackEachPerson(Draft draft) =>
        draft.Track && IsSignedIn && !HasFullMailAccess && !Gmail.SendsFromOtherAccount(draft.From) && PeopleIn(draft.To).Count + PeopleIn(draft.Cc).Count > 1;

    async Task<string?> DeliverPerPersonAsync(Draft draft)
    {
        var from = FromPerson(draft);
        var domain = from.Email.Split('@').LastOrDefault() ?? "dewmail";
        var messageID = $"<dew.{GoogleAuth.RandomString(24)}@{domain}>";
        var copies = new List<(byte[] Raw, List<string> Recipients)>();
        var people = new List<Tracker.Copy>();
        // Everyone in To and Cc gets their own copy; Bcc'd people share one (they can't be told apart anyway).
        var groups = PeopleIn(draft.To).Concat(PeopleIn(draft.Cc)).Select(p => (Name: p.Name, Emails: new List<string> { p.Email })).ToList();
        var bcc = PeopleIn(draft.Bcc);
        // A person's name (or "", never their address, which goes in "email"); several Bcc'd people share one copy.
        if (bcc.Count > 0) groups.Add((bcc.Count == 1 ? bcc[0].Name : $"Bcc ({bcc.Count})", bcc.Select(p => p.Email).ToList()));
        foreach (var group in groups)
        {
            var trackID = GoogleAuth.RandomString(16);
            var person = group.Name.Length == 0 ? string.Join(", ", group.Emails) : group.Name;
            await Tracker.RegisterAsync(trackID, draft.Links, draft.Notify ? Tracker.AlertText(draft.Subject, "", person) : null);
            var (raw, _) = await PrepareAsync(draft, fixedTrackID: trackID, messageID: messageID, includeBcc: false);
            copies.Add((raw, group.Emails));
            people.Add(new Tracker.Copy(trackID, group.Name, string.Join(", ", group.Emails)));
        }
        if (Gmail.SendsFromOtherAccount(from.Email)) await Gmail.SendCopiesAsync(copies, from.Email);
        else await GmailSmtp.SendAsync(copies, from.Email, Auth.Email ?? from.Email, await Auth.TokenAsync());
        // One copy is filed in Sent (they share a Message-ID): find it to show the tracking on.
        (string Id, string Thread)? sent = null;
        for (var attempt = 0; attempt < 8 && sent == null; attempt++)
        {
            if (attempt > 0) await Task.Delay(1000);
            try { sent = (await Gmail.MessagesAsync("rfc822msgid:" + messageID.Trim('<', '>'), from.Email)).Cast<(string, string)?>().FirstOrDefault(); } catch { }
        }
        await FinishedWithDraftAsync(draft);
        if (sent is { } found)
        {
            Tracker.Remember(found.Id, found.Thread, people[0].TrackID, draft.Notify, draft.Subject, Names(draft.To), people);
            await ArrivedAsync(found.Thread);
        }
        else { Status = "Sent; its tracking will show once Gmail lists it"; Notify(); }
        return null;
    }

    /// A sent email's conversation: fetched on its own (not a whole refresh), with its text if it's on screen.
    async Task ArrivedAsync(string threadID)
    {
        try { await FetchAsync([threadID]); } catch { }
        ApplyTracking();
        if (SelectedID == threadID) await LoadAsync(threadID);
        await LoadDraftsAsync();
        Notify();
    }

    // Scheduled

    /// Saves the draft to Gmail, tracked and marked with when it goes. Returns an error to show, or null.
    public async Task<string?> ScheduleAsync(Draft draft, DateTimeOffset date)
    {
        ScheduledEmail item;
        if (IsSignedIn)
        {
            try
            {
                saving?.Cancel();
                if (saveTask != null) await saveTask;
                var (raw, trackID) = await PrepareAsync(draft, sendAt: date);
                string id;
                if ((draft.GmailDraftID ?? lastSavedDraftID) is { } existing)
                    id = await Gmail.UpdateDraftAsync(existing, raw, draft.ReplyTo?.Id, draft.From);   // the same draft, now scheduled
                else id = await Gmail.CreateDraftAsync(raw, draft.ReplyTo?.Id, draft.From);
                await FinishedWithDraftAsync(draft, keep: id);   // any other copies of this reply go
                DraftList.RemoveAll(d => d.Id == id);
                item = new ScheduledEmail(id, date, draft.To, draft.Subject, draft.ReplyTo?.Id, trackID, draft.Notify);
            }
            catch (Exception error) { return error.Message; }
        }
        else item = new ScheduledEmail(Guid.NewGuid().ToString(), date, draft.To, draft.Subject, draft.ReplyTo?.Id, null, draft.Notify);   // sample mode
        Scheduled.RemoveAll(s => s.Id == item.Id);
        Scheduled.Add(item);
        Scheduled.Sort((a, b) => a.SendAt.CompareTo(b.SendAt));
        FinishCompose();
        return null;
    }

    public void SendScheduledNow(string id)
    {
        if (Scheduled.FirstOrDefault(s => s.Id == id) is { } item) _ = SendScheduledAsync(item);
    }

    public void CancelScheduled(string id)
    {
        Scheduled.RemoveAll(s => s.Id == id);
        Remote(new Change("deleteDraft", id));
        Notify();
    }

    /// Sends whatever's due (the drafts are looked at first, so ones scheduled on another device count too).
    public async Task CheckScheduledAsync()
    {
        foreach (var item in Scheduled.Where(s => s.SendAt <= DateTimeOffset.Now).ToList()) await SendScheduledAsync(item);
    }

    /// Sends a scheduled draft. Gmail only sends a draft once: if another device got there first it's gone, and it's just
    /// dropped here.
    async Task SendScheduledAsync(ScheduledEmail item)
    {
        if (!IsSignedIn) { Scheduled.RemoveAll(s => s.Id == item.Id); Notify(); return; }
        try
        {
            var sent = await Gmail.SendDraftAsync(item.Id);
            if (item.TrackID != null) Tracker.Remember(sent.Message, sent.Thread, item.TrackID, item.Notify, item.Subject, Names(item.To));
            Scheduled.RemoveAll(s => s.Id == item.Id);
            await ArrivedAsync(sent.Thread);
        }
        catch (Exception e) when (IsNotFound(e)) { Scheduled.RemoveAll(s => s.Id == item.Id); }
        catch (Exception error) { Status = $"A scheduled email couldn't be sent yet ({error.Message}); trying again shortly"; }
        Notify();
    }

    /// Once a launch: your "Send mail as" addresses as Gmail has them now, and any of their signatures not yet imported
    /// (an inbox that synced before signatures existed here never had them brought in).
    async Task RefreshAliasesAsync()
    {
        if (!IsSignedIn) return;
        try
        {
            var found = await Gmail.AliasesAsync();
            if (found.Count == 0) return;
            Aliases = found;
            Settings.Set("aliases", found);
            Signatures.ImportFromGmail(found);
            Notify();
        }
        catch { /* next launch */ }
    }

    /// Imports Gmail's signatures again (Settings).
    public async Task ImportGmailSignaturesAsync()
    {
        if (!IsSignedIn) return;
        try
        {
            Aliases = await Gmail.AliasesAsync();
            Settings.Set("aliases", Aliases);
            Signatures.ImportFromGmail(Aliases, force: true);
            Notify();
        }
        catch (Exception error) { Error = error.Message; Notify(); }
    }
}
