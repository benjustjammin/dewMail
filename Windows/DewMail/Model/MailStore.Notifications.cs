using System.Text.RegularExpressions;

namespace DewMail.Model;

/// New-mail notifications and the taskbar number, ported from the Mac's MailStore.
public sealed partial class MailStore
{
    /// Settings: a notification for each new email (sender, subject, a line of it).
    public bool NotifyNewMail { get => Settings.Get("notifyNewMail", true); set => Settings.Set("notifyNewMail", value); }

    /// Settings: what the number on the taskbar icon counts: all unread in the inbox, or just new ones.
    public bool BadgeNewOnly { get => Settings.Get("badgeNewOnly", false); set { Settings.Set("badgeNewOnly", value); UpdateBadge(); } }
    /// Settings: no number on the taskbar icon at all.
    public bool ShowBadge { get => Settings.Get("showBadge", true); set { Settings.Set("showBadge", value); UpdateBadge(); } }

    /// When you last had Dew Mail in front: "new" means unread emails that arrived after this.
    DateTimeOffset lastLooked = Settings.Get<DateTimeOffset?>("lastLooked", null) ?? DateTimeOffset.Now;

    /// You're looking at the app: everything here so far is no longer new.
    public void LookedAtInbox()
    {
        lastLooked = DateTimeOffset.Now;
        Settings.Set("lastLooked", lastLooked);
        UpdateBadge();
    }

    /// Puts the count on the taskbar icon (all unread, or just the ones that arrived since you last looked).
    public void UpdateBadge()
    {
        if (!IsSignedIn) return;
        // Muted (and blocked) senders don't count.
        // Every account's, whichever is on screen.
        var inbox = Threads.Where(t => IsInInbox(t) && !hiddenIDs.Contains(t.Id) && t.IsUnread && !IsQuiet(t));
        if (BadgeNewOnly) inbox = inbox.Where(t => t.Date > lastLooked);
        Notifications.Badge(ShowBadge ? inbox.Select(t => t.Id).Distinct().Count() : 0);
    }

    /// Notifies about unread inbox emails newer than the last ones this PC told you about (the first time, it just takes
    /// note). More than a handful at once become one summary.
    void AnnounceNewMail()
    {
        var seen = Settings.Get("mailSeenUpTo", 0.0);
        var inbox = Threads.Where(t => !t.IsArchived && !hiddenIDs.Contains(t.Id)).ToList();
        var newest = inbox.Count > 0 ? inbox.Max(t => t.Latest.Date.ToUnixTimeMilliseconds() / 1000.0) : DateTimeOffset.Now.ToUnixTimeSeconds();
        Settings.Set("mailSeenUpTo", Math.Max(seen, newest));
        if (seen <= 0 || !NotifyNewMail) return;
        var fresh = inbox.Where(t => t.IsUnread && !t.Latest.IsFromMe && t.Latest.Date.ToUnixTimeMilliseconds() / 1000.0 > seen && !IsQuiet(t))
            .OrderByDescending(t => t.Date).ToList();
        if (fresh.Count == 0) return;
        if (fresh.Count > 5) Notifications.Summary(fresh.Count, fresh.Select(t => t.Correspondent.DisplayName));
        else foreach (var thread in fresh) Notifications.NewMail(thread, HasSeveralAccounts ? AccountName(MailAccount.Key(thread.Id)) : null);
    }

    bool tidying;

    /// Takes away notifications for conversations you've since dealt with, and updates the taskbar number. Run (at most
    /// every couple of seconds) whenever something changes.
    void Housekeeping()
    {
        if (tidying || !IsSignedIn) return;
        tidying = true;
        _ = Later();

        async Task Later()
        {
            await Task.Delay(2000);
            tidying = false;
            var waiting = Threads.Where(t => t.IsUnread && !t.IsArchived && !hiddenIDs.Contains(t.Id)).Select(t => t.Id).ToHashSet();
            await Notifications.TidyAsync(waiting);
            UpdateBadge();
        }
    }

    /// A button on a new-mail notification: done here and sent to Gmail straight away.
    public async Task HandleNotificationAsync(string action, string id, string? text)
    {
        if (!IsSignedIn) return;
        if (Find(id) == null) try { await FetchAsync([id]); } catch { }   // the notification came before the email did
        if (Find(id) is not { } thread) return;
        switch (action)
        {
            case "mail.read":
                thread.IsUnread = false;
                Remote(Change.Modify(id, remove: ["UNREAD"]));
                break;
            case "mail.archive":
                var alsoRead = MarkReadOnArchive;
                if (thread.Labels.Contains("SENT") || thread.Latest.IsFromMe) MarkDone(thread);
                thread.IsArchived = true; thread.IsStarred = false; thread.Labels.Remove("INBOX");
                if (alsoRead) thread.IsUnread = false;
                Remote(Change.Modify(id, remove: alsoRead ? ["INBOX", "STARRED", "UNREAD"] : ["INBOX", "STARRED"]));
                break;
            case "mail.delete":
                thread.Labels.Add("TRASH"); thread.Labels.Remove("INBOX"); thread.IsArchived = true;
                Remote(new Change("trash", id));
                break;
            case "mail.reply":
                var words = (text ?? "").Trim();
                if (words.Length == 0) return;
                await LoadAsync(id);   // the full email, for the quote underneath and the reply's threading
                if (Find(id) is not { } full) return;
                var draft = NewDraft(full, false, null);
                draft.Text = words;
                draft.BodyHtml = string.Join("", words.Replace("\r\n", "\n").Split('\n')
                    .Select(l => l.Length == 0 ? "<div><br></div>" : $"<div>{Composer.Escape(l)}</div>"));
                draft.Links = Regex.Matches(words, @"https?://\S+").Select(m => m.Value.TrimEnd('.', ',', ')')).Distinct().ToList();
                if (await DeliverAsync(draft) is { } problem)
                {
                    // Nothing's lost: it comes back as a draft to finish in the app.
                    Restore(draft);
                    Notifications.Problem("Your reply wasn't sent", problem, id);
                    return;
                }
                full.IsUnread = false;
                Remote(Change.Modify(id, remove: ["UNREAD"]));
                break;
        }
        await SendWaitingChangesAsync();
        SaveCache();
        Notify();
    }
}
