using System.Globalization;
using System.Net.Http;
using System.Net.Sockets;
using System.Text.Json;
using System.Text.Json.Serialization;
using Microsoft.UI.Dispatching;

namespace DewMail.Model;

/// Everything the app shows: conversations, the selected mailbox and conversation, and the actions on them. Signed in,
/// it's your Gmail; signed out, sample mail (so the design can be judged without an account). Lives on the UI thread
/// (like the Mac's @MainActor store); `Changed` fires after anything on screen should update.
public sealed partial class MailStore
{
    public List<MailThread> Threads { get; private set; } = [];
    public Mailbox Mailbox { get; private set; } = Mailbox.Inbox;
    public string? SelectedID { get; private set; }
    public bool IsLoading { get; private set; }
    public DateTimeOffset? LastSynced { get; private set; }
    public string? Error { get; set; }
    /// A quiet note under Synced (e.g. backing off), rather than an alert.
    public string? Status { get; private set; }
    public List<Alias> Aliases { get; private set; } = Settings.Get<List<Alias>>("aliases", []);
    public List<GmailLabel> Labels { get; private set; } = [];

    public bool StarredOnTop { get => Settings.Get("starredOnTop", true); set { Settings.Set("starredOnTop", value); Notify(); } }
    public bool SentInInbox { get => Settings.Get("sentInInbox", true); set { Settings.Set("sentInInbox", value); Notify(); } }
    public bool NewestFirst { get => Settings.Get("newestFirst", false); set { Settings.Set("newestFirst", value); Notify(); } }
    public int UndoSeconds { get => Settings.Get("undoSeconds", 10); set => Settings.Set("undoSeconds", value); }
    public bool MarkReadOnArchive { get => Settings.Get("markReadOnArchive", false); set => Settings.Set("markReadOnArchive", value); }
    public bool OpensNextAfterAction { get => Settings.Get("opensNextAfterAction", false); set => Settings.Set("opensNextAfterAction", value); }
    /// Privacy: remote images load in emails (with trackers taken out), or wait until you ask.
    public bool LoadImages { get => Settings.Get("loadImages", true); set { Settings.Set("loadImages", value); Notify(); } }
    /// Privacy: take known tracking images (and other senders' read receipts) out of emails.
    public bool BlockTrackers { get => Settings.Get("blockTrackers", true); set { Settings.Set("blockTrackers", value); Notify(); } }
    /// The key caps on buttons ("Archive  E").
    public bool ShowKeyHints { get => Settings.Get("showKeyHints", true); set { Settings.Set("showKeyHints", value); Notify(); } }
    /// The tracking server (its own image is always taken out of emails you read).
    public string TrackHost => Tracker.Host;

    public readonly GoogleAuth Auth = new();
    public readonly Tracker Tracker = new();
    /// A tracked email was first opened or clicked (the window shows a notification).
    public event Action<MailThread, Message, string>? TrackingNews;
    /// Every account (the Google one and any others), behind Gmail's calls.
    MailHub? hub;
    MailHub Gmail => hub ??= new MailHub(Auth);
    /// The accounts besides the Google one (other Google accounts, iCloud, other IMAP mailboxes).
    public List<MailAccount> OtherAccounts { get; private set; } = AccountList.Load();
    readonly DispatcherQueue dispatcher = DispatcherQueue.GetForCurrentThread();

    /// Debug: `--sample` shows sample mail only and never touches Gmail (screenshots).
    public static bool SampleOnly { get; set; }
    public bool IsSignedIn => (Auth.IsSignedIn || OtherAccounts.Count > 0) && !SampleOnly;
    /// Signed in to the main Google account (not just others).
    public bool HasGoogle => Auth.IsSignedIn && !SampleOnly;
    public string? Account => Auth.Email;

    /// Something on screen should update. Coalesced, so a burst of changes redraws once.
    public event Action? Changed;
    bool notifyQueued;

    public void Notify()
    {
        Housekeeping();
        if (notifyQueued) return;
        notifyQueued = true;
        dispatcher.TryEnqueue(DispatcherQueuePriority.Low, () => { notifyQueued = false; Changed?.Invoke(); });
    }

    public MailStore()
    {
        if (IsSignedIn)
        {
            Threads = LoadCache();   // the inbox as it was, so it shows at once; then only what changed is fetched
            StartRefreshing();
        }
        else
        {
            if (SampleOnly)
            {
                // Two fake accounts beside the sample Google one, so the switcher, dots and Settings › Account show.
                AccountList.Sample = SampleMail.Accounts();
                OtherAccounts = AccountList.Load();
                Aliases = SampleMail.Aliases();
            }
            Threads = SampleMail.Threads();
            LastSynced = DateTimeOffset.Now;
            SampleDrafts();
        }
    }

    public MailThread? Selected => Threads.FirstOrDefault(t => t.Id == SelectedID);
    public MailThread? Find(string id) => Threads.FirstOrDefault(t => t.Id == id);

    // What's shown

    /// Starred first (they never scroll away), then the rest, newest first.
    public List<MailThread> StarredThreads =>
        Threads.Where(t => t.IsStarred && IsInInbox(t) && !hiddenIDs.Contains(t.Id) && Shows(t)).OrderByDescending(t => t.Date).ToList();

    /// In Gmail's inbox, or (with Sent in the inbox) a conversation where you sent the last email and haven't marked
    /// it done.
    public bool IsInInbox(MailThread thread)
    {
        if (thread.IsInBin || thread.IsSpam) return false;
        if (!thread.IsArchived) return true;
        if (!SentInInbox || !thread.Latest.IsFromMe || !thread.Labels.Contains("SENT")) return false;
        return done.GetValueOrDefault(thread.Id) != thread.Latest.Id;
    }

    /// Sent conversations you've archived from the inbox (conversation → its last message then). On the Mac this is
    /// in iCloud; here it's kept on this PC.
    Dictionary<string, string> done = Settings.Get<Dictionary<string, string>>("done", []);

    void MarkDone(MailThread thread)
    {
        done[thread.Id] = thread.Latest.Id;
        if (done.Count > 400) foreach (var id in done.Keys.Order().Take(done.Count - 400).ToList()) done.Remove(id);
        Settings.Set("done", done);
    }

    public List<MailThread> ThreadsIn(Mailbox box)
    {
        var all = Threads.Where(t => !hiddenIDs.Contains(t.Id) && Shows(t)).ToList();
        var threads = all.Where(t => !t.IsInBin && !t.IsSpam);
        IEnumerable<MailThread> list = box switch
        {
            Mailbox.Inbox => threads.Where(t => IsInInbox(t) && (!t.IsStarred || !StarredOnTop)),
            Mailbox.Starred => threads.Where(t => t.IsStarred),
            Mailbox.Sent => threads.Where(t => t.Messages.Any(m => m.IsFromMe)),
            Mailbox.Archive => threads.Where(t => t.IsArchived && !IsInInbox(t)),
            Mailbox.Spam => all.Where(t => t.IsSpam),
            Mailbox.Trash => all.Where(t => t.IsInBin),
            _ => [],
        };
        return list.OrderByDescending(t => t.Date).ToList();
    }

    /// What J/K move through: what's on screen, in order.
    public List<MailThread> VisibleThreads =>
        SearchResults ?? (Mailbox == Mailbox.Inbox && StarredOnTop ? [.. StarredThreads, .. ThreadsIn(Mailbox.Inbox)] : ThreadsIn(Mailbox));

    public int UnreadCount =>
        ThreadsIn(Mailbox.Inbox).Concat(StarredThreads).Where(t => t.IsUnread).Select(t => t.Id).Distinct().Count();

    public sealed record Section(string Title, List<MailThread> Threads, bool IsStarred = false);

    /// The list, as shown: in the inbox Starred comes first, then everything else grouped by day.
    public List<Section> Sections
    {
        get
        {
            if (SearchResults is { } results)
                return results.Count == 0 ? [] : [new Section(results.Count == 1 ? "1 result" : $"{results.Count} results", results)];
            var result = new List<Section>();
            var starred = StarredThreads;
            if (Mailbox == Mailbox.Inbox && StarredOnTop && starred.Count > 0) result.Add(new Section("Starred", starred, true));
            foreach (var thread in ThreadsIn(Mailbox))
            {
                var title = Format.Group(thread.Date);
                var section = result.FirstOrDefault(s => s.Title == title && !s.IsStarred);
                if (section != null) section.Threads.Add(thread); else result.Add(new Section(title, [thread]));
            }
            return result;
        }
    }

    /// "4 today · 2 unread", under the title.
    public string Summary
    {
        get
        {
            if (Mailbox == Mailbox.Drafts && SearchResults == null)
            {
                var shownDrafts = ShownDrafts.Count;
                var drafts = new List<string> { $"{shownDrafts} draft{(shownDrafts == 1 ? "" : "s")}" };
                if (ShownScheduled.Count > 0) drafts.Add($"{ShownScheduled.Count} scheduled");
                return string.Join(" · ", drafts);
            }
            var list = VisibleThreads;
            var today = list.Count(t => t.Date.LocalDateTime.Date == DateTime.Today);
            var unread = list.Count(t => t.IsUnread);
            var parts = new List<string> { $"{today} today" };
            if (Mailbox == Mailbox.Inbox || unread > 0) parts.Add($"{unread} unread");
            if (!IsSignedIn) parts.Add("sample mail");
            return string.Join(" · ", parts);
        }
    }

    public void MarkAllRead()
    {
        foreach (var thread in VisibleThreads.Where(t => t.IsUnread))
        {
            thread.IsUnread = false;
            Remote(Change.Modify(thread.Id, remove: ["UNREAD"]));
        }
        Notify();
    }

    // Search

    string searchText = "";
    CancellationTokenSource? searchCancel;
    List<string>? searchIDs;
    readonly HashSet<string> leftResults = [];
    string lastQuery = "";
    public bool IsSearching { get; private set; }
    public string? SearchProblem { get; private set; }

    /// What you've typed in the search field (Gmail's search: words, from:, has:attachment, before:…).
    public string SearchText
    {
        get => searchText;
        set
        {
            if (value == searchText) return;
            searchText = value;
            searchCancel?.Cancel();
            var query = value.Trim();
            if (query.Length == 0) { searchIDs = null; IsSearching = false; SearchProblem = null; ClearFilters(); return; }
            var cancel = searchCancel = new CancellationTokenSource();
            _ = SearchSoon(query, cancel.Token);
        }
    }

    async Task SearchSoon(string query, CancellationToken cancel)
    {
        try { await Task.Delay(350, cancel); } catch (TaskCanceledException) { return; }   // wait for a pause in typing
        await SearchAsync(query);
    }

    /// The results, with the filters applied.
    public List<MailThread>? SearchResults
    {
        get
        {
            var found = searchIDs?.Select(id => Threads.FirstOrDefault(t => t.Id == id && !hiddenIDs.Contains(id) && !leftResults.Contains(id)))
                .OfType<MailThread>().Where(t => Shows(t) && PassesFilters(t)).ToList();
            // Several accounts' results come one account after another; mixed together by date instead.
            return found == null || OtherAccounts.Count == 0 ? found : found.OrderByDescending(t => t.Date).ToList();
        }
    }

    // Search filters

    /// Who sent the last email in a conversation.
    public enum Direction { All, Received, Sent }
    bool unreadOnly, attachmentsOnly;
    Direction direction = Direction.All;
    public bool UnreadOnly { get => unreadOnly; set { unreadOnly = value; Notify(); } }
    public bool AttachmentsOnly { get => attachmentsOnly; set { attachmentsOnly = value; Notify(); } }
    public Direction Directions { get => direction; set { direction = value; Notify(); } }
    public bool IsFiltering => unreadOnly || attachmentsOnly || direction != Direction.All;
    public bool IsShowingSearch => searchIDs != null;

    public void ClearFilters()
    {
        unreadOnly = attachmentsOnly = false;
        direction = Direction.All;
        Notify();
    }

    /// Whether a conversation is shown with the filters on (the one you're reading always is, so it doesn't vanish).
    bool PassesFilters(MailThread thread)
    {
        if (thread.Id == SelectedID) return true;
        if (unreadOnly && !thread.IsUnread) return false;
        if (attachmentsOnly && !thread.HasAttachments) return false;
        return direction switch
        {
            Direction.Received => !thread.Latest.IsFromMe,
            Direction.Sent => thread.Latest.IsFromMe,
            _ => true,
        };
    }

    async Task SearchAsync(string query)
    {
        var again = query == lastQuery && searchIDs != null;
        if (!again) leftResults.Clear();
        lastQuery = query;
        IsSearching = true;
        Notify();
        try
        {
            if (!IsSignedIn)
            {
                // Sample mode: look through what's here.
                var words = query.ToLowerInvariant();
                searchIDs = Threads.Where(t => new[] { t.Subject, t.Correspondent.DisplayName, t.Correspondent.Email }
                        .Concat(t.Messages.Select(m => m.Body)).Any(s => s.Contains(words, StringComparison.CurrentCultureIgnoreCase)))
                    .OrderByDescending(t => t.Date).Select(t => t.Id).ToList();
                return;
            }
            SearchProblem = null;
            var (ids, next) = await Gmail.ThreadPageAsync(query, 40);
            if (SearchText.Trim() != query) return;
            var older = again ? (searchIDs ?? []).Where(id => !ids.Contains(id)).ToList() : [];
            if (older.Count == 0) nextPage[query] = next;
            searchIDs = [.. ids, .. older];
            Notify();
            await FetchAsync(ids.Where(id => Threads.All(t => t.Id != id)).ToList());
        }
        catch (Exception error) { SearchProblem = error.Message; }
        finally { IsSearching = false; Notify(); }
    }

    // Account

    public async Task SignInAsync()
    {
        try
        {
            await Auth.SignInAsync();
            Threads = [];
            SelectedID = null;
            historyID = null;
            Notify();
            StartRefreshing();
        }
        catch (Exception error) { Error = error.Message; Notify(); }
    }

    public void SignOut()
    {
        try { File.Delete(CachePath); } catch { }
        refreshLoop?.Cancel();
        Auth.SignOut();
        historyID = null;
        SelectedID = null;
        if (OtherAccounts.Count == 0) Threads = SampleMail.Threads();
        else
        {
            // The other accounts carry on; only the Google account's mail goes.
            Threads.RemoveAll(t => MailAccount.Key(t.Id).Length == 0);
            DraftList.RemoveAll(d => MailAccount.Key(d.Id).Length == 0);
            Aliases = Aliases.Where(a => OtherAccounts.Any(o => o.Email.Equals(a.Email, StringComparison.OrdinalIgnoreCase))).ToList();
            if (AccountFilter == "") AccountFilter = null;
            StartRefreshing();
        }
        Notify();
    }

    CancellationTokenSource? refreshLoop;

    void StartRefreshing()
    {
        refreshLoop?.Cancel();
        var cancel = refreshLoop = new CancellationTokenSource();
        _ = Loop();

        async Task Loop()
        {
            var first = true;
            while (!cancel.IsCancellationRequested)
            {
                await RefreshAsync();
                if (first) { first = false; await RefreshAliasesAsync(); }
                // Only asks Gmail what changed, so this stays light; sooner after a dropped connection.
                try { await Task.Delay(TimeSpan.FromSeconds(retrySoon ? 5 : 60), cancel.Token); } catch (TaskCanceledException) { return; }
            }
        }
        // Opens and clicks come from your own server, so it's asked more often than Gmail.
        _ = TrackLoop();

        async Task TrackLoop()
        {
            while (!cancel.IsCancellationRequested)
            {
                // Drafts too: emails scheduled on any device are seen, and sent when due (one light request if nothing changed).
                await LoadDraftsAsync();
                await CheckScheduledAsync();
                await CheckTrackingAsync();
                try { await Task.Delay(TimeSpan.FromSeconds(30), cancel.Token); } catch (TaskCanceledException) { return; }
            }
        }
    }

    // Read tracking

    bool checkingTracking;

    /// News from the tracking server: the shared record of tracked emails (from every device, each with its opens and
    /// clicks), and the opens and clicks to tell you about.
    public async Task CheckTrackingAsync()
    {
        if (!IsSignedIn || !Tracker.IsSetUp || checkingTracking) return;
        checkingTracking = true;
        try
        {
            await Tracker.HandOverAsync(Describe);   // once: what this PC knew before the server kept the record
            if (HasGoogle) await Tracker.FixNamesAsync(Gmail.ToHeaderAsync);   // once: names, not addresses, in older records' "to"
            var (_, announce) = await Tracker.RefreshAsync();
            ApplyTracking();
            await Senders.SyncAsync();   // blocked and muted senders, from your other devices
            BinBlocked();
            Notify();
            foreach (var (messageID, kind) in announce)
            {
                if (Threads.FirstOrDefault(t => t.Messages.Any(m => SameMessage(m.Id, messageID))) is { } thread)
                    TrackingNews?.Invoke(thread, thread.Messages.First(m => SameMessage(m.Id, messageID)), kind);
            }
        }
        catch (Exception error) when (IsConnectionProblem(error)) { /* try again in 30 seconds */ }
        catch (Exception error) { Status = "Read tracking: " + error.Message; Notify(); }
        finally { checkingTracking = false; }
    }

    /// The same email, though another device marks another account's IDs with its own account ID.
    static bool SameMessage(string here, string shared) =>
        here == shared || (MailAccount.Key(here).Length > 0 && MailAccount.Key(shared).Length > 0
                           && MailAccount.Unprefixed(here) == MailAccount.Unprefixed(shared));

    /// A sent email's conversation, subject, who it went to and when (for its shared record).
    (string? Thread, string? Subject, string? To, DateTimeOffset? Sent) Describe(string messageID)
    {
        if (Threads.FirstOrDefault(t => t.Messages.Any(m => m.Id == messageID)) is not { } thread) return (null, null, null, null);
        var message = thread.Messages.First(m => m.Id == messageID);
        return (thread.Id, message.Subject ?? thread.Subject, string.Join(", ", message.To.Select(p => p.DisplayName)), message.Date);
    }
    /// Puts each tracked sent message's news on it. Another account's emails are matched by their ID without the
    /// account mark ("m~<hash>"): this PC's mark for an account differs from the Mac's.
    void ApplyTracking()
    {
        var news = Tracker.ByMessage;
        Dictionary<string, Tracking>? unmarked = null;
        foreach (var message in Threads.SelectMany(t => t.Messages).Where(m => m.IsFromMe))
        {
            if (news.TryGetValue(message.Id, out var tracking)) { message.Tracking = tracking; continue; }
            if (MailAccount.Key(message.Id).Length == 0) continue;
            unmarked ??= news.Where(n => MailAccount.Key(n.Key).Length > 0)
                .GroupBy(n => MailAccount.Unprefixed(n.Key)).ToDictionary(g => g.Key, g => g.First().Value);
            if (unmarked.TryGetValue(MailAccount.Unprefixed(message.Id), out var shared)) message.Tracking = shared;
        }
    }

    bool retrySoon;
    DateTimeOffset backoffUntil = DateTimeOffset.MinValue;
    readonly HashSet<Mailbox> loadedMailboxes = [];
    string? historyID { get => Settings.Get<string?>("historyID", null); set => Settings.Set("historyID", value); }

    /// Brings the lists up to date. The first time (or if Gmail's history has expired) it lists the inbox, starred and
    /// the open mailbox; after that it only asks Gmail what changed since last time and fetches just those.
    public async Task RefreshAsync()
    {
        if (!IsSignedIn || IsLoading || DateTimeOffset.Now < backoffUntil) return;
        IsLoading = true;
        Notify();
        try
        {
            // What you did offline goes first; until it has, Gmail's older state would undo it on screen.
            if (!await SendWaitingChangesAsync()) return;
            if (historyID is { } marker && Threads.Count > 0)
            {
                try
                {
                    var (changed, latest) = await Gmail.ChangesAsync(marker);
                    await FetchAsync(changed.ToList());
                    historyID = latest;
                }
                catch (GmailApi.HistoryExpiredException) { await FullLoadAsync(); }
            }
            else await FullLoadAsync();
            if (!loadedMailboxes.Contains(Mailbox)) await ListAsync(Mailbox);
            if (SentInInbox && !loadedMailboxes.Contains(Mailbox.Sent)) await ListAsync(Mailbox.Sent);
            LastSynced = DateTimeOffset.Now;
            Error = null;
            Status = null;
            retrySoon = false;
            BinBlocked();
            AnnounceNewMail();
            if (SearchText.Trim() is { Length: > 0 } query && !IsSearching) _ = SearchAsync(query);
            SaveCache();
            if (Selected is { IsLoaded: false } selected) await LoadAsync(selected.Id);
        }
        catch (GmailApi.BusyException)
        {
            backoffUntil = DateTimeOffset.Now.AddSeconds(60);   // Gmail's limits are per minute
            Status = "Gmail asked to slow down; retrying in a minute";
        }
        catch (Exception error) when (IsConnectionProblem(error))
        {
            retrySoon = true;
            Status = "Couldn't connect; trying again shortly";
        }
        catch (Exception error) { Error = error.Message; }
        finally { IsLoading = false; Notify(); }
    }

    /// No connection, or one that dropped (the usual thing just after waking).
    public static bool IsConnectionProblem(Exception error) =>
        error is HttpRequestException or TaskCanceledException or SocketException or IOException or Mail.MailException { Lost: true }
        || error.InnerException is { } inner && IsConnectionProblem(inner);

    /// Gone from its account (deleted elsewhere), or its account was removed.
    static bool IsNotFound(Exception error) =>
        error is GmailApi.GmailException { IsNotFound: true } or MailHub.AccountGoneException
        || (error is ImapMailbox.MailboxException && error.Message == "Not found.");

    async Task FullLoadAsync()
    {
        var marker = await Gmail.HistoryIDAsync();   // taken first, so nothing that happens meanwhile is missed
        try { Labels = await Gmail.LabelsAsync(); } catch { }
        loadedMailboxes.Clear();
        var listed = new HashSet<string>();
        nextPage.Clear();
        foreach (var box in new[] { Mailbox.Inbox, Mailbox.Starred }.Concat(SentInInbox ? [Mailbox.Sent] : []))
        {
            var (ids, next) = await Gmail.ThreadPageAsync(Query(box), box == Mailbox.Inbox ? 50 : 30);
            nextPage[Query(box)] = next;
            await FetchAsync(ids);
            listed.UnionWith(ids);
            loadedMailboxes.Add(box);
        }
        // An account that couldn't be reached keeps its conversations until it can.
        Threads.RemoveAll(t => !listed.Contains(t.Id) && t.Id != SelectedID && !Gmail.Unreachable(t.Id));
        historyID = marker;
        await RefreshAliasesAsync(quietly: true);
        Status = null;
    }

    /// Every account's addresses again (a new Google account brings its "Send mail as" names and signatures).
    async Task RefreshAliasesAsync(bool quietly)
    {
        try
        {
            var found = await Gmail.AliasesAsync();
            if (found.Count > 0) { Aliases = found; Settings.Set("aliases", found); Signatures.ImportFromGmail(found); }
        }
        catch when (quietly) { }
    }

    static string Query(Mailbox box) => box switch
    {
        Mailbox.Inbox => "in:inbox",
        Mailbox.Starred => "is:starred",
        Mailbox.Sent => "in:sent",
        Mailbox.Archive => "-in:inbox -in:sent -in:spam -in:trash",
        Mailbox.Spam => "in:spam",
        Mailbox.Trash => "in:trash",
        _ => "",
    };

    async Task ListAsync(Mailbox box)
    {
        if (box == Mailbox.Drafts) return;   // Drafts come with writing (next milestone)
        var (ids, next) = await Gmail.ThreadPageAsync(Query(box), box == Mailbox.Inbox ? 50 : 30, box is Mailbox.Spam or Mailbox.Trash);
        nextPage[Query(box)] = next;
        await FetchAsync(ids.Where(id => Threads.All(t => t.Id != id)).ToList());
        loadedMailboxes.Add(box);
    }

    // Older emails

    readonly Dictionary<string, string?> nextPage = [];
    public bool IsLoadingMore { get; private set; }
    string? ShownQuery => searchIDs != null ? lastQuery : Mailbox == Mailbox.Drafts ? null : Query(Mailbox);
    public bool CanLoadMore => IsSignedIn && ShownQuery is { } q && nextPage.GetValueOrDefault(q) != null;

    /// Fetches the next page of the list on screen (scrolling to the bottom does this).
    public async Task LoadMoreAsync()
    {
        if (ShownQuery is not { } query || nextPage.GetValueOrDefault(query) is not { } page || IsLoadingMore) return;
        IsLoadingMore = true;
        Notify();
        try
        {
            var (ids, next) = await Gmail.ThreadPageAsync(query, 50, searchIDs == null && Mailbox is Mailbox.Spam or Mailbox.Trash, page);
            if (nextPage.GetValueOrDefault(query) != page) return;   // the list started again meanwhile
            nextPage[query] = next;
            if (searchIDs != null && lastQuery == query) searchIDs = [.. searchIDs, .. ids.Where(id => !searchIDs.Contains(id))];
            await FetchAsync(ids.Where(id => Threads.All(t => t.Id != id)).ToList());
            SaveCache();
        }
        catch (GmailApi.BusyException) { Status = "Gmail asked to slow down; scroll down again in a minute"; }
        catch (Exception error) when (IsConnectionProblem(error)) { Status = "Couldn't connect; scroll down to try again"; }
        catch (Exception error) { Error = error.Message; }
        finally { IsLoadingMore = false; Notify(); }
    }

    HashSet<string> MyAddresses =>
        Aliases.Select(a => a.Email.ToLowerInvariant()).Append(Auth.Email?.ToLowerInvariant() ?? "").Where(e => e.Length > 0).ToHashSet();

    /// Fetches conversations' headers (five at a time) and merges them in, keeping text already loaded where nothing
    /// new arrived. Ones that no longer exist are dropped.
    async Task FetchAsync(List<string> ids)
    {
        var me = MyAddresses;
        foreach (var chunk in ids.Chunk(5))
        {
            var results = await Task.WhenAll(chunk.Select(async id =>
            {
                try { return (id, thread: (MailThread?)await Gmail.ThreadAsync(id, false, me)); }
                catch (Exception e) when (IsNotFound(e)) { return (id, thread: (MailThread?)null); }
            }));
            foreach (var (id, fresh) in results)
            {
                var index = Threads.FindIndex(t => t.Id == id);
                if (fresh == null) { if (index >= 0) Threads.RemoveAt(index); continue; }
                if (index >= 0)
                {
                    var known = Threads[index];
                    if (known.IsLoaded && known.Messages.Count == fresh.Messages.Count)
                    {
                        known.IsStarred = fresh.IsStarred;
                        known.IsUnread = fresh.IsUnread;
                        known.IsArchived = fresh.IsArchived;
                        known.Labels = fresh.Labels;
                    }
                    else Threads[index] = fresh;
                    KeepOpenOneRead(id);
                }
                else Threads.Add(fresh);
            }
            ApplyTracking();
            Notify();
        }
    }

    async Task LoadAsync(string id)
    {
        if (!IsSignedIn) return;
        MailThread thread;
        try { thread = await Gmail.ThreadAsync(id, true, MyAddresses); }
        catch
        {
            Status = "Couldn't load that conversation; it'll try again on the next refresh";
            Notify();
            return;
        }
        var index = Threads.FindIndex(t => t.Id == id);
        if (index < 0) return;
        Threads[index] = thread;
        KeepOpenOneRead(id);
        ApplyTracking();
        Notify();
    }

    /// The conversation on screen stays read, even if Gmail hasn't caught up with "read" yet.
    void KeepOpenOneRead(string id)
    {
        if (id != SelectedID || Find(id) is not { IsUnread: true } thread) return;
        thread.IsUnread = false;
        Remote(Change.Modify(id, remove: ["UNREAD"]));
    }

    // Actions

    public void Open(MailThread thread)
    {
        SelectedID = thread.Id;
        if (thread.IsUnread)
        {
            thread.IsUnread = false;
            Remote(Change.Modify(thread.Id, remove: ["UNREAD"]));
        }
        if (!thread.IsLoaded) _ = LoadAsync(thread.Id);
        Notify();
    }

    /// A click on the open one closes it.
    public void ToggleOpen(MailThread thread)
    {
        if (SelectedID == thread.Id) Close(); else Open(thread);
    }

    public void Close() { SelectedID = null; Notify(); }

    /// Shows a mailbox (listing it from Gmail the first time).
    public void Show(Mailbox box)
    {
        Mailbox = box;
        if (box == Mailbox.Drafts) _ = LoadDraftsAsync();
        SelectedID = null;
        SearchText = "";
        Notify();
        _ = RefreshAsync();
    }

    /// Starred if any aren't, else unstarred.
    public void ToggleStar(params string[] ids)
    {
        var anyUnstarred = ids.Any(id => Find(id) is { IsStarred: false });
        foreach (var id in ids)
        {
            if (Find(id) is { } t) t.IsStarred = anyUnstarred;
            Remote(anyUnstarred ? Change.Modify(id, add: ["STARRED"]) : Change.Modify(id, remove: ["STARRED"]));
        }
        Notify();
    }

    /// Read if any are unread, else unread.
    public void ToggleRead(params string[] ids)
    {
        var anyUnread = ids.Any(id => Find(id) is { IsUnread: true });
        foreach (var id in ids)
        {
            if (Find(id) is { } t) t.IsUnread = !anyUnread;
            Remote(anyUnread ? Change.Modify(id, remove: ["UNREAD"]) : Change.Modify(id, add: ["UNREAD"]));
        }
        Notify();
    }

    public void MarkUnread(string id)
    {
        if (Find(id) is { } t) t.IsUnread = true;
        Remote(Change.Modify(id, add: ["UNREAD"]));
        if (SelectedID == id) SelectedID = null;
        Notify();
    }

    public enum Filing { Archive, ToInbox, Restore, NotSpam }

    public Filing FilingFor(MailThread thread) =>
        thread.IsInBin ? Filing.Restore : thread.IsSpam ? Filing.NotSpam : thread.IsArchived && !IsInInbox(thread) ? Filing.ToInbox : Filing.Archive;

    /// The label and Segoe Fluent glyph for the archive button.
    public (string Title, string Glyph) ArchiveLabel(MailThread thread) => FilingFor(thread) switch
    {
        Filing.Archive => ("Archive", ""),
        Filing.ToInbox => ("Move to Inbox", ""),
        Filing.Restore => ("Restore", ""),
        _ => ("Not Spam", ""),
    };

    public string DeleteLabel(MailThread thread) => thread.IsInBin || thread.IsSpam ? "Delete Forever" : "Delete";

    /// Archives conversations, or brings them back: from Archive to the inbox, out of the Bin, or out of Spam.
    public void Archive(params string[] ids)
    {
        var found = ids.Select(Find).OfType<MailThread>().ToList();
        string[] Ones(Filing kind) => found.Where(t => FilingFor(t) == kind).Select(t => t.Id).ToArray();
        static string Title(string word, int count) => count == 1 ? word : $"{word} {count}";

        var archiving = Ones(Filing.Archive);
        Leave(archiving, Title("Archived", archiving.Length), id =>
        {
            if (Find(id) is not { } thread) return;
            if (thread.Labels.Contains("SENT") || thread.Latest.IsFromMe) MarkDone(thread);
            var alsoRead = MarkReadOnArchive;
            thread.IsArchived = true; thread.IsStarred = false; thread.Labels.Remove("INBOX");
            if (alsoRead) thread.IsUnread = false;
            Remote(Change.Modify(id, remove: alsoRead ? ["INBOX", "STARRED", "UNREAD"] : ["INBOX", "STARRED"]));
        });
        var toInbox = Ones(Filing.ToInbox);
        Leave(toInbox, Title("Moved to Inbox", toInbox.Length), id =>
        {
            if (Find(id) is { } t) { t.IsArchived = false; t.Labels.Add("INBOX"); }
            Remote(Change.Modify(id, add: ["INBOX"]));
        });
        var restoring = Ones(Filing.Restore);
        Leave(restoring, Title("Restored", restoring.Length), id =>
        {
            Find(id)?.Labels.Remove("TRASH");
            Remote(new Change("untrash", id));
        });
        var notSpam = Ones(Filing.NotSpam);
        Leave(notSpam, Title("Moved to Inbox", notSpam.Length), id =>
        {
            if (Find(id) is { } t) { t.Labels.Remove("SPAM"); t.Labels.Add("INBOX"); t.IsArchived = false; }
            Remote(Change.Modify(id, add: ["INBOX"], remove: ["SPAM"]));
        });
    }

    /// Moves conversations to Gmail's Bin; from the Bin (or Spam), deletes them for good.
    public void Delete(params string[] ids)
    {
        var forever = ids.Where(id => Find(id) is { } t && (t.IsInBin || t.IsSpam)).ToArray();
        var binned = ids.Except(forever).ToArray();
        Leave(binned, binned.Length == 1 ? "Deleted" : $"Deleted {binned.Length}", id =>
        {
            if (Find(id) is { } t) { t.Labels.Add("TRASH"); t.Labels.Remove("INBOX"); t.IsArchived = true; }
            Remote(new Change("trash", id));
        });
        Leave(forever, forever.Length == 1 ? "Deleted for good" : $"Deleted {forever.Length} for good", id =>
        {
            Threads.RemoveAll(t => t.Id == id);
            Remote(new Change("deleteForever", id));
        });
    }

    /// Into Spam (Gmail learns from it).
    public void ReportSpam(params string[] ids) =>
        Leave(ids, ids.Length == 1 ? "Reported as spam" : $"Reported {ids.Length} as spam", id =>
        {
            if (Find(id) is { } t) { t.Labels.Add("SPAM"); t.Labels.Remove("INBOX"); t.IsArchived = true; }
            Remote(Change.Modify(id, add: ["SPAM"], remove: ["INBOX"]));
        });

    /// Delete, Archive and Move to Inbox: the conversation leaves the list at once (and the one open moves on), and
    /// Gmail is told once the undo time is up; Undo just brings it back.
    void Leave(string[] ids, string title, Action<string> perform)
    {
        if (ids.Length == 0) return;
        if (searchIDs != null) leftResults.UnionWith(ids);
        var open = SelectedID is { } s && ids.Contains(s) ? s : null;
        var index = open == null ? -1 : VisibleThreads.FindIndex(t => t.Id == open);
        var remaining = VisibleThreads.Where(t => !ids.Contains(t.Id)).ToList();
        hiddenIDs.UnionWith(ids);
        Queue(title, () =>
        {
            hiddenIDs.ExceptWith(ids);
            foreach (var id in ids) perform(id);
        }, () =>
        {
            hiddenIDs.ExceptWith(ids);
            leftResults.ExceptWith(ids);
        });
        if (open != null)
        {
            SelectedID = null;
            if (OpensNextAfterAction && index >= 0 && remaining.Count > 0) Open(remaining[Math.Min(index, remaining.Count - 1)]);
        }
        Notify();
    }

    /// Fetches a conversation's full text if it hasn't been yet (a popped-out window), and marks it read.
    public void EnsureLoaded(string id)
    {
        if (Find(id) is not { } thread) return;
        if (thread.IsUnread)
        {
            thread.IsUnread = false;
            Remote(Change.Modify(id, remove: ["UNREAD"]));
            Notify();
        }
        if (!thread.IsLoaded) _ = LoadAsync(id);
    }

    /// Deleted or archived, waiting for its undo time to run out.
    public bool IsHidden(string id) => hiddenIDs.Contains(id);

    public MailThread? ThreadOf(Message message) => Threads.FirstOrDefault(t => t.Messages.Any(m => m.Id == message.Id));

    // Attachments

    /// A received file on disk (downloaded once, then kept in Dew Mail's folder), ready to open or save.
    public async Task<string> FileForAsync(MailAttachment attachment)
    {
        var folder = Path.Combine(AppPaths.Folder, "Attachments", Downloads.SafeName(attachment.MessageID));
        var path = Path.Combine(folder, Downloads.SafeName(attachment.Name));
        if (File.Exists(path)) return path;
        var data = attachment.Data ?? (IsSignedIn ? await Gmail.AttachmentAsync(attachment) : SampleAttachment(attachment));
        Directory.CreateDirectory(folder);
        await File.WriteAllBytesAsync(path, data);
        MarkFromInternet(path);
        return path;
    }

    /// Tags a file as downloaded from the internet (its "Mark of the Web"), so Windows and Office open it with care.
    public static void MarkFromInternet(string path)
    {
        try { File.WriteAllText(path + ":Zone.Identifier", "[ZoneTransfer]\r\nZoneId=3\r\n"); } catch { }
    }

    static byte[] SampleAttachment(MailAttachment file) => System.Text.Encoding.UTF8.GetBytes($"{file.Name}\n\n(Sample mail: a made-up file.)\n");

    /// Downloads attachments to your download folder. Returns where they were saved.
    public async Task<List<string>> DownloadAsync(IEnumerable<MailAttachment> attachments)
    {
        var files = new List<string>();
        foreach (var attachment in attachments) files.Add(await FileForAsync(attachment));
        return Downloads.Save(files);
    }

    /// The pictures shown inside an email (`cid:` images), as data: URLs to put in its HTML. Only small ones.
    public async Task<Dictionary<string, string>> InlineImagesAsync(Message message, string html)
    {
        var found = new Dictionary<string, string>();
        foreach (var file in message.Attachments.Where(f => f.Size < 3_000_000 && f.ContentID != null))
        {
            if (!html.Contains("cid:" + file.ContentID, StringComparison.OrdinalIgnoreCase)) continue;
            try
            {
                var data = file.Data ?? await Gmail.AttachmentAsync(file);
                found[file.ContentID!] = $"data:{file.Type};base64," + Convert.ToBase64String(data);
            }
            catch { /* left as a broken picture */ }
        }
        return found;
    }

    // Invitations

    /// Your answers to invitations (by the event's ID). On the Mac these are shared through iCloud.
    readonly Dictionary<string, string> inviteAnswers = Settings.Get<Dictionary<string, string>>("inviteAnswers", []);

    public Invite.Answer? AnswerFor(Invite invite) =>
        inviteAnswers.TryGetValue(invite.Uid, out var a) && Enum.TryParse<Invite.Answer>(a, true, out var answer) ? answer : null;

    public Alias? DefaultAlias => Aliases.FirstOrDefault(a => a.IsDefault) ?? Aliases.FirstOrDefault();

    /// You, as the address an email came to (one of your "Send mail as" addresses), for answering it.
    Person Me(Message message)
    {
        var addressed = message.To.Concat(message.Cc ?? []).Select(p => p.Email.ToLowerInvariant()).ToHashSet();
        var alias = Aliases.FirstOrDefault(a => addressed.Contains(a.Id))
                    ?? Aliases.FirstOrDefault(a => MailAccount.Key(message.Id) is { Length: > 0 } key && AccountKeyOfAlias(a.Id) == key) ?? DefaultAlias;
        return alias != null ? new Person(alias.Name, alias.Email) : new Person("", Auth.Email ?? "");
    }

    static string FromHeader(Person me) => me.Name.Length == 0 ? me.Email : $"{GmailApi.EncodeHeader(me.Name)} <{me.Email}>";
    static string NewMessageID(Person me) => $"<dew.{GoogleAuth.RandomString(18)}@{me.Email.Split('@').LastOrDefault() ?? "dewmail"}>";

    /// Answers an invitation: on your Google Calendar when it's there (Google tells the organizer), else by email to
    /// the organizer, as other calendar apps do. Whether it went.
    public async Task<bool> AnswerAsync(Invite invite, Message message, Invite.Answer answer)
    {
        if (IsSignedIn)
        {
            try
            {
                bool onCalendar;
                try { onCalendar = MailAccount.Key(message.Id).Length == 0 && await new CalendarApi(Auth).AnswerAsync(invite, answer); }
                catch (GoogleAuth.AuthException e) when (e.Message.Contains("cancelled")) { return false; }   // backed out of Google's page
                catch { onCalendar = false; }   // not on your Google Calendar, or Google said no: answer by email
                if (!onCalendar) await EmailAnswerAsync(invite, answer, message);
            }
            catch (Exception error)
            {
                Error = "Couldn't answer the invitation: " + error.Message;
                Notify();
                return false;
            }
        }
        inviteAnswers[invite.Uid] = answer.ToString().ToLowerInvariant();
        if (inviteAnswers.Count > 300) inviteAnswers.Remove(inviteAnswers.Keys.First());
        Settings.Set("inviteAnswers", inviteAnswers);
        Notify();
        return true;
    }

    /// The answer as an email to the organizer (iCalendar REPLY), from the address the invitation came to.
    async Task EmailAnswerAsync(Invite invite, Invite.Answer answer, Message message)
    {
        if (invite.Organizer is not { Email.Length: > 0 } organizer) throw new CalendarApi.UnavailableException();
        var me = Me(message);
        var boundary = "dew-" + GoogleAuth.RandomString(12);
        var who = me.Name.Length == 0 ? me.Email : me.Name;
        var verb = answer switch { Invite.Answer.Tentative => "tentatively accepted", Invite.Answer.Accepted => "accepted", _ => "declined" };
        var raw = string.Join("\r\n",
            $"From: {FromHeader(me)}", $"To: {organizer.Email}",
            $"Subject: {GmailApi.EncodeHeader($"{Invite.SubjectWord(answer)}: {invite.Summary}")}",
            $"Message-ID: {NewMessageID(me)}", "MIME-Version: 1.0", $"Content-Type: multipart/alternative; boundary=\"{boundary}\"", "",
            $"--{boundary}", "Content-Type: text/plain; charset=UTF-8", "", $"{who} has {verb} the invitation: {invite.Summary}",
            $"--{boundary}", "Content-Type: text/calendar; charset=UTF-8; method=REPLY", "", invite.Reply(answer, me),
            $"--{boundary}--", "");
        await Gmail.SendRawAsync(raw, null, me.Email);
    }

    // Unsubscribe

    /// Senders you've unsubscribed from (by address), so their emails say so instead of offering it again.
    readonly HashSet<string> unsubscribed = Settings.Get<HashSet<string>>("unsubscribed", []);
    public bool IsUnsubscribed(Message message) => unsubscribed.Contains(message.From.Email.ToLowerInvariant());

    public abstract record UnsubscribeOutcome
    {
        public sealed record Done : UnsubscribeOutcome;
        /// The sender wants it finished on their web page.
        public sealed record FinishOnPage(string Url) : UnsubscribeOutcome;
        public sealed record Failed(string Reason) : UnsubscribeOutcome;
    }

    /// Asks a mailing list to stop: by itself where the sender allows (one click, or an email from you), otherwise it
    /// hands back the sender's page to finish on.
    public async Task<UnsubscribeOutcome> UnsubscribeAsync(Message message)
    {
        if (message.Unsubscribe is not { } way) return new UnsubscribeOutcome.Failed("This email doesn't say how to unsubscribe.");
        var sender = message.From.Email.ToLowerInvariant();
        void Remember() { unsubscribed.Add(sender); Settings.Set("unsubscribed", unsubscribed); Notify(); }
        if (!IsSignedIn) { Remember(); return new UnsubscribeOutcome.Done(); }   // sample mode
        if (way.OneClick is { } oneClick)
        {
            try
            {
                using var response = await Http.Client.PostAsync(oneClick,
                    new StringContent("List-Unsubscribe=One-Click", System.Text.Encoding.UTF8, "application/x-www-form-urlencoded"));
                if (response.IsSuccessStatusCode) { Remember(); return new UnsubscribeOutcome.Done(); }
            }
            catch { }
        }
        string? problem = null;
        if (way.Mail is { } mail)
        {
            try
            {
                await EmailUnsubscribeAsync(mail, message);
                Remember();
                return new UnsubscribeOutcome.Done();
            }
            catch (Exception error) { problem = error.Message; }
        }
        if (way.Web is { } web) return new UnsubscribeOutcome.FinishOnPage(web);
        return new UnsubscribeOutcome.Failed(problem ?? "The sender's unsubscribe address didn't answer. Try the link at the bottom of their email.");
    }

    /// The email a list asks for (mailto:list-off@…?subject=unsubscribe), from the address its emails come to.
    async Task EmailUnsubscribeAsync(string mailto, Message message)
    {
        var rest = mailto["mailto:".Length..];
        var address = Uri.UnescapeDataString(rest.Split('?')[0]);
        if (address.Length == 0) throw new InvalidOperationException("The unsubscribe address is empty.");
        var query = rest.Contains('?') ? rest[(rest.IndexOf('?') + 1)..] : "";
        string? Field(string name) => query.Split('&').Select(p => p.Split('=', 2))
            .FirstOrDefault(p => p[0].Equals(name, StringComparison.OrdinalIgnoreCase) && p.Length == 2) is { } pair ? Uri.UnescapeDataString(pair[1]) : null;
        var me = Me(message);
        var raw = string.Join("\r\n",
            $"From: {FromHeader(me)}", $"To: {address}", $"Subject: {GmailApi.EncodeHeader(Field("subject") ?? "unsubscribe")}",
            $"Message-ID: {NewMessageID(me)}", "MIME-Version: 1.0", "Content-Type: text/plain; charset=UTF-8", "",
            Field("body") ?? "unsubscribe", "");
        await Gmail.SendRawAsync(raw, null, me.Email);
    }

    // Undo

    /// Something that's happened on screen but not yet in Gmail, until its time runs out.
    public sealed record Pending(Guid Id, string Title, DateTimeOffset Deadline, Func<Task> Perform, Action Undo);
    public List<Pending> PendingItems { get; } = [];
    readonly HashSet<string> hiddenIDs = [];

    void Queue(string title, Action perform, Action undo) => Queue(title, () => { perform(); return Task.CompletedTask; }, undo);

    void Queue(string title, Func<Task> perform, Action undo)
    {
        if (UndoSeconds <= 0) { _ = perform(); return; }
        var item = new Pending(Guid.NewGuid(), title, DateTimeOffset.Now.AddSeconds(UndoSeconds), perform, undo);
        PendingItems.Add(item);
        _ = Later();

        async Task Later()
        {
            await Task.Delay(TimeSpan.FromSeconds(UndoSeconds));
            await CompleteAsync(item.Id);
        }
    }

    async Task CompleteAsync(Guid id)
    {
        var index = PendingItems.FindIndex(p => p.Id == id);
        if (index < 0) return;   // undone, or already done
        var item = PendingItems[index];
        PendingItems.RemoveAt(index);
        Notify();
        await item.Perform();
        Notify();
    }

    public void Undo(Guid id)
    {
        var index = PendingItems.FindIndex(p => p.Id == id);
        if (index < 0) return;
        var item = PendingItems[index];
        PendingItems.RemoveAt(index);
        item.Undo();
        Notify();
    }

    /// Does everything waiting now (closing the window), so nothing's left undone.
    public async Task FlushPendingAsync()
    {
        while (PendingItems.Count > 0)
        {
            var item = PendingItems[0];
            PendingItems.RemoveAt(0);
            await item.Perform();
        }
        await SendWaitingChangesAsync();
    }

    // The inbox kept on this device

    static string CachePath => AppPaths.File("inbox.json");
    static readonly JsonSerializerOptions CacheOptions = new() { DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingNull };

    /// Saves the conversations' headers and the latest text (no designed HTML or attachments' contents, which are
    /// fetched again when you open one).
    void SaveCache()
    {
        if (!IsSignedIn) return;
        var light = Threads.Take(300).Select(thread => new MailThread
        {
            Id = thread.Id, Subject = thread.Subject, IsStarred = thread.IsStarred, IsUnread = thread.IsUnread,
            IsArchived = thread.IsArchived, Labels = thread.Labels,
            IsLoaded = thread.IsLoaded && !thread.Messages.Any(m => m.Html != null || m.Attachments.Any(a => a.Data != null)),
            Messages = thread.Messages.Select(m => new Message
            {
                Id = m.Id, From = m.From, To = m.To, Cc = m.Cc, Date = m.Date, Body = m.Body, IsFromMe = m.IsFromMe,
                Tracking = m.Tracking, Subject = m.Subject, MessageID = m.MessageID, HasAttachments = m.HasAttachments,
                Attachments = m.Attachments.Select(a => new MailAttachment
                {
                    Id = a.Id, MessageID = a.MessageID, Name = a.Name, Type = a.Type, Size = a.Size, ContentID = a.ContentID,
                }).ToList(),
            }).ToList(),
        }).ToList();
        var json = JsonSerializer.Serialize(light, CacheOptions);
        _ = Task.Run(() =>
        {
            try
            {
                File.WriteAllText(CachePath + ".tmp", json);
                File.Move(CachePath + ".tmp", CachePath, overwrite: true);
            }
            catch { }
        });
    }

    static List<MailThread> LoadCache()
    {
        try { return JsonSerializer.Deserialize<List<MailThread>>(File.ReadAllText(CachePath), CacheOptions) ?? []; }
        catch { return []; }
    }

    // Plumbing

    /// A change made here (the screen has already changed) for Gmail. It goes straight away; without a connection it
    /// waits, kept on the device, and goes in order once Gmail can be reached again, so nothing you did is lost.
    public sealed record Change(string Kind, string Id, string[]? Add = null, string[]? Remove = null)
    {
        public static Change Modify(string id, string[]? add = null, string[]? remove = null) => new("modify", id, add, remove);

        public Task ApplyAsync(MailHub gmail) => Kind switch
        {
            "modify" => gmail.ModifyAsync(Id, Add, Remove),
            "trash" => gmail.TrashAsync(Id),
            "untrash" => gmail.UntrashAsync(Id),
            "deleteForever" => gmail.DeleteForeverAsync(Id),
            "deleteDraft" => gmail.DeleteDraftAsync(Id),
            _ => Task.CompletedTask,
        };
    }

    readonly List<Change> waitingChanges = Settings.Get<List<Change>>("waitingChanges", []);
    bool sendingChanges;

    void Remote(Change change)
    {
        if (!IsSignedIn) return;
        waitingChanges.Add(change);
        Settings.Set("waitingChanges", waitingChanges);
        _ = SendWaitingChangesAsync();
    }

    /// Sends the waiting changes, in order. Without a connection (or when Gmail asks to slow down) they stay for the
    /// next try; one Gmail turns down is dropped with the reason shown. Returns whether they've all gone.
    public async Task<bool> SendWaitingChangesAsync()
    {
        if (!IsSignedIn) return true;
        while (sendingChanges) await Task.Delay(150);   // one sender at a time, in order
        sendingChanges = true;
        try
        {
            while (waitingChanges.Count > 0)
            {
                try { await waitingChanges[0].ApplyAsync(Gmail); }
                catch (Exception error) when (IsConnectionProblem(error) || error is GmailApi.BusyException)
                {
                    retrySoon = true;
                    Status = waitingChanges.Count == 1 ? "Offline: 1 change waiting for Gmail" : $"Offline: {waitingChanges.Count} changes waiting for Gmail";
                    Notify();
                    return false;
                }
                catch (Exception e) when (IsNotFound(e)) { /* already gone in Gmail */ }
                catch (Exception error) { Error = AccountError(waitingChanges[0].Id, error); Notify(); }
                waitingChanges.RemoveAt(0);
                Settings.Set("waitingChanges", waitingChanges);
            }
            return true;
        }
        finally { sendingChanges = false; }
    }
}

/// Dates as the Mac shows them.
public static class Format
{
    static CultureInfo Culture => CultureInfo.CurrentCulture;

    /// Newton-style list time: 9:41 today, Yesterday, Mon this week, else 12 Nov.
    public static string ListTime(DateTimeOffset date)
    {
        var local = date.LocalDateTime;
        if (local.Date == DateTime.Today) return local.ToString("t", Culture);
        if (local.Date == DateTime.Today.AddDays(-1)) return "Yesterday";
        if ((DateTime.Now - local).TotalDays < 7) return local.ToString("ddd", Culture);
        return local.ToString("d MMM", Culture);
    }

    /// The inbox's groups: Today, Yesterday, This Week, then by month.
    public static string Group(DateTimeOffset date)
    {
        var local = date.LocalDateTime;
        if (local.Date == DateTime.Today) return "Today";
        if (local.Date == DateTime.Today.AddDays(-1)) return "Yesterday";
        if ((DateTime.Now - local).TotalDays < 7) return "This Week";
        return local.Year == DateTime.Today.Year ? local.ToString("MMMM", Culture) : local.ToString("MMMM yyyy", Culture);
    }

    /// "30 Nov 2026 at 13:10".
    public static string Full(DateTimeOffset date) =>
        date.LocalDateTime.ToString("d MMM yyyy", Culture) + " at " + date.LocalDateTime.ToString("t", Culture);

    public static string Time(DateTimeOffset date) => date.LocalDateTime.ToString("t", Culture);

    public static string Size(long bytes) => bytes switch
    {
        < 1000 => $"{bytes} bytes",
        < 1_000_000 => $"{bytes / 1000.0:0} KB",
        _ => $"{bytes / 1_000_000.0:0.#} MB",
    };
}
