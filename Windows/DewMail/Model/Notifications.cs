using Microsoft.Windows.AppLifecycle;
using Microsoft.Windows.AppNotifications;
using Microsoft.Windows.AppNotifications.Builder;
using Microsoft.Windows.BadgeNotifications;

namespace DewMail.Model;

/// Windows notifications (the Mac's UNUserNotificationCenter): new mail, with buttons to archive, mark as read, delete
/// or reply right there; and opens and clicks on tracked emails. Clicking one opens that conversation, starting Dew Mail
/// if it isn't running. Plus the number on the taskbar icon.
public static class Notifications
{
    static bool registered;
    /// Called (on a background thread) with the conversation a clicked notification is about.
    public static event Action<string>? Opened;
    /// A button on a new-mail notification: what it was (mail.archive, mail.read, mail.delete, mail.reply), which
    /// conversation, and for a reply, what you wrote. Called on a background thread.
    public static event Action<string, string, string?>? Acted;

    public static void Register()
    {
        try
        {
            AppNotificationManager.Default.NotificationInvoked += (_, args) =>
            {
                if (!args.Arguments.TryGetValue("thread", out var thread)) return;
                if (args.Arguments.TryGetValue("action", out var action))
                    Acted?.Invoke(action, thread, args.UserInput.TryGetValue("reply", out var text) ? text : null);
                else Opened?.Invoke(thread);
            };
            var icon = Path.Combine(AppContext.BaseDirectory, "Assets", "DewMail.png");
            AppNotificationManager.Default.Register("Dew Mail", new Uri(icon));
            registered = true;
        }
        catch { /* notifications unavailable (an older Windows, or turned off): carry on without */ }
    }

    public static void Unregister()
    {
        if (registered) try { AppNotificationManager.Default.Unregister(); } catch { }
    }

    /// The conversation, if Dew Mail was started by clicking a notification (and the button, if one was pressed).
    public static (string Thread, string? Action, string? Text)? LaunchedFor()
    {
        try
        {
            if (AppInstance.GetCurrent().GetActivatedEventArgs() is { Kind: ExtendedActivationKind.AppNotification } args
                && args.Data is AppNotificationActivatedEventArgs note && note.Arguments.TryGetValue("thread", out var thread))
                return (thread, note.Arguments.TryGetValue("action", out var action) ? action : null,
                    note.UserInput.TryGetValue("reply", out var text) ? text : null);
        }
        catch { }
        return null;
    }

    // New mail

    /// The buttons that can go on a new-mail notification, in this order.
    public static readonly (string Id, string Title)[] Buttons =
        [("mail.archive", "Archive"), ("mail.delete", "Delete"), ("mail.read", "Mark as Read"), ("mail.reply", "Reply")];

    /// The ones chosen in Settings (Archive, Mark as Read and Reply to start with, as on the Mac).
    public static List<string> ChosenButtons
    {
        get => Settings.Get<List<string>>("notificationButtons", ["mail.archive", "mail.read", "mail.reply"]);
        set => Settings.Set("notificationButtons", value);
    }

    /// One new email: who from, the subject and a line of it, with the chosen buttons (Reply has a box to write in).
    public static void NewMail(MailThread thread, string? account = null)
    {
        if (!registered) return;
        var line = thread.Latest.Body.Replace("\r", "").Replace('\n', ' ');
        var builder = new AppNotificationBuilder()
            .AddArgument("thread", thread.Id)
            .AddText(thread.Correspondent.DisplayName)
            .AddText(thread.Subject)
            .AddText(line.Length > 200 ? line[..200] : line);
        if (account != null) builder.SetAttributionText(account);   // with several accounts, which one it came to
        var chosen = ChosenButtons;
        if (chosen.Contains("mail.reply")) builder.AddTextBox("reply", "Write a reply", "");
        foreach (var (id, title) in Buttons.Where(b => chosen.Contains(b.Id)))
        {
            var button = new AppNotificationButton(title).AddArgument("action", id).AddArgument("thread", thread.Id);
            if (id == "mail.reply") button.SetInputId("reply");
            builder.AddButton(button);
        }
        Show(builder, "mail", thread.Id);
    }

    /// "8 new emails": when more than a handful arrive at once.
    public static void Summary(int count, IEnumerable<string> names)
    {
        if (!registered) return;
        Show(new AppNotificationBuilder().AddArgument("thread", "").AddText($"{count} new emails")
            .AddText(string.Join(", ", names.Take(3)) + " and others"), "mail", "summary");
    }

    /// A reply from a notification that didn't go (it's back as a draft in Dew Mail).
    public static void Problem(string title, string body, string thread)
    {
        if (!registered) return;
        Show(new AppNotificationBuilder().AddArgument("thread", thread).AddText(title).AddText(body), "problem", thread);
    }

    static void Show(AppNotificationBuilder builder, string group, string tag)
    {
        try
        {
            var note = builder.BuildNotification();
            note.Group = group;
            note.Tag = tag.Length > 64 ? tag[..64] : tag;
            AppNotificationManager.Default.Show(note);
        }
        catch { }
    }

    /// Takes away new-mail notifications for conversations no longer waiting for you (read, archived or deleted here,
    /// in Gmail or on another device), so the notification centre only shows what still needs you.
    public static async Task TidyAsync(ISet<string> waiting)
    {
        if (!registered) return;
        try
        {
            foreach (var note in await AppNotificationManager.Default.GetAllAsync())
            {
                if (note.Group != "mail") continue;
                var gone = note.Tag == "summary" ? waiting.Count == 0 : !waiting.Contains(note.Tag);
                if (gone) await AppNotificationManager.Default.RemoveByTagAndGroupAsync(note.Tag, note.Group);
            }
        }
        catch { }
    }

    /// The number on Dew Mail's taskbar icon.
    public static void Badge(int count)
    {
        if (!registered) return;
        try
        {
            if (count > 0) BadgeNotificationManager.Current.SetBadgeAsCount((uint)count);
            else BadgeNotificationManager.Current.ClearBadge();
        }
        catch { }
    }

    // Read tracking

    /// "“Signed quote” to Sarah was just opened." The same words as the Mac's.
    public static void TrackingNews(MailThread thread, Message message, string kind)
    {
        if (!registered) return;
        var subject = string.IsNullOrEmpty(message.Subject) ? thread.Subject : message.Subject;
        var to = string.Join(", ", message.To.Select(p => p.DisplayName));
        var what = (string.IsNullOrEmpty(subject) ? "Your email" : $"“{subject}”") + (to.Length == 0 ? "" : $" to {to}");
        var body = kind == "clicked" ? $"{what}: someone clicked a link." : $"{what} was just opened.";
        Show(new AppNotificationBuilder().AddArgument("thread", thread.Id).AddText(kind == "clicked" ? "Link clicked" : "Opened").AddText(body),
            "tracking", message.Id + "." + kind);
    }
}
