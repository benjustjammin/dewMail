using System.Diagnostics;
using System.Text.RegularExpressions;
using DewMail.Model;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Documents;
using Microsoft.UI.Xaml.Media;
using Windows.Storage.Pickers;
using Windows.System;

namespace DewMail.Views;

/// The open conversation: the actions (with their keys), the subject, and each email on its card. The newest is open;
/// earlier ones are folded to a line (click to open). Quoted history hides behind •••. Beside the list, or popped out
/// into its own window (just the newest email there, as on the Mac). Ported from ThreadView.swift.
///
/// Cards are only rebuilt when something on them changed, so emails (each a WebView2) don't reload on every refresh.
public sealed class ConversationView
{
    readonly MailStore store;
    readonly Func<string?> threadID;
    readonly bool inWindow;
    readonly Action close;
    /// Opens a conversation in its own window (beside the list only).
    public Action<string>? PopOut { get; set; }
    /// Opens one email (from anywhere in the conversation) in its own window.
    public Action<string, string>? PopOutMessage { get; set; }
    /// In its own window: the email it shows (one picked from further up), or null for the newest.
    readonly string? windowMessage;

    public ScrollViewer Root { get; }
    readonly StackPanel content;
    readonly Border header = new();
    readonly StackPanel cards = new() { Spacing = 10 };
    readonly Border footer = new();

    // What's shown, per conversation (reset when another opens).
    string? shownThread;
    readonly HashSet<string> expanded = [], showQuoted = [], showDetails = [], originalColors = [];
    readonly Dictionary<string, bool> allowImages = [];
    readonly Dictionary<string, string> filled = [];   // emails with their inline pictures put in
    readonly HashSet<string> filling = [];
    readonly Dictionary<string, FileState> files = [];
    readonly HashSet<string> answering = [];
    readonly HashSet<string> unsubscribing = [];
    readonly Dictionary<string, (string Signature, FrameworkElement Card, HtmlMessage? Html)> built = [];

    sealed class FileState
    {
        public HashSet<string> Loading { get; } = [];
        public List<string> Saved { get; set; } = [];
        public string? Problem { get; set; }
    }

    public ConversationView(MailStore store, Func<string?> threadID, bool inWindow, Action close, string? windowMessage = null)
    {
        this.windowMessage = windowMessage;
        this.store = store;
        this.threadID = threadID;
        this.inWindow = inWindow;
        this.close = close;
        content = new StackPanel { Spacing = 10, Padding = new Thickness(22, 16, 22, 24) };   // fills the pane: no strips either side
        content.Children.Add(header);
        content.Children.Add(cards);
        content.Children.Add(footer);
        Root = new ScrollViewer
        {
            Content = content,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
        };
        // Narrow or wide enough for the buttons' words: redrawn when that changes.
        Root.SizeChanged += (_, e) => { if (Roomy(e.NewSize.Width) != Roomy(e.PreviousSize.Width)) Render(); };
    }

    // The buttons' words when there's room for all of them (Reply, Reply All, Forward, Archive, Star, Unread, Delete, keys).
    static bool Roomy(double width) => width == 0 || width >= 900;
    string? Words(string title) => Roomy(Root.ActualWidth) ? title : null;

    /// With the pane dragged to a width of its own, the email fills it; otherwise it keeps to a comfortable reading width.

    void ScrollBy(double delta) => Root.ChangeView(null, Math.Max(0, Root.VerticalOffset + delta), null, disableAnimation: true);

    public void Render()
    {
        var thread = threadID() is { } id ? store.Find(id) : null;
        if (thread == null || shownThread != thread.Id) Reset(thread?.Id);
        if (thread == null) { header.Child = null; footer.Child = null; return; }

        header.Child = Header(thread);
        var messages = inWindow ? [thread.Messages.FirstOrDefault(m => m.Id == windowMessage) ?? thread.Latest] : store.NewestFirst ? thread.Messages.AsEnumerable().Reverse().ToList() : thread.Messages;
        var wanted = new List<FrameworkElement>();
        var keep = new HashSet<string>();
        foreach (var message in messages)
        {
            var open = inWindow || message.Id == thread.Latest.Id || expanded.Contains(message.Id);   // alone in a window: always open
            var signature = Signature(message, open);
            keep.Add(message.Id);
            if (built.TryGetValue(message.Id, out var existing) && existing.Signature == signature)
            {
                wanted.Add(existing.Card);
                continue;
            }
            existing.Html?.Close();
            var (card, html) = Card(thread, message, open);
            built[message.Id] = (signature, card, html);
            wanted.Add(card);
        }
        foreach (var gone in built.Keys.Where(k => !keep.Contains(k)).ToList())
        {
            built[gone].Html?.Close();
            built.Remove(gone);
        }
        Place(wanted);
        footer.Child = thread.IsLoaded ? null : new ProgressRing { IsActive = true, Width = 18, Height = 18, Margin = new Thickness(8) };
    }

    /// Puts the cards in order, leaving the ones already in place where they are (moving a WebView2 reloads it).
    void Place(List<FrameworkElement> wanted)
    {
        var children = cards.Children;
        for (var i = 0; i < wanted.Count; i++)
        {
            if (i < children.Count && ReferenceEquals(children[i], wanted[i])) continue;
            var elsewhere = children.IndexOf(wanted[i]);
            if (elsewhere >= 0) children.RemoveAt(elsewhere);   // moved (newest-first switched): has to reload
            if (i < children.Count) children[i] = wanted[i]; else children.Add(wanted[i]);
        }
        while (children.Count > wanted.Count) children.RemoveAt(children.Count - 1);
    }

    /// Lets go of everything (its window has closed): the emails' browsers are freed.
    public void Release()
    {
        Reset(null);
        header.Child = null;
        footer.Child = null;
    }

    void Reset(string? id)
    {
        shownThread = id;
        foreach (var entry in built.Values) entry.Html?.Close();
        built.Clear();
        cards.Children.Clear();
        expanded.Clear(); showQuoted.Clear(); showDetails.Clear(); originalColors.Clear(); allowImages.Clear();
        filled.Clear(); filling.Clear(); files.Clear(); answering.Clear(); unsubscribing.Clear();
        Root.ChangeView(null, 0, null, disableAnimation: true);
    }

    /// Everything a card shows: when this changes, the card is rebuilt.
    string Signature(Message m, bool open)
    {
        var f = files.GetValueOrDefault(m.Id);
        var invite = m.Calendar != null ? Invite.Parse(m.Calendar) : null;
        return string.Join("|", open, m.Html?.Length, m.Body.Length, m.Attachments.Count, showQuoted.Contains(m.Id), showDetails.Contains(m.Id),
            allowImages.GetValueOrDefault(m.Id, store.LoadImages), originalColors.Contains(m.Id), Theme.IsDark, store.BlockTrackers,
            filled.ContainsKey(m.Id), f == null ? "" : $"{string.Join(",", f.Loading)}/{f.Saved.Count}/{f.Problem}",
            invite == null ? "" : $"{store.AnswerFor(invite)}/{answering.Contains(m.Id)}", store.IsUnsubscribed(m), unsubscribing.Contains(m.Id),
            m.Tracking?.Status, m.Tracking?.Events?.Count, m.Tracking?.Opens, TextScale.Factor);
    }

    // The top: actions and subject

    FrameworkElement Header(MailThread thread)
    {
        var stack = new StackPanel { Spacing = 10 };
        var row = new Grid { Margin = new Thickness(0, 0, 0, 4) };
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var keys = store.ShowKeyHints;
        var buttons = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
        buttons.Children.Add(Parts.Capsule(Glyphs.Reply, Words("Reply"), keys ? "R" : null, () => store.Compose(thread), "Reply (R)"));
        if (store.CanReplyAll(thread))
            buttons.Children.Add(Parts.Capsule(Glyphs.ReplyAll, Words("Reply All"), keys ? "A" : null, () => store.Compose(thread, all: true), "Reply All (A)"));
        buttons.Children.Add(Parts.Capsule(Glyphs.Forward, Words("Forward"), keys ? "F" : null, () => _ = store.ForwardAsync(thread), "Forward (F)"));
        var (archive, archiveGlyph) = store.ArchiveLabel(thread);
        buttons.Children.Add(Parts.Capsule(archiveGlyph, Words(archive), keys ? "E" : null, () => store.Archive(thread.Id), $"{archive} (E)"));
        var star = thread.IsStarred ? "Unstar" : "Star";
        buttons.Children.Add(Parts.Capsule(thread.IsStarred ? Glyphs.StarFill : Glyphs.Star, Words(star), keys ? "S" : null, () => store.ToggleStar(thread.Id), $"{star} (S)"));
        buttons.Children.Add(Parts.Capsule(Glyphs.Unread, Words("Unread"), keys ? "U" : null, () => store.MarkUnread(thread.Id), "Mark as unread (U)"));
        var delete = store.DeleteLabel(thread);
        buttons.Children.Add(Parts.Capsule(Glyphs.Delete, Words(delete), keys ? "Del" : null, () => store.Delete(thread.Id), $"{delete} (Del)"));
        row.Children.Add(new ScrollViewer
        {
            Content = buttons, HorizontalScrollBarVisibility = ScrollBarVisibility.Hidden, HorizontalScrollMode = ScrollMode.Enabled,
            VerticalScrollMode = ScrollMode.Disabled,
        });
        var end = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 2, VerticalAlignment = VerticalAlignment.Center };
        if (!inWindow && PopOut is { } popOut)
            end.Children.Add(Parts.IconButton("", "Open in its own window", () => popOut(thread.Id), 28, 12.5));
        var closeRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 5 };
        closeRow.Children.Add(Theme.Icon(Glyphs.Close, 12, Theme.Secondary));
        if (keys) closeRow.Children.Add(Parts.KeyHint("Esc"));
        end.Children.Add(Parts.Plain(new Border { Padding = new Thickness(6, 5, 2, 5), Child = closeRow, Background = Theme.Transparent },
            close, "Close (Esc)"));
        Grid.SetColumn(end, 1);
        row.Children.Add(end);
        stack.Children.Add(row);

        var subjectRow = new Grid { Margin = new Thickness(0, 0, 0, 2) };
        subjectRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        subjectRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        subjectRow.Children.Add(new TextBlock
        {
            Text = thread.Subject, FontSize = Theme.Size(20), FontWeight = FontWeights.SemiBold, FontFamily = Theme.Display,
            Foreground = Theme.Primary, TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true, CharacterSpacing = -5,
        });
        if (thread.IsStarred)
        {
            var icon = Theme.Icon(Glyphs.StarFill, 14, Theme.Orange);
            icon.VerticalAlignment = VerticalAlignment.Top;
            icon.Margin = new Thickness(8, 6, 0, 0);
            Grid.SetColumn(icon, 1);
            subjectRow.Children.Add(icon);
        }
        stack.Children.Add(subjectRow);
        // A reply you started (here or in Gmail), at the top so it isn't missed: carry on writing it.
        if (!inWindow)
        {
            foreach (var item in store.ScheduledIn(thread.Id)) stack.Children.Add(ScheduledCard(item));
            if (store.Draft?.ReplyTo?.Id != thread.Id)
                foreach (var draft in store.DraftsIn(thread.Id)) stack.Children.Add(DraftCard(draft));
        }
        return stack;
    }

    /// A draft in the conversation: what it says so far, and a pencil to carry on.
    FrameworkElement DraftCard(DraftSummary draft)
    {
        var grid = new Grid { ColumnSpacing = 10 };
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(28) });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var icon = Theme.Icon(Glyphs.Document, 14, new SolidColorBrush(Theme.WithOpacity(Theme.Red.Color, 0.8)));
        icon.VerticalAlignment = VerticalAlignment.Top;
        grid.Children.Add(icon);
        var words = new StackPanel { Spacing = 2 };
        var top = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
        top.Children.Add(Theme.Label("Draft", 13, FontWeights.SemiBold, new SolidColorBrush(Theme.WithOpacity(Theme.Red.Color, 0.85))));
        top.Children.Add(Theme.Label(Format.ListTime(draft.Date), 11, color: Theme.Secondary));
        words.Children.Add(top);
        var snippet = Theme.Label(draft.Snippet.Length == 0 ? "(Nothing written yet)" : draft.Snippet, 12.5, color: Theme.Secondary);
        snippet.TextWrapping = TextWrapping.Wrap;
        snippet.MaxLines = 2;
        words.Children.Add(snippet);
        Grid.SetColumn(words, 1);
        grid.Children.Add(words);
        var pencil = new Border { Width = 30, Height = 30, CornerRadius = new CornerRadius(15), Background = Theme.Background, Child = Theme.Icon(Glyphs.Compose, 13) };
        ((FontIcon)pencil.Child).HorizontalAlignment = HorizontalAlignment.Center;
        ToolTipService.SetToolTip(pencil, "Carry on writing");
        Grid.SetColumn(pencil, 2);
        grid.Children.Add(pencil);
        var card = new Border
        {
            Padding = new Thickness(14), CornerRadius = new CornerRadius(14), Background = Theme.Card, Child = grid,
            BorderBrush = new SolidColorBrush(Theme.WithOpacity(Theme.Red.Color, 0.3)), BorderThickness = new Thickness(1),
        };
        var menu = new MenuFlyout();
        var delete = new MenuFlyoutItem { Text = "Delete Draft", Icon = new FontIcon { Glyph = Glyphs.Delete } };
        delete.Click += (_, _) => store.DeleteGmailDraft(draft.Id);
        menu.Items.Add(delete);
        card.ContextFlyout = menu;
        return Parts.Plain(card, () => _ = store.OpenDraftAsync(draft));
    }

    /// A reply waiting to go at a set time: when, and who to; Send Now or Cancel. Blue, where a draft is red.
    FrameworkElement ScheduledCard(ScheduledEmail item)
    {
        var grid = new Grid { ColumnSpacing = 10 };
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(28) });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var icon = Theme.Icon(Glyphs.Clock, 14, Theme.Blue);
        icon.VerticalAlignment = VerticalAlignment.Top;
        grid.Children.Add(icon);
        var words = new StackPanel { Spacing = 2 };
        var top = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
        top.Children.Add(Theme.Label("Scheduled", 13, FontWeights.SemiBold, Theme.Blue));
        top.Children.Add(Theme.Label("sends " + item.SendAt.LocalDateTime.ToString("ddd d MMM") + " at " + Format.Time(item.SendAt), 11, color: Theme.Secondary));
        words.Children.Add(top);
        words.Children.Add(Theme.Label("To " + MailStore.Names(item.To), 12.5, color: Theme.Secondary));
        Grid.SetColumn(words, 1);
        grid.Children.Add(words);
        var more = new Border { Width = 30, Height = 30, CornerRadius = new CornerRadius(15), Background = Theme.Background, Child = Theme.Icon(Glyphs.More, 13) };
        ((FontIcon)more.Child).HorizontalAlignment = HorizontalAlignment.Center;
        var button = Parts.Plain(more, () => { });
        button.Flyout = ScheduledMenu(store, item);
        Grid.SetColumn(button, 2);
        grid.Children.Add(button);
        return new Border
        {
            Padding = new Thickness(14), CornerRadius = new CornerRadius(14), Background = Theme.Card, Child = grid,
            BorderBrush = new SolidColorBrush(Theme.WithOpacity(Theme.BlueColor, 0.35)), BorderThickness = new Thickness(1),
        };
    }

    public static MenuFlyout ScheduledMenu(MailStore store, ScheduledEmail item)
    {
        var menu = new MenuFlyout();
        var now = new MenuFlyoutItem { Text = "Send Now", Icon = new FontIcon { Glyph = "" } };
        now.Click += (_, _) => store.SendScheduledNow(item.Id);
        var cancel = new MenuFlyoutItem { Text = "Cancel Sending", Icon = new FontIcon { Glyph = Glyphs.Close } };
        cancel.Click += (_, _) => store.CancelScheduled(item.Id);
        menu.Items.Add(now);
        menu.Items.Add(cancel);
        return menu;
    }

    // A card

    /// One message on its card. Folded: who, a line of it, when. Open: who it's to, the email (HTML as designed, with
    /// trackers taken out), its files, and on what you sent, the read status.
    (FrameworkElement, HtmlMessage?) Card(MailThread thread, Message message, bool open)
    {
        HtmlMessage? html = null;
        var stack = new StackPanel { Spacing = 10 };
        var head = new Grid { ColumnSpacing = 10, Background = Theme.Transparent };
        head.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        head.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        head.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var avatar = Parts.Avatar(message.From, 28);
        avatar.VerticalAlignment = VerticalAlignment.Center;
        head.Children.Add(avatar);

        var who = new StackPanel { Spacing = 1, VerticalAlignment = VerticalAlignment.Center };
        var nameRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
        nameRow.Children.Add(Theme.Label(message.IsFromMe ? "You" : message.From.DisplayName, 13, FontWeights.SemiBold));
        if (message.Tracking is { } tracking) nameRow.Children.Add(Parts.ReadDrop(tracking));
        who.Children.Add(nameRow);
        if (open)
        {
            // "to Sarah, Tom ⌄": click for who exactly, and when.
            var line = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4 };
            line.Children.Add(Theme.Label("to " + string.Join(", ", message.To.Concat(message.Cc ?? []).Select(p => p.DisplayName)), 11.5,
                color: Theme.Secondary));
            line.Children.Add(Theme.Icon(showDetails.Contains(message.Id) ? "" : "", 8, Theme.Secondary));
            var toggle = Parts.Plain(line, () => { Toggle(showDetails, message.Id); Render(); },
                showDetails.Contains(message.Id) ? "Hide details" : "Show who it's from and to, and when");
            toggle.HorizontalAlignment = HorizontalAlignment.Left;
            who.Children.Add(toggle);
        }
        // Folded: the start of it on one line (every run of spaces and line breaks, \r included, as one space).
        else who.Children.Add(Theme.Label(Regex.Replace(message.Body.Length > 400 ? message.Body[..400] : message.Body, @"\s+", " ").Trim(), 11.5, color: Theme.Secondary));
        Grid.SetColumn(who, 1);
        head.Children.Add(who);

        var trailing = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 10, VerticalAlignment = VerticalAlignment.Center };
        if (open && !message.IsFromMe && message.Unsubscribe != null) trailing.Children.Add(UnsubscribeButton(thread, message));
        if (open && !inWindow) trailing.Children.Add(ReplyMenu(thread, message));
        // Just this email, on its own window (not in a window already).
        if (open && !inWindow && PopOutMessage is { } popOutMessage)
            trailing.Children.Add(Parts.IconButton("\uE8A7", "Open this email in its own window", () => popOutMessage(thread.Id, message.Id), 22, 10.5));
        trailing.Children.Add(Theme.Label(Format.Full(message.Date), 11, color: Theme.Secondary));
        // An earlier email, open: its header folds it (the chevron says so); clicking in the email itself doesn't.
        if (open && !inWindow && message.Id != thread.Latest.Id)
        {
            var fold = Theme.Icon("\uE70E", 10, Theme.Tertiary);
            ToolTipService.SetToolTip(fold, "Fold this email");
            trailing.Children.Add(fold);
        }
        Grid.SetColumn(trailing, 2);
        head.Children.Add(trailing);
        stack.Children.Add(head);

        if (open)
        {
            if (showDetails.Contains(message.Id)) stack.Children.Add(Details(message));
            if (!message.IsFromMe && message.Calendar != null && Invite.Parse(message.Calendar) is { } invite)
                stack.Children.Add(InviteCard(invite, message));
            var inline = InlineIDs(message);
            if (message.Html is { } source)
            {
                var (clean, removed) = TrackerFilter.Clean(Emoji.Fix(source), store.BlockTrackers, store.TrackHost);
                var page = filled.GetValueOrDefault(message.Id) ?? clean;
                if (inline.Count > 0 && !filled.ContainsKey(message.Id)) _ = FillInlineAsync(message, clean);
                var images = allowImages.GetValueOrDefault(message.Id, store.LoadImages);
                var quoted = QuoteTrimmer.HasQuote(source, message.Subject);
                if (ImageBar(message, page, images, removed) is { } bar) stack.Children.Add(bar);
                html = new HtmlMessage(ScrollBy);
                html.Load(page, images, quoted && !showQuoted.Contains(message.Id), Theme.IsDark, originalColors.Contains(message.Id));
                stack.Children.Add(html.View);
                if (quoted) stack.Children.Add(QuoteToggle(message));
            }
            else
            {
                var (main, trimmed) = QuoteTrimmer.Split(message.Body, message.Subject);
                stack.Children.Add(Body(showQuoted.Contains(message.Id) || !trimmed ? message.Body : main));
                if (trimmed) stack.Children.Add(QuoteToggle(message));
            }
            var shown = message.Attachments.Where(a => a.ContentID == null || !inline.Contains(a.ContentID)).ToList();
            if (shown.Count > 0) stack.Children.Add(Attachments(message, shown));
            if (message.Tracking is { Status: >= TrackStatus.Delivered } sentTracking) stack.Children.Add(TrackingPill(sentTracking));
        }

        var card = new Border
        {
            Background = Theme.Card, CornerRadius = new CornerRadius(14), Padding = new Thickness(14),
            BorderBrush = Theme.CardEdge, BorderThickness = new Thickness(1), Child = stack,
        };
        if (message.Id != thread.Latest.Id && !inWindow)
        {
            // Earlier emails fold and unfold from their header (not the text, so it can still be selected).
            head.Tapped += (_, e) =>
            {
                if (e.OriginalSource is DependencyObject source && IsInButton(source, head)) return;
                Toggle(expanded, message.Id);
                Render();
            };
            if (!open) card.Tapped += (_, _) => { expanded.Add(message.Id); Render(); };
        }
        return (card, html);
    }

    /// On each open email: reply to that one (its sender, and it's what's quoted); the menu adds Reply All when it went
    /// to others too. Earlier emails can have had more people on them than the newest.
    FrameworkElement ReplyMenu(MailThread thread, Message message)
    {
        var all = store.CanReplyAll(thread, message);
        var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 2 };
        row.Children.Add(Theme.Icon(all ? Glyphs.ReplyAll : Glyphs.Reply, 11.5, Theme.Secondary));
        // Someone else's email: the menu also has Mute and Block for its sender.
        if (!all && message.IsFromMe) return Parts.Plain(row, () => store.Compose(thread, message: message), "Reply to this email");
        row.Children.Add(Theme.Icon("", 7, Theme.Secondary));
        var button = Parts.Plain(row, () => { }, all ? "Reply to this email, or everyone on it" : "Reply to this email, and more");
        var menu = new MenuFlyout();
        menu.Opening += (_, _) =>
        {
            menu.Items.Clear();
            var reply = new MenuFlyoutItem { Text = "Reply", Icon = new FontIcon { Glyph = Glyphs.Reply } };
            reply.Click += (_, _) => store.Compose(thread, message: message);
            menu.Items.Add(reply);
            if (all)
            {
                var everyone = new MenuFlyoutItem { Text = "Reply All", Icon = new FontIcon { Glyph = Glyphs.ReplyAll } };
                everyone.Click += (_, _) => store.Compose(thread, all: true, message: message);
                menu.Items.Add(everyone);
            }
            if (!message.IsFromMe)
            {
                menu.Items.Add(new MenuFlyoutSeparator());
                SenderMenu.Add(menu, store, message.From, () => Root.XamlRoot);
            }
        };
        button.Flyout = menu;
        return button;
    }

    static bool IsInButton(DependencyObject element, DependencyObject stop)
    {
        for (var node = element; node != null && node != stop; node = VisualTreeHelper.GetParent(node))
            if (node is Button) return true;
        return false;
    }

    static void Toggle(HashSet<string> set, string id)
    {
        if (!set.Add(id)) set.Remove(id);
    }

    /// The full header: who it's from, to, copied in, and the exact date.
    FrameworkElement Details(Message message)
    {
        var grid = new Grid { ColumnSpacing = 10, RowSpacing = 4, Padding = new Thickness(10), CornerRadius = new CornerRadius(9),
            Background = new SolidColorBrush(Theme.WithOpacity(Theme.BackgroundColor, 0.7)) };
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        var rows = new List<(string, IEnumerable<string>)>
        {
            ("From", [Address(message.From)]),
            ("To", message.To.Select(Address)),
        };
        if (message.Cc is { Count: > 0 } cc) rows.Add(("Cc", cc.Select(Address)));
        rows.Add(("Date", [message.Date.LocalDateTime.ToString("F")]));
        for (var i = 0; i < rows.Count; i++)
        {
            grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            var label = Theme.Label(rows[i].Item1, 11.5, color: Theme.Secondary);
            label.HorizontalAlignment = HorizontalAlignment.Right;
            label.VerticalAlignment = VerticalAlignment.Top;
            Grid.SetRow(label, i);
            grid.Children.Add(label);
            var values = new TextBlock
            {
                Text = string.Join("\n", rows[i].Item2), FontSize = Theme.Size(12), FontFamily = Theme.Text, Foreground = Theme.Primary,
                IsTextSelectionEnabled = true, TextWrapping = TextWrapping.Wrap,
            };
            Grid.SetRow(values, i);
            Grid.SetColumn(values, 1);
            grid.Children.Add(values);
        }
        return grid;
    }

    static string Address(Person p) => p.Name.Length == 0 ? p.Email : $"{p.Name}  <{p.Email}>";

    /// Gmail's "•••": shows or hides the earlier emails quoted underneath this one.
    FrameworkElement QuoteToggle(Message message)
    {
        var shown = showQuoted.Contains(message.Id);
        var dots = new Border
        {
            Background = shown ? Theme.PrimaryFaded(0.12) : Theme.PrimaryFaded(0.07), CornerRadius = new CornerRadius(9),
            Width = 34, Height = 18, Child = Theme.Icon(Glyphs.More, 11, Theme.Secondary),
        };
        ((FontIcon)dots.Child).HorizontalAlignment = HorizontalAlignment.Center;
        var button = Parts.Plain(dots, () => { Toggle(showQuoted, message.Id); Render(); },
            shown ? "Hide the earlier emails" : "Show the earlier emails quoted here");
        button.HorizontalAlignment = HorizontalAlignment.Left;
        return button;
    }

    /// Pictures that appear inside the email (so they aren't listed again as attachments).
    static HashSet<string> InlineIDs(Message message) =>
        message.Html is not { } html ? []
            : message.Attachments.Select(a => a.ContentID).OfType<string>()
                .Where(cid => html.Contains("cid:" + cid, StringComparison.OrdinalIgnoreCase)).ToHashSet();

    /// Fills in the pictures sent with the email (logos in signatures, photos pasted in).
    async Task FillInlineAsync(Message message, string page)
    {
        if (!filling.Add(message.Id)) return;
        var thread = shownThread;
        foreach (var (cid, url) in await store.InlineImagesAsync(message, page))
            page = Regex.Replace(page, "cid:" + Regex.Escape(cid), url.Replace("$", "$$"), RegexOptions.IgnoreCase);
        if (shownThread != thread) return;
        filled[message.Id] = page;
        Render();
    }

    /// Images: hidden (with Load images) or shown (with Hide images), Original colours in dark mode, and how many
    /// trackers were taken out.
    FrameworkElement? ImageBar(Message message, string page, bool images, int removed)
    {
        var hasRemote = Regex.IsMatch(page, "<img[^>]+src=[\"']?(https?:)?//", RegexOptions.IgnoreCase);
        var colors = Theme.IsDark && HtmlMessage.HasOwnColors(page);
        if (!hasRemote && removed == 0 && !colors) return null;
        var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 14 };
        if (hasRemote)
            row.Children.Add(LinkButton(images ? "" : "", images ? "Hide images" : "Images are hidden. Load images",
                () => { allowImages[message.Id] = !images; Render(); }));
        if (colors)
        {
            var original = originalColors.Contains(message.Id);
            row.Children.Add(LinkButton("", original ? "Dark colours" : "Original colours",
                () => { Toggle(originalColors, message.Id); Render(); },
                original ? "Turn this email's colours dark" : "Show this email in the sender's own colours"));
        }
        if (removed > 0)
        {
            var blocked = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 5 };
            blocked.Children.Add(Theme.Icon("", 11, Theme.Secondary));
            blocked.Children.Add(Theme.Label($"{removed} tracker{(removed == 1 ? "" : "s")} blocked", 11, color: Theme.Secondary));
            ToolTipService.SetToolTip(blocked, "Images senders use to see when you've opened their email were taken out (Settings → Privacy).");
            row.Children.Add(blocked);
        }
        return row;
    }

    static Button LinkButton(string glyph, string text, Action action, string? tooltip = null)
    {
        var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 5 };
        row.Children.Add(Theme.Icon(glyph, 11, Theme.Blue));
        row.Children.Add(Theme.Label(text, 11, FontWeights.Medium, Theme.Blue));
        return Parts.Plain(row, action, tooltip);
    }

    static readonly Regex Detect = new(
        @"(?<url>\b(?:https?://|www\.)[^\s<>""]*[^\s<>"".,;:!?)\]])|(?<mail>\b[\w.%+\-]+@[\w\-]+(?:\.[\w\-]+)+\b)|(?<phone>(?<![\w/])\+?\d[\d \-()]{7,}\d(?![\w/]))",
        RegexOptions.Compiled);

    /// Plain-text email, selectable, with its web links, email addresses and phone numbers clickable.
    static FrameworkElement Body(string text)
    {
        var block = new RichTextBlock
        {
            FontFamily = Theme.Text, FontSize = Theme.Size(14), Foreground = Theme.Primary, IsTextSelectionEnabled = true,
            TextWrapping = TextWrapping.Wrap, LineHeight = Theme.Size(21),
        };
        var paragraph = new Paragraph();
        var last = 0;
        foreach (Match match in Detect.Matches(text))
        {
            string? target = null;
            if (match.Groups["url"].Success) target = match.Value.StartsWith("www.", StringComparison.OrdinalIgnoreCase) ? "https://" + match.Value : match.Value;
            else if (match.Groups["mail"].Success) target = "mailto:" + match.Value;
            else if (match.Value.Count(char.IsDigit) >= 9) target = "tel:" + new string(match.Value.Where(c => c == '+' || char.IsDigit(c)).ToArray());
            if (target == null || !Uri.TryCreate(target, UriKind.Absolute, out var uri)) continue;
            if (match.Index > last) paragraph.Inlines.Add(new Run { Text = text[last..match.Index] });
            var link = new Hyperlink { NavigateUri = uri, Foreground = Theme.Blue, UnderlineStyle = UnderlineStyle.None };
            link.Inlines.Add(new Run { Text = match.Value });
            paragraph.Inlines.Add(link);
            last = match.Index + match.Length;
        }
        if (last < text.Length) paragraph.Inlines.Add(new Run { Text = text[last..] });
        block.Blocks.Add(paragraph);
        return block;
    }

    /// "Opened 12:24 · 3 times" under a sent message; hover for the full timeline.
    static FrameworkElement TrackingPill(Tracking tracking)
    {
        var opened = tracking.Status >= TrackStatus.Opened;
        var color = opened ? Theme.Blue : Theme.Secondary;
        var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 5 };
        row.Children.Add(Parts.Drop(10, opened, Theme.Secondary));
        row.Children.Add(Theme.Label(Parts.Description(tracking), 11, FontWeights.Medium, color));
        var pill = new Border
        {
            Height = 22, Padding = new Thickness(9, 0, 9, 0), CornerRadius = new CornerRadius(11), HorizontalAlignment = HorizontalAlignment.Left,
            Background = new SolidColorBrush(Theme.WithOpacity(opened ? Theme.BlueColor : Theme.Primary.Color, 0.08)), Child = row,
        };
        ToolTipService.SetToolTip(pill, new ToolTip { Content = Parts.TrackingDetails(tracking), Padding = new Thickness(0), MaxWidth = 340 });
        return pill;
    }

    // Attachments

    /// The files that came with a message: click to open, the arrow downloads it; right-click for Save As.
    FrameworkElement Attachments(Message message, List<MailAttachment> attachments)
    {
        var state = files.TryGetValue(message.Id, out var s) ? s : files[message.Id] = new FileState();
        var stack = new StackPanel { Spacing = 6 };
        var flow = new FlowPanel();
        foreach (var file in attachments) flow.Children.Add(Chip(message, file, state));
        stack.Children.Add(flow);

        var below = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 12 };
        if (attachments.Count > 1) below.Children.Add(LinkButton(Glyphs.Download, "Download all", () => Download(message, attachments)));
        if (state.Saved.Count > 0)
        {
            var saved = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 5 };
            saved.Children.Add(Theme.Icon("", 11, Theme.Green));
            saved.Children.Add(Theme.Label("Saved to " + Model.Downloads.Name, 11, color: Theme.Green));
            below.Children.Add(saved);
            var first = state.Saved[0];
            below.Children.Add(LinkButton("", "Show in folder", () => Process.Start("explorer.exe", $"/select,\"{first}\"")));
        }
        if (state.Problem is { } problem)
        {
            var text = Theme.Label(problem, 11, color: Theme.Orange);
            text.TextWrapping = TextWrapping.Wrap;
            text.MaxLines = 2;
            below.Children.Add(text);
        }
        if (below.Children.Count > 0) stack.Children.Add(below);
        return stack;
    }

    FrameworkElement Chip(Message message, MailAttachment file, FileState state)
    {
        var grid = new Grid { ColumnSpacing = 7 };
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var main = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 7 };
        var icon = Theme.Icon(FileGlyph(file), 14, Theme.Blue);
        icon.Width = 16;
        main.Children.Add(icon);
        var words = new StackPanel { MaxWidth = 170 };
        var name = Theme.Label(file.Name, 11.5, FontWeights.Medium);
        words.Children.Add(name);
        words.Children.Add(Theme.Label(Format.Size(file.Size), 10, color: Theme.Secondary));
        main.Children.Add(words);
        grid.Children.Add(Parts.Plain(main, () => Open(message, file), $"{file.Name} · {Format.Size(file.Size)}"));

        FrameworkElement arrow = state.Loading.Contains(file.Id)
            ? new ProgressRing { IsActive = true, Width = 14, Height = 14 }
            : Theme.Icon(Glyphs.Download, 14, Theme.Secondary);
        var download = Parts.Plain(new Border { Width = 20, Height = 20, Child = arrow, Background = Theme.Transparent },
            () => Download(message, [file]), "Download to " + Model.Downloads.Name);
        arrow.HorizontalAlignment = HorizontalAlignment.Center;
        Grid.SetColumn(download, 1);
        grid.Children.Add(download);

        var chip = new Border
        {
            Padding = new Thickness(9, 6, 6, 6), CornerRadius = new CornerRadius(9), Background = Theme.Background,
            BorderBrush = Theme.CardBorder, BorderThickness = new Thickness(1), Child = grid,
        };
        var menu = new MenuFlyout();
        void Item(string text, string glyph, Action action)
        {
            var item = new MenuFlyoutItem { Text = text, Icon = new FontIcon { Glyph = glyph } };
            item.Click += (_, _) => action();
            menu.Items.Add(item);
        }
        Item("Open", "", () => Open(message, file));
        Item("Download to " + Model.Downloads.Name, Glyphs.Download, () => Download(message, [file]));
        Item("Save As…", "", () => _ = SaveAsAsync(message, file));
        chip.ContextFlyout = menu;
        return chip;
    }

    static string FileGlyph(MailAttachment file)
    {
        var type = file.Type;
        if (type.StartsWith("image/")) return "";
        if (type == "application/pdf") return "";
        if (type.Contains("zip") || type.Contains("compressed")) return "";
        if (type.Contains("spreadsheet") || type.Contains("excel") || file.Name.EndsWith(".csv", StringComparison.OrdinalIgnoreCase)) return "";
        if (type.StartsWith("audio/")) return "";
        if (type.StartsWith("video/")) return "";
        return Glyphs.Document;
    }

    /// Kinds of file that would run as programs: never opened straight from an email, only shown in their folder.
    static readonly HashSet<string> Runnable = new(StringComparer.OrdinalIgnoreCase)
    {
        ".exe", ".com", ".bat", ".cmd", ".scr", ".pif", ".msi", ".msp", ".ps1", ".psm1", ".vbs", ".vbe", ".js", ".jse", ".wsf",
        ".wsh", ".hta", ".lnk", ".reg", ".cpl", ".jar", ".msc", ".scf", ".url", ".appref-ms", ".iso", ".img", ".vhd", ".vhdx",
    };

    void Run(Message message, MailAttachment file, Func<string, Task> then)
    {
        var state = files.TryGetValue(message.Id, out var s) ? s : files[message.Id] = new FileState();
        state.Loading.Add(file.Id);
        state.Problem = null;
        Render();
        _ = Go();

        async Task Go()
        {
            try { await then(await store.FileForAsync(file)); }
            catch (Exception error) { state.Problem = error.Message; }
            state.Loading.Remove(file.Id);
            Render();
        }
    }

    void Open(Message message, MailAttachment file) => Run(message, file, async path =>
    {
        if (Runnable.Contains(Path.GetExtension(path)))
        {
            Process.Start("explorer.exe", $"/select,\"{path}\"");   // look before running anything from an email
            return;
        }
        await Launcher.LaunchFileAsync(await Windows.Storage.StorageFile.GetFileFromPathAsync(path));
    });

    void Download(Message message, List<MailAttachment> attachments)
    {
        var state = files.TryGetValue(message.Id, out var s) ? s : files[message.Id] = new FileState();
        foreach (var a in attachments) state.Loading.Add(a.Id);
        state.Problem = null;
        Render();
        _ = Go();

        async Task Go()
        {
            try { state.Saved = await store.DownloadAsync(attachments); }
            catch (Exception error) { state.Problem = $"Couldn't save to {Model.Downloads.Name}: {error.Message}"; }
            foreach (var a in attachments) state.Loading.Remove(a.Id);
            Render();
        }
    }

    async Task SaveAsAsync(Message message, MailAttachment file)
    {
        var picker = new FileSavePicker { SuggestedFileName = Path.GetFileNameWithoutExtension(file.Name), SuggestedStartLocation = PickerLocationId.Downloads };
        var ext = Path.GetExtension(file.Name);
        picker.FileTypeChoices.Add(ext.Length > 0 ? ext.TrimStart('.').ToUpperInvariant() + " file" : "File", [ext.Length > 0 ? ext : "."]);
        WinRT.Interop.InitializeWithWindow.Initialize(picker, App.WindowHandle);
        if (await picker.PickSaveFileAsync() is not { } target) return;
        Run(message, file, path =>
        {
            File.Copy(path, target.Path, overwrite: true);
            files[message.Id].Saved = [target.Path];
            return Task.CompletedTask;
        });
    }

    // Invitations and unsubscribing

    /// A calendar invitation: what, when, where and who from, with Accept, Maybe and Decline (your answer shows once
    /// given, and can be changed). A cancelled event just says so.
    FrameworkElement InviteCard(Invite invite, Message message)
    {
        var answered = store.AnswerFor(invite);
        var sending = answering.Contains(message.Id);
        var cancelled = invite.Kind == Invite.InviteKind.Cancelled;
        var stack = new StackPanel { Spacing = 8 };
        var top = new Grid { ColumnSpacing = 10 };
        top.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(24) });
        top.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        top.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var icon = Theme.Icon("", 18, cancelled ? Theme.Red : Theme.Blue);
        icon.VerticalAlignment = VerticalAlignment.Top;
        top.Children.Add(icon);
        var words = new StackPanel { Spacing = 2 };
        var title = Theme.Label(invite.Summary, 14, FontWeights.SemiBold);
        title.TextDecorations = cancelled ? Windows.UI.Text.TextDecorations.Strikethrough : Windows.UI.Text.TextDecorations.None;
        title.TextWrapping = TextWrapping.Wrap;
        words.Children.Add(title);
        if (invite.When.Length > 0) words.Children.Add(Theme.Label(invite.When, 12.5));
        if (invite.Location is { } location)
        {
            var place = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 5 };
            place.Children.Add(Theme.Icon("", 11, Theme.Secondary));
            var text = Theme.Label(location, 12, color: Theme.Secondary);
            text.IsTextSelectionEnabled = true;
            place.Children.Add(text);
            words.Children.Add(place);
        }
        if (invite.Organizer is { } organizer) words.Children.Add(Theme.Label("From " + organizer.DisplayName, 12, color: Theme.Secondary));
        Grid.SetColumn(words, 1);
        top.Children.Add(words);
        FrameworkElement? status = cancelled ? Theme.Label("Cancelled", 12, FontWeights.SemiBold, Theme.Red)
            : answered is { } a && !sending ? Theme.Label(Invite.Done(a), 12, FontWeights.SemiBold, a == Invite.Answer.Declined ? Theme.Secondary : Theme.Blue)
            : null;
        if (status != null)
        {
            status.VerticalAlignment = VerticalAlignment.Top;
            Grid.SetColumn(status, 2);
            top.Children.Add(status);
        }
        stack.Children.Add(top);

        if (invite.Kind == Invite.InviteKind.Request)
        {
            var buttons = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, Margin = new Thickness(34, 0, 0, 0) };
            foreach (var answer in Enum.GetValues<Invite.Answer>())
            {
                var chosen = answered == answer;
                var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 5 };
                row.Children.Add(Theme.Icon(Invite.Glyph(answer), 11, chosen ? Theme.Blue : Theme.Primary));
                row.Children.Add(Theme.Label(Invite.Title(answer), 12, FontWeights.Medium, chosen ? Theme.Blue : Theme.Primary));
                var pill = new Border
                {
                    Height = 28, Padding = new Thickness(12, 0, 12, 0), CornerRadius = new CornerRadius(14), Child = row,
                    Background = chosen ? new SolidColorBrush(Theme.WithOpacity(Theme.BlueColor, 0.16)) : Theme.PrimaryFaded(0.05),
                };
                var button = Parts.Plain(pill, () =>
                {
                    answering.Add(message.Id);
                    Render();
                    _ = Go();

                    async Task Go()
                    {
                        await store.AnswerAsync(invite, message, answer);
                        answering.Remove(message.Id);
                        Render();
                    }
                });
                button.IsEnabled = !sending;
                buttons.Children.Add(button);
            }
            stack.Children.Add(buttons);
        }
        return new Border
        {
            Padding = new Thickness(12), CornerRadius = new CornerRadius(10), Child = stack,
            Background = new SolidColorBrush(Theme.WithOpacity(Theme.BlueColor, 0.06)),
            BorderBrush = new SolidColorBrush(Theme.WithOpacity(Theme.BlueColor, 0.15)), BorderThickness = new Thickness(1),
        };
    }

    /// "Unsubscribe" on a mailing list's email: asks first (with the choice to archive it too), then does it by itself
    /// where the sender allows, or opens their page to finish.
    FrameworkElement UnsubscribeButton(MailThread thread, Message message)
    {
        if (store.IsUnsubscribed(message))
        {
            var done = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4 };
            done.Children.Add(Theme.Icon("", 10, Theme.Secondary));
            done.Children.Add(Theme.Label("Unsubscribed", 11, FontWeights.Medium, Theme.Secondary));
            return done;
        }
        if (unsubscribing.Contains(message.Id)) return new ProgressRing { IsActive = true, Width = 12, Height = 12 };
        var button = Parts.Plain(Theme.Label("Unsubscribe", 11, FontWeights.Medium, Theme.Blue), () => _ = AskAsync(),
            "Stop emails from " + message.From.Email);
        return button;

        async Task AskAsync()
        {
            var dialog = new ContentDialog
            {
                XamlRoot = Root.XamlRoot, RequestedTheme = Theme.IsDark ? ElementTheme.Dark : ElementTheme.Light,
                Title = $"Unsubscribe from {message.From.DisplayName}?",
                Content = $"Dew Mail will ask {message.From.Email} to stop sending you emails.",
                PrimaryButtonText = "Unsubscribe", SecondaryButtonText = "Unsubscribe and Archive", CloseButtonText = "Cancel",
                DefaultButton = ContentDialogButton.Primary,
            };
            var choice = await dialog.ShowAsync();
            if (choice == ContentDialogResult.None) return;
            unsubscribing.Add(message.Id);
            Render();
            var outcome = await store.UnsubscribeAsync(message);
            unsubscribing.Remove(message.Id);
            Render();
            switch (outcome)
            {
                case MailStore.UnsubscribeOutcome.FinishOnPage page:
                    await Launcher.LaunchUriAsync(new Uri(page.Url));
                    break;
                case MailStore.UnsubscribeOutcome.Failed failed:
                    await new ContentDialog
                    {
                        XamlRoot = Root.XamlRoot, RequestedTheme = dialog.RequestedTheme, Title = "Couldn't unsubscribe",
                        Content = failed.Reason, CloseButtonText = "OK",
                    }.ShowAsync();
                    return;
            }
            if (choice == ContentDialogResult.Secondary) store.Archive(thread.Id);
        }
    }
}
